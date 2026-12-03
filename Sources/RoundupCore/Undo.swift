import CryptoKit
import Darwin
import Foundation

/// What an undo did. Items in `failures` stay in the journal for another try; the rest are gone from it.
public struct Undone: Sendable {
    public let operation: Operation
    /// Files moved back, or copies moved to the Trash.
    public var undone = 0
    /// Targets that were no longer there (not just out of reach), so there was nothing to undo; dropped from the journal.
    public var gone: [String] = []
    /// Items left as they are, by original path.
    public var failures: [Failure] = []
    /// Cancelled before the end: the items not reached stay in the journal.
    public var cancelled = false
}

/// The latest journal in `folder`, or `noJournal`.
public func latestJournal(in folder: String = journalFolder) throws -> String {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    guard let last = names.sorted().last(where: { $0.hasSuffix(".journal") && journalHasChanges(folder + "/" + $0) }) else {
        throw RoundupError.noJournal(folder)
    }
    return folder + "/" + last
}

/// Ignore operation-only journals left by a run cancelled before its first change.
private func journalHasChanges(_ path: String) -> Bool {
    // Only the start is read: the app asks at launch, and a journal can be large. Room for the longest first pair.
    guard let file = FileHandle(forReadingAtPath: path), let data = try? file.read(upToCount: 64 * 1024),
          let fields = journalFields(data) else { return false }
    return fields.count >= 3 // one whole pair; undo drops a source with no target
}

/// The operation, then the paths; nil when `data` isn't a journal.
private func journalFields(_ data: Data) -> [Data]? {
    var fields = data.split(separator: 0, omittingEmptySubsequences: false)
    fields.removeLast() // empty after the final NUL, or a field cut short by a crash
    guard let operation = fields.first, operation == Data("move".utf8) || operation == Data("copy".utf8) else { return nil }
    return fields
}

