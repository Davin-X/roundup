import Foundation
import Testing
@testable import RoundupCore

/// Makes a file with exactly these name bytes; FileManager would store an accented name decomposed.
@discardableResult func rawFile(_ path: String, _ text: String = "x") -> String {
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
    precondition(fd >= 0, "can't create \(path)")
    _ = text.utf8CString.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count - 1) }
    close(fd)
    return path
}

func contents(_ path: String) -> String? { FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) } }

/// Paths as bytes: Swift's `==` treats precomposed and decomposed accents as equal.
func bytes(_ paths: [String]) -> [[UInt8]] { paths.map { Array($0.utf8) } }

/// The test runner's process, for helpers that must be another process.
func sh(_ script: String, _ args: String...) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", script, "sh"] + args
    try! p.run()
    p.waitUntilExit()
}

/// Starts the built `roundup` with its journals and locks in `home`, and kills it with SIGKILL once `started` is true.
/// Returns false if it finished first.
func killMidway(_ args: [String], home: String, once started: () -> Bool) throws -> Bool {
    let process = Process()
    process.environment = ProcessInfo.processInfo.environment.merging(["CFFIXED_USER_HOME": home]) { $1 }
    process.executableURL = Bundle(for: Temp.self).bundleURL.deletingLastPathComponent().appendingPathComponent("roundup")
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    while process.isRunning && !started() { usleep(200) }
    kill(process.processIdentifier, SIGKILL)
    process.waitUntilExit()
    return process.terminationReason == .uncaughtSignal
}

/// `count` files `f<i>.txt` holding `<i>`, so a lost, duplicated or mixed-up file shows.
func manyFiles(_ t: Temp, _ count: Int, in folder: String = "src") -> [String] {
    let src = t.folder(folder)
    return (0..<count).map { rawFile("\(src)/f\($0).txt", "\($0)") }
}

func everyFileIsBack(_ sources: [String]) -> Bool {
    sources.allSatisfy { contents($0) == String(($0 as NSString).lastPathComponent.dropFirst().dropLast(4)) }
}

// 17, and the spec's timing check: 10,000 small files planned, moved and moved back
@Test func tenThousandFiles() throws {
    let t = Temp()
    let sources = manyFiles(t, 10_000)
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let clock = ContinuousClock()
    var plan: Plan?
    let planning = try clock.measure { plan = try r.plan() }
    #expect(plan!.rows.count == 10_000)
    #expect(Set(plan!.rows.map(\.source)) == Set(sources) && Set(plan!.rows.map(\.target)).count == 10_000)

    var outcome: Outcome?
    let running = try clock.measure { outcome = try r.run(plan!) }
    #expect(outcome!.done == 10_000 && outcome!.stopped == nil)
    var undone: Undone?
    let undoing = try clock.measure { undone = try undo(outcome!.journal) }
    #expect(undone!.undone == 10_000 && undone!.failures.isEmpty)
    #expect(t.listing() == ["dest"] + before && everyFileIsBack(sources))
    print("10,000 files: scan and plan \(planning), run \(running), undo \(undoing)")
    // Generous, so a slow CI machine passes; a per-file process or a quadratic step would not.
    // Timed only when run alone: the run waits on the disk for every file, which other tests slow down.
    if ProcessInfo.processInfo.environment["ROUNDUP_TIMING"] != nil {
        #expect(planning + running + undoing < .seconds(60))
    }
}

