import CryptoKit
import Foundation
import Testing
@testable import RoundupCore

/// A temporary folder, removed when the test ends.
final class Temp: Sendable {
    let path: String
    init() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("roundup-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        path = realPath(url.path)!
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }

    /// Creates a file (and its folders) at a path relative to the temp folder, and returns the full path.
    @discardableResult func file(_ relative: String, _ text: String = "x") -> String {
        let full = path + "/" + relative
        try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full, contents: Data(text.utf8))
        return full
    }

    @discardableResult func folder(_ relative: String) -> String {
        let full = path + "/" + relative
        try! FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    func link(_ relative: String, to destination: String) -> String {
        let full = path + "/" + relative
        try! FileManager.default.createSymbolicLink(atPath: full, withDestinationPath: destination)
        return full
    }

    /// Every path under the temp folder, to prove planning changed nothing.
    func listing() -> [String] {
        (FileManager.default.subpaths(atPath: path) ?? []).sorted()
    }
}

func names(_ plan: Plan) -> [String] { plan.rows.map { ($0.target as NSString).lastPathComponent } }
func sources(_ plan: Plan, in t: Temp) -> [String] { plan.rows.map { String($0.source.dropFirst(t.path.count + 1)) } }

// 1
@Test func typeCounts() throws {
    let t = Temp()
    for name in ["a.JPG", "b.jpg", "c.jpg", "d.png", "README", ".env", ".DS_Store", "sub/.DS_Store", "e.tar.gz"] { t.file("in/" + name) }
    let types = try scan([t.path + "/in"]).types
    #expect(types.map(\.type) == ["jpg", ".", "gz", "png"])
    #expect(types.map(\.count) == [3, 2, 1, 1])
}

// 2
@Test func depth() throws {
    let t = Temp()
    t.file("r/top.txt"); t.file("r/s1/one.txt"); let two = t.file("r/s1/s2/two.txt")
    let r = t.path + "/r"
    #expect(try scan([r], depth: 1).items.map(\.path) == [r + "/top.txt"])
    #expect(try scan([r], depth: 2).items.map(\.path) == [r + "/s1/one.txt", r + "/top.txt"])
    #expect(try scan([r]).items.count == 3)
    #expect(try scan([two], depth: 1).items.map(\.path) == [two])
    #expect(throws: RoundupError.badDepth) { try scan([r], depth: 0) }
}

// 3
@Test func extList() throws {
    #expect(try parseTypes("jpg, *.PNG") == ["jpg", "png"])
    #expect(try parseTypes(".JPG .") == ["jpg", "."])
    #expect(throws: RoundupError.badTypes("*.")) { try parseTypes("jpg,*.") }
    #expect(throws: RoundupError.badTypes(" ,")) { try parseTypes(" ,") }
}

// 4
@Test func collection() throws {
    let t = Temp()
    let roots = (1...4).map { t.file("r\($0)/f\($0).txt") }.map { ($0 as NSString).deletingLastPathComponent }
    let twice = t.file("r1/twice.txt")
    t.file("r2/.hidden")
    t.file("target/inside.txt")
    _ = t.link("r3/link", to: t.path + "/target")
    _ = t.link("r3/broken", to: t.path + "/nowhere")
    let selectedLink = t.link("folderlink", to: t.path + "/target")
    try FileManager.default.linkItem(atPath: roots[3] + "/f4.txt", toPath: roots[3] + "/hard.txt")

    let s = try scan(roots + [twice, selectedLink])
    let p = try plan(s, Request(.move, to: t.path + "/dest"))
    #expect(sources(p, in: t) == ["folderlink", "r1/f1.txt", "r1/twice.txt", "r2/.hidden", "r2/f2.txt",
                                  "r3/broken", "r3/f3.txt", "r3/link", "r4/f4.txt", "r4/hard.txt"])
    #expect(p.rows.allSatisfy { $0.destination == t.path + "/dest" && $0.target.hasPrefix(t.path + "/dest/") })
    #expect(s.items.first { $0.path == twice }?.roots == [roots[0], twice])
    let hard = p.rows.filter { $0.source.hasPrefix(roots[3]) }
    #expect(hard.count == 2 && hard[0].identity.file == hard[1].identity.file)
}

@Test func selectedSymlinkToFolderIsOneItem() throws {
    let t = Temp()
    t.file("target/a.txt"); t.file("target/b.txt")
    let link = t.link("ln", to: t.path + "/target")
    let items = try scan([link]).items
    #expect(items.map(\.path) == [link])
    #expect(items[0].type == ".")
}

@Test func symlinkedParentIsResolved() throws {
    let t = Temp()
    let real = t.file("real/a.txt")
    _ = t.link("alias", to: t.path + "/real")
    #expect(try scan([t.path + "/alias/a.txt", real]).items.map(\.path) == [real])
}

