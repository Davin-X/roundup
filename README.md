# Roundup

Sort files from many folders.

Select folders in Finder, tick the kinds of files you want (Images, Videos,
Documents…), and Roundup moves or copies them into one folder, or one folder
per kind. You see every file before anything happens, nothing is overwritten,
and Undo puts it all back.

Status: in development. The core (`RoundupCore`: plan, run, undo) and the
`roundup` command are built and tested; the Mac app is in progress.

```sh
swift build
swift test
swift run roundup ~/Desktop/Camera --to ~/Pictures/Trip --dry-run
swift run roundup ~/Desktop/Camera --to ~/Pictures/Trip
swift run roundup --undo
```

- [design/roundup.md](design/roundup.md): the spec
- [design/build-plan.md](design/build-plan.md): how it will be built
- [design/roundup-concept.html](design/roundup-concept.html): an interactive
  concept page; open it in a browser
