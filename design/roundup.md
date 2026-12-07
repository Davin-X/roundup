# Roundup — Sort files from many folders

Status: proposal for a new, standalone tool. The app is **Roundup** (tagline: "Sort files from many folders"); the command is `roundup`.

## Summary

A new Mac tool: a **Roundup…** Finder action, its own window, and a
`roundup` command line that the window drives.
Select any number of folders and files, and the window shows every file type it
found in them, with counts. Tick the types you want, choose how deep into the
subfolders to look, pick **Move** or **Copy**, and get all of those files in one
destination folder, flat, optionally renamed. You see every planned file before
anything changes, and Undo reverses the run.

Two promises define the feature:

1. **The plan you see is the plan that runs.** If anything would change
   it, the run stops before it touches a single file.
2. **Name clashes get a numeric suffix.** See the [FAT and exFAT limitation](hardening.md#2-external-and-exfat-drives) for concurrent writes during a transfer.

It is built from scratch and shares no code with Merge Folders. Everything it
needs (planner, lock, undo journal, window) is specified here.

## Who it is for

Any Mac user whose files are spread across Downloads, the Desktop, camera
imports and project folders, and who wants them in one place without learning a
tool. So the window speaks plain words. It says Images, not `heic`. It says
"Every folder inside", not depth. Renaming means typing a name, not writing a
template. The exact extensions and tokens are still there for those who look for
them, one click away.

## Product decisions

- **One folder, or a folder per kind.** By default every file goes to one
  destination. **By file type** sends each group to its own folder instead:
  Images to `~/Pictures`, Videos to `~/Movies`, Documents to `~/Documents`,
  Audio to `~/Music`. Each can be changed. Code & data, Archives, Apps &
  installers and Other / unknown have no natural home, so they default to "Leave where they are" until a
  folder is chosen.
- Flatten: files land directly in their destination and source subfolders are
  not recreated.
- **Move** is the default, with **Copy** beside it. Copy never changes the
  sources.
- **Subfolder depth** defaults to top level only. The other choices are up to
  1, 2 or 3 levels of subfolders, or all levels.
- **File types** come from what is actually in the selection at the chosen
  depth, so nobody has to remember or type extensions. They are grouped into
  Images, Videos, Documents, Audio, Code & data, Archives, Apps & installers
  and Other / unknown (the list is under CLI). No
  type starts ticked.
- **Rename** takes a plain name: `Trip to Goa` gives `Trip to Goa-001.jpg`,
  `Trip to Goa-002.heic`, and so on. Text with `{` in it is read as a template
  instead (see Rename).
- Number files in the order of their full source paths, sorted bytewise
  (by UTF-8 bytes, like `LC_ALL=C`) across all selected items combined. Finder selection order
  doesn't matter, so the same selection always numbers the same way.
  With By file type, files are grouped by destination first, then in that
  order.
- Skip `.DS_Store`. Include every other hidden file.
- Skip the destination folder if it is selected. Also skip
  any selected file that already sits directly in the destination. A
  destination may sit inside a selected folder, to sort a folder into its own
  subfolders; files already anywhere below it are left alone.

## Finder flow

A Finder Sync extension adds **Organize with Roundup…** to the context menu for
selected items, and sends them to the app in a `roundup://select` link. macOS
leaves the extension off until the user turns it on. Any app can send such a
link, so the app lists every path and asks before it adds anything. The app
accepts only absolute paths that exist and are readable, and ignores the rest; a
request with no valid path opens nothing.

The Roundup window reads top to bottom as from → what → to:

1. **From**: the selected folders and files, one per line, each with its file
   count. Past five, only the first four and a Show All button.
2. **Look in**: a pop-up button with Just these folders (the default), + 1 folder down,
   + 2 folders down, Every folder inside. These map to
   `--depth 1`, `2`, `3` and no `--depth`.
3. **What to take**: one checkbox per group that is present, with its count
   (`Images 792`, `Videos 22`, `Documents 3`, `Other 2`). A group checkbox is
   mixed when only some of its types are ticked. Each group opens to
   its own per-type checkboxes, largest first (`JPG 412`, `HEIC 380`,
   `No extension 2`). **All** and **None** buttons sit above the list, and a
   total line under it reads "794 of 819 files selected".
4. **Action**: a segmented control, Move | Copy.
5. **New name** (optional): a text field with the placeholder "Keep the
   original names", and a hint showing the first result, such as "IMG_0001.JPG
   becomes Trip to Goa-001.JPG".
6. **To**: a segmented control, **One folder | By file type**, placed last so
   it sits right above the run button.
   - One folder: the destination and its Choose button.
   - By file type: one row per ticked group, such as `Images → ~/Pictures
     [Choose…]`. The Other row starts as "Leave where they are". Unticking a
     group removes its row.
   - The preview pane lists the files under one heading per destination, and
     the status reads "412 to Pictures, 22 to Movies, 3 to Documents".
7. The preview pane: every planned file, one per row, from the core's `Plan`.
   The list draws only the rows on screen, so 10,000 rows scroll smoothly.
8. **Move Files** or **Copy Files**, Cancel while running, then Open Folder,
   Done and **Undo** afterwards. There is no Preview button: the preview is
   always live.

The app calls `RoundupCore` directly and works on its typed results (`Scan`,
`Plan`); it never runs the `roundup` command or reads its text. The command's
output is for people only. The type list comes from a scan, made when the
window opens and again whenever the depth changes. "Scanning…" shows while it
runs, and the call is cancelled if the window closes. Types keep their ticks
across depth changes, and a type that appears for the first time starts unticked.

**Leave out.** Right-click a file or a kind in the plan to leave those files out:
they stay where they are, and move to a "Left out" section with Put Back. ⌘Z
puts the last ones back, until a run; after it, ⌘Z undoes the run. Nothing is
remembered once the window closes.

**Rename one file.** Click a new name in the plan to change it, for this plan
only. The extension stays, the typed name wins over the Rename template, and a
name that is taken still gets a number. Pointing at a row also shows Preview
(Quick Look) and Leave Out buttons.

**Live preview.** Any change to the action, depth, types, name or destination
plans again, 300 ms after the last change, and cancels a plan still in
progress. While it runs, the old list dims and the run button is
disabled, so the button always acts on the list on screen. With no type
ticked, the status reads "Tick at least one kind of file." Label every
control for VoiceOver, keep the standard key-view order, and use semantic
system colors.

## Dialogs

Sheets drop from the window's title bar. Each one says what happened to the
files and what each button will do. The default button is the safe or
expected next step.

| When | Title | Buttons |
| --- | --- | --- |
| Running | Moving 15 files… (bar in kind colours, current file, `6 of 15`) | Stop |
| Finished | 15 files moved (one line per destination, folders tidied) | **Done**, Show in Finder, Undo |
| Plan check failed | Your files changed since this plan | **Show New Plan**, Cancel |
| Some failed | 13 moved, 2 couldn't be (each file with its reason) | **Done**, Show in Finder, Undo |
| Undo of a copy | Remove the 15 copies? They go to the Trash; a copy that was edited, or whose original is gone, stays | **Move Copies to Trash**, Cancel |
| Window closed during a run | Notification: 15 files moved to Pictures… | Show, Undo |

Choose… opens the standard folder picker in the kind's usual home, with folders
inside the selection disabled. Undo of a move needs no confirmation: it is
itself undone by running again.

## Plan check

The live preview and the run use the same planner (one function). A dry run
prints every planned file and then one line:

```text
plan: 3f9a1c0e7b2d4a65
```

The value is the first 16 hex characters of a SHA-256 over the operation (`M`
or `C`); every destination (sorted) with its **identity** (device and file
number), or `missing` if it does not exist yet; and, in plan order, every
source path, the source's identity (device, file number, size, modification
time, from `lstat`) and its target path. Including identities means a file or
destination folder replaced by a different one at the same path changes the
fingerprint. The app keeps the `Plan` it shows and passes its fingerprint to
the run; on the command line the dry run prints it and the real run takes it
as `--plan 3f9a…`. Under the destination lock, the real run plans again,
hashes, and refuses with `plan changed` (exit 1, nothing touched) if the
values differ. A destination this run created just before locking counts as
`missing` in that second plan. The window then shows the new plan with "Your files changed since this
plan", and the user runs again after a look. That covers a file that was
added, removed, renamed or replaced, a destination folder that was replaced,
and a destination name that became occupied. On the CLI, `--plan` is optional.

