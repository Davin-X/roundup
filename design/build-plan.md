# Roundup: build plan

Status: proposal, to be agreed before any code. The product spec is
[roundup.md](roundup.md); this file decides how to build it.

## The one big decision: Swift, not a shell script

The spec describes the engine as a shell tool (`find`, `mv -n`, `cp -c`,
`mkdir` locks). That was fine for a sketch, but a shell engine has limits that
an app moving people's files cannot accept:

| Problem with shell | What Swift on macOS gives instead |
| --- | --- |
| `mv -n` checks and then renames, so another app can slip in a file between the two | `renameatx_np(…, RENAME_EXCL)` on open folder handles: fails if the name is taken, in one step, and a folder swapped at the same path can't redirect it |
| One `mv`/`cp` process per file; 10,000 files is 10,000 processes | In-process calls, no process per file |
| File names with newlines, quotes or leading dashes need care everywhere | Paths are `URL`s, never parsed as text |
| A `mkdir` lock stays behind after a crash | `flock` on a lock file is released by the system when the process dies |
| Trash via `mv` into `~/.Trash` has no "Put Back" | `FileManager.trashItem` gives Finder's Put Back |

**Decision: one Swift package, `RoundupCore`, does all the work. The `roundup`
command and the app are two thin front ends on it.** The spec's behaviour (plan,
fingerprint, journal, undo, cleanup, exit codes) stays the same. Its "Move and
Copy", "Locking" and "Speed" sections are written in these terms.

## What goes where

```text
roundup/
├── Package.swift              RoundupCore + roundup command + tests
├── Sources/
│   ├── RoundupCore/           all logic, no UI
│   │   ├── Scan.swift           walk the selection to a depth, count types
│   │   ├── Kinds.swift          the groups (Photos, Videos, …, Archives & installers)
│   │   ├── Plan.swift           selection + options → ordered rows + fingerprint
│   │   ├── Rename.swift         plain names and {name}/{ext}/{n} templates
│   │   ├── Run.swift            move/copy via held folder handles, RENAME_EXCL, fcopyfile, cancel
│   │   ├── Journal.swift        write-ahead undo record, written before each change
│   │   ├── Undo.swift           move back, or copies to Trash
│   │   └── Lock.swift           flock per destination folder identity, sorted order
│   └── roundup/               the command (swift-argument-parser)
├── Tests/RoundupCoreTests/    the spec's 15 test cases, on temp folders
├── App/                       Xcode project: Roundup.app (SwiftUI)
└── design/                    spec, concept page, this plan
```

| Piece | Use | Why |
| --- | --- | --- |
| Language | Swift 6, strict concurrency | Native, fast, safe file APIs; one language for all of it |
| Lowest macOS | 14 Sonoma | SwiftUI `@Observable` and modern `Table`; covers almost every Mac in use |
| Command line | `swift-argument-parser` | Apple's own; the only package dependency for the core |
| Window | SwiftUI, AppKit where SwiftUI falls short | Standard macOS look, VoiceOver, dark mode for free |
| Live preview | Swift `Task` per change, cancelled by the next one | Matches the spec's "cancel the running dry run" |
| Fingerprint | CryptoKit SHA-256 | Built in; same hash the spec defines |
| Copy | `fclonefileat` from the open, checked source, then `fcopyfile` if cloning fails | Instant, space-free copies on APFS |
| Undo record | NUL-separated fields in Application Support (format documented at the top of Journal.swift) | Any path byte but NUL is safe; a journal cut short by a crash still reads |
| Logs | `os.Logger` | Shows in Console.app; no files to manage |
| Finder entry | Start with a **Services** item (shows under right-click › Quick Actions); add a Finder Sync extension only if testers can't find it | Services needs no extension for the user to enable; Finder Sync does |
| Updates (direct download) | Sparkle | The standard for Mac apps outside the App Store |

No network access, no analytics, no account. The app only touches the files
the user picked.

## How it is built: milestones

Each milestone ends with something that runs and is tested.

1. **Setup.** `Package.swift`, CI on GitHub Actions (macOS runner: build, test),
   SwiftFormat, a licence. Half a day.
