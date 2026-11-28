# Hardening (milestone 5): checks

Checked on 2026-11-28, macOS 27.2.1, with scratch folders and RAM disks only.
Tests are in `Tests/RoundupCoreTests/HardeningTests.swift`; `swift test` runs them.

## 1. Folder access and first run

- Test `unreadableFoldersAreNotSilent`: a folder that can't be read is reported, not shown as empty.
- Manual: the "Before you start" screen appears on first run. The built app's
  Info.plist has the five folder and drive usage descriptions.
- Manual: a `chmod 000` subfolder shows the warning in full.
- Not verified: real macOS permission prompts and Don't Allow (scratch folders
  are not protected); pressing Return on the first-run screen; that no folder is
  read before Continue.

## 2. External and exFAT drives

- Test `externalDrive` (ExFAT, FAT32, HFS+ RAM disks): move, copy, undo of moves,
  both directions across volumes, empty files, a name taken just before the rename.
- exFAT and FAT have no exclusive rename. There Roundup claims the name with an
  empty file, then renames over it. **Risk:** another app that writes into that
  empty file in the moment between loses what it wrote. A crash there can leave
  an empty file. The spec's "never overwrites" has this one exception.
- Not verified: physical drives, unplugging mid-run, NTFS, SMB and other network
  drives, undo of a copy (to the Trash) on an external drive. The RAM disk tests
  have not run on CI.

## 3. iCloud files that are not downloaded

- Test `datalessFlag`: the flag check only.
- Not verified: real iCloud placeholders (macOS alone can set the flag), so the
  count, the notice, downloading, working offline and Stop during a download.

## 4. Cancel during a large copy

- Test `cancelDuringALargeCopy` (copy and move): stops partway, no partial or temp
  file, source intact.
- Not verified: undo cancelled partway through a copy across volumes (its
  journal-keeping branch has no test); the app's "Stopped" dialog and Escape.

## 5. VoiceOver and keyboard

Manual, through the accessibility tree, not with VoiceOver speaking:

- Fixed: the Photos, Videos and Documents group checkboxes were missing from the
  tree. They are now buttons, and pressing Photos this way unticked it.
- Fixed: with One folder and no folder chosen, the plan used the per-kind folders
  (`~/Pictures` and so on) and Move Files, the Return button, was enabled. It is
  now disabled until a folder is chosen. The app has no test target.
- Not verified: VoiceOver speech and the spoken checkbox names and states; a
  Tab-only pass (the system's Keyboard navigation setting was not set); the ⌘O,
  ⌘Z, ⇧⌘Z and Escape changes; preview rows, progress and result dialogs. These
  need a chosen destination or full control of the screen.

## Follow-ups

- Journal regressions are covered by `sameSecondJournalsAreUniqueAndOrdered`,
  and `latestJournalSkipsEmptyRunJournal`.
- Opening a scratch folder through LaunchServices and the Finder `Roundup…`
  Quick Action were checked in the running app; both populate its one window.
  Add and Remove are disabled during a run, and external additions are ignored.
- The window redesign is in place as two columns for settings and preview.
  Verify spacing, section hierarchy and preview density with testers.
