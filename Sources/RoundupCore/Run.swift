import Darwin
import Foundation

public struct Failure: Sendable, Equatable {
    public let source: String
    public let reason: String
}

/// What a run did. Once the journal exists, a run reports here rather than throwing.
public struct Outcome: Sendable {
    public let journal: String
    /// Files moved, or copied.
    public var done = 0
    /// Of those, the ones whose name changed.
    public var renamed = 0
    public let skipped: Int
    public var failures: [Failure] = []
    /// Why the run stopped before the last row: `stale`, `notPutBack`, `journalFailed` or `cancelled`.
    public var stopped: RoundupError?
}

/// Runs `plan`, which was made from `selection`, `depth` and `request`: locks the destinations,
/// plans again and refuses with `planChanged` unless the fingerprint is the same, then moves or
/// copies each row through the open folders, journaling each change before making it.
/// After a move that went through, removes the folders it emptied unless `keep`.
/// `progress` is called before each row.
public func run(_ plan: Plan, selection: [String], depth: Int?, request: Request, keep: Bool = false,
                journals: String = journalFolder, completed: (Row) -> Void = { _ in },
                progress: (Row) -> Void = { _ in }) throws -> Outcome {
    let locks = try lock(plan.destinations)
    defer { withExtendedLifetime(locks) {} }
    let roots: [String]
    let journal: Journal
    do {
        let found = try scan(selection, depth: depth)
        let again = try RoundupCore.plan(found, request)
        // A folder the lock just created was missing when the plan was made.
        let asPlanned = again.destinations.map { locks.created.contains($0.path) ? Destination(path: $0.path, identity: nil) : $0 }
        guard fingerprint(again.operation, asPlanned, again.rows) == plan.fingerprint,
              again.destinations.allSatisfy({ $0.identity == folderIdentity(locks.folders[$0.path]!) })
        else { throw RoundupError.planChanged }
        roots = found.roots
        journal = try Journal(plan.operation, in: journals)
    } catch {
        locks.removeCreated()
        throw error
    }

    var outcome = Outcome(journal: journal.path, skipped: plan.skipped)
    var emptied = Set<String>()
    // Source folders are opened one at a time, as the run reaches them.
    var folder: (path: String, fd: Int32)?
    defer { if let folder, folder.fd >= 0 { close(folder.fd) } }
    for row in plan.rows {
        if Task.isCancelled {
            outcome.stopped = .cancelled
            break
        }
        progress(row)
        let parent = (row.source as NSString).deletingLastPathComponent
        let name = (row.source as NSString).lastPathComponent
        let target = (row.target as NSString).lastPathComponent
        if folder?.path != parent {
            if let folder, folder.fd >= 0 { close(folder.fd) }
            folder = (parent, open(parent, O_RDONLY | O_DIRECTORY))
        }
        let dest = locks.folders[row.destination]!
        let file = File(row: row, journal: journal, folder: folder!.fd, name: name, dest: dest, target: target)
        do {
            guard file.folder >= 0 else { throw errno == ENOENT ? RoundupError.stale(row.source) : Failed() }
            switch plan.operation {
            case .copy: try file.copy()
            case .move where row.identity.device == folderIdentity(dest)?.device: try file.move()
            case .move: try file.moveAcross()
            }
            outcome.done += 1
            if name != target { outcome.renamed += 1 }
            emptied.insert(parent)
        } catch let failed as Failed {
            outcome.failures.append(Failure(source: row.source, reason: failed.reason))
        } catch {
            outcome.stopped = error as? RoundupError
            break
        }
        completed(row)
    }

    if outcome.stopped == nil, plan.operation == .move, !keep { prune(emptied, below: roots) }
    return outcome
}

/// Test-only: called with the row's source in the instant between the last check and the change it guards
/// (before a move's rename, after a copy opens its source, before a cross-volume move removes its hidden original),
/// so race tests can swap a path there; a task-local, so tests running in parallel never see each other's.
enum Race {
    @TaskLocal static var hook: (@Sendable (String) -> Void)?
    /// Called once the bytes of a full copy are over, for a test to change the original mid-move.
    @TaskLocal static var copied: (@Sendable () -> Void)?
}