**Folders are held, not looked up again.** When the run starts it opens every
destination folder and checks its identity against the plan. Source folders
are opened one at a time as the run reaches them (a selection can span
thousands of folders, more than a process may hold open), and each file's
identity is checked through that open folder. The plan stores no identity for
source folders: a replaced source folder shows up as files whose identity no
longer matches. All work goes through those open handles
(`renameatx_np(srcdir, name, destdir, target, RENAME_EXCL)`). If someone
replaces a folder at the same path mid-run, files still go to the folder that
was checked and come from the folder that was opened.

Every write is an exclusive rename: it fails, in one step, if the target name
exists, so not even another app can be overwritten. The lock keeps other
Roundup runs out.

**Files: what is and isn't guaranteed.** macOS has no "rename only if this is
still the same file", so a file can be swapped by another app in the instant
between Roundup's last check and its rename. Roundup closes or catches every
case:

- **Copy** opens the source once (`O_NOFOLLOW`), checks the open file's
  identity, and copies from that open file (`fcopyfile`). What is copied is
  exactly what was checked. No race.
- **Move** checks the source, renames it, then checks the moved file's identity
  at its new name. If it is not the planned file, Roundup renames it back to
  where it came from and stops the run as stale. The other app's file is never
  left in the destination.
- **Move across volumes** first renames the source to a hidden temporary name
  in its own folder, checks that, copies from it, and removes it only once the
  copy is on the disk and in place. A swapped file, or one written to during the
  copy, is renamed back, never removed. The
  temporary name is journaled before the rename, and the destination staging
  path is journaled before copying, so a crash leaves the run undoable.
