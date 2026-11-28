<p align="center">
  <img src="design/icon.png" width="128" height="128" alt="Roundup icon: three lines merging into one arrow">
</p>

<h1 align="center">Roundup</h1>

<p align="center">
  <b>Sort files from many folders into one place, and undo it all with one click.</b><br>
  <sub>macOS 14+ · Swift 6 · MIT</sub>
</p>

---

Select folders in Finder, tick the kinds of files you want (Images, Videos,
Documents…), and Roundup moves or copies them into one folder, or one folder
per kind.

- **See it first.** Every file is listed before anything happens.
- **Nothing is overwritten.** A name clash gets a ` (2)` suffix.
- **Undo puts it all back.** Every run writes a journal, and `--undo` replays it in reverse.
- **Plain words.** It says Images, not `heic`, and "Every folder inside", not depth.

> **Status:** in development. The core (`RoundupCore`: plan, run, undo) and the
> `roundup` command are built and tested; the Mac app is in progress.

## Quick start

```sh
swift build
swift test
```

```sh
# Look first: print the plan and change nothing
swift run roundup ~/Desktop/Camera --to ~/Pictures/Trip --dry-run

# Do it
swift run roundup ~/Desktop/Camera --to ~/Pictures/Trip

# Changed your mind
swift run roundup --undo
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
- [design/build-plan.md](design/build-plan.md): how it is being built
- [design/hardening.md](design/hardening.md): what was tested and fixed
- [design/roundup-concept.html](design/roundup-concept.html): an interactive concept page; open it in a browser

## License

[MIT](LICENSE)