/// A per-file error: the run reports it and goes on.
struct Failed: Error {
    let reason: String
    init(_ code: Int32 = errno) { reason = String(cString: strerror(code)) }
    init(reason: String) { self.reason = reason }
}

/// One row, worked through open folders: `folder` holds the source `name`, `dest` gets `target`.
private struct File {
    let row: Row
    let journal: Journal
    let folder: Int32
    let name: String
    let dest: Int32
    let target: String

    func move() throws {
        guard identity(at: folder, name) == row.identity else { throw RoundupError.stale(row.source) }
        let mark = try journal.record(row.source, row.target, moved: row.identity)
        Race.hook?(row.source)
        guard renameExclusive(folder, name, dest, target) == 0 else {
            let code = errno
            journal.cut(to: mark)
            if code == EEXIST { throw RoundupError.stale(row.target) }
            if code == ENOENT { throw RoundupError.stale(row.source) }
            throw Failed(code)
        }
        // Swapped in the instant before the rename: not ours, so it goes back.
        guard isPlanned(identity(at: dest, target), on: dest, renamed: true) else {
            guard renameExclusive(dest, target, folder, name) == 0 else { throw RoundupError.notPutBack(row.target) }
            journal.cut(to: mark)
            throw RoundupError.stale(row.source)
        }
    }

    func copy() throws {
        let source = try openChecked(name)
        defer { close(source) }
        Race.hook?(row.source)
        let temp = tempName()
        let tempPath = row.destination + "/" + temp
        let mark = try journal.record(row.source, tempPath)
        do { _ = try copyToTemp(source, into: dest, name: temp) } catch {
            journal.cut(to: mark)
            throw error
        }
        do { try journal.record(tempPath, row.target) } catch {
            unlinkat(dest, temp, 0)
            journal.cut(to: mark)
            throw error
        }
        guard renameExclusive(dest, temp, dest, target) == 0 else {
            let code = errno
            unlinkat(dest, temp, 0)
            journal.cut(to: mark)
            throw code == EEXIST ? RoundupError.stale(row.target) : Failed(code)
        }
    }

    /// The spec's cross-volume move: rename to a hidden name in the source's folder, check it, copy
    /// it, and remove it only once the copy is in place.
    func moveAcross() throws {
        guard identity(at: folder, name) == row.identity else { throw RoundupError.stale(row.source) }
        var hidden = tempName()
        while identity(at: folder, hidden) != nil { hidden = tempName() }
        let hiddenPath = (row.source as NSString).deletingLastPathComponent + "/" + hidden
        let mark = try journal.record(row.source, hiddenPath)
        guard renameExclusive(folder, name, folder, hidden) == 0 else {
            let code = errno
            journal.cut(to: mark)
            throw code == ENOENT ? RoundupError.stale(row.source) : Failed(code)
        }
        func putBack(_ error: Error) -> Error {
            guard renameExclusive(folder, hidden, folder, name) == 0 else { return RoundupError.notPutBack(hiddenPath) }
            journal.cut(to: mark)
            return error
        }

        let source: Int32
        do { source = try openChecked(hidden) } catch { throw putBack(error) }
        defer { close(source) }
        var checked = stat(), copied = stat()
        fstat(source, &checked)
        let temp: String
        temp = tempName()
        let tempPath = row.destination + "/" + temp
        do { try journal.record(hiddenPath, tempPath) } catch { throw putBack(error) }
        do { _ = try copyToTemp(source, into: dest, name: temp, sync: true) } catch { throw putBack(error) }
        fstat(source, &copied)
        guard identity(copied) == identity(checked) else { // written to through a handle another app had open
            unlinkat(dest, temp, 0)
            throw putBack(RoundupError.stale(row.source))
        }
        do { try journal.record(tempPath, row.target, moved: identity(at: dest, temp)) } catch {
            unlinkat(dest, temp, 0)
            throw putBack(error)
        }
        guard renameExclusive(dest, temp, dest, target) == 0 else {
            let code = errno
            unlinkat(dest, temp, 0)
            throw putBack(code == EEXIST ? RoundupError.stale(row.target) : Failed(code))
        }
        fsync(dest) // the copy's new name; not every volume can sync a folder
        // Only the file that was checked and copied is removed.
        Race.hook?(row.source)
        if identity(at: folder, hidden) == identity(checked) { unlinkat(folder, hidden, 0) }
    }