// Newlines, emoji, and an accent written precomposed (é) and decomposed (e + ◌́) go through unchanged.
@Test func unusualNames() throws {
    let t = Temp()
    let src = t.folder("src")
    mkdir(src + "/Caf\u{E9}", 0o755) // precomposed, pruned by the move, so undo must recreate it as it was
    mkdir(src + "/nfd", 0o755)
    let sources = [rawFile(src + "/Caf\u{E9}/caf\u{E9}.jpg", "nfc"), rawFile(src + "/new\nline.jpg"),
                   rawFile(src + "/nfd/cafe\u{301}.jpg", "nfd"), rawFile(src + "/🐙 octo.jpg")]
    let before = t.listing()
    let r = Runner(selection: [src], request: Request(.move, to: t.path + "/dest"))
    let plan = try r.plan()
    let d = t.path + "/dest/"
    // The two cafés are one name on a Mac volume, so the second gets (2), keeping its own bytes.
    let targets = [d + "caf\u{E9}.jpg", d + "new\nline.jpg", d + "cafe\u{301} (2).jpg", d + "🐙 octo.jpg"]
    #expect(bytes(plan.rows.map(\.source)) == bytes(sources) && bytes(plan.rows.map(\.target)) == bytes(targets))

    let outcome = try r.run(plan)
    #expect(outcome.done == 4 && outcome.stopped == nil)
    #expect(bytes(paths(outcome.journal)) == bytes(["move-id"] + zip(sources, targets).flatMap { [$0, $1] }))
    #expect(bytes(t.listing()) == bytes(["dest"] + targets.map { String($0.dropFirst(t.path.count + 1)) }.sorted() + ["src"]))
    #expect(contents(targets[0]) == "nfc" && contents(targets[2]) == "nfd")

    #expect(try undo(outcome.journal).undone == 4)
    #expect(bytes(t.listing()) == bytes(["dest"] + before))
    #expect(contents(sources[0]) == "nfc" && contents(sources[2]) == "nfd")
}

// 18: the destination folder is swapped for another mid-run
@Test func destinationSwappedMidRun() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/b.jpg"); t.file("src/c.jpg"); t.folder("dest")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan()) { row in
        if row.source.hasSuffix("b.jpg") {
            rename(t.path + "/dest", t.path + "/checked")
            mkdir(t.path + "/dest", 0o755)
        }
    }
    #expect(outcome.done == 3 && outcome.stopped == nil)
    #expect(t.listing() == ["checked", "checked/a.jpg", "checked/b.jpg", "checked/c.jpg", "dest", "src"])
}

// 18: a source swapped in the instant between its check and its rename is renamed back
@Test func sourceSwappedBeforeItsMove() throws {
    let t = Temp()
    let a = t.file("src/a.jpg"), b = t.file("src/b.jpg", "planned")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let plan = try r.plan()
    let outcome = try Race.$hook.withValue({ source in
        guard source == b else { return }
        rename(b, b + ".aside")
        rawFile(b, "impostor")
    }) { try r.run(plan) }
    #expect(outcome.stopped == .stale(b) && outcome.done == 1)
    #expect(paths(outcome.journal) == ["move-id", a, t.path + "/dest/a.jpg"])
    #expect(t.listing() == ["dest", "dest/a.jpg", "src", "src/b.jpg", "src/b.jpg.aside"])
    #expect(contents(b) == "impostor" && contents(b + ".aside") == "planned")
}

// 18: a source swapped while it is being copied: the copy holds the checked file
@Test func sourceSwappedDuringCopy() throws {
    let t = Temp()
    let a = t.file("src/a.jpg", "checked")
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let plan = try r.plan()
    let outcome = try Race.$hook.withValue({ _ in
        rename(a, a + ".aside")
        rawFile(a, "impostor")
    }) { try r.run(plan) }
    #expect(outcome.done == 1 && outcome.stopped == nil)
    #expect(contents(t.path + "/dest/a.jpg") == "checked")
    #expect(t.listing() == ["dest", "dest/a.jpg", "src", "src/a.jpg", "src/a.jpg.aside"])
}

