# Roadmap

FiloFinder's direction: **light and fast above everything else.** Every change has to fit the
[speed budgets](PERF.md). We keep our own style, we never remove a feature to fix a bug, and
installing stays a one-line Terminal command.

## v0.1.2: fixes

Most of these were found and reported by [@vsenderov](https://github.com/vsenderov) while
building the FiloBroot fork. Thank you.

| Fix | What changes |
|---|---|
| Split view ignored clicks and scrolling in the focused pane | The focus ring lets mouse events through. A pane takes focus when you click it (or press Tab), not when the pointer passes over it |
| Tag colours could freeze the window | Tags are read in the background, for visible rows only, and cached |
| Opening Trash moved the sidebar highlight to Home | The Trash row is selected directly |
| Sidebar highlight jumped between two rows for the same folder | The row you clicked keeps the highlight |
| Hover highlight stuck on the wrong row while scrolling | Hover is worked out from the pointer position, including during scrolling (list and grid) |
| Close/minimise/zoom buttons sat too high and too close to the corner | They are placed on the toolbar's centre line. A system toolbar was not used, because it covers our toolbar and takes its clicks |
| ⌘C ⌘X ⌘V ⌘A ⌘Z didn't work in text fields (Go to Folder, filter) | The Edit menu sends the standard actions, so a focused text field handles them first |
| First row hidden under the column header in list view after opening a folder | Scrolling to the top accounts for the header |
| Menu items never greyed out or showed a tick (Paste, Undo, Show Hidden Files…) | Menu validation is connected |
| Thumbnails could download files kept only in Dropbox, OneDrive or Google Drive | Files whose contents are not on this Mac are skipped, as iCloud files already were |

## v0.1.3: speed

| Change | Effect |
|---|---|
| The folder tree lists subfolders in the background, with a Rust call that reads folders only | Expanding or revealing a folder never blocks the window, even on a slow drive |
| A folder that changes on disk is compared with what is on screen | Nothing is redrawn if no row changed; only the changed rows if sizes or dates changed; a reload (keeping scroll position) only if items were added or removed |
| The folder watcher ignores changes to the folder's own metadata, and reports at most about every 2 s during a long burst | No re-reading for every file of an install or unzip |
| Icons of apps and folders are read and first drawn in the background | Opening a folder of apps no longer stalls the window (it took about 15 ms per app on the main thread) |
| Folder display names are cached | No disk read per folder row while scrolling |
| Thumbnails and custom icons are off on network drives by default (View Options → Thumbnails on Network Drives) | Browsing a NAS reads only the file list |
| The first folder is read while the window is being built | The window opens with its files in place, not empty |

Still open: launch takes about 445 ms to the first fully drawn frame (the window appears at about
305 ms). Nearly all of it is inside AppKit (starting the app, the first layout and the first draw),
and a release build is no faster than a debug build. Getting under the 300 ms budget means building
fewer views before the first frame.

## v0.2: lightweight features

Each one runs in the Rust core and adds no background service.

- Byte-level copy and move progress, with cancel.
- ⌘P quick open: fuzzy search of names under the current folder.
- Folder size on demand.
- Restore all tabs and the split state on launch; remember sort order per folder.
- Whole-UI zoom; Tab and ⇧Tab move focus between the tree and the list.

## Not now

SFTP and cloud connections, AI features, plugins, an embedded terminal, and a whole-disk index
running in the background. Each makes the app heavier. We revisit them after v0.2 and add one
only if it fits the speed budgets.
