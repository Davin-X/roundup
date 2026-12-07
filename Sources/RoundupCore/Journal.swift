/// The undo journal: one file per run, in `~/Library/Application Support/Roundup/`, named
/// `yyyyMMdd-HHmmss-<pid>.journal` in UTC, with `_000001` and up for same-second runs in one process.
///
/// Format: a sequence of fields, each a byte string ended by one NUL byte (a path can hold any
/// byte but NUL, newlines included).
/// - The first field is `move-id` or `copy-2`. `move` and `copy` come from older versions: undo leaves
///   their moves, and a lone `.roundup-XXXXXX` target of theirs, unless told to undo them anyway.
/// - Then records: a source path, then a target path. Each is written before its change is made.
///   Undo puts each record's target back at its source, last record first.
/// - A `move-id` record has a third field. It is empty for a step through a hidden or staged name; for
///   the step that publishes the final name it is the moved file's `number size mtime_s mtime_ns volume-uuid` (`-` for a volume without one),
///   and undo leaves a file there that no longer matches.
/// - A copy writes `source → .roundup-XXXXXX` before creating its staged copy, then
///   `.roundup-XXXXXX → target` before its final rename. Undo trashes the staged file if interrupted,
///   or the final copy if complete.
/// - A cross-volume move writes `source → .roundup-XXXXXX` before hiding the source, then
///   `hidden → staged copy` before copying, then `staged copy → target` before its final rename.
///   Undoing the chain in reverse restores the original, including after interruption.
/// - A pair whose change did not happen is cut off the end again, so the journal holds only
///   planned files that were acted on. If that cut fails, undo finds the target missing and reports it.
/// - Reading a journal cut short by a crash: drop a last field with no NUL, and an incomplete record.
import Darwin
import Foundation

/// Journals live here.
public let journalFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Roundup").path

final class Journal {
    let path: String
    private let fd: Int32
    private let isMove: Bool

    /// Creates the journal, locked until the run ends so undo waits for it, and writes its first record, or throws `journalFailed`.
    init(_ operation: Operation, in folder: String) throws {
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(identifier: "UTC") // local time sorts wrong after a time-zone or DST change
        let prefix = "\(folder)/\(stamp.string(from: Date()))-\(getpid())"
        do { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) } catch {
            throw RoundupError.journalFailed(prefix + ".journal")
        }
        var suffix = 0
        var candidate = prefix + ".journal"
        var handle = open(candidate, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_APPEND | O_NOFOLLOW, 0o600)
        while handle < 0 && errno == EEXIST {
            suffix += 1
            candidate = "\(prefix)_\(String(format: "%06d", suffix)).journal"
            handle = open(candidate, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK | O_APPEND | O_NOFOLLOW, 0o600)
        }
        guard handle >= 0 else { throw RoundupError.journalFailed(candidate) }
        path = candidate
        fd = handle
        isMove = operation == .move
        do { try write([isMove ? "move-id" : "copy-2"]) } catch {
            close(fd)
            unlink(path)
            throw error
        }
    }

    deinit {
        fsync(fd)
        close(fd)
    }

    /// Appends a record and returns the journal's length before it, for `cut(to:)`.
    /// `moved` is given for the step that publishes a moved file's final name.
    @discardableResult func record(_ source: String, _ target: String, moved: SourceIdentity? = nil) throws -> off_t {
        let before = lseek(fd, 0, SEEK_END)
        let id = moved.map { "\($0.file) \($0.size) \($0.mtimeSeconds) \($0.mtimeNanoseconds) \(volumeUUID((target as NSString).deletingLastPathComponent))" } ?? ""
        try write(isMove ? [source, target, id] : [source, target])
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw RoundupError.journalFailed(path) }
        return before
    }

    /// Removes the pairs written since `length`, for a change that was not made after all.
    func cut(to length: off_t) {
        ftruncate(fd, length)
    }

    private func write(_ fields: [String]) throws {
        var bytes: [UInt8] = []
        for field in fields { bytes += field.utf8 + [0] }
        var done = 0
        while done < bytes.count {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress! + done, bytes.count - done) }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw RoundupError.journalFailed(path) }
            done += n
        }
    }
}