// Another process takes the target name just before the exclusive rename: refused, nothing overwritten.
@Test func secondProcessTakesTheTargetName() throws {
    for operation in [Operation.move, .copy] {
        let t = Temp()
        let a = t.file("src/a.jpg"), b = t.file("src/b.jpg", "ours")
        let d = t.path + "/dest/"
        let r = Runner(selection: [t.path + "/src"], request: Request(operation, to: t.path + "/dest"))
        let plan = try r.plan()
        let outcome = try Race.$hook.withValue({ source in
            if source == b { sh(#"printf theirs > "$1""#, d + "b.jpg") }
        }) { try r.run(plan) }
        #expect(outcome.stopped == .stale(d + "b.jpg") && outcome.done == 1, "\(operation)")
        let entries = fields(outcome.journal)
        if operation == .move {
            #expect(paths(outcome.journal) == ["move-id", a, d + "a.jpg"])
        } else {
            try #require(entries.count == 5)
            #expect(entries == ["copy-2", a, entries[2], entries[2], d + "a.jpg"])
            #expect(entries[2].hasPrefix(d + ".roundup-"))
        }
        #expect(contents(d + "b.jpg") == "theirs" && contents(b) == "ours")
        #expect(t.listing() == ["dest", "dest/a.jpg", "dest/b.jpg", "src"] + (operation == .move ? [] : ["src/a.jpg"]) + ["src/b.jpg"])
    }
}

// The built command killed mid-run, then `--undo`: every file is back, once, with its own bytes.
@Test func crashMidRunThenUndo() throws {
    let t = Temp(), home = Temp()
    let sources = manyFiles(t, 10_000)
    let before = t.listing()
    let killed = try killMidway(["--to", t.path + "/dest", t.path + "/src"], home: home.path) {
        !FileManager.default.fileExists(atPath: sources[0]) // the first row has moved
    }
    #expect(killed, "the run finished before it could be killed")
    let moved = (try? FileManager.default.contentsOfDirectory(atPath: t.path + "/dest").count) ?? 0
    #expect(moved > 0 && moved < 10_000)

    let r = try roundup(["--undo"], home: home.path)
    #expect(r.status == 0, "\(r.err)")
    #expect(t.listing() == ["dest"] + before && everyFileIsBack(sources))
}

// A crash mid-undo, then a second undo finishes the job.
@Test func crashMidUndoThenUndoAgain() throws {
    let t = Temp(), home = Temp()
    let sources = manyFiles(t, 10_000)
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    let killed = try killMidway(["--undo", outcome.journal], home: home.path) {
        !FileManager.default.fileExists(atPath: t.path + "/dest/f9999.txt") // undo starts from the last pair
    }
    #expect(killed, "the undo finished before it could be killed")
    let left = (try? FileManager.default.contentsOfDirectory(atPath: t.path + "/dest").count) ?? 0
    #expect(left > 0 && left < 10_000)

    let undone = try undo(outcome.journal)
    #expect(undone.undone == left && undone.gone.count == 10_000 - left && undone.failures.isEmpty)
    #expect(t.listing() == ["dest"] + before && everyFileIsBack(sources))
    #expect(!FileManager.default.fileExists(atPath: outcome.journal))
}

@Test func undoWithATargetFolderGone() throws {
    let t = Temp()
    let a = t.file("src/a.jpg"); t.file("src/b.png")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, routes: ["jpg": t.path + "/Photos", "png": t.path + "/Images"]))
    let outcome = try r.run(try r.plan())
    try FileManager.default.moveItem(atPath: t.path + "/Images", toPath: t.path + "/Elsewhere")
    let undone = try undo(outcome.journal)
    // Moved by someone else: at neither end, so it is kept for another try.
    #expect(undone.undone == 1 && undone.gone.isEmpty && undone.failures.map(\.source) == [t.path + "/src/b.png"])
    #expect(paths(outcome.journal) == ["move-id", t.path + "/src/b.png", t.path + "/Images/b.png"])
    #expect(t.listing() == ["Elsewhere", "Elsewhere/b.png", "Photos", "src", "src/a.jpg"] && FileManager.default.fileExists(atPath: a))
}