// 5
@Test func ordering() throws {
    let t = Temp()
    let a = (t.file("a/x.txt") as NSString).deletingLastPathComponent
    let ab = (t.file("a-b/x.txt") as NSString).deletingLastPathComponent
    let p = try plan(try scan([a, ab]), Request(.copy, to: t.path + "/dest", rename: "{n}"))
    #expect(sources(p, in: t) == ["a-b/x.txt", "a/x.txt"])
    #expect(names(p) == ["1.txt", "2.txt"])
}

// 6
@Test func templates() throws {
    #expect(render("{name}-{n}{ext}", name: "IMG.JPG", n: 3, count: 9) == "IMG-3.JPG")
    #expect(render("Trip-{n}", name: "IMG_0001.JPG", n: 1, count: 128) == "Trip-001.JPG")
    #expect(render("{n}-{name}", name: ".env", n: 12, count: 128) == "012-.env")
    #expect(render("{name}", name: "{n}.txt", n: 1, count: 1) == "{n}.txt")
    #expect(render("{x}-{n}", name: "a.tar.gz", n: 1, count: 1) == "{x}-1.gz")
    #expect(template(forNewName: "Trip to Goa") == "Trip to Goa-{n}")
    #expect(template(forNewName: "{name} old") == "{name} old")
    #expect(template(forNewName: "") == nil)

    let t = Temp()
    let nine = (1...9).map { t.file("nine/f\($0).jpg") }
    _ = (1...128).map { t.file("many/f\(String(format: "%03d", $0)).jpg") }
    let p9 = try plan(try scan([t.path + "/nine"]), Request(.copy, to: t.path + "/d9", rename: "Trip to Goa-{n}"))
    #expect(names(p9).first == "Trip to Goa-1.jpg" && names(p9).last == "Trip to Goa-9.jpg")
    let p128 = try plan(try scan([t.path + "/many"]), Request(.copy, to: t.path + "/d128", rename: "{n}"))
    #expect(names(p128).first == "001.jpg" && names(p128).last == "128.jpg")

    let s = try scan(nine)
    #expect(throws: RoundupError.badTemplate("trip{ext}")) { try plan(s, Request(.copy, to: t.path + "/d", rename: "trip{ext}")) }
    #expect(throws: RoundupError.badName(source: nine[0], name: "a/1.jpg")) { try plan(s, Request(.copy, to: t.path + "/d", rename: "a/{n}")) }
    let long = String(repeating: "x", count: 252) + "{n}"
    #expect(throws: RoundupError.badName(source: nine[0], name: String(repeating: "x", count: 252) + "1.jpg")) {
        try plan(s, Request(.copy, to: t.path + "/d", rename: long))
    }
}

// 7
@Test func collisions() throws {
    let t = Temp()
    t.file("a/x.jpg"); t.file("b/X.jpg"); t.file("c/x.jpg"); t.file("d/readme")
    t.file("dest/x.JPG"); t.file("dest/x (2).jpg"); t.file("dest/README")
    let p = try plan(try scan(["a", "b", "c", "d"].map { t.path + "/" + $0 }), Request(.move, to: t.path + "/dest"))
    #expect(names(p) == ["x (3).jpg", "X (4).jpg", "x (5).jpg", "readme (2)"])
}

// 8
@Test func planningChangesNothingAndRepeats() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/sub/b.png")
    let before = t.listing()
    let request = Request(.move, to: t.path + "/new/dest", rename: "Trip-{n}")
    let first = try plan(try scan([t.path + "/src"]), request)
    let second = try plan(try scan([t.path + "/src"]), request)
    #expect(t.listing() == before)
    #expect(first.fingerprint == second.fingerprint)
    #expect(first.fingerprint.count == 16 && first.fingerprint.allSatisfy(\.isHexDigit))
    #expect(try plan(try scan([t.path + "/src"]), Request(.copy, to: t.path + "/new/dest", rename: "Trip-{n}")).fingerprint != first.fingerprint)
}