/// Undoes the run that wrote `journal`, last pair first, with the journal and the folders of its targets locked:
/// a move goes back with an exclusive rename, recreating missing folders; a copy goes to the Trash
/// only while its original still holds the same bytes.
/// Then rewrites the journal to hold only the failures, or removes it when nothing failed.
public func undo(_ journal: String, timeout: Double = 30) throws -> Undone {
    let deadline = Date().addingTimeInterval(timeout)
    let journalLock = try lockJournal(journal, until: deadline)
    defer { close(journalLock) }
    guard let data = FileManager.default.contents(atPath: journal) else { throw RoundupError.notFound(journal) }
    guard let fields = journalFields(data)?.map({ String(decoding: $0, as: UTF8.self) }) else { throw RoundupError.notFound(journal) }
    let first = fields[0]
    let operation: Operation = first == "move" ? .move : .copy
    let pairs = stride(from: 1, to: fields.count - 1, by: 2).map { (source: fields[$0], target: fields[$0 + 1]) }

    // A target folder that is gone can't be locked; its items are reported as gone below.
    let folders = Set(pairs.map { ($0.target as NSString).deletingLastPathComponent }).compactMap { path -> Destination? in
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Destination(path: path, identity: FolderIdentity(device: st.st_dev, file: st.st_ino))
    }
    let locks = try lock(folders, timeout: deadline.timeIntervalSinceNow)
    defer { withExtendedLifetime(locks) {} }

    var result = Undone(operation: operation)
    var kept: [(source: String, target: String)] = []
    var i = pairs.count - 1
    while i >= 0 {
        if Task.isCancelled {
            result.cancelled = true
            kept += pairs[...i].reversed()
            break
        }
        let (source, target) = pairs[i]
        // The second half of a cross-volume move: its source is the hidden name the first half made.
        let hiddenHalf = operation == .move && i > 0 && pairs[i - 1].target == source
        let stagedTemp = operation == .copy && i + 1 < pairs.count && pairs[i + 1].source == target
        do {
            if operation == .copy {
                let published = i > 0 && pairs[i - 1].target == source
                if isStaged(target) {
                    try trash(target) // unfinished: nobody has seen it, so there is nothing to compare
                } else if try published && exists(source) {
                    // The final rename never happened, so whatever is at `target` isn't ours. The staged copy is next.
                } else {
                    guard try exists(target) else { throw Gone() }
                    let original = published ? pairs[i - 1].source : source
                    // shortcut: an edit between this compare and the move to the Trash goes with it, where it can be put back.
                    guard try exists(original), try sameContents(original, target) else {
                        throw Failed(reason: "the copy changed or its original is gone; it stays at \(target)")
                    }
                    try trash(target)
                    result.undone += 1
                    if published { i -= 1 } // skip the staged temp after removing the final copy
                }
            } else if try pairs[chainStart(pairs, i)...i].allSatisfy({ try !exists($0.target) })
                        && !exists(pairs[chainStart(pairs, i)].source) {
                // At none of its names: perhaps a renamed folder, so the whole chain is kept.
                throw Failed(reason: "the moved file is missing; it was last at \(target)")
            } else if hiddenHalf, i > 1, pairs[i - 2].target == pairs[i - 1].source,
                      try exists(target), try !exists(source) {
                // The staged copy has already been published. Keep its final name if undo fails.
                try moveBack(target, to: pairs[i - 1].source, hiddenHalf: true)
                i -= 1
            } else {
                try moveBack(target, to: source, hiddenHalf: hiddenHalf)
                result.undone += hiddenHalf ? 0 : 1
            }
        } catch RoundupError.cancelled { // partway through comparing a copy, or copying one back across volumes
            result.cancelled = true
            kept += pairs[...i].reversed()
            break
        } catch is Gone {
            if !hiddenHalf && !stagedTemp && !(operation == .copy && isStaged(target)) { result.gone.append(target) }
        } catch let failed as Failed {
            let first = chainStart(pairs, i)
            result.failures.append(Failure(source: pairs[first].source, reason: failed.reason))
            kept += pairs[first...i].reversed()
            i = first
        }
        i -= 1
    }

    if kept.isEmpty {
        unlink(journal)
    } else {
        let bytes = Data(([first] + kept.reversed().flatMap { [$0.source, $0.target] }).flatMap { Array($0.utf8) + [0] })
        let temp = journal + ".new" // not `.journal`, so a crash here never leaves a second "latest"
        guard FileManager.default.createFile(atPath: temp, contents: bytes, attributes: [.posixPermissions: 0o600]),
              rename(temp, journal) == 0 else {
            unlink(temp)
            result.failures.append(Failure(source: journal, reason: "can't rewrite the undo journal; undoing it again is safe"))
            return result
        }
    }
    return result
}

/// The first pair of the chain of steps for one file that ends at `i`.
private func chainStart(_ pairs: [(source: String, target: String)], _ i: Int) -> Int {
    var first = i
    while first > 0 && pairs[first - 1].target == pairs[first].source { first -= 1 }
    return first
}

/// Whether `path` is a staged copy's temporary name, as `tempName` makes them.
private func isStaged(_ path: String) -> Bool {
    let name = (path as NSString).lastPathComponent
    return name.hasPrefix(".roundup-") && name.utf8.count == 15
}

/// Whether `copy` still holds what `original` does: a link's destination, or a file's bytes.
private func sameContents(_ original: String, _ copy: String) throws -> Bool {
    var a = stat(), b = stat()
    guard lstat(original, &a) == 0, lstat(copy, &b) == 0 else { throw Failed() }
    guard a.st_mode & S_IFMT == b.st_mode & S_IFMT else { return false }
    do {
        if a.st_mode & S_IFMT == S_IFLNK {
            let links = FileManager.default
            return try links.destinationOfSymbolicLink(atPath: original) == links.destinationOfSymbolicLink(atPath: copy)
        }
        guard a.st_mode & S_IFMT == S_IFREG, a.st_size == b.st_size else { return false }
        let first = try FileHandle(forReadingFrom: URL(fileURLWithPath: original))
        let second = try FileHandle(forReadingFrom: URL(fileURLWithPath: copy))
        var same = true, more = true
        while same && more {
            if Task.isCancelled { throw RoundupError.cancelled }
            try autoreleasepool {
                let x = try first.read(upToCount: 1 << 20) ?? Data(), y = try second.read(upToCount: 1 << 20) ?? Data()
                same = x == y
                more = !x.isEmpty
            }
        }
        return same
    } catch RoundupError.cancelled { throw RoundupError.cancelled } catch {
        throw Failed(reason: error.localizedDescription)
    }
}

