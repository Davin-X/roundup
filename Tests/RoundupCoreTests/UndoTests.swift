import Foundation
import Testing
@testable import RoundupCore

/// Writes a journal by hand, as a crash might have left it.
func journal(_ fields: [String], in folder: String, ending: String = "") -> String {
    let path = folder + "/20260101-000000-1.journal"
    FileManager.default.createFile(atPath: path, contents: Data((fields.map { $0 + "\0" }.joined() + ending).utf8))
    return path
}

// 11 and 12: a move goes back, into the folders the run pruned; an already-empty folder is untouched
@Test func undoMove() throws {
    let t = Temp()
    t.file("src/a\nnewline 🐙.jpg"); t.file("src/sub/deep/b.jpg"); t.file("src/kept/note.txt"); t.folder("src/empty")
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    #expect(!FileManager.default.fileExists(atPath: t.path + "/src/sub"))
    let undone = try undo(outcome.journal)
    #expect(undone.undone == 3 && undone.failures.isEmpty && undone.gone.isEmpty)
    #expect(t.listing() == ["dest"] + before)
    #expect(!FileManager.default.fileExists(atPath: outcome.journal))
}

// 11: the copies go to the Trash, the sources stay as they are
@Test func undoCopy() throws {
    let t = Temp()
    t.file("src/a.jpg", "photo"); t.file("src/sub/b.jpg")
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    try FileManager.default.removeItem(atPath: t.path + "/dest/b.jpg")
    let undone = try undo(outcome.journal)
    #expect(undone.undone == 1 && undone.gone == [t.path + "/dest/b.jpg"] && undone.failures.isEmpty)
    #expect(t.listing() == ["dest"] + before)
    #expect(FileManager.default.contents(atPath: t.path + "/src/a.jpg") == Data("photo".utf8))
    #expect(!FileManager.default.fileExists(atPath: outcome.journal))
}

