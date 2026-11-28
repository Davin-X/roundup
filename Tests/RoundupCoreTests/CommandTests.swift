import Foundation
import Testing

func roundup(_ args: String...) throws -> (status: Int32, out: String, err: String) { try roundup(args) }

@Test func commandTypes() throws {
    let t = Temp()
    for name in ["a.JPG", "b.jpg", "README", ".DS_Store", "sub/c.mov"] { t.file("in/" + name) }
    let r = try roundup("--types", t.path + "/in")
    #expect(r.status == 0)
    #expect(r.out == "2\tjpg\n1\t.\n1\tmov\n")
    #expect(try roundup("--types", "--depth", "1", t.path + "/in").out == "2\tjpg\n1\t.\n")
}

@Test func commandDryRun() throws {
    let t = Temp()
    t.file("src/a.jpg"); t.file("src/b.png")
    let before = t.listing()
    let args = ["--ext", "jpg", "--rename", "Trip-{n}", "--to", t.path + "/dest", "--dry-run", t.path + "/src"]
    let first = try roundup(args), second = try roundup(args)
    #expect(first.status == 0)
    #expect(first.out == "\(t.path)/src/a.jpg → \(t.path)/dest/Trip-1.jpg\nplan: \(first.out.suffix(17).prefix(16))\n")
    #expect(first.out == second.out)
    #expect(t.listing() == before)
}

@Test func commandRefusals() throws {
    let t = Temp()
    let src = (t.file("src/a.jpg") as NSString).deletingLastPathComponent
    let pictures = t.folder("Pictures")
    for args in [
        ["--depth", "0", "--types", src],
        ["--depth", "two", "--types", src],
        ["--ext", "*.", "--to", pictures, "--dry-run", src],
        ["--ext", "jpg", "--route", "png=\(pictures)", "--dry-run", src],
        ["--route", "jpg=\(pictures)", "--route", "jpg,png=\(t.path)", "--dry-run", src],
        ["--route", "jpg=\(t.path)/missing", "--dry-run", src],
        ["--route", "jpg=\(t.folder("src/sub"))", "--dry-run", src],
        ["--to", pictures, src], // the real run is not built yet
    ] {
        let r = try roundup(args)
        #expect(r.status == 1, "\(args)")
        #expect(r.err.hasPrefix("roundup: "), "\(args)")
    }
    #expect(try roundup("--ext", "mov", "--to", pictures, src).out == "nothing to move\n")
    #expect(try roundup("--route", "jpg=\(src)", "--dry-run", src).out == "nothing to move\n") // a selected destination is skipped
    #expect(t.listing() == ["Pictures", "src", "src/a.jpg", "src/sub"])
}

/// Runs the built `roundup` binary, which sits next to the test bundle.
func roundup(_ args: [String]) throws -> (status: Int32, out: String, err: String) {
    let process = Process()
    process.executableURL = Bundle(for: Temp.self).bundleURL.deletingLastPathComponent().appendingPathComponent("roundup")
    process.arguments = args
    let out = Pipe(), err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let error = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, output, error)
}