2. **Core and the `roundup` command.** First the `Plan` model and its tests:
   collected sources with their identity, resolved destinations, collision
   names and the fingerprint. The command and, later, the window both consume
   that model. Then run, journal, undo and lock, with the spec's tests plus: a 10,000-file timing test, names with
   newlines and emoji, a second process racing for the same name, and a crash
   mid-run (kill the process, then undo). The bulk of the work; it is all
   testable without a window.
3. **The window.** SwiftUI version of the concept page: from → what → to, live
   preview, run, progress, the spec's seven dialogs, Undo. Calls the core directly.
4. **Finder entry.** Services item that opens the window with the selection.
5. **Hardening.** Folder-access prompts (macOS asks before an app reads
   Desktop, Documents and Downloads; the first run must explain why), external
   and exFAT drives, iCloud Drive files that aren't downloaded yet, a
   cancel during a large copy, VoiceOver and keyboard-only walkthrough.
6. **Try it with people.** Two people who don't use Terminal gather their own
   files without help; fix every place they hesitate.
7. **Release.** Developer ID signing and Apple notarization, a DMG, a Homebrew
   cask for the app and a formula for the command, Sparkle updates, a one-page
   website.

## Logo and icons

| Asset | Use | Notes |
| --- | --- | --- |
| App icon | Built in Apple's **Icon Composer** as a layered `.icon` file | Gets the current glass look, light, dark and tinted versions on macOS 26, and a flat fallback for 14–15. Idea from the concept page: three coloured paths flowing into one folder |
| Icons inside the app | **SF Symbols** only: `photo`, `film`, `doc.text`, `music.note`, `archivebox`, `questionmark.folder`, `folder`, `arrow.uturn.backward` | Free, match the system, scale and adapt to dark mode and accessibility settings. No custom icon set to maintain |
| Kind colours | The same five colours as the concept page, as named colours in the asset catalogue with light and dark values | One source for the window, the flow diagram and the progress bar |
| Logo (website, README, Homebrew, social) | The app icon plus the word "Roundup" in SF Pro, exported as SVG and PNG | SF Symbols may not be used outside the app, so the website uses the icon and its own drawings |
| Menu bar or Dock badges | None | Not needed for a window-and-Finder app |

Timing: a rough icon in milestone 3 so testers see a real app, and the final
icon before release. A designer for the final icon costs a few hundred
dollars and is the one design job worth paying for. Otherwise I can draft it
as SVG layers for Icon Composer.

## What makes it "industry grade"

- **Nothing is lost, ever.** Journal before the first change, exclusive
  renames, copies through temp files, Trash instead of delete. Each of these
  has a test that tries to break it.
- **Same answer every time.** The plan is a pure function of the files on disk
  and the options; the fingerprint proves it, and the run re-checks it.
- **Fast where it matters.** One scan per selection, re-plans from memory,
  moves as renames, copies as clones. The timing test fails CI if 10,000 files
  get slow.
- **Feels like a Mac app.** System controls, semantic colours, dark mode,
  VoiceOver labels, full keyboard use, standard shortcuts (⌘Z for Undo).
- **Shipped properly.** Signed and notarized, so it opens without warnings;
  automatic updates; release notes with the timing numbers.

## Decisions for you

1. **Swift core instead of the shell tool.** Decided: Swift. The spec is
   updated to match.
2. **Where to sell it first.** Recommended: direct download plus Homebrew. It
   needs an Apple Developer account ($99 a year) for signing and notarization.
   **The Mac App Store is out of scope for version 1.** A sandboxed app needs
   its own design for file access (security-scoped bookmarks for every folder
   the user picks, and for files handed over by Finder), and that has to be
   built and tested before it can be promised.
3. **Open source or closed?** Changes the licence and whether the GitHub repo
   is public. No effect on the code.
4. **Lowest macOS version.** Recommended: 14 Sonoma.
5. **App icon: designer or draft.** Recommended: I draft it now for testing;
   decide on a designer before release.

## Not in this plan

The spec's Deferred list (date folders, presets, folder watching, per-type
destinations in the window, project-folder warning), localisation, and a
Windows or iOS version.