@Test func undoCopyKeepsAnEditedCopyAndOneWithoutItsOriginal() throws {
    let t = Temp()
    let a = t.file("src/a.jpg", "photo"), b = t.file("src/b.jpg", "other")
    let r = Runner(selection: [t.path + "/src"], request: Request(.copy, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    t.file("dest/a.jpg", "PHOTO") // same size, other bytes
    try FileManager.default.removeItem(atPath: b)
    let undone = try undo(outcome.journal)
    #expect(undone.undone == 0 && undone.gone.isEmpty && Set(undone.failures.map(\.source)) == [a, b])
    #expect(t.listing() == ["dest", "dest/a.jpg", "dest/b.jpg", "src", "src/a.jpg"])

    t.file("dest/a.jpg", "photo"); t.file("src/b.jpg", "other")
    #expect(try undo(outcome.journal).undone == 2)
    #expect(t.listing() == ["dest", "src", "src/a.jpg", "src/b.jpg"])
}

// Copies cut short: a staged temp is removed without comparing, and a file at the name never published is left.
@Test func undoInterruptedCopy() throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("src/a.jpg", "photo"); t.file("dest/.roundup-aaaaaa", "ph"); t.file("dest/a.jpg", "theirs")
    t.file("src/b.jpg", "photo"); t.file("dest/.roundup-bbbbbb", "ph")
    let path = journal(["copy-2", s + "a.jpg", d + ".roundup-aaaaaa", d + ".roundup-aaaaaa", d + "a.jpg",
                        s + "b.jpg", d + ".roundup-bbbbbb"], in: t.folder("j"))
    let undone = try undo(path)
    #expect(undone.gone.isEmpty && undone.failures.isEmpty)
    #expect(t.listing() == ["dest", "dest/a.jpg", "j", "src", "src/a.jpg", "src/b.jpg"])
}

@Test func takenOriginalFailsAndStaysInTheJournal() throws {
    let t = Temp()
    let a = t.file("src/a.jpg"), b = t.file("src/b.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    t.file("src/a.jpg", "new")
    let undone = try undo(outcome.journal)
    #expect(undone.undone == 1 && undone.failures.map(\.source) == [a])
    #expect(t.listing() == ["dest", "dest/a.jpg", "src", "src/a.jpg", "src/b.jpg"])
    #expect(FileManager.default.contents(atPath: a) == Data("new".utf8))
    #expect(paths(outcome.journal) == ["move-id", a, t.path + "/dest/a.jpg"])

    try FileManager.default.removeItem(atPath: a)
    #expect(try undo(outcome.journal).undone == 1)
    #expect(t.listing() == ["dest", "src", "src/a.jpg", "src/b.jpg"] && FileManager.default.fileExists(atPath: b))
}

@Test func truncatedJournal() throws {
    let t = Temp()
    t.file("dest/a.jpg"); t.file("dest/b.jpg"); t.file("dest/c.jpg")
    let s = t.path + "/src/", d = t.path + "/dest/"
    // An unpaired source, then a last field with no NUL.
    let unpaired = journal(["move", s + "a.jpg", d + "a.jpg", s + "b.jpg"], in: t.folder("j1"))
    #expect(try undo(unpaired, unverified: true).undone == 1)
    let cut = journal(["move", s + "c.jpg", d + "c.jpg"], in: t.folder("j2"), ending: s + "b.jpg\0" + d + "b.j")
    #expect(try undo(cut, unverified: true).undone == 1)
    #expect(t.listing() == ["dest", "dest/b.jpg", "j1", "j2", "src", "src/a.jpg", "src/c.jpg"])
}

@Test func latestJournalSkipsEmptyRunJournal() throws {
    let t = Temp(), folder = t.folder("journals")
    let changed = journal(["move", "/source", "/target"], in: folder)
    let empty = folder + "/99999999-235959-999999999.journal"
    FileManager.default.createFile(atPath: empty, contents: Data("move\0".utf8))

    #expect(try latestJournal(in: folder) == changed)
    #expect(FileManager.default.fileExists(atPath: empty))
}

@Test func latestJournalKeepsARunCutShort() throws {
    let t = Temp()
    for (i, ending) in ["/b", "/b\0", "/b\0/target/b"].enumerated() {
        let folder = t.folder("j\(i)")
        let cut = journal(["move", "/a", "/target/a"], in: folder, ending: ending)
        #expect((try? latestJournal(in: folder)) == cut)
    }
    // Cut inside its first pair, before any file was touched.
    let folder = t.folder("none")
    _ = journal(["move", "/a"], in: folder, ending: "/target/a")
    #expect(throws: RoundupError.self) { try latestJournal(in: folder) }
}

@Test func sameSecondJournalsAreUniqueAndOrdered() throws {
    let t = Temp()
    // Stay near the start of a second so both creations use the same timestamp.
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.5 { usleep(10_000) }
    let second = Int(Date().timeIntervalSince1970)
    let first = try Journal(.move, in: t.path)
    let newer = try Journal(.move, in: t.path)
    #expect(Int(Date().timeIntervalSince1970) == second)

    try first.record("/first-source", "/first-target")
    try newer.record("/newer-source", "/newer-target")
    #expect(first.path != newer.path)
    #expect(try latestJournal(in: t.path) == newer.path)
}

@Test func journalNamesUseUTC() throws {
    let t = Temp()
    while Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1) > 0.5 { usleep(10_000) }
    let utc = DateFormatter()
    utc.dateFormat = "yyyyMMdd-HHmmss"
    utc.locale = Locale(identifier: "en_US_POSIX")
    utc.timeZone = TimeZone(identifier: "UTC")
    let expected = utc.string(from: Date())
    let made = try Journal(.move, in: t.path)
    #expect((made.path as NSString).lastPathComponent.hasPrefix(expected + "-"))
}

@Test func undoAfterAStaleStop() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/b.jpg")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan()) { row in
        if row.source.hasSuffix("b.jpg") { t.file("dest/b.jpg", "someone else's") }
    }
    #expect(outcome.stopped != nil)
    #expect(try undo(outcome.journal).undone == 1)
    #expect(t.listing() == ["dest", "dest/b.jpg", "src", "src/a.jpg", "src/b.jpg"])
    #expect(FileManager.default.contents(atPath: t.path + "/dest/b.jpg") == Data("someone else's".utf8))
}

// The two pairs of a cross-volume move, after a crash with and without the copy in place.
@Test func undoCrossVolumePairs() throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("src/.roundup-aaaaaa", "original"); t.file("dest/a.jpg", "copy")
    t.file("dest/b.jpg", "moved")
    let path = journal(["move", s + "a.jpg", s + ".roundup-aaaaaa", s + ".roundup-aaaaaa", d + "a.jpg",
                        s + "b.jpg", s + ".roundup-bbbbbb", s + ".roundup-bbbbbb", d + "b.jpg"], in: t.folder("j"))
    let undone = try undo(path, unverified: true)
    #expect(undone.undone == 2 && undone.gone.isEmpty && undone.failures.isEmpty)
    #expect(t.listing() == ["dest", "j", "src", "src/a.jpg", "src/b.jpg"])
    #expect(FileManager.default.contents(atPath: s + "a.jpg") == Data("original".utf8))
    #expect(FileManager.default.contents(atPath: s + "b.jpg") == Data("moved".utf8))
}