/// The name a file is copied back under. Fixed per target, so undoing again clears what a killed undo left.
// shortcut: the partial file stays until then; journal the copy back if abandoned undos matter.
func backName(_ target: String) -> String {
    ".roundup-" + SHA256.hash(data: Data(target.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".partial"
}

/// Waits for the run writing `journal`, or another undo of it, to end; closing the handle releases the lock.
private func lockJournal(_ journal: String, until deadline: Date) throws -> Int32 {
    while true {
        let fd = open(journal, O_RDONLY)
        guard fd >= 0 else { throw RoundupError.notFound(journal) }
        guard waitForLock(fd, until: deadline) else {
            close(fd)
            throw RoundupError.lockTimeout
        }
        var opened = stat(), current = stat()
        if fstat(fd, &opened) == 0, stat(journal, &current) == 0,
           opened.st_dev == current.st_dev, opened.st_ino == current.st_ino { return fd }
        close(fd) // another undo removed or rewrote it meanwhile
    }
}

/// Nothing at the target: nothing to undo.
private struct Gone: Error {}

/// Whether something is at `path`; fails when that can't be told, so the item stays in the journal.
private func exists(_ path: String) throws -> Bool {
    var st = stat()
    if lstat(path, &st) == 0 { return true }
    guard errno == ENOENT || errno == ENOTDIR else { throw Failed() }
    // shortcut: only drives under /Volumes are recognised as disconnected; record the volume in the journal if others matter.
    let parts = path.split(separator: "/", maxSplits: 2)
    if parts.count > 1, parts[0] == "Volumes" {
        var volume = stat(), boot = stat()
        guard stat("/Volumes/\(parts[1])", &volume) == 0, stat("/Volumes", &boot) == 0, volume.st_dev != boot.st_dev else {
            throw Failed(reason: "the drive \(parts[1]) isn't connected")
        }
    }
    return false
}

private func trash(_ path: String) throws {
    guard try exists(path) else { throw Gone() }
    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) } catch {
        throw Failed(reason: error.localizedDescription)
    }
}

/// Puts `target` back at `source`, never over a file. Across volumes it copies back, then removes `target`.
private func moveBack(_ target: String, to source: String, hiddenHalf: Bool) throws {
    // A crash after the copy landed but before the hidden original was removed: the target is a spare copy.
    if try hiddenHalf && exists(source) {
        if try exists(target) { try trash(target) }
        return
    }
    guard try exists(target) else { throw Gone() }
    let parent = (source as NSString).deletingLastPathComponent
    // mkdir, not FileManager, which would store an accented name decomposed and so not as it was.
    do { _ = try makeFolders(parent) } catch { throw Failed(reason: "can't recreate \(parent)") }
    if renameExclusive(AT_FDCWD, target, AT_FDCWD, source) == 0 { return }
    guard errno == EXDEV else { throw errno == EEXIST ? Failed(reason: "the original path is taken; it stays at \(target)") : Failed() }

    let file = open(target, O_RDONLY | O_SYMLINK)
    guard file >= 0 else { throw Failed() }
    defer { close(file) }
    let folder = open(parent, O_RDONLY | O_DIRECTORY)
    guard folder >= 0 else { throw Failed() }
    defer { close(folder) }
    var opened = stat()
    fstat(file, &opened)
    let temp = backName(target)
    unlinkat(folder, temp, 0)
    _ = try copyToTemp(file, into: folder, name: temp, sync: true)
    let changed = Failed(reason: "it changed while it was being moved back; it stays at \(target)")
    guard identity(at: AT_FDCWD, target) == identity(opened) else {
        unlinkat(folder, temp, 0)
        throw changed
    }
    guard renameExclusive(folder, temp, folder, (source as NSString).lastPathComponent) == 0 else {
        let code = errno
        unlinkat(folder, temp, 0)
        throw code == EEXIST ? Failed(reason: "the original path is taken; it stays at \(target)") : Failed(code)
    }
    fsync(folder) // the copy's new name; not every volume can sync a folder
    guard identity(at: AT_FDCWD, target) == identity(opened) else { throw changed }
    unlink(target)
}
