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
    #expect(planning + running + undoing < .seconds(60))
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
    #expect(bytes(fields(outcome.journal)) == bytes(["move"] + zip(sources, targets).flatMap { [$0, $1] }))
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
    #expect(fields(outcome.journal) == ["move", a, t.path + "/dest/a.jpg"])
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
        #expect(fields(outcome.journal) == [operation == .move ? "move" : "copy", a, d + "a.jpg"])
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
    #expect(undone.undone == 1 && undone.gone == [t.path + "/Images/b.png"] && undone.failures.isEmpty)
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

/// A small APFS RAM disk, mounted under /Volumes and detached when the returned value goes away; nil if it can't be made.
final class RamDisk {
    let device: String, path: String
    init?() {
        let name = "RoundupTest-\(UUID().uuidString.prefix(8))"
        let attach = Process(), out = Pipe()
        attach.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        attach.arguments = ["attach", "-nomount", "ram://20480"] // 10 MB
        attach.standardOutput = out
        attach.standardError = FileHandle.nullDevice
        guard (try? attach.run()) != nil else { return nil }
        device = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        attach.waitUntilExit()
        path = "/Volumes/" + name
        guard attach.terminationStatus == 0, device.hasPrefix("/dev/disk") else { return nil }
        let erase = Process()
        erase.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        erase.arguments = ["erasevolume", "APFS", name, device]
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
    #expect(fields(outcome.journal).count == 9) // two pairs per file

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
