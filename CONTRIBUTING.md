# Contributing to FiloFinder

Thanks for helping! Bug reports, ideas and pull requests are all welcome.

## Build
See [Build from source](README.md#build-from-source). In short:

```sh
./try                # build what is in your folder now and open it
cd core && cargo test
```

`./try` builds your working folder as it is, committed or not, and opens that build beside any FiloFinder you
have installed (it never replaces it). Run it again after each change. `./try ~/Downloads` opens it in that folder.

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

More checks, by name: `selection`, `sort`, `zip`, `paste`, `update`, `index`, `sizes`, `search`, `storage`, `drives`, `eject`,
`transfer`, `archive`, `freeup`, `cloud`, `keychain`, `basics`, `photos`, `preview`, `clipboard`, `markup`,
`transcribe`, `text`, `gone`, `video`, `autopreview`. Each says at its top in `app/Sources/Filofinder/DebugTests2.swift` or `DebugTests3.swift` what it needs. The ones about the disk index run on a scratch folder that
stands in for the Mac's disk (`FILOFINDER_INDEX_ROOT=<folder>`), with their files kept apart from yours
(`FILOFINDER_INDEX_DIR=<empty folder>`). Drive tests use a small disk image; cloud tests use `scripts/mock_cloud.py`,
a tiny S3 and WebDAV server that checks every request's signature itself.
Speed budgets and how to measure them are in [docs/PERF.md](docs/PERF.md).

## The website
[filofinder.bipul.site](https://filofinder.bipul.site) is in `landing/`: the words are in `public/index.html`, the 3D folder in `src/scene.js`.
After a change to `src/`, run `npm install && npm run build` there and open `public/` with any local web server.

## Guidelines
- All filesystem changes go through the Rust core (`core/`); the Swift UI never deletes or moves files itself.
- Keep it fast: no blocking work on the main thread.
- Match Finder's behaviour and shortcuts unless there's a good reason not to.
- Run `cargo test` and try the change in light and dark mode before opening a PR.
