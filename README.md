# Roundup

Sort files from many folders.

Select folders in Finder, tick the kinds of files you want (Photos, Videos,
Documents…), and Roundup moves or copies them into one folder, or one folder
per kind. You see every file before anything happens, nothing is overwritten,
and Undo puts it all back.

Status: in development. The planning core (`RoundupCore`) is built and
tested; the run, undo, the `roundup` command and the app are not yet.

```sh
swift build
swift test
```

- [design/roundup.md](design/roundup.md): the spec
- [design/build-plan.md](design/build-plan.md): how it will be built
- [design/roundup-concept.html](design/roundup-concept.html): an interactive
  concept page; open it in a browser