// A different file now at the moved file's place is not ours, even after a partial undo rewrote the journal.
@Test func undoLeavesAReplacement() throws {
    let t = Temp()
    let a = t.file("src/a.jpg", "photo"), b = t.file("src/b.jpg", "other")
    let r = Runner(selection: [t.path + "/src"], request: Request(.move, to: t.path + "/dest"))
    let outcome = try r.run(try r.plan())
    t.file("src/b.jpg", "taken")
    try FileManager.default.moveItem(atPath: t.path + "/dest/a.jpg", toPath: t.path + "/elsewhere")
    t.file("dest/a.jpg", "photo")
    let first = try undo(outcome.journal)
    #expect(first.undone == 0 && Set(first.failures.map(\.source)) == [a, b])
    try FileManager.default.removeItem(atPath: b)
    let second = try undo(outcome.journal)
    #expect(second.undone == 1 && second.failures.map(\.source) == [a])
    #expect(!FileManager.default.fileExists(atPath: a))
    #expect(FileManager.default.contents(atPath: t.path + "/dest/a.jpg") == Data("photo".utf8))
}

// A cross-volume move stopped before its final rename: a file at the final name is someone else's.
@Test func undoInterruptedPublish() throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("src/.roundup-aaaaaa", "original"); t.file("dest/.roundup-bbbbbb", "orig"); t.file("dest/a.jpg", "theirs")
    let path = journal(["move", s + "a.jpg", s + ".roundup-aaaaaa", s + ".roundup-aaaaaa", d + ".roundup-bbbbbb",
                        d + ".roundup-bbbbbb", d + "a.jpg"], in: t.folder("j"))
    #expect(try undo(path, unverified: true).failures.isEmpty)
    #expect(t.listing() == ["dest", "dest/a.jpg", "j", "src", "src/a.jpg"])
}

// Published, but the hidden original is still there: it goes back, and a changed final file stays too.
@Test func undoPublishedBesideItsHiddenOriginal() throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("src/.roundup-aaaaaa", "original"); t.file("dest/a.jpg", "edited")
    let path = journal(["move", s + "a.jpg", s + ".roundup-aaaaaa", s + ".roundup-aaaaaa", d + ".roundup-bbbbbb",
                        d + ".roundup-bbbbbb", d + "a.jpg"], in: t.folder("j"))
    let undone = try undo(path, unverified: true)
    #expect(undone.failures.map(\.source) == [s + "a.jpg"])
    #expect(t.listing() == ["dest", "dest/a.jpg", "j", "j/20260101-000000-1.journal", "src", "src/a.jpg"])
    #expect(fields(path) == ["move", s + "a.jpg", d + "a.jpg"])
}

// The same, but the final file is a replacement with the same bytes: only its identity tells.
@Test func undoPublishedReplacementBesideItsHiddenOriginal() throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("src/.roundup-aaaaaa", "original"); t.file("dest/a.jpg", "original")
    let path = journal(["move-id", s + "a.jpg", s + ".roundup-aaaaaa", "", s + ".roundup-aaaaaa", d + ".roundup-bbbbbb", "",
                        d + ".roundup-bbbbbb", d + "a.jpg", "0 8 0 0 -"], in: t.folder("j"))
    #expect(try undo(path).failures.map(\.source) == [s + "a.jpg"])
    #expect(t.listing() == ["dest", "dest/a.jpg", "j", "j/20260101-000000-1.journal", "src", "src/a.jpg"])
}

// A user's file named like a staged copy is a final name: an edited copy of it is kept.
@Test func undoKeepsAnEditedCopyNamedLikeAStagedOne() throws {
    let t = Temp()
    t.file("src/.roundup-abcdef", "photo"); t.file("dest/.roundup-abcdef", "edited")
    let s = t.path + "/src/", d = t.path + "/dest/"
    let path = journal(["copy", s + ".roundup-abcdef", d + ".roundup-zzzzzz", d + ".roundup-zzzzzz", d + ".roundup-abcdef"],
                       in: t.folder("j"))
    #expect(try undo(path).failures.count == 1)
    #expect(FileManager.default.contents(atPath: d + ".roundup-abcdef") == Data("edited".utf8))
}

