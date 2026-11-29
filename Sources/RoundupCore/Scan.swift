import Darwin
import Foundation

/// One file or symlink found in the selection.
public struct Item: Sendable, Hashable {
    public let path: String
    /// Lowercased final extension, or "." for none.
    public let type: String
    /// The selected items it was found through (a file can be selected directly and through its folder).
    public internal(set) var roots: [String]
}

/// The file list, taken once, sorted by the UTF-8 bytes of each path.
public struct Scan: Sendable {
    /// The selection, with symlinks resolved in each item's parent.
    public let roots: [String]
    public let items: [Item]
    /// Folders inside the selection that couldn't be listed (permissions, or access macOS was told to deny):
    /// nothing in them is in `items`.
    public let unreadable: [String]
    /// Folders macOS shows as one file (apps, photo libraries): taking files out breaks them, so nothing in them is in `items`.
    public let packages: [String]

    /// One entry per type, by count (largest first) then by name, as `--types` prints them.
    /// Counted once here: the app reads it on every redraw.
    public let types: [(type: String, count: Int)]

    init(roots: [String], items: [Item], unreadable: [String], packages: [String]) {
        self.roots = roots
        self.items = items
        self.unreadable = unreadable
        self.packages = packages
        types = Dictionary(items.map { ($0.type, 1) }, uniquingKeysWith: +)
            .map { (type: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.type.utf8.lexicographicallyPrecedes($1.type.utf8) }
    }
}

/// Walks the selected items. `depth` 1 is only the files directly inside a selected folder; nil is every level.
public func scan(_ selection: [String], depth: Int? = nil) throws -> Scan {
    if let depth, depth < 1 { throw RoundupError.badDepth }
    let roots = try selection.map(resolveParent)
    var found: [Item] = []
    var unreadable: [String] = []
    var packages: [String] = []
    for (selected, root) in zip(selection, roots) {
        var st = stat()
        guard lstat(root, &st) == 0 else { throw RoundupError.notFound(selected) }
        guard st.st_mode & S_IFMT == S_IFDIR else {
            // A selected file or symlink is one item, whatever the depth, and a symlink is never followed.
            if (root as NSString).lastPathComponent != ".DS_Store" { found.append(item(root, root: root)) }
            continue
        }
        if isPackage(root) { packages.append(root); continue }
        // The enumerator lists a folder it can't read as empty, so each folder is tried by itself.
        guard canList(root), let walk = FileManager.default.enumerator(atPath: root) else { throw RoundupError.notFound(selected) }
        while let relative = walk.nextObject() as? String {
            try Task.checkCancellation()
            if walk.fileAttributes?[.type] as? FileAttributeType == .typeDirectory {
                if let depth, walk.level >= depth { walk.skipDescendants() }
                else if isPackage(root + "/" + relative) {
                    packages.append(root + "/" + relative)
                    walk.skipDescendants()
                } else if !canList(root + "/" + relative) { unreadable.append(root + "/" + relative) }
                continue
            }
            if (relative as NSString).lastPathComponent == ".DS_Store" { continue }
            found.append(item(root + "/" + relative, root: root))
        }
    }
    found.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
    // Duplicates are the same path, compared as bytes; hard links are different paths and both stay.
    var items: [Item] = []
    for next in found {
        if let last = items.last, last.path.utf8.elementsEqual(next.path.utf8) {
            items[items.count - 1].roots += next.roots
        } else {
            items.append(next)
        }
    }
    return Scan(roots: roots, items: items, unreadable: unreadable, packages: packages)
}

private func isPackage(_ folder: String) -> Bool {
    (try? URL(fileURLWithPath: folder, isDirectory: true).resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
}

private func canList(_ folder: String) -> Bool {
    guard let open = opendir(folder) else { return false }
    closedir(open)
    return true
}

private func item(_ path: String, root: String) -> Item {
    Item(path: path, type: fileType((path as NSString).lastPathComponent), roots: [root])
}

/// The type of a file name: its final extension lowercased, or "." when it has none (`README`, `.env`, `name.`).
public func fileType(_ name: String) -> String {
    let ext = splitName(name).ext
    return ext.isEmpty ? "." : String(ext.dropFirst()).lowercased()
}

/// Splits a file name into the part before its final extension and the extension with its dot.
public func splitName(_ name: String) -> (base: String, ext: String) {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
        return (name, "")
    }
    return (String(name[..<dot]), String(name[dot...]))
}

/// Parses an `--ext` list: commas or spaces, optional leading `.` or `*.`, any case. A lone `.` means no extension.
/// A list with no type in it throws `badTypes`.
public func parseTypes(_ list: String) throws -> [String] {
    let tokens = list.split(whereSeparator: { $0 == "," || $0 == " " })
    guard !tokens.isEmpty else { throw RoundupError.badTypes(list) }
    return try tokens.map { token in
        if token == "." { return "." }
        var type = Substring(token)
        if type.hasPrefix("*") { type = type.dropFirst() }
        if type.hasPrefix(".") { type = type.dropFirst() }
        guard !type.isEmpty else { throw RoundupError.badTypes(String(token)) }
        return type.lowercased()
    }
}

/// Resolves symlinks in the parent folder only, so a selected symlink stays itself.
func resolveParent(_ path: String) throws -> String {
    let ns = path as NSString
    let name = ns.lastPathComponent
    if name == "/" || name == "." || name == ".." {
        guard let real = realPath(path) else { throw RoundupError.notFound(path) }
        return real
    }
    let parent = ns.deletingLastPathComponent
    guard let real = realPath(parent.isEmpty ? "." : parent) else { throw RoundupError.notFound(path) }
    return (real == "/" ? "" : real) + "/" + name
}

func realPath(_ path: String) -> String? {
    guard let resolved = realpath(path, nil) else { return nil }
    defer { free(resolved) }
    return String(cString: resolved)
}