    /// Whether `found` on `volume` is still the planned file; after our own rename, by the volume's rules.
    private func isPlanned(_ found: SourceIdentity?, on volume: Int32, renamed: Bool) -> Bool {
        guard let found else { return false }
        return found == row.identity || renamed && isSameAfterRename(found, planned: row.identity, volume: volumeType(volume))
    }

    /// Opens `name` in the source folder once, without following a symlink, and checks it is the planned file.
    private func openChecked(_ name: String) throws -> Int32 {
        // O_SYMLINK opens a symlink itself, so it is copied as a link; any other file opens as usual.
        // O_NONBLOCK because opening a named pipe otherwise waits for a writer; it is cleared before reading.
        let fd = openat(folder, name, O_RDONLY | O_SYMLINK | O_NONBLOCK)
        guard fd >= 0 else { throw errno == ENOENT ? RoundupError.stale(row.source) : Failed() }
        var st = stat()
        fstat(fd, &st)
        // A cross-volume move opens the file under the hidden name it has just given it; a copy renames nothing.
        guard isPlanned(identity(st), on: folder, renamed: name != self.name) else {
            close(fd)
            throw RoundupError.stale(row.source)
        }
        guard st.st_mode & S_IFMT == S_IFREG || st.st_mode & S_IFMT == S_IFLNK else {
            close(fd)
            throw Failed(reason: "not a regular file, so it can't be copied")
        }
        _ = fcntl(fd, F_SETFL, 0)
        return fd
    }
}

