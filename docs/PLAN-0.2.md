# FiloFinder 0.2 plan

One release. Built in steps on the `v0.2` branch; each step is tested locally before the next.
Goal: a fast, free file manager that shows clearly what is stored where (Mac, drives, cloud),
helps free space safely, and finds anything at once.

## Steps

| # | Step | Test gate |
|---|---|---|
| 1 | Fixes: selection count, date columns and sort (remembered per folder), Compress, quiet update reminders with release notes | `selection`, `sort`, `zip`, `update` |
| 2 | Index core: whole-drive index saved to disk, kept current from file-system events, one index per drive | counts match a directory walk; relaunch catches up without a re-walk |
| 3 | Search panel (⌘F), folder jump (⇧⌘J), filters in plain words, smart folders | 5 ms per keystroke; expected result first for sample searches |
| 4 | Offline drives: results from unplugged drives with "last seen" | index, forget the mount, search |
| 5 | Correct sizes: folder sizes, hard links and clones counted once | totals match `du` |
| 6 | Storage page and Space view | totals match the volume's figures |
| 7 | Drives, verified moves, transfer queue with progress, pause and cancel | cancelled move loses nothing |
| 8 | Archive: suggestions, review, catalog, Bring back, history | archive, find, restore, checksums match |
| 9 | Cloud accounts: R2 first, then S3 and WebDAV presets | upload, list, open, delete against a local test server |
| 10 | Cleanup, duplicates (replace with clone), eject helper | freed space equals the preview |
| 11 | Finder basics: Get Info, batch rename, Share, spring-loaded folders, iCloud badges, undo history, workspaces, Copy Text, Smart Rename | each through its test hook |
| 12 | Photo search (opt-in, on-device) | labelled test images are found |
| 13 | Full regression, docs, release notes | all green |

## Rules

- Native AppKit and SF Symbols. Numbers and bars before sentences. One idea per screen.
- Every destructive or slow action shows its effect first, goes to the Trash, and can be undone.
- When unsure, ask: rename, cleanup, archive and duplicate picks are suggestions the user confirms.
- One shared "never touch" list: code projects, apps, libraries, cloud-only files.
- Smart features are optional layers. Everything works on macOS 13 without Apple Intelligence.
- Every step adds a `FILOFINDER_TEST` hook, checks snapshots, and re-measures the speed budgets.

## Not building

Auto-clean, auto-sort, a sync engine, our own drive mounting, Google/Dropbox/OneDrive sign-ins,
bundled rclone, an NTFS driver, help with creating extra free accounts, online-only placeholders
(they need notarisation), decorative extras.