@Test func undoWaitsForTheLockThenGivesUp() throws {
    let t = Temp()
    t.file("src/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    let journalBefore = fields(outcome.journal), before = t.listing()
    do {
        let held = try lock([planned(t.path + "/dest")])
        #expect(throws: RoundupError.lockTimeout) { try undo(outcome.journal, timeout: 0.1) }
        #expect(t.listing() == before && fields(outcome.journal) == journalBefore)
        withExtendedLifetime(held) {}
    }
    #expect(try undo(outcome.journal).undone == 1)
}

/// A small RAM disk, APFS unless told otherwise, mounted under /Volumes and detached when the returned value goes away; nil if it can't be made.
final class RamDisk {
    let device: String, path: String
    init?(_ format: String = "APFS", sectors: Int = 20480) {
        // FAT volume names hold 11 characters.
        let name = "RU\(UUID().uuidString.prefix(8))"
        let attach = Process(), out = Pipe()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-nomount", "ram://\(sectors)"] // 512-byte sectors, 10 MB by default
        attach.standardOutput = out
        attach.standardError = FileHandle.nullDevice
        guard (try? attach.run()) != nil else { return nil }
        device = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        attach.waitUntilExit()
        path = "/Volumes/" + name
        guard attach.terminationStatus == 0, device.hasPrefix("/dev/disk") else { return nil }
        let erase = Process()
        erase.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        erase.arguments = ["erasevolume", format, name, device]
        erase.standardOutput = FileHandle.nullDevice
        erase.standardError = FileHandle.nullDevice
        try? erase.run()
        erase.waitUntilExit()
        guard erase.terminationStatus == 0, let real = realPath(path), real == path else {
            detach()
            return nil
        }
    }
    deinit { detach() }
    private func detach() { sh(#"hdiutil detach "$1" -force >/dev/null 2>&1"#, device) }
}

// A cross-volume move and its undo (copy back), and 18: a hidden original swapped before its removal is kept.
@Test func crossVolumeMoveAndUndo() throws {
    guard let disk = RamDisk() else {
        print("skipped crossVolumeMoveAndUndo: can't make a RAM disk")
        return
    }
    let t = Temp()
    let src = disk.path + "/src"
    mkdir(src, 0o755); mkdir(src + "/sub", 0o755)
    let a = rawFile(src + "/a.jpg", "a"), b = rawFile(src + "/sub/b.jpg", "b")
    let d = t.path + "/dest/"
    let r = Runner(selection: [src], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 2 && outcome.stopped == nil && outcome.failures.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: src).isEmpty) // no hidden name left, sub pruned
    #expect(contents(d + "a.jpg") == "a" && contents(d + "b.jpg") == "b")
    #expect(fields(outcome.journal).count == 19) // three records per file

    let undone = try undo(outcome.journal)
    #expect(undone.undone == 2 && undone.failures.isEmpty && undone.gone.isEmpty)
    #expect(contents(a) == "a" && contents(b) == "b" && t.listing() == ["dest"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: src).sorted() == ["a.jpg", "sub"])

    // The hidden original is swapped after it was copied: the swapped-in file is not removed.
    let c = rawFile(src + "/c.jpg", "checked")
    try FileManager.default.removeItem(atPath: a); try FileManager.default.removeItem(atPath: src + "/sub")
    let again = Runner(selection: [src], request: Request(.move, to: t.path + "/dest"))
    let plan = try again.plan()
    let swapped = try Race.$hook.withValue({ _ in
        let hidden = src + "/" + (try! FileManager.default.contentsOfDirectory(atPath: src)).first { $0.hasPrefix(".roundup-") }!
        rename(hidden, c + ".aside")
        rawFile(hidden, "impostor")
    }) { try again.run(plan) }
    #expect(swapped.done == 1 && swapped.stopped == nil)
    #expect(contents(d + "c.jpg") == "checked" && contents(c + ".aside") == "checked")
    let left = try FileManager.default.contentsOfDirectory(atPath: src)
    #expect(left.count == 2 && left.contains("c.jpg.aside") && contents(src + "/" + left.first { $0.hasPrefix(".roundup-") }!) == "impostor")
}

// Undo after a move to another volume refuses a file put in the moved one's place, even with the same bytes.
@Test func undoLeavesAReplacementOnAnotherVolume() throws {
    guard let disk = RamDisk() else {
        Issue.record("can't make a RAM disk")
        return
    }
    let t = Temp()
    let a = t.file("src/a.txt", "photo"), moved = disk.path + "/dest/a.txt"
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: disk.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 1)
    rename(moved, moved + ".aside") // kept, so its file number isn't given to the replacement
    rawFile(moved, "photo")
    let undone = try undo(outcome.journal)
    #expect(undone.undone == 0 && undone.failures.map(\.source) == [a])
    #expect(contents(moved) == "photo" && !FileManager.default.fileExists(atPath: a))
}

// The original written to while it is copied across volumes, by a run and then by its undo: the edit is kept.
@Test func editedDuringACrossVolumeCopy() throws {
    guard let disk = RamDisk() else {
        Issue.record("can't make a RAM disk")
        return
    }
    let t = Temp()
    let a = t.file("src/a.txt", "old"), moved = disk.path + "/dest/a.txt"
    @Sendable func write(_ text: String, to handle: Int32) { _ = pwrite(handle, text, text.utf8.count, 0) }
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: disk.path + "/dest"))
    let plan = try r.plan()
    let editor = open(a, O_WRONLY)
    defer { close(editor) }
    let stopped = try Race.$copied.withValue({ write("edited", to: editor) }) { try r.run(plan) }
    #expect(stopped.done == 0 && stopped.stopped == .stale(a) && fields(stopped.journal) == ["move-id"])
    #expect(contents(a) == "edited" && t.listing() == ["src", "src/a.txt"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path + "/dest").isEmpty)

    unlink(stopped.journal) // journals are named by the second: the next run may come within it
    let outcome = try r.run(try r.plan(), keep: true)
    #expect(outcome.done == 1 && contents(moved) == "edited")
    let mover = open(moved, O_WRONLY)
    defer { close(mover) }
    let failed = try Race.$copied.withValue({ write("edited again", to: mover) }) { try undo(outcome.journal) }
    #expect(failed.undone == 0 && failed.failures.count == 1 && contents(moved) == "edited again" && t.listing() == ["src"])
    #expect(try undo(outcome.journal).undone == 1)
    #expect(contents(a) == "edited again" && t.listing() == ["src", "src/a.txt"])
}

