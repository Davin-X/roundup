import Foundation
import Testing
@testable import RoundupCore

/// Plans, then runs, with the journal in its own temp folder so the user's undo history is never touched.
struct Runner {
    let selection: [String]
    let request: Request
    let journals = Temp()

    func plan() throws -> Plan { try RoundupCore.plan(scan(selection), request) }

    func run(_ plan: Plan, keep: Bool = false, progress: (Row) -> Void = { _ in }) throws -> Outcome {
        try RoundupCore.run(plan, selection: selection, depth: nil, request: request, keep: keep,
                            journals: journals.path, progress: progress)
    }
}

/// A journal's fields, as phase 2 will read them.
func fields(_ journal: String) -> [String] {
    let text = String(decoding: FileManager.default.contents(atPath: journal)!, as: UTF8.self)
    return Array(text.split(separator: "\0", omittingEmptySubsequences: false).dropLast().map(String.init))
}

/// A move journal without each record's identity, which differs from run to run.
func paths(_ journal: String) -> [String] {
    let all = fields(journal)
    return all.first == "move-id" ? all.enumerated().filter { $0.offset == 0 || $0.offset % 3 != 0 }.map(\.element) : all
}

func mtime(_ path: String) -> Int {
    var st = stat()
    lstat(path, &st)
    return st.st_mtimespec.tv_sec
}

// 12, and a move end to end
@Test func moveAndPrune() throws {
    let t = Temp()
    let a = t.file("src/a\nnewline.jpg"), b = t.file("src/sub/deep/b.jpg"), c = t.file("src/tidy/c.jpg")
    t.file("src/tidy/.DS_Store"); t.file("src/kept/d.jpg"); t.file("src/kept/note.txt"); t.folder("src/empty")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, routes: ["jpg": t.path + "/dest"]))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 4 && outcome.failures.isEmpty && outcome.stopped == nil)
    #expect(t.listing() == ["dest", "dest/a\nnewline.jpg", "dest/b.jpg", "dest/c.jpg", "dest/d.jpg",
                            "src", "src/empty", "src/kept", "src/kept/note.txt"])
    let d = t.path + "/dest/"
    #expect(paths(outcome.journal) == ["move-id", a, d + "a\nnewline.jpg", t.path + "/src/kept/d.jpg", d + "d.jpg",
                                        b, d + "b.jpg", c, d + "c.jpg"])
}

@Test func excludedFilesStay() throws {
    let t = Temp()
    t.file("src/a.jpg"); let left = t.file("src/sub/a.jpg"); t.file("src/z/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest", excluded: [left]))
    // The run plans again and must leave the same file out, not refuse; its name frees up for the next one.
    #expect(try r.run(try r.plan()).done == 2)
    #expect(t.listing() == ["dest", "dest/a (2).jpg", "dest/a.jpg", "src", "src/sub", "src/sub/a.jpg"])
}

@Test func chosenNames() throws {
    let t = Temp()
    let a = t.file("src/a.jpg"); t.file("src/b.jpg"); let c = t.file("src/c.jpg")
    let request = Request(.move, to: t.path + "/dest", rename: "x-{n}", names: [a: "x-2.jpg", c: "trip.jpg"])
    let r = Runner(selection: [t.path + "/src"], request: request)
    #expect(try r.run(try r.plan()).done == 3)
    #expect(t.listing() == ["dest", "dest/trip.jpg", "dest/x-2 (2).jpg", "dest/x-2.jpg", "src"])

    #expect(newName("a.jpg", typed: " trip ") == "trip.jpg" && newName("a.jpg", typed: "trip.JPG") == "trip.jpg")
    #expect(newName("a.jpg", typed: "trip.png") == "trip.png.jpg" && newName("README", typed: "notes") == "notes")
    #expect(newName("a.jpg", typed: "") == "a.jpg" && newName("a.jpg", typed: ".jpg") == "a.jpg")
    #expect(newName("a.jpg", typed: "a/b") == nil && newName("README", typed: "..") == nil)
    #expect(newName("a.jpg", typed: String(repeating: "x", count: 252)) == nil)
}

