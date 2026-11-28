import Foundation
import Testing
@testable import RoundupCore

/// A destination as the plan records it.
func planned(_ path: String) -> Destination {
    var st = stat()
    guard stat(path, &st) == 0 else { return Destination(path: path, identity: nil) }
    return Destination(path: path, identity: FolderIdentity(device: st.st_dev, file: st.st_ino))
}

@Test func secondRunWaitsWhateverThePath() throws {
    let t = Temp()
    let dest = t.folder("Dest")
    t.folder("other")
    _ = t.link("alias", to: dest)
    do {
        let first = try lock([planned(dest)])
        for path in [t.path + "/alias", t.path + "/other/../Dest", t.path + "/DEST"] {
            #expect(throws: RoundupError.lockTimeout, "\(path)") { try lock([planned(path)], timeout: 0.1) }
        }
        withExtendedLifetime(first) {}
    }
    _ = try lock([planned(t.path + "/alias")], timeout: 0.1)
}

@Test func refusedRunLeavesNoEmptyFolder() throws {
    let t = Temp()
    let held = t.folder("Held")
    let first = try lock([planned(held)])
    #expect(throws: RoundupError.lockTimeout) { try lock([planned(held), planned(t.path + "/New/Deep")], timeout: 0.1) }
    #expect(t.listing() == ["Held"])
    withExtendedLifetime(first) {}
}

@Test func createdFoldersAndTheirCleanup() throws {
    let t = Temp()
    // Two missing paths that differ only in case are one folder, and one lock.
    let locks = try lock([planned(t.path + "/A/New"), planned(t.path + "/A/new")], timeout: 0.1)
    #expect(locks.created == [t.path + "/A/New", t.path + "/A"])
    #expect(locks.folders.count == 2)
    t.file("A/New/kept.txt")
    locks.removeCreated()
    #expect(t.listing() == ["A", "A/New", "A/New/kept.txt"])
}

@Test func replacedDestinationIsRefused() throws {
    let t = Temp()
    let dest = t.folder("Dest")
    let before = planned(dest)
    try FileManager.default.removeItem(atPath: dest)
    t.folder("Dest")
    #expect(throws: RoundupError.planChanged) { try lock([before]) }
}