// A file locked in Finder is copied, unlocked, by a clone and by a full copy; no hidden file is left.
@Test func lockedFileIsCopied() throws {
    guard let disk = RamDisk() else {
        Issue.record("can't make a RAM disk")
        return
    }
    let t = Temp()
    let a = t.file("src/a.txt", "a")
    chflags(a, UInt32(UF_IMMUTABLE))
    defer { chflags(a, 0) }
    for dest in [t.path + "/dest", disk.path + "/dest"] {
        let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: dest))
        let outcome = try r.run(try r.plan())
        #expect(outcome.done == 1 && outcome.failures.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dest) == ["a.txt"])
        #expect(contents(dest + "/a.txt") == "a" && chflags(dest + "/a.txt", 0) == 0)
        var st = stat()
        #expect(lstat(a, &st) == 0 && st.st_flags & UInt32(UF_IMMUTABLE) != 0)
    }
}

// Opening a named pipe waits for a writer: copying one must fail instead.
@Test(.timeLimit(.minutes(1))) func namedPipeFailsInsteadOfHanging() throws {
    let t = Temp()
    t.file("src/a.txt")
    #expect(mkfifo(t.path + "/src/pipe", 0o644) == 0)
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 1 && outcome.failures.map(\.source) == [t.path + "/src/pipe"])
    #expect(t.listing() == ["dest", "dest/a.txt", "src", "src/a.txt", "src/pipe"])
}

// Names macOS takes as one although their lowercase forms differ.
@Test func namesThatDifferOnlyByFolding() throws {
    let t = Temp()
    t.file("src/1/\u{3BF}\u{3C2}.txt"); t.file("src/2/\u{39F}\u{3A3}.txt")
    t.file("src/3/\u{1C80}.txt"); t.file("src/4/\u{412}.txt")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 4 && outcome.stopped == nil && outcome.renamed == 2)
}

// A selected folder is never removed, even inside another selected one.
@Test func nestedSelectedFolderIsKept() throws {
    let t = Temp()
    t.file("a/x.txt"); t.file("a/b/y.txt")
    let r = Runner(selection: [t.path + "/a", t.path + "/a/b"], request: Request(.move, to: t.path + "/dest"))
    #expect(try r.run(try r.plan()).done == 2)
    #expect(t.listing() == ["a", "a/b", "dest", "dest/x.txt", "dest/y.txt"])
}

