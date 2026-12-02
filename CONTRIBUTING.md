# Contributing to FiloFinder

Thanks for helping! Bug reports, ideas and pull requests are all welcome.

## Build
See [Build from source](README.md#build-from-source). In short:

```sh
scripts/build.sh --debug --run
cd core && cargo test
```

## Checks that run inside the app
A debug build can test itself. Start it with `FILOFINDER_TEST` set; it prints `[test] …` lines and quits.

```sh
B=build/Filofinder.app/Contents/MacOS/Filofinder
FILOFINDER_TEST=hover   $B ~/Downloads   # hover highlight follows the pointer, also while scrolling
FILOFINDER_TEST=keys    $B ~/Downloads   # ⌘A and ⌘Z act on the Go to Folder field
FILOFINDER_TEST=buttons $B ~/Downloads   # window buttons stay put (resize, title change, full screen)
FILOFINDER_TEST=scroll  $B ~/Downloads   # fast scroll, counts dropped frames
FILOFINDER_TEST=fileops $B /tmp/scratch  # ⌘C ⌘V ⌘Z ⌘D through the menu (use a scratch folder with a file in it)
```

Add `-viewMode list` or `-viewMode grid` after the folder to pick the view without changing your own setting.
Speed budgets and how to measure them are in [docs/PERF.md](docs/PERF.md).

## Guidelines
- All filesystem changes go through the Rust core (`core/`); the Swift UI never deletes or moves files itself.
- Keep it fast: no blocking work on the main thread.
- Match Finder's behaviour and shortcuts unless there's a good reason not to.
- Run `cargo test` and try the change in light and dark mode before opening a PR.
