<p align="center">
  <img src="design/icon.png" width="128" height="128" alt="Three colored documents flowing into one folder">
</p>

<h1 align="center">Roundup</h1>

<p align="center">
  <b>Gather files by type with previews and undo.</b><br>
  <sub>macOS 14+ · Swift 6 · MIT</sub>
</p>

---

This repository contains the `roundup` command-line tool and `RoundupCore`, the Swift library used by the Roundup macOS app. The CLI gathers files by type into one destination or routes file types to different folders.

- Preview the plan with `--dry-run`. Pass its code to `--plan` to require the same plan when you run the transfer.
- Existing names are handled by adding a numeric suffix. See the [filesystem limitations](design/hardening.md#2-external-and-exfat-drives) for exFAT and FAT.
- Use `--undo` to restore moved files or send unedited copies to Trash.

## Recover an interrupted run

A run records its changes in `~/Library/Application Support/Roundup/`. After stopping or force quitting, use `--undo` for the latest journal or pass the specific journal path. Undo can recover a hidden original from an interrupted cross-volume move and handle staged copies recorded in the journal. Undo leaves entries from an older version that it cannot check; look at those files, then add `--anyway`. Reconnect any involved external drives first. If an original path is occupied, Roundup reports the conflict and keeps the failed item in the journal for retry.

## Install

Needs macOS 14 or later and Swift 6.

```sh
git clone https://github.com/Davin-X/roundup.git
cd roundup
swift build -c release
sudo mkdir -p /usr/local/bin
sudo cp .build/release/roundup /usr/local/bin/
```

To try it without installing, use `swift run roundup` in place of `roundup`. Run the tests with `swift test`.

## Quick start

```sh
# Look first: print the plan and change nothing
roundup ~/Desktop/Camera --to ~/Pictures/Trip --dry-run

# Do it
roundup ~/Desktop/Camera --to ~/Pictures/Trip

# Changed your mind
roundup --undo
```

## More examples

```sh
# Copy only photos and PNGs; the sources stay untouched
roundup ~/Downloads ~/Desktop --ext "jpg, heic, png" --copy --to ~/Pictures/Gathered

# Videos to Movies, PDFs to Documents, everything else to one folder
roundup ~/Downloads --route "mov mp4=~/Movies" --route "pdf=~/Documents" --to ~/Sorted

# Only the files directly inside, renamed Trip-1.jpg, Trip-2.jpg… ({ext} keeps the dot; numbers pad to the count)
roundup ~/Desktop/Camera --depth 1 --rename "Trip-{n}{ext}" --to ~/Pictures/Trip

# What types are in here?
roundup ~/Downloads --types
```

## Options

| Option | What it does |
| --- | --- |
| `--to DIR` | Destination folder |
| `--copy` | Copy instead of move; the sources are never changed |
| `--ext LIST` | Types to take, such as `"jpg, *.PNG"`; a lone `.` means no extension |
| `--route LIST=DIR` | Send these types to DIR; repeat for more folders |
| `--depth N` | How deep to look; `1` is only the files directly inside |
| `--rename TEMPLATE` | New names from `{name}`, `{ext}` and `{n}` |
| `--dry-run` | Print the plan and change nothing |
| `--plan CODE` | Refuse to run if the files changed since that dry run |
| `--types` | List the types found, as count and type |
| `--keep` | Keep the folders a move empties |
| `--undo [JOURNAL]` | Undo the latest run, or a given one |
| `--anyway` | With `--undo`: also undo what an older version recorded and undo can't check |

## Kinds

| Kind | Extensions |
| --- | --- |
| Images | jpg heic png gif tiff webp avif raw formats svg… |
| Videos | mov mp4 m4v avi mkv webm… |
| Documents | pdf docx pages txt md key pptx numbers xlsx csv… |
| Audio | mp3 m4a wav aiff flac aac ogg… |
| Code & data | html css js json yaml py sql swift go rs log… |
| Archives | zip rar 7z tar gz xz iso… |
| Apps & installers | dmg pkg exe msi apk deb ipa… |

Anything else shows under Other / unknown. The full lists are in [the spec](design/roundup.md).

## Design docs

- [design/roundup.md](design/roundup.md): the spec
- [design/hardening.md](design/hardening.md): what was tested and fixed
- [design/roundup-concept.html](design/roundup-concept.html): an interactive concept page; open it in a browser

## License

[MIT](LICENSE)