// External drives: exFAT and FAT have no exclusive rename and renumber empty files; HFS+ has no clones.
@Test(arguments: [("ExFAT", 20480), ("MS-DOS FAT32", 131_072), ("HFS+", 20480)])
func externalDrive(format: String, sectors: Int) throws {
    guard let disk = RamDisk(format, sectors: sectors) else {
        Issue.record("can't make a \(format) RAM disk")
        return
    }
    func listing(_ folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }
    let src = disk.path + "/src", dest = disk.path + "/dest"
    mkdir(src, 0o755); mkdir(src + "/sub", 0o755)
    let a = rawFile(src + "/a.jpg", "a"), b = rawFile(src + "/sub/b.jpg", "b"), empty = rawFile(src + "/empty.jpg", "")
    setxattr(a, "com.example.tag", "v", 1, 0, 0)
    func intact() -> Bool { contents(a) == "a" && contents(b) == "b" && contents(empty) == "" }

    // Within the drive: move and undo.
    let move = Runner(selection: [src], request: Request(.move, to: dest))
    let moved = try move.run(try move.plan())
    #expect(moved.done == 3 && moved.stopped == nil && moved.failures.isEmpty)
    #expect(listing(dest) == ["a.jpg", "b.jpg", "empty.jpg"] && listing(src).isEmpty)
    #expect(getxattr(dest + "/a.jpg", "com.example.tag", nil, 0, 0, 0) == 1)
    let back = try undo(moved.journal)
    #expect(back.undone == 3 && back.failures.isEmpty && intact() && listing(dest).isEmpty)

    // Within the drive: copy, then a name that appears just before the rename is not replaced.
    let copy = Runner(selection: [src], request: Request(.copy, to: dest))
    let copied = try copy.run(try copy.plan())
    #expect(copied.done == 3 && copied.failures.isEmpty && intact())
    #expect(listing(dest) == ["a.jpg", "b.jpg", "empty.jpg"]) // no temp file left
    for name in listing(dest) { unlink(dest + "/" + name) }
    let plan = try move.plan()
    let raced = try Race.$hook.withValue({ _ in rawFile(dest + "/a.jpg", "theirs") }) { try move.run(plan) }
    #expect(raced.done == 0 && raced.stopped == .stale(dest + "/a.jpg"))
    #expect(contents(dest + "/a.jpg") == "theirs" && intact())
    unlink(dest + "/a.jpg")

    // Off the drive and back, then onto the drive from the Mac's own volume.
    let t = Temp()
    let out = Runner(selection: [src], request: Request(.move, to: t.path + "/out"))
    let left = try out.run(try out.plan())
    // The messages show what the engine reported: a failure on CI is otherwise silent about why.
    #expect(left.done == 3 && left.stopped == nil && left.failures.isEmpty && listing(src).isEmpty, "\(left) left behind: \(listing(src))")
    let returned = try undo(left.journal)
    #expect(returned.undone == 3 && returned.failures.isEmpty && intact() && listing(t.path + "/out").isEmpty, "\(returned)")
    let local = t.file("local/c.jpg", "c"), localEmpty = t.file("local/d.jpg", "")
    let onto = Runner(selection: [t.path + "/local"], request: Request(.move, to: dest))
    let arrived = try onto.run(try onto.plan())
    #expect(arrived.done == 2 && arrived.failures.isEmpty && listing(dest) == ["c.jpg", "d.jpg"])
    let home = try undo(arrived.journal)
    #expect(home.undone == 2 && home.failures.isEmpty && contents(local) == "c" && contents(localEmpty) == "")
}

// A large full copy (across volumes, so no clone) stops partway when cancelled: no partial or temp file,
// the sources stay whole. The copy that undo uses across volumes stops the same way.
@Test(arguments: [RoundupCore.Operation.copy, .move])
func cancelDuringALargeCopy(operation: RoundupCore.Operation) async throws {
    guard let disk = RamDisk("APFS", sectors: 131_072) else {
        Issue.record("can't make a RAM disk")
        return
    }
    let t = Temp()
    let big = Data(repeating: 7, count: 16 << 20)
    let source = t.folder("src") + "/big.mov"
    FileManager.default.createFile(atPath: source, contents: big)
    let r = Runner(selection: [t.path + "/src"], request: Request(operation, to: disk.path + "/dest"))
    let plan = try r.plan()
    // Cancelled as the row starts, so the first status call inside the copy sees it.
    let stopped = try await Task { try r.run(plan) { _ in withUnsafeCurrentTask { $0?.cancel() } } }.value
    #expect(stopped.stopped == .cancelled && stopped.done == 0 && stopped.failures.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: disk.path + "/dest").isEmpty)
    #expect(t.listing() == ["src", "src/big.mov"] && FileManager.default.contents(atPath: source) == big)
    #expect(fields(stopped.journal) == [operation == .move ? "move-id" : "copy-2"])

    guard operation == .move else { return }
    unlink(stopped.journal) // journals are named by the second: the next run may come within it
    let moved = try r.run(try r.plan(), keep: true)
    #expect(moved.done == 1)
    let copied = disk.path + "/dest/big.mov", folder = t.path + "/src"
    let halted = try await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try copyToTempCancelled(copied, into: folder)
    }.value
    #expect(halted && t.listing() == ["src"])
    t.file("src/" + backName(copied), "left by a killed undo")
    let undone = try undo(moved.journal)
    #expect(undone.undone == 1 && FileManager.default.contents(atPath: source) == big && t.listing() == ["src", "src/big.mov"])
}