// What an older version recorded can't be checked, so a file there stays until the user says to go ahead.
@Test(arguments: [("move", "a.jpg"), ("copy", ".roundup-abcdef")]) func undoLeavesWhatAnOlderVersionRecorded(header: String, name: String) throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.folder("src"); t.file("dest/" + name, "somebody else's")
    let path = journal([header, s + name, d + name], in: t.folder("j"))
    #expect(undoNeedsConfirmation(path))
    let held = try undo(path)
    #expect(held.undone == 0 && held.failures.map(\.source) == [s + name])
    #expect(fields(path) == [header, s + name, d + name])
    #expect(FileManager.default.fileExists(atPath: d + name))
    #expect(try undo(path, unverified: true).failures.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: d + name) && !FileManager.default.fileExists(atPath: path))
}

@Test func movedFileIdentityByVolume() {
    let found = SourceIdentity(device: 2, file: 7, size: 5, mtimeSeconds: 100, mtimeNanoseconds: 0)
    #expect(isMoved(found, recorded: "7 9 1 1 U", volume: "apfs", uuid: "U")) // edited in place
    #expect(!isMoved(found, recorded: "8 5 100 0 U", volume: "apfs", uuid: "U"))
    #expect(isMoved(found, recorded: "7 5 98 0 U", volume: "msdos", uuid: "U"))
    #expect(!isMoved(found, recorded: "7 6 100 0 U", volume: "exfat", uuid: "U"))
    #expect(isMoved(found, recorded: "8 5 100 0 U", volume: "smbfs", uuid: "U"))
    #expect(!isMoved(found, recorded: "junk", volume: "apfs", uuid: "U"))
    #expect(!isMoved(found, recorded: "7 5 100 0 V", volume: "apfs", uuid: "U")) // another drive at the same path
}

// 15: one --undo reverses both route folders; a second finds nothing left to undo
@Test func commandUndo() throws {
    let t = Temp(), home = Temp()
    t.file("src/a.jpg"); t.file("src/sub/b.mp4"); t.file("src/c.txt")
    let before = t.listing()
    let photos = t.folder("Photos"), movies = t.folder("Movies")
    let run = try roundup(["--route", "jpg=\(photos)", "--route", "mp4=\(movies)", t.path + "/src"], home: home.path)
    #expect(run.status == 0)
    #expect(t.listing() == ["Movies", "Movies/b.mp4", "Photos", "Photos/a.jpg", "src", "src/c.txt"])

    let moved = t.listing()
    let dry = try roundup(["--undo", "--dry-run"], home: home.path)
    #expect(dry.status == 1 && dry.err.hasPrefix("roundup: ") && t.listing() == moved)

    let r = try roundup(["--undo"], home: home.path)
    #expect(r.status == 0 && r.err.isEmpty, "\(r.err)")
    #expect(r.out == "moved back 2 · failed 0\n")
    #expect(t.listing() == ["Movies", "Photos"] + before)

    let again = try roundup(["--undo"], home: home.path)
    #expect(again.status == 1 && again.err.hasPrefix("roundup: nothing to undo"))
    #expect(t.listing() == ["Movies", "Photos"] + before)
}

// The hint to go ahead anyway is only about the journal just undone, never the older one that is now the latest.
@Test func commandUndoHintsOnlyAtTheJournalItLeft() throws {
    let t = Temp(), home = Temp()
    t.file("src/a.jpg")
    _ = try roundup(["--to", t.path + "/dest", t.path + "/src"], home: home.path)
    let journals = home.path + "/Library/Application Support/Roundup"
    let older = journals + "/20200101-000000-1.journal"
    FileManager.default.createFile(atPath: older, contents: Data("move\0\(t.path)/src/b.jpg\0\(t.path)/dest/b.jpg\0".utf8))
    t.file("dest/b.jpg")

    let newest = try roundup(["--undo"], home: home.path)
    #expect(newest.status == 0 && newest.err.isEmpty, "\(newest.err)")
    let held = try roundup(["--undo"], home: home.path)
    #expect(held.status == 1 && held.err.contains("/20200101-000000-1.journal'"), "\(held.err)") // Foundation spells the temp folder without /private
    #expect(FileManager.default.fileExists(atPath: older) && FileManager.default.fileExists(atPath: t.path + "/dest/b.jpg"))
}

