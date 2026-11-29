import CryptoKit
import Darwin
import Foundation

public enum RoundupError: Error, Equatable, Sendable {
    case badDepth
    case badTypes(String)
    case badTemplate(String)
    case badName(source: String, name: String)
    case notAFolder(String)
    case notFound(String)
    case planChanged
    case lockTimeout
    /// The journal at this path can't be created or written.
    case journalFailed(String)
    /// This source changed, or this target appeared, since the plan: the run stopped.
    case stale(String)
    /// A swapped-in file could not be put back and stays at this path, in the journal.
    case notPutBack(String)
    case cancelled
    /// No journal in this folder to undo.
    case noJournal(String)
}

public enum Operation: String, Sendable {
    case move = "M"
    case copy = "C"
}

/// What to do with a scan. A type `routes` names goes to its folder, every other type to `to`; nil leaves them in place.
public struct Request: Sendable {
    public var operation: Operation
    public var to: String?
    public var routes: [String: String]
    /// A template (see `template(forNewName:)`); nil keeps the names.
    public var rename: String?
    /// Paths of scanned items to leave in place.
    public var excluded: Set<String>
    /// File names chosen by path (see `newName`), used as they are instead of `rename`.
    public var names: [String: String]

    public init(_ operation: Operation, to: String? = nil, routes: [String: String] = [:], rename: String? = nil, excluded: Set<String> = [],
                names: [String: String] = [:]) {
        self.operation = operation
        self.to = to
        self.routes = routes
        self.rename = rename
        self.excluded = excluded
        self.names = names
    }
}

/// A folder's identity: device and file number.
public struct FolderIdentity: Sendable, Hashable {
    public let device: Int32
    public let file: UInt64
}

/// A source's identity from `lstat`, so a different file at the same path is noticed.
public struct SourceIdentity: Sendable, Hashable {
    public let device: Int32
    public let file: UInt64
    public let size: Int64
    public let mtimeSeconds: Int
    public let mtimeNanoseconds: Int
}

public struct Destination: Sendable, Hashable {
    public let path: String
    /// nil when the folder does not exist yet.
    public let identity: FolderIdentity?
}

public struct Row: Sendable, Hashable {
    public let source: String
    public let identity: SourceIdentity
    public let target: String
    public let destination: String
}

public struct Plan: Sendable {
    public let operation: Operation
    /// The destinations that receive rows, sorted.
    public let destinations: [Destination]
    /// Grouped by destination, then in scan order.
    public let rows: [Row]
    /// Files left alone because they are already in their destination, or in a selected destination folder.
    public let skipped: Int
    /// Rows whose contents are only in the cloud (iCloud Drive, not downloaded). macOS downloads one when
    /// it is read, so it can be slow, fails offline, and a cancel waits for the download.
    public let inCloud: Int
    public let fingerprint: String
}