- If a file can't be put back (its old name was taken in the meantime), it
  stays where it is, is recorded in the journal, and is named in the error.

So the promise is: **Roundup only acts on the files its plan showed you. If
another app swaps a file at the very moment it is moved, Roundup notices,
puts it back and stops.**

If a source no longer matches the plan, or a write is refused because its
target has appeared, the run **stops** as stale. Completed work stays in the journal and
can be undone, and the exit status is 1. Other per-file errors, such as a
permission problem, are reported and the run continues.

## File collection, depth and types

- Walk each selected folder with `FileManager`'s directory enumerator,
  without following symlinks, skipping `.DS_Store`. Files and symlinks are
  items.
- `--depth N` limits how deep the walk goes:
  - `1` means only files directly inside the selected folder.
  - `2` adds one level of subfolders, and so on.
  - Leaving it out means all levels.
- A selected file or symlink always counts as a single item, whatever the
  depth.
- Symlinks are items, named by the link itself and never followed. This
  includes links to folders and broken links.
- Folders are never items.
- A package (a folder macOS shows as one file, such as an app or a photo
  library) is left whole, selected or not, and reported: taking files out
  breaks it.
- Resolve symlinks in each selected item's **parent** folder, never in the
  item itself: a selected symlink stays one item, even if it points to a
  folder, and is never scanned through.