/// Renames without ever replacing a file: 0, or -1 with `errno`, `EEXIST` when the name is taken.
/// Where the volume has no exclusive rename (exFAT, FAT), the name is claimed with an empty file
/// made with `O_EXCL`, which is then renamed over.
// shortcut: there another app could write into that empty file in the instant before the rename and lose
// it, and a crash in that instant leaves the empty file behind; these volumes offer nothing atomic.
func renameExclusive(_ fromFolder: Int32, _ from: String, _ toFolder: Int32, _ to: String) -> Int32 {
    if renameatx_np(fromFolder, from, toFolder, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
    guard errno == ENOTSUP else { return -1 }
    let claim = openat(toFolder, to, O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard claim >= 0 else { return -1 }
    defer { close(claim) }
    if renameat(fromFolder, from, toFolder, to) == 0 { return 0 }
    let code = errno
    var made = stat(), there = stat()
    if fstat(claim, &made) == 0, fstatat(toFolder, to, &there, AT_SYMLINK_NOFOLLOW) == 0,
       there.st_ino == made.st_ino, there.st_size == 0 { unlinkat(toFolder, to, 0) }
    errno = code
    return -1
}

/// Whether a renamed file is still `planned`, on a `volume` of that file system type. exFAT and FAT give
/// an empty file a new number on every rename (it has no bytes to lose), and macOS 15's FAT driver can
/// move any file's date on by 2 s, FAT's date step.
func isSameAfterRename(_ found: SourceIdentity, planned: SourceIdentity, volume: String) -> Bool {
    if found == planned { return true }
    guard volume == "msdos" || volume == "exfat", found.device == planned.device, found.size == planned.size,
          found.file == planned.file || planned.size == 0,
          found.mtimeNanoseconds == planned.mtimeNanoseconds else { return false }
    return found.mtimeSeconds == planned.mtimeSeconds || volume == "msdos" && found.mtimeSeconds == planned.mtimeSeconds + 2
}

private func volumeType(_ fd: Int32) -> String {
    var fs = statfs()
    guard fstatfs(fd, &fs) == 0 else { return "" }
    return withUnsafeBytes(of: fs.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
}

/// Copies the open `source` to a new `.roundup-XXXXXX` in the destination: a clone where the
/// volume allows it, else a full copy. Leaves nothing behind if it fails, or if the task is
/// cancelled partway through the bytes, which throws `cancelled`. `sync` makes sure the bytes
/// are on the disk, for a caller about to remove the original.
func copyToTemp(_ source: Int32, into dest: Int32, name: String? = nil, sync: Bool = false) throws -> String {
    while true {
        let temp = name ?? tempName()
        if fclonefileat(source, dest, temp, 0) == 0 {
            unlock(dest, temp)
            return temp
        }
        if errno == EEXIST { if name == nil { continue }; throw Failed() }
        var st = stat()
        fstat(source, &st)
        if st.st_mode & S_IFMT == S_IFLNK {
            var link = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let n = freadlink(source, &link, Int(PATH_MAX))
            guard n >= 0 else { throw Failed() }
            link[n] = 0
            // shortcut: a link copied off APFS gets new dates, not the original's; keep them with utimensat if asked.
            if symlinkat(link, dest, temp) == 0 { return temp }
            if errno == EEXIST && name == nil { continue }
            throw Failed()
        }
        let out = openat(dest, temp, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        if out < 0 && errno == EEXIST && name == nil { continue }
        guard out >= 0 else { throw Failed() }
        // fcopyfile calls this as the bytes go over, so a cancel doesn't wait for a large file.
        let stopOnCancel: copyfile_callback_t = { _, _, _, _, _, _ in Task.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE }
        let state = copyfile_state_alloc()
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(stopOnCancel, to: UnsafeRawPointer.self))
        var copied = fcopyfile(source, out, state, copyfile_flags_t(COPYFILE_ALL)) == 0
        // Not every volume has F_FULLFSYNC, which also empties the drive's own cache.
        if copied && sync { copied = fcntl(out, F_FULLFSYNC) == 0 || fsync(out) == 0 }
        let code = errno
        copyfile_state_free(state)
        unlock(dest, temp)
        close(out)
        if copied {
            Race.copied?()
            return temp
        }
        unlinkat(dest, temp, 0)
        if Task.isCancelled { throw RoundupError.cancelled }
        throw Failed(code)
    }
}

/// Copies are made unlocked: a file locked in Finder could be neither renamed into place nor removed.
private func unlock(_ folder: Int32, _ name: String) {
    let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
    var st = stat()
    guard fstatat(folder, name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_flags & locks != 0 else { return }
    let fd = openat(folder, name, O_RDONLY | O_SYMLINK)
    guard fd >= 0 else { return }
    fchflags(fd, st.st_flags & ~locks)
    close(fd)
}

private func tempName() -> String {
    ".roundup-" + String((0..<6).map { _ in "abcdefghijklmnopqrstuvwxyz0123456789".randomElement()! })
}

func identity(_ st: stat) -> SourceIdentity {
    SourceIdentity(device: st.st_dev, file: st.st_ino, size: st.st_size,
                   mtimeSeconds: st.st_mtimespec.tv_sec, mtimeNanoseconds: st.st_mtimespec.tv_nsec)
}

/// The identity of `name` in an open folder, from `lstat`; nil if it is not there.
func identity(at folder: Int32, _ name: String) -> SourceIdentity? {
    var st = stat()
    return fstatat(folder, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? identity(st) : nil
}

private func folderIdentity(_ fd: Int32?) -> FolderIdentity? {
    var st = stat()
    guard let fd, fstat(fd, &st) == 0 else { return nil }
    return FolderIdentity(device: st.st_dev, file: st.st_ino)
}

/// For each folder a file was moved out of, up to (not including) its selected root: if nothing
/// but a `.DS_Store` is left, delete that, then remove the folder.
private func prune(_ folders: Set<String>, below roots: [String]) {
    for start in folders {
        guard let root = roots.filter({ start.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) else { continue }
        var folder = start
        while folder.hasPrefix(root + "/"), !roots.contains(folder) {
            guard let left = try? FileManager.default.contentsOfDirectory(atPath: folder),
                  left.isEmpty || left == [".DS_Store"] else { break }
            if !left.isEmpty { unlink(folder + "/.DS_Store") }
            guard rmdir(folder) == 0 else { break }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }
}
