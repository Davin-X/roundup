import Foundation

/// The open, locked destination folders of one run. Closing the handles releases the locks,
/// and the system does that too if the process dies.
public final class Locks {
    /// Open folder handles, by destination path, for the run to work through.
    public let folders: [String: Int32]
    /// Folders this run created, deepest first.
    public let created: [String]
    private let lockFiles: [Int32]

    init(folders: [String: Int32], created: [String], lockFiles: [Int32]) {
        self.folders = folders
        self.created = created
        self.lockFiles = lockFiles
    }

    /// For a run that stops before moving anything: remove the folders it created if still empty.
    public func removeCreated() {
        for path in created { rmdir(path) } // rmdir refuses a folder that is not empty
    }

    deinit {
        for fd in lockFiles { close(fd) }
        for fd in Set(folders.values) { close(fd) }
    }
}

/// Lock files live here, one per destination folder identity.
let lockFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Roundup/locks").path

/// Creates missing destinations, opens each one, checks it against the plan, then locks every
/// folder by identity in sorted order, waiting up to `timeout` seconds for another run.
public func lock(_ destinations: [Destination], timeout: Double = 30) throws -> Locks {
    var created: [String] = []
    var folders: [String: Int32] = [:]
    var lockFiles: [Int32] = []
    func giveUp(_ error: RoundupError) -> RoundupError {
        for fd in lockFiles { close(fd) }
        for fd in Set(folders.values) { close(fd) }
        for path in created { rmdir(path) }
        return error
    }

    var identities = Set<FolderIdentity>()
    for destination in destinations {
        if destination.identity == nil {
            do { created = try makeFolders(destination.path) + created } catch { throw giveUp(.notFound(destination.path)) }
        }
        let fd = open(destination.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw giveUp(.notFound(destination.path)) }
        folders[destination.path] = fd
        var st = stat()
        fstat(fd, &st)
        let identity = FolderIdentity(device: st.st_dev, file: st.st_ino)
        // A folder that was missing at planning and appeared since is caught when the run plans again.
        if let planned = destination.identity, planned != identity { throw giveUp(.planChanged) }
        identities.insert(identity)
    }

    do {
        try FileManager.default.createDirectory(atPath: lockFolder, withIntermediateDirectories: true)
    } catch {
        throw giveUp(.notFound(lockFolder))
    }
    let deadline = Date().addingTimeInterval(timeout)
    // Two destinations that turn out to be one folder get one lock, or the run would wait on itself.
    for identity in identities.sorted(by: { ($0.device, $0.file) < ($1.device, $1.file) }) {
        let path = "\(lockFolder)/\(identity.device)-\(identity.file).lock"
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw giveUp(.notFound(path)) }
        lockFiles.append(fd)
        guard waitForLock(fd, until: deadline) else { throw giveUp(.lockTimeout) }
    }
    return Locks(folders: folders, created: created, lockFiles: lockFiles)
}

/// Whether `fd` could be locked by `deadline`.
func waitForLock(_ fd: Int32, until deadline: Date) -> Bool {
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
        guard errno == EWOULDBLOCK || errno == EINTR, Date() < deadline else { return false }
        usleep(50_000)
    }
    return true
}

/// Makes `path` and any missing parents; returns the ones made, deepest first.
func makeFolders(_ path: String) throws -> [String] {
    var missing: [String] = []
    var folder = path
    while !FileManager.default.fileExists(atPath: folder) {
        missing.append(folder)
        folder = (folder as NSString).deletingLastPathComponent
    }
    var made: [String] = []
    for folder in missing.reversed() {
        if mkdir(folder, 0o777) == 0 {
            made.insert(folder, at: 0)
        } else if errno != EEXIST {
            for path in made { rmdir(path) }
            throw RoundupError.notFound(folder)
        }
    }
    return made
}