- Sort all items from all roots by their path's UTF-8 bytes and drop duplicate
  paths. That single step sets the numbering order and removes a file selected
  both directly and through its folder. Duplicates are found by path, not by
  file identity: two hard links to one file are two names, and both are
  moved.
- Take the file list once, before any change.

**Type of a file**: its final extension, lowercased: the text after the last
dot. A name that starts with a dot and has no other dot (`.env`), or
has no dot at all (`README`), has **no extension**.

**`--types`** prints one line per type found at the given depth, as
`count<TAB>type`, sorted by count then by name. `type` is the lowercase
extension, or `.` for no extension:

```text
412	jpg
380	heic
22	mov
2	.
```

**`--ext LIST`** takes extensions separated by commas or spaces, with an
optional leading `.` or `*.`, in any capitalization. `jpg, *.PNG` means
`jpg png`. A lone `.` means "files with no extension". Any other token that is
empty after normalizing (such as `*.`) is an error. With no `--ext`, every type
is included. The window always passes the ticked types explicitly, so the plan
check also catches a new type appearing after the dry run.

No matching files is a successful no-op: print `nothing to move` and exit 0.

## Rename template

The template is optional. Without one, each file keeps its name.

The window's **New name** field turns plain text into a template: `Trip to Goa`
is sent as `Trip to Goa-{n}`. Text that has a `{` in it is sent unchanged. The
CLI always takes `--rename` exactly as given.

| Token | Meaning |
| --- | --- |
| `{name}` | Original filename without its final extension |
| `{ext}` | Original final extension, including the dot; empty if none |
| `{n}` | 1-based position among the files going to the same destination, zero-padded to the digit count of that destination's file count |

Rules:

- If the template has no `{ext}`, the original extension is appended.
  `Trip-{n}` turns `IMG_0001.JPG` into `Trip-001.JPG` when 100–999 files are
  planned. `{ext}` already contains the dot, so write `{n}{ext}`, not
  `{n}.{ext}`.
- 9 files give `1`–`9`; 128 files give `001`–`128`. Skipped items are not
  counted.
- A template must contain `{name}` or `{n}`, or every file would get the same
  name.
- Unknown `{…}` text stays literal.
- Every generated name is checked before anything changes. It must not be
  empty, `.` or `..`, must not contain `/`, and must be at most 255 bytes. One
  bad name fails the whole run with that file named in the error.

## Collisions

The planner reserves names for the whole plan in memory, seeded with the names
already in each destination and compared case-insensitively (the default on a
Mac). Collisions between incoming files, and with existing files, take the
first free `name (2).ext`, `name (3).ext`, and so on. The dry run and the run both plan
this way, so they always agree. On a case-sensitive destination,
that can add an unneeded ` (2)` to names that differ only in case. That is
safe, and it shows up in the preview.

## Move and Copy

- **Move**: an exclusive rename to the planned name.
  - Across volumes a rename is impossible, so the move is a copy (below)
    followed by removing the source, only after the copy is in place.
- **Copy**: open the source once, check its identity, then copy from that open
  file to a temporary `.roundup-XXXXXX` file inside the destination
  (`fclonefileat`, falling back to `fcopyfile`), then an exclusive rename to
  its planned name. On APFS this is a clone; elsewhere a full copy.
  - The copy keeps dates, permissions and extended attributes, and copies a
    symlink as a link. A file locked in Finder gives an unlocked copy.
  - A named pipe or other special file can't be copied; it is reported as failed.
  - If the copy fails, or the run is cancelled, the temporary file is removed.
    The temporary path is journaled before it is created so Undo can clean it up after interruption.
  - The sources are never touched, and Copy never cleans up folders.

## Speed

A single folder can hold 10,000 files, so the common cases must not wait
on file sizes:

- **A move within one volume is a rename.** Cost does not depend on file size,
  so 40 GB of RAW files move as fast as 40 KB of notes.
- **A copy within one APFS volume is a clone.** It finishes at once and
  uses no extra disk space until either copy is edited. Copying to an external
  drive is a real copy, and the window shows its progress per file.
