import ArgumentParser
import Foundation
import RoundupCore

@main
struct Roundup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Sort files from many folders.")

    @Flag(help: "Copy instead of move. The sources are never changed.") var copy = false
    @Option(help: "How deep to look: 1 is only the files directly inside each folder. Default: every level.") var depth: String?
    @Option(help: "Types to take, separated by commas or spaces, such as \"jpg, *.PNG\". A lone . means no extension.") var ext: String?
    @Option(help: "LIST=DIR: send these types to DIR. Repeat for more folders.") var route: [String] = []
    @Option(help: "Rename template with {name}, {ext} and {n}.") var rename: String?
    @Option(help: "Destination folder (with --route: for every type no route names).") var to: String?
    @Flag(help: "Print the plan and change nothing.") var dryRun = false
    @Flag(help: "List the types found, as count<TAB>type.") var types = false
    @Option(name: .customLong("plan"), help: "The plan code a dry run printed: refuse if the files changed since.") var expected: String?
    @Flag(help: "Keep the folders a move empties.") var keep = false
    @Flag(help: "Undo the latest run, or the run whose journal is given.") var undo = false
    @Flag(help: "With --undo: also undo what an older version recorded and undo can't check.") var anyway = false
    @Argument(help: "Folders and files to gather from; with --undo, at most one journal.") var items: [String] = []

    func run() async throws {
        let command = self
        let task = Task.detached { try command.roundup() }
        // Ctrl-C cancels: the run finishes the current file, and the journal keeps what is done.
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT)
        interrupt.setEventHandler { task.cancel() }
        interrupt.resume()
        do {
            try await task.value
        } catch let error as RoundupError {
            throw fail(describe(error))
        } catch is CancellationError {
            throw ExitCode(130)
        }
    }

    func roundup() throws {
        if undo {
            if dryRun { throw fail("--undo can't be used with --dry-run") }
            guard items.count <= 1 else { throw fail("--undo takes at most one journal") }
            let journal = try items.first.map(expand) ?? latestJournal() // resolved once: the next latest is another run
            let unchecked = !anyway && undoNeedsConfirmation(journal)
            let undone = try RoundupCore.undo(journal, unverified: anyway)
            for target in undone.gone { warn("\(target): already gone") }
            for failure in undone.failures { warn("\(failure.source): \(failure.reason)") }
            print("\(undone.operation == .move ? "moved back" : "copies in the Trash") \(undone.undone) · failed \(undone.failures.count)")
            if unchecked && !undone.failures.isEmpty {
                warn("check those files, then run: roundup --undo --anyway '\(journal)'")
            }
            if undone.cancelled { throw ExitCode(130) }
            if !undone.failures.isEmpty { throw ExitCode.failure }
            return
        }
        if anyway { throw fail("--anyway is only for --undo") }
        guard !items.isEmpty else { throw fail("choose the folders or files to gather from") }
        if items.contains("") { throw fail("an item to gather from is empty") } // an empty path would mean the current folder
        if to == "" { throw fail("--to is empty") }
        var levels: Int?
        if let depth {
            guard let n = Int(depth), n >= 1 else { throw fail("--depth must be a whole number, 1 or more") }
            levels = n
        }
        let found = try scan(items, depth: levels)
        for folder in found.unreadable { warn("\(folder): can't read this folder; its files are left out") }
        for package in found.packages { warn("\(package): a package, left whole") }
        if types {
            for t in found.types { print("\(t.count)\t\(t.type)") }
            return
        }

        if ext != nil && !route.isEmpty { throw fail("--route can't be used with --ext") }
        let to = self.to.map(expand)
        var routes: [String: String] = [:]
        for r in route {
            guard let eq = r.firstIndex(of: "=") else { throw fail("--route needs LIST=DIR: \(r)") }
            let dir = expand(String(r[r.index(after: eq)...]))
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: dir, isDirectory: &isFolder), isFolder.boolValue else {
                throw fail("no such folder: \(dir)")
            }
            for type in Set(try parseTypes(String(r[..<eq]))) {
                if routes[type] != nil { throw fail("\(type) is in two routes") }
                routes[type] = dir
            }
        }
        var request = Request(copy ? .copy : .move, to: to, routes: routes, rename: rename)
        if let ext {
            guard let to else { throw fail("--ext needs --to") }
            for type in try parseTypes(ext) { request.routes[type] = to }
            request.to = nil
        }
        guard request.to != nil || !request.routes.isEmpty else { throw fail("choose a destination with --to or --route") }

        let planned = try RoundupCore.plan(found, request)
        // Before the empty plan: files that have all gone are a changed plan too.
        if !dryRun, let expected, expected != planned.fingerprint { throw RoundupError.planChanged }
        if planned.rows.isEmpty {
            print("nothing to move")
            return
        }
        if planned.inCloud > 0 { warn("\(planned.inCloud) not downloaded from iCloud yet; macOS downloads each one when it is read") }
        if dryRun {
            for row in planned.rows { print("\(row.source) → \(row.target)") }
            print("plan: \(planned.fingerprint)")
            return
        }

        let outcome = try RoundupCore.run(planned, selection: items, depth: levels, request: request, keep: keep)
        for failure in outcome.failures { warn("\(failure.source): \(failure.reason)") }
        if case .journalFailed(let path) = outcome.stopped, outcome.done > 0 {
            warn("can't write the undo journal \(path); stopped after \(outcome.done) \(outcome.done == 1 ? "file" : "files"), which --undo can reverse")
        } else if let stopped = outcome.stopped, stopped != .cancelled { warn(describe(stopped)) }
        print("journal: \(outcome.journal)")
        print("\(copy ? "copied" : "moved") \(outcome.done) · renamed \(outcome.renamed) · skipped \(outcome.skipped) · failed \(outcome.failures.count)")
        if outcome.stopped == .cancelled { throw ExitCode(130) }
        if outcome.stopped != nil || !outcome.failures.isEmpty { throw ExitCode.failure }
    }
}

/// `~` after `=` in `--route jpg=~/Pictures` is not expanded by every shell.
func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

func fail(_ text: String) -> ExitCode {
    warn(text)
    return .failure
}

func warn(_ text: String) {
    FileHandle.standardError.write(Data("roundup: \(text)\n".utf8))
}

func describe(_ error: RoundupError) -> String {
    switch error {
    case .badDepth: "--depth must be a whole number, 1 or more"
    case .badTypes(let token): "not a file type: \"\(token)\""
    case .badTemplate(let template): "the template needs {name} or {n}, or every file gets the same name: \(template)"
    case .badName(let source, let name): "bad name \"\(name)\" for \(source)"
    case .notAFolder(let path): "not a folder: \(path)"
    case .notFound(let path): "can't read \(path)"
    case .planChanged: "plan changed"
    case .lockTimeout: "another Roundup run is using a destination folder; try again when it ends"
    case .journalFailed(let path): "can't write the undo journal \(path); nothing was changed"
    case .stale(let path): "\(path) changed since the plan; stopped"
    case .notPutBack(let path): "another app swapped in a file that couldn't be put back; it is at \(path)"
    case .cancelled: "cancelled"
    case .noJournal(let folder): "nothing to undo: no journal in \(folder)"
    }
}
