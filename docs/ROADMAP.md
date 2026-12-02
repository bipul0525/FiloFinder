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

1. Expand tree folders in the background, with a Rust call that lists subfolders only.
2. Update a listing with what changed on disk, without re-listing the whole folder or losing scroll position.
3. Remove the remaining file-system calls from the main thread.
4. Skip thumbnails on network drives (a setting, on by default for network volumes).
5. Faster launch: show the first folder before building anything else.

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