/// Whether the copy an undo makes across volumes stops with `cancelled` when its task is.
private func copyToTempCancelled(_ file: String, into folder: String) throws -> Bool {
    let from = open(file, O_RDONLY), to = open(folder, O_RDONLY | O_DIRECTORY)
    defer { close(from); close(to) }
    do { _ = try copyToTemp(from, into: to) } catch RoundupError.cancelled { return true }
    return false
}

// A folder macOS won't let Roundup list (a denied access prompt looks the same as no permission) is never
// shown as empty: a selected one is an error, one further down is reported.
@Test func unreadableFoldersAreNotSilent() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/locked/b.jpg")
    let locked = t.path + "/src/locked"
    chmod(locked, 0)
    defer { chmod(locked, 0o755) }
    #expect(throws: RoundupError.notFound(locked)) { try scan([locked]) }
    let found = try scan([t.path + "/src"])
    #expect(found.items.count == 1 && found.unreadable == [locked])
    #expect(try scan([t.path + "/src"], depth: 1).unreadable.isEmpty) // not looked into, so nothing is missing
    let said = try roundup("--types", t.path + "/src")
    #expect(said.status == 0 && said.err.contains("\(locked): can't read this folder"))
}

// Taking files out of an app or a document that is a folder inside breaks it, so a package is left whole and reported.
@Test func packagesAreLeftWhole() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/sub/b.jpg"); t.file("src/sub/X.app/Contents/Info.plist"); t.file("src/note.rtfd/pic.png")
    let found = try scan([t.path + "/src"])
    #expect(found.items.map(\.type) == ["jpg", "jpg"])
    #expect(Set(found.packages) == [t.path + "/src/sub/X.app", t.path + "/src/note.rtfd"])
    let selected = try scan([t.path + "/src/note.rtfd"])
    #expect(selected.items.isEmpty && selected.packages == [t.path + "/src/note.rtfd"])
    let said = try roundup("--types", t.path + "/src")
    #expect(said.status == 0 && said.out == "2\tjpg\n" && said.err.contains("X.app: a package, left whole"))
}

// iCloud files that aren't downloaded. Only the kernel can set the flag, so no test can make such a file.
@Test func datalessFlag() throws {
    #expect(isDataless(0x4000_0000) && isDataless(0x4000_0020) && !isDataless(0) && !isDataless(UInt32(UF_HIDDEN)))
    let t = Temp()
    t.file("src/a.jpg")
    #expect(try plan(scan([t.path + "/src"]), Request(.copy, to: t.path + "/dest")).inCloud == 0)
}

// macOS 15's FAT driver can move a file's date on by its 2 s step when it renames it (seen on CI).
@Test func fatMayMoveTheDateOnARename() {
    func file(_ number: UInt64, size: Int64, date: Int, device: Int32 = 1) -> SourceIdentity {
        SourceIdentity(device: device, file: number, size: size, mtimeSeconds: date, mtimeNanoseconds: 0)
    }
    let planned = file(7, size: 1, date: 100), later = file(7, size: 1, date: 102)
    #expect(isSameAfterRename(later, planned: planned, volume: "msdos"))
    #expect(!isSameAfterRename(later, planned: planned, volume: "exfat"))
    #expect(!isSameAfterRename(later, planned: planned, volume: "apfs"))
    for other in [file(7, size: 1, date: 104), file(7, size: 1, date: 98), file(7, size: 2, date: 102),
                  file(8, size: 1, date: 102), file(7, size: 1, date: 102, device: 2)] {
        #expect(!isSameAfterRename(other, planned: planned, volume: "msdos"), "\(other)")
    }
    // An empty file also gets a new number, on exFAT too.
    let empty = file(7, size: 0, date: 100)
    #expect(isSameAfterRename(file(9, size: 0, date: 102), planned: empty, volume: "msdos"))
    #expect(isSameAfterRename(file(9, size: 0, date: 100), planned: empty, volume: "exfat"))
    #expect(!isSameAfterRename(file(9, size: 0, date: 100), planned: empty, volume: "apfs"))
}