@Test func missingDestinationHashesAsMissing() throws {
    let t = Temp()
    let src = t.file("src/a.jpg")
    let p = try plan(try scan([src]), Request(.copy, to: t.path + "/dest"))
    #expect(p.destinations == [Destination(path: t.path + "/dest", identity: nil)])
    let id = p.rows[0].identity
    let text = "C\0\(t.path)/dest\0missing\0\0\(src)\0\(id.device) \(id.file) \(id.size) \(id.mtimeSeconds).\(id.mtimeNanoseconds)\0\(t.path)/dest/a.jpg\0"
    let expected = SHA256.hash(data: Data(text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    #expect(p.fingerprint == expected)
}

@Test func replacingSourceAtSamePathChangesFingerprint() throws {
    let t = Temp()
    let src = t.file("src/a.jpg", "same")
    let request = Request(.move, to: t.folder("dest"))
    let before = try plan(try scan([src]), request)
    let mtime = try FileManager.default.attributesOfItem(atPath: src)[.modificationDate]!
    let replacement = t.file("other.jpg", "same")
    try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: replacement)
    #expect(rename(replacement, src) == 0)
    let after = try plan(try scan([src]), request)
    #expect(after.rows.map(\.source) == before.rows.map(\.source))
    #expect(after.fingerprint != before.fingerprint)
}

@Test func replacingDestinationAtSamePathChangesFingerprint() throws {
    let t = Temp()
    let src = t.file("src/a.jpg")
    let dest = t.folder("dest")
    let before = try plan(try scan([src]), Request(.move, to: dest))
    try FileManager.default.moveItem(atPath: dest, toPath: t.path + "/old")
    t.folder("dest")
    let after = try plan(try scan([src]), Request(.move, to: dest))
    #expect(after.rows == before.rows)
    #expect(after.fingerprint != before.fingerprint)
}

// 14
@Test func destinationInsideSourceTakesTheRestAndSkipsWhatIsBelowIt() throws {
    let t = Temp()
    let a = t.file("src/a.mp4")
    t.file("src/Videos/b.mp4"); t.file("src/Videos/old/c.mp4")
    let s = try scan([t.path + "/src"])
    let p = try plan(s, Request(.move, to: t.path + "/src/Videos"))
    #expect(p.rows.map(\.source) == [a])
    #expect(p.skipped == 2)
    // Through a symlink to it, too.
    _ = t.link("alias", to: t.path + "/src/Videos")
    #expect(try plan(s, Request(.move, to: t.path + "/alias")).rows.map(\.source) == [a])
    // A destination that doesn't exist yet has nothing below it.
    #expect(try plan(s, Request(.move, to: t.path + "/src/new/out")).rows.count == 3)
    // A destination above the selected folder takes everything, as before.
    #expect(try plan(s, Request(.move, to: t.path)).rows.count == 3)
    #expect(throws: RoundupError.notAFolder(t.path + "/src/a.mp4")) { try plan(s, Request(.move, to: t.path + "/src/a.mp4")) }
}

@Test func destinationSelectedWithItsParentSkipsWhatIsBelowIt() throws {
    let t = Temp()
    let a = t.file("src/a.jpg")
    let dest = (t.file("src/dest/b.jpg") as NSString).deletingLastPathComponent
    t.file("src/dest/sub/c.jpg"); t.file("src/dest/sub/deep/d.jpg")
    let p = try plan(scan([t.path + "/src", dest]), Request(.move, to: dest))
    #expect(p.rows.map(\.source) == [a] && p.skipped == 3)
    // A folder selected by itself inside the destination is still taken.
    #expect(try plan(scan([dest, dest + "/sub"]), Request(.move, to: dest)).rows.count == 2)
}

@Test func selectedDestinationAndItsFilesAreSkipped() throws {
    let t = Temp()
    let dest = t.folder("dest")
    let inDest = t.file("dest/in.jpg")
    t.file("dest/sub/deep.jpg")
    let other = t.file("src/a.jpg")
    let p = try plan(try scan([dest, inDest, other]), Request(.move, to: dest))
    #expect(p.rows.map(\.source) == [other])
    #expect(p.skipped == 2)
}

// 15, plan side
@Test func routes() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/b.mp4"); t.file("src/c.jpg"); t.file("src/d.txt")
    let pictures = t.folder("Pictures"), movies = t.folder("Movies")
    let s = try scan([t.path + "/src"])
    let p = try plan(s, Request(.move, routes: ["jpg": pictures, "mp4": movies], rename: "{n}"))
    #expect(p.destinations.map(\.path) == [movies, pictures])
    #expect(p.rows.map(\.target) == [movies + "/1.mp4", pictures + "/1.jpg", pictures + "/2.jpg"])
    let withTo = try plan(s, Request(.move, to: t.path + "/rest", routes: ["jpg": pictures, "mp4": movies]))
    #expect(withTo.rows.last?.target == t.path + "/rest/d.txt")
    let inside = try plan(s, Request(.move, routes: ["jpg": pictures, "mp4": t.path + "/src/x"]))
    #expect(inside.rows.map(\.target).contains(t.path + "/src/x/b.mp4"))
}

@Test func kinds() {
    #expect(Kind(type: "svg") == .photos)
    #expect(Kind(type: "mts") == .videos)
    #expect(Kind(type: "gz") == .archives)
    #expect(Kind(type: "html") == .codeData)
    #expect(Kind(type: "dmg") == .installers)
    #expect(Kind(type: "xyz") == .other)
    #expect(Kind(type: ".") == .other)
}