- **One scan feeds everything.** Opening the window, or changing Look in, runs a
  single scan. Ticking types, changing the name or switching
  Move and Copy only re-plans from that scan; it does not walk the disk again.
- **The preview pane lists every row.** It draws only the rows on screen, so
  a 10,000-row plan costs no more to show than a 20-row one.
- All work happens in one process: no program is started per file.
  A test times 10,000 small files and, run alone with `ROUNDUP_TIMING=1` (as CI
  does), fails if scanning, planning or moving gets slow. Put the numbers in the release notes.

## CLI

```sh
roundup [--copy] [--depth N] [--ext LIST | --route LIST=DIR ...] \
           [--rename TEMPLATE] [--to DIR] [--dry-run] [--plan HASH] [--keep] [--notify] ITEM...
roundup --types [--depth N] ITEM...
roundup --undo [--anyway] [JOURNAL]
```

```sh
# What file types are in these four folders, at most two levels deep?
roundup --types --depth 2 ~/DCIM/100APPLE ~/DCIM/101APPLE \
  ~/Downloads/Album ~/Desktop/Export

# Copy only the photos from them into one folder
roundup --copy --depth 2 --ext jpg,heic,png --to ~/Pictures/Trip \
  ~/DCIM/100APPLE ~/DCIM/101APPLE ~/Downloads/Album ~/Desktop/Export

# Show the plan for renamed PSDs without changing anything
roundup --ext psd --rename 'art-{n}' --to ~/Archive --dry-run ./projects
```

The window's groups are fixed lists of lowercase extensions. Any type that is
in none of them shows under Other / unknown:

| Group | Extensions |
| --- | --- |
| Images | jpg jpeg jpe heic heif png gif tif tiff webp avif bmp jp2 dng cr2 cr3 nef arw raf orf rw2 svg ico icns |
| Videos | mov mp4 m4v avi mkv mts webm wmv mpg mpeg 3gp flv |
| Documents | pdf doc docx pages txt rtf md key ppt pptx numbers xls xlsx csv |
| Audio | mp3 m4a wav aiff aif flac aac ogg opus wma mid midi alac |
| Code & data | html htm css js mjs cjs jsx ts tsx json xml yaml yml toml ini cfg conf py ipynb sql db sqlite sqlite3 sh bash zsh c h cc cpp hpp java kt swift go rs php rb pl r ps1 bat cmd log terminal |
| Archives | zip rar 7z tar gz tgz bz2 xz zst cab iso |
| Apps & installers | dmg pkg mpkg exe msi apk deb rpm appimage ipa |

Web and developer files (html, css, js, json, xml and the like) go in Code &
data, which starts as "Leave where they are": they only work next to each
other. A `.tar.gz` shows as `gz`, because only the last extension
counts.

The CLI has no groups. The window expands them into `--ext`.

**`--route LIST=DIR`** can be repeated. Files whose type is in `LIST` (the
same syntax as `--ext`) go to `DIR`. With routes, `--to` is optional and takes
every type no route names. Without it, those files are not taken. These are
errors: `--route` together with `--ext`, a type in two routes, a missing or
non-folder `DIR`. The window sends one
`--route` per group with a folder.

```sh
# Ten messy folders: photos to Pictures, videos to Movies, PDFs and docs to Documents
roundup --route jpg,jpeg,heic,png=~/Pictures \
  --route mp4,mkv,mov=~/Movies --route pdf,doc,docx=~/Documents ~/Downloads/*/
```

## Undo journal

- One journal per run, in `~/Library/Application Support/Roundup/`.
  `--undo` with no argument takes the latest. `--undo` with `--dry-run` is an error.
- A journal starts with one record, `move-id` or `copy-2`, then source/target
  pairs for a copy, and source/target/identity triples for a move. A run can
  have several destinations, so none is stored. Each target's folder is its
  destination. The identity (file number, size, time, volume) is set only on the
  step that gives a file its final name.