public func plan(_ scan: Scan, _ request: Request) throws -> Plan {
    if let rename = request.rename { try checkTemplate(rename) }

    let rootFolders = Set(scan.roots.compactMap { lstatFolder($0) })
    var canonicalOf: [String: String] = [:]
    var identities: [String: FolderIdentity] = [:]
    for requested in Set(request.routes.values).union(request.to.map { [$0] } ?? []) {
        let path = canonical(requested)
        canonicalOf[requested] = path
        var st = stat()
        if stat(path, &st) == 0 {
            guard st.st_mode & S_IFMT == S_IFDIR else { throw RoundupError.notAFolder(requested) }
            identities[path] = FolderIdentity(device: st.st_dev, file: st.st_ino)
        }
    }
    let destinationFolders = Set(identities.values)
    let skippedRoots = Set(scan.roots.filter { lstatFolder($0).map(destinationFolders.contains) ?? false })

    var taken: [(item: Item, identity: SourceIdentity, destination: String)] = []
    var skipped = 0
    var inCloud = 0
    var parentFolders: [String: FolderIdentity?] = [:]
    // A destination can sit inside a selected folder (sorting a folder into its own subfolders).
    // Files already anywhere below such a destination stay put, so a second run changes nothing.
    // Per folder: 0 = no selected folder above, 1 = a selected folder above, 2 = a destination at or below that folder.
    var reach: [String: Int] = [:]
    func below(_ folder: String) -> Int {
        if let known = reach[folder] { return known }
        let id = statFolder(folder)
        var r = 0
        if let id, folder != "/" {
            if rootFolders.contains(id) { r = destinationFolders.contains(id) ? 2 : 1 }
            else { let up = below((folder as NSString).deletingLastPathComponent); r = up == 0 ? 0 : destinationFolders.contains(id) ? 2 : up }
        }
        reach[folder] = r
        return r
    }
    for item in scan.items {
        try Task.checkCancellation()
        if request.excluded.contains(item.path) { continue }
        guard let requested = request.routes[item.type] ?? request.to, let destination = canonicalOf[requested] else { continue }
        let parent = (item.path as NSString).deletingLastPathComponent
        if parentFolders[parent] == nil { parentFolders[parent] = statFolder(parent) }
        if item.roots.allSatisfy(skippedRoots.contains) || (identities[destination] != nil && parentFolders[parent]! == identities[destination])
            || below(parent) == 2 {
            skipped += 1
            continue
        }
        var st = stat()
        guard lstat(item.path, &st) == 0 else { continue } // gone since the scan
        let identity = SourceIdentity(device: st.st_dev, file: st.st_ino, size: st.st_size,
                                      mtimeSeconds: st.st_mtimespec.tv_sec, mtimeNanoseconds: st.st_mtimespec.tv_nsec)
        if isDataless(st.st_flags) { inCloud += 1 }
        taken.append((item, identity, destination))
    }

    let groups = Dictionary(grouping: taken, by: \.destination)
    let destinations = groups.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    var rows: [Row] = []
    for destination in destinations {
        let group = groups[destination]!
        // Names compare as on a default Mac volume, and existing files count.
        var reserved = Set(((try? FileManager.default.contentsOfDirectory(atPath: destination)) ?? []).map(folded))
        for (index, entry) in group.enumerated() {
            let original = (entry.item.path as NSString).lastPathComponent
            var name = request.names[entry.item.path] ?? request.rename.map { render($0, name: original, n: index + 1, count: group.count) } ?? original
            try checkName(name, source: entry.item.path)
            if reserved.contains(folded(name)) {
                let (base, ext) = splitName(name)
                var k = 2
                while reserved.contains(folded("\(base) (\(k))\(ext)")) { k += 1 }
                name = "\(base) (\(k))\(ext)"
                try checkName(name, source: entry.item.path)
            }
            reserved.insert(folded(name))
            rows.append(Row(source: entry.item.path, identity: entry.identity, target: destination + "/" + name, destination: destination))
        }
    }

    let planned = destinations.map { Destination(path: $0, identity: identities[$0]) }
    return Plan(operation: request.operation, destinations: planned, rows: rows, skipped: skipped, inCloud: inCloud,
                fingerprint: fingerprint(request.operation, planned, rows))
}

/// `name` without its letter case. Neither step is enough alone: macOS takes "ος" and "ΟΣ" as one name, and "ᲀ" and "В".
func folded(_ name: String) -> String { name.uppercased().folding(options: .caseInsensitive, locale: nil) }

/// A file whose data a file provider has not downloaded.
func isDataless(_ flags: UInt32) -> Bool { flags & UInt32(SF_DATALESS) != 0 }

/// The spec's "Plan check": operation, destinations with identities, then each source, its identity and its target.
/// Fields are NUL-separated, since a path can hold any other byte.
func fingerprint(_ operation: Operation, _ destinations: [Destination], _ rows: [Row]) -> String {
    var text = operation.rawValue + "\0"
    for d in destinations {
        text += d.path + "\0" + (d.identity.map { "\($0.device) \($0.file)" } ?? "missing") + "\0"
    }
    text += "\0"
    for r in rows {
        let id = r.identity
        text += r.source + "\0\(id.device) \(id.file) \(id.size) \(id.mtimeSeconds).\(id.mtimeNanoseconds)\0" + r.target + "\0"
    }
    return SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
}

/// The real path of a folder that may not exist yet: its nearest existing ancestor resolved, the rest appended.
func canonical(_ path: String) -> String {
    if let real = realPath(path) { return real }
    guard path != "." else { return path } // the current folder is gone: stop here, planning then reports it
    let ns = path as NSString
    let parent = canonical(ns.deletingLastPathComponent.isEmpty ? "." : ns.deletingLastPathComponent)
    return (parent == "/" ? "" : parent) + "/" + ns.lastPathComponent
}

private func statFolder(_ path: String) -> FolderIdentity? {
    var st = stat()
    guard stat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
    return FolderIdentity(device: st.st_dev, file: st.st_ino)
}

/// A selected folder, not a symlink to one.
private func lstatFolder(_ path: String) -> FolderIdentity? {
    var st = stat()
    guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return nil }
    return FolderIdentity(device: st.st_dev, file: st.st_ino)
}