@Test func keepLeavesFolders() throws {
    let t = Temp()
    t.file("src/sub/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    _ = try r.run(try r.plan(), keep: true)
    #expect(t.listing() == ["dest", "dest/a.jpg", "src", "src/sub"])
}

// 10
@Test func copy() async throws {
    let t = Temp()
    let a = t.file("src/sub/a.jpg", "photo"), locked = t.file("src/b.jpg")
    var old = [timespec(tv_sec: 1_000_000, tv_nsec: 0), timespec(tv_sec: 1_000_000, tv_nsec: 0)]
    utimensat(AT_FDCWD, a, &old, 0)
    _ = t.link("src/link", to: "sub/a.jpg")
    chmod(locked, 0)
    defer { chmod(locked, 0o644) }
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(outcome.done == 2)
    #expect(outcome.failures == [Failure(source: locked, reason: "Permission denied")])
    #expect(t.listing() == ["dest", "dest/a.jpg", "dest/link"] + before)
    #expect(mtime(t.path + "/dest/a.jpg") == 1_000_000)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: t.path + "/dest/link") == "sub/a.jpg")
    #expect(FileManager.default.contents(atPath: t.path + "/dest/a.jpg") == Data("photo".utf8))
}

@Test func cancelFinishesTheCurrentFile() async throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/b.jpg"); t.file("src/sub/c.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let plan = try r.plan()
    let outcome = try await Task {
        try r.run(plan) { _ in withUnsafeCurrentTask { $0?.cancel() } }
    }.value
    #expect(outcome.stopped == .cancelled && outcome.done == 1)
    #expect(t.listing() == ["dest", "dest/a.jpg", "src", "src/a.jpg", "src/b.jpg", "src/sub", "src/sub/c.jpg"])
}

// 9
@Test func planCheck() throws {
    func refused(_ change: (Temp) throws -> Void) throws {
        let t = Temp()
        t.file("src/a.jpg"); t.file("src/b.jpg"); t.folder("dest")
        let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
        let plan = try r.plan()
        try change(t)
        let before = t.listing()
        #expect(throws: RoundupError.planChanged) { try r.run(plan) }
        #expect(t.listing() == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: r.journals.path).isEmpty)
    }
    try refused { $0.file("src/c.jpg") }
    try refused { $0.file("dest/a.jpg") }
    try refused { t in
        try FileManager.default.removeItem(atPath: t.path + "/src/b.jpg")
        t.file("src/b.jpg")
    }
    try refused { t in
        try FileManager.default.moveItem(atPath: t.path + "/dest", toPath: t.path + "/old")
        t.folder("dest")
    }

    // A missing destination is made by the run, and removed again when the run is refused.
    let t = Temp()
    t.file("src/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/new/dest"))
    let plan = try r.plan()
    t.file("src/b.jpg")
    #expect(throws: RoundupError.planChanged) { try r.run(plan) }
    #expect(t.listing() == ["src", "src/a.jpg", "src/b.jpg"])
    #expect(try r.run(try r.plan()).done == 2)
}

// 13
@Test func journalFailureChangesNothing() throws {
    let t = Temp()
    t.file("src/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    chmod(r.journals.path, 0o500)
    defer { chmod(r.journals.path, 0o700) }
    #expect(throws: RoundupError.self) { try r.run(try r.plan()) }
    #expect(t.listing() == ["src", "src/a.jpg"])
}

@Test func targetThatAppearsStopsTheRun() throws {
    let t = Temp()
    let a = t.file("src/a.jpg"); t.file("src/b.jpg"); t.file("src/c.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan()) { row in
        if row.source.hasSuffix("b.jpg") { t.file("dest/b.jpg", "someone else's") }
    }
    #expect(outcome.stopped == .stale(t.path + "/dest/b.jpg") && outcome.done == 1)
    #expect(paths(outcome.journal) == ["move-id", a, t.path + "/dest/a.jpg"])
    #expect(t.listing() == ["dest", "dest/a.jpg", "dest/b.jpg", "src", "src/b.jpg", "src/c.jpg"])
}

@Test func swappedSourceStopsTheRun() throws {
    let t = Temp()
    t.file("src/a.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan()) { row in
        try? FileManager.default.removeItem(atPath: row.source)
        t.file("src/a.jpg", "swapped")
    }
    #expect(outcome.stopped == .stale(t.path + "/src/a.jpg") && outcome.done == 0)
    #expect(fields(outcome.journal) == ["copy-2"])
    #expect(t.listing() == ["dest", "src", "src/a.jpg"])
}