- Older versions wrote `move` and `copy`. Undo can't check a `move` journal's
  files, or tell a lone `.roundup-XXXXXX` copy target from a user's file of that
  name, so it keeps those entries and reports them. `--undo --anyway`, or
  **Undo Anyway** in the app, undoes them as recorded.
- A copy journals its source to a destination temp name before copying, then
  journals that temp name to the final target before renaming it. A cross-volume
  move journals the hidden source, destination temp, and final target in order.
  Undo handles each chain as one file and cleans up an unfinished temp copy.
  A step is staging or final by its place in the chain, not by its name.
- `--undo` on a move journal moves each file back with an exclusive rename. If
  the original path is taken, or the file is at neither end, that item fails and
  stays in the journal. One already back at its source is reported and dropped.
  A file at the target that does not match the recorded identity stays there,
  and its entry stays in the journal.
- `--undo` on a copy journal moves each copy that is still there **to the
  Trash**, never deletes it. A copy that was edited, or whose original is gone,
  stays where it is: it fails and stays in the journal. A copy that is already gone is reported and dropped from the
  journal. One that is only out of reach (its drive is not connected, or its
  folder can't be read) fails and stays in the journal.
- `FileManager.trashItem` does the move, so Finder's Put Back works and no
  scripting prompt appears.

## Locking, cancel and cleanup

- Create any missing destination folder first, open it, then lock each
  destination with `flock` on a lock file in Application Support, named by
  the open folder's **identity** (device and file number), not its path. The
  identity is checked against the plan before the lock is used. A symlink, `..` or a
  different letter case in the path all reach the same lock. Take the locks in
  sorted order so two runs cannot deadlock. A run that stops before moving
  anything removes the folders it created if they are still empty. The system releases a lock when its process dies, so a
  crash never leaves a folder locked. `--undo` locks the folders of the journal's
  targets the same way. A run also holds a lock on its journal, and `--undo` takes it
  before reading, so it waits for a run or another undo still using that journal.
- Create the undo journal **before** the first change. If it can't be created
  or written, stop before changing anything (or right after the last journaled
  item). There is no "carry on without undo" mode: a change without an undo
  record is the one data-loss path we can close.
- Cancel finishes the current file (or removes the partial copy), journals what
  is complete, skips cleanup, and exits 130.
- After a successful **move** run, and unless `--keep` is given, remove only the
  folders that **this run emptied**. For each folder a file was moved out of,
  walking up to, but not including, its selected root: if only a `.DS_Store`
  is left, delete that file, then remove the folder. A selected folder is
  never removed, so emptying `~/Downloads` leaves `Downloads` in place. Folders that were already empty are left
  alone. Undo recreates missing parent folders.

## Errors and exit status

| Case | Exit |
| --- | --- |
| Success, or nothing matched | 0 |
| Bad filter, bad depth, bad template, lock timeout, journal failure | 1, nothing changed |
| Plan changed, or a target appeared during the run | 1, completed work undoable |
| Some per-file failures | 1, completed work undoable |
| Cancelled | 130 |

The last line is a summary,
`moved N · renamed N · skipped N · failed N` (`copied N` for Copy), which the
window shows as is. Each failure line names the source file.

## Tests

`Tests/RoundupCoreTests` (Swift Testing), run against temporary folders.
The command's flags get a few end-to-end tests of their own.

1. `--types`: counts per type, mixed case merged (`JPG` + `jpg`), `.` for
   `README` and `.env`, `.DS_Store` absent, order by count.
2. `--depth`: `1` takes only top-level files; `2` adds one level; no flag takes
   everything; a selected file is always included; `0` and non-numbers are
   refused.
3. `--ext`: `jpg, *.PNG`, a lone `.`, `*.` refused.
4. Collection: four roots flatten into one folder; a file selected twice is
   handled once; dotfiles included; symlinks handled as links; a **selected**
   symlink to a folder is one item and its folder is not scanned; two hard
   links to one file are both taken.
5. Ordering: numbering follows the C sort of full paths across roots, including
   the `a/` vs `a-b/` case.
6. Template: `{name}`, `{ext}`, `{n}` padding at 9 and 128 files, extension
   appended, and refusal of a template with no `{name}`/`{n}`, a `/` in the
   result, or an over-long name.
7. Collisions: two incoming files with the same name, and an existing file in
   the destination.
8. `--dry-run` changes nothing and prints a `plan:` line that is the same on
   two runs.
9. `--plan`: the matching hash runs; a hash taken before adding a source file,
   occupying a target, **replacing a source with a different file at the
   same path**, or **replacing a destination folder** with another folder at
   the same path, refuses and changes nothing.
10. Copy: the sources are unchanged, the copies keep their mtime, and no
    `.roundup-*` file is left after a success, a failure or a cancel.
11. Undo: a move journal restores files, including into pruned folders; a copy
    journal moves the copies to the Trash and leaves the sources alone.
12. Cleanup: folders a move emptied are removed; an already-empty folder
    survives; `--keep` and Copy keep everything.
13. Journal failure (read-only journal folder) changes nothing.
14. A destination inside a source takes the rest and skips what is below it; a
    selected destination folder, and a file already in it, are skipped.
15. `--route`: jpg and mp4 land in two folders, each numbered from 1; a type
    in two routes and `--route` with `--ext` are refused; unrouted types go to `--to` or are left alone; one `--undo`
    reverses both folders.
16. Locks: a second run reaching the same destination through a symlink, a
    `..` path or a different letter case waits for the first; a refused run
    leaves no empty destination folder behind.
17. Preview: a 10,000-file plan lists every row.
18. Races, with a helper process that swaps paths on cue:
    - a destination folder swapped mid-run: every file still lands in the
      folder that was checked, and the new folder is untouched;
    - a source swapped right before its move: the swapped-in file is renamed
      back, the run stops as stale, and the journal holds only planned files;
    - a source swapped during a copy: the copy holds the checked file's bytes;
    - a source swapped during a cross-volume move: nothing is removed that
      wasn't checked.

Before release, check by hand in Finder:

- **Roundup…** opens the window with the selection.
- Selecting 4 folders lists their types with counts.
- Changing the depth updates the counts.
- Move → Undo and Copy → Undo both work.
- Changing any control updates the list within a moment, and the run button
  waits for it.
- Cancel during a large copy leaves no temporary file.
- Copy within the home volume is instant and free space barely changes; copy to
  an HFS+ or exFAT drive falls back to a full copy and still works.
- Ticking Images only, with `.xmp` files present, shows the sidecar warning.
- A plain New name gives `Name-001…`; text with `{` is used as a template.
- Ask two people who don't use Terminal, without help, to gather their files.
  Note every place they hesitate.

## Deferred

- Regex and find/replace, metadata-based names, presets and saved rules,
  folder watching.
- Filtering by size or date.
- Sorting into folders by date (`2024/07`).
- Choosing a destination per exact type in the window (the CLI's `--route`
  already can).
  This is the most likely next request.
- Keeping RAW sidecars together. A `.xmp` file lands under Other / unknown, so a
  user who ticks only Images leaves their Lightroom edits behind. Until
  this is built, the window should show (not yet done) "Tick Other too to keep .xmp edit files with
  their photos" when a selection holds both.
- A separate preview table, reordering files, editing the destination path as
  text, drag-and-drop.
- Free-space estimates before a copy, onboarding, and completion notifications
  beyond `--notify`.
- Recreating source folder structure.
- Warning when a selected folder looks like a project (`.git`,
  `package.json`), since pulling its files out breaks it.