@Test func commandUndoFailure() throws {
    let t = Temp(), home = Temp()
    let a = t.file("src/a.jpg")
    _ = try roundup(["--to", t.path + "/dest", t.path + "/src"], home: home.path)
    t.file("src/a.jpg", "new")
    let r = try roundup(["--undo"], home: home.path)
    #expect(r.status == 1)
    #expect(r.err == "roundup: \(a): the original path is taken; it stays at \(t.path)/dest/a.jpg\n")
}

// Undo must not read the journal of a run still writing it, or it would delete the records added later.
@Test(arguments: [false, true]) func undoWaitsForTheRunWritingTheJournal(recordedFirst: Bool) async throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("dest/a.jpg"); t.file("dest/b.jpg")
    var running: Journal? = try Journal(.move, in: t.folder("j"))
    let path = running!.path
    if recordedFirst { try running!.record(s + "a.jpg", d + "a.jpg") }
    #expect(throws: RoundupError.lockTimeout) { try undo(path, timeout: 0.1) }
    #expect(FileManager.default.fileExists(atPath: path))

    let undoing = Task.detached { try undo(path) }
    try await Task.sleep(for: .milliseconds(200))
    if !recordedFirst { try running!.record(s + "a.jpg", d + "a.jpg") }
    try running!.record(s + "b.jpg", d + "b.jpg")
    running = nil
    #expect(try await undoing.value.undone == 2)
    #expect(t.listing() == ["dest", "j", "src", "src/a.jpg", "src/b.jpg"])
}

// An undo that waited for another one reads the journal the other rewrote.
@Test func undoReadsTheJournalAnotherUndoRewrote() async throws {
    let t = Temp()
    let s = t.path + "/src/", d = t.path + "/dest/"
    t.file("dest/a.jpg"); t.file("dest/b.jpg")
    let path = journal(["move", s + "a.jpg", d + "a.jpg"], in: t.folder("j"))
    let held = open(path, O_RDONLY | O_EXLOCK)
    let undoing = Task.detached { try undo(path, unverified: true) }
    try await Task.sleep(for: .milliseconds(200))
    let rewritten = journal(["move", s + "b.jpg", d + "b.jpg"], in: t.folder("new"))
    #expect(rename(rewritten, path) == 0)
    close(held)
    #expect(try await undoing.value.undone == 1)
    #expect(t.listing() == ["dest", "dest/a.jpg", "j", "new", "src", "src/b.jpg"])
}

// Files that are only out of reach are not gone: they fail and stay in the journal.
@Test(arguments: [RoundupCore.Operation.move, .copy]) func undoKeepsWhatItCannotReach(operation: RoundupCore.Operation) throws {
    let t = Temp()
    t.file("src/a.jpg")
    let before = t.listing()
    let r = Runner(selection: [t.path + "/src"], request: Request(operation, to: t.path + "/closed/dest"))
    let outcome = try r.run(try r.plan())
    chmod(t.path + "/closed", 0)
    let blocked = try undo(outcome.journal)
    chmod(t.path + "/closed", 0o755)
    #expect(blocked.undone == 0 && blocked.gone.isEmpty && blocked.failures.count == 1)
    #expect(try undo(outcome.journal).undone == 1)
    #expect(t.listing() == ["closed", "closed/dest"] + before)

    let pair = [t.path + "/src/b.jpg", "/Volumes/Roundup test, not connected/b.jpg"]
    let path = journal([operation == .move ? "move" : "copy"] + pair, in: t.folder("j"))
    let unplugged = try undo(path, unverified: true)
    #expect(unplugged.gone.isEmpty && unplugged.failures.count == 1)
    #expect(fields(path) == [operation == .move ? "move" : "copy"] + pair)
}

// On a drive that is connected, a file at neither end is reported as missing, not as out of reach.
@Test func missingFromAConnectedDriveStaysInTheJournal() throws {
    guard let disk = RamDisk() else {
        Issue.record("can't make a RAM disk")
        return
    }
    let t = Temp()
    let path = journal(["move", t.path + "/b.jpg", disk.path + "/b.jpg"], in: t.folder("j"))
    let undone = try undo(path, unverified: true)
    #expect(undone.gone.isEmpty && undone.failures.map(\.reason) == ["the moved file is missing; it was last at \(disk.path)/b.jpg"])
    #expect(FileManager.default.fileExists(atPath: path))
}
