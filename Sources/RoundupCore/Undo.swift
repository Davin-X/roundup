import Darwin
import Foundation

/// What an undo did. Items in `failures` stay in the journal for another try; the rest are gone from it.
public struct Undone: Sendable {
    public let operation: Operation
    /// Files moved back, or copies moved to the Trash.
    public var undone = 0
    /// Targets that were no longer there, so there was nothing to undo; dropped from the journal.
    public var gone: [String] = []
    /// Items left as they are, by original path.
    public var failures: [Failure] = []
    /// Cancelled before the end: the items not reached stay in the journal.
    public var cancelled = false
}

/// The latest journal in `folder`, or `noJournal`.
public func latestJournal(in folder: String = journalFolder) throws -> String {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    guard let last = names.filter({ $0.hasSuffix(".journal") && journalHasChanges(folder + "/" + $0) }).sorted().last else {
        throw RoundupError.noJournal(folder)
    }
    return folder + "/" + last
}

/// Ignore operation-only journals left by a run cancelled before its first change.
private func journalHasChanges(_ path: String) -> Bool {
    guard let data = FileManager.default.contents(atPath: path), !data.isEmpty else { return false }
    var fields = data.split(separator: 0, omittingEmptySubsequences: false)
    if data.last != 0 { fields.removeLast() } // drop a field cut short by a crash
    if fields.last?.isEmpty == true { fields.removeLast() } // trailing NUL
    guard let operation = fields.first, operation == Data("move".utf8) || operation == Data("copy".utf8) else { return false }
    let pairFields = fields.count - 1
    return pairFields >= 2 && pairFields.isMultiple(of: 2)
}

/// Undoes the run that wrote `journal`, last pair first, with the folders of its targets locked:
/// a move goes back with an exclusive rename, recreating missing folders; a copy goes to the Trash.
/// Then rewrites the journal to hold only the failures, or removes it when nothing failed.
public func undo(_ journal: String, timeout: Double = 30) throws -> Undone {
    guard let data = FileManager.default.contents(atPath: journal) else { throw RoundupError.notFound(journal) }
    var fields = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    fields.removeLast() // empty after the final NUL, or a field cut short by a crash
    guard let first = fields.first, first == "move" || first == "copy" else { throw RoundupError.notFound(journal) }
    let operation: Operation = first == "move" ? .move : .copy
    let pairs = stride(from: 1, to: fields.count - 1, by: 2).map { (source: fields[$0], target: fields[$0 + 1]) }

    // A target folder that is gone can't be locked; its items are reported as gone below.
    let folders = Set(pairs.map { ($0.target as NSString).deletingLastPathComponent }).compactMap { path -> Destination? in
        var st = stat()
        guard stat(path, &st) == 0 else { return nil }
        return Destination(path: path, identity: FolderIdentity(device: st.st_dev, file: st.st_ino))
    }
    let locks = try lock(folders, timeout: timeout)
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
        do {
            if operation == .copy { try trash(target) } else { try moveBack(target, to: source, hiddenHalf: hiddenHalf) }
            result.undone += hiddenHalf ? 0 : 1
        } catch RoundupError.cancelled { // partway through copying one back across volumes
            result.cancelled = true
            kept += pairs[...i].reversed()
            break
        } catch is Gone {
            if !hiddenHalf { result.gone.append(target) }
        } catch let failed as Failed {
            result.failures.append(Failure(source: hiddenHalf ? pairs[i - 1].source : source, reason: failed.reason))
            kept.append(pairs[i])
            if hiddenHalf { // its first half can't go back without it
                kept.append(pairs[i - 1])
                i -= 1
            }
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

/// Nothing at the target: nothing to undo.
private struct Gone: Error {}

private func exists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
}

private func trash(_ path: String) throws {
    guard exists(path) else { throw Gone() }
    do { try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil) } catch {
        throw Failed(reason: error.localizedDescription)
    }
}

/// Puts `target` back at `source`, never over a file. Across volumes it copies back, then removes `target`.
private func moveBack(_ target: String, to source: String, hiddenHalf: Bool) throws {
    // A crash after the copy landed but before the hidden original was removed: the target is a spare copy.
    if hiddenHalf && exists(source) {
        if exists(target) { try trash(target) }
        return
    }
    guard exists(target) else { throw Gone() }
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
    let temp = try copyToTemp(file, into: folder)
    guard renameExclusive(folder, temp, folder, (source as NSString).lastPathComponent) == 0 else {
        let code = errno
        unlinkat(folder, temp, 0)
        throw code == EEXIST ? Failed(reason: "the original path is taken; it stays at \(target)") : Failed(code)
    }
    unlink(target)
}
