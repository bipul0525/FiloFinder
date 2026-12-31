# Roadmap

FiloFinder's direction: **light and fast above everything else.** Every change has to fit the
[speed budgets](PERF.md). We keep our own style, we never remove a feature to fix a bug, and
installing stays a one-line Terminal command.

## v0.1.3 (released)

### Fixes

Most of these were found and reported by [@vsenderov](https://github.com/vsenderov) while
building the FiloBroot fork. Thank you.

| Fix | What changes |
|---|---|
| Split view ignored clicks and scrolling in the focused pane | The focus ring lets mouse events through. A pane is in use once the pointer rests in it, on a click, or with Tab (not while the pointer is on its way up to the toolbar, or while you type a name or a filter) |
| Tag colours could freeze the window | Tags are read in the background, for visible rows only, and cached |
| Opening Trash moved the sidebar highlight to Home | The Trash row is selected directly |
| Sidebar highlight jumped between two rows for the same folder | The row you clicked keeps the highlight |
| Hover highlight stuck on the wrong row while scrolling | Hover is worked out from the pointer position, including during scrolling (list and grid) |
| Close/minimise/zoom buttons sat too high and too close to the corner | They are placed on the toolbar's centre line. A system toolbar was not used, because it covers our toolbar and takes its clicks. They are put back whenever macOS moves them (title change, light/dark switch, full screen) |
| ⌘C ⌘X ⌘V ⌘A ⌘Z didn't work in text fields (Go to Folder, filter) | The Edit menu sends the standard actions, so a focused text field handles them first. Undo has its own target, because macOS switches off menu items handled by a window that has a sheet on it |
| First row hidden under the column header in list view after opening a folder | Scrolling to the top accounts for the header |
| Menu items never greyed out or showed a tick (Paste, Undo, Show Hidden Files…) | Menu validation is connected |
| Thumbnails could download files kept only in Dropbox, OneDrive or Google Drive | Files whose contents are not on this Mac are skipped, as iCloud files already were |

### Speed

| Change | Effect |
|---|---|
| The folder tree lists subfolders in the background, with a Rust call that reads folders only | Expanding or revealing a folder never blocks the window, even on a slow drive |
| A folder that changes on disk is compared with what is on screen | Nothing is redrawn if no row changed; only the changed rows if sizes or dates changed; a reload (keeping scroll position) only if items were added or removed |
| The folder watcher ignores changes to the folder's own metadata, and reports at most about every 2 s during a long burst | No re-reading for every file of an install or unzip |
| Icons of apps and folders are read and first drawn in the background | Opening a folder of apps no longer stalls the window (it took about 15 ms per app on the main thread) |
| Folder display names are cached | No disk read per folder row while scrolling |
| Thumbnails and custom icons are off on network drives by default (View Options → Thumbnails on Network Drives) | Browsing a NAS reads only the file list |
| The first folder is read while the window is being built | The window opens with its files in place, not empty |

### Launch

Launch to the first drawn frame went from about 420 ms to about 305 ms (warm, release build,
Apple M2; the budget is 300 ms). The window is on screen at about 230 ms.

| Change | Why it helps |
|---|---|
| Tree rows and grid tiles place their own subviews, with no constraints | The constraint solver was most of the cost of building a row or a tile. Also makes scrolling and expanding cheaper |
| The tree waits a moment for its listings at launch | It is built once, already open at the first folder, not built collapsed and rebuilt |
| The right pane, the preview pane and the split-view headers are built when first shown | Most launches never show them |
| File rows are created once, by one layout pass, after the folder is filled in | They used to be built by the first layout and thrown away by the reload that followed |
| The window is only laid out on the spot when a panel appears or goes | That used to happen on every folder change |
| Toolbar and sidebar symbols are drawn once in the background while AppKit starts | The main thread finds them ready |
| Sidebar icons, the home folder and the Trash location are looked up once | They were recomputed for every tree row |

About 130 ms of what is left is AppKit starting up and creating the window, before any of our
code builds a view. The very first launch after an install or update is slower (around a second),
because macOS checks the new app before running it.

## v0.2

One release, built in thirteen steps ([the plan](PLAN-0.2.md)), each with a test that runs inside
the app. What is in it:

| Area | What |
|---|---|
| Find | A disk index per volume (one file, read in place), built on first use and kept current from the changes macOS records. Find (⌘F), Find in This Folder (⌘P), Jump to Folder (⇧⌘J), filters in plain words, smart folders. Drives stay searchable when unplugged. Optional search inside pictures |
| Sizes | Folder sizes in the list, the selection's size, space on disk that counts hard links and clones once |
| Storage | Storage page (Mac, drives, cloud accounts) and the Space view |
| Transfers | One queue with byte progress, pause and cancel; moves to another volume compared before the original goes |
| Free up space | Archive to a drive with a catalog and Bring Back; Clean Up; Duplicates with Share Storage |
| Cloud | S3-compatible services and WebDAV, several accounts, keys in the Keychain |
| Everyday | Get Info, batch rename, Smart Rename, Copy Text, Compress, Share, date columns, per-folder sort, Undo History, workspaces, spring-loaded folders |
| Storage, more | Three groups (your files, apps and their data, macOS) with each part explained; which folders grew since last week |
| Free up space, more | An overview with one total, split by what clearing costs; apps not opened for six months; iPhone and iPad backups |
| Inspector | Action tiles and fact tiles in the preview pane; checksum; app version; lines and words; picture copies without the place taken |
| Yours | A picture of your own behind the files (blur, strength, behind the folder tree too); Settings window; FiloFinder's mark on tabs |
| Updates | Told, shown what changed, installed on agreement |

## v0.5.0 (released)

| Area | What |
|---|---|
| Text in Files | Find words inside your documents and code, folder by folder, next to the search by name |
| Archives as folders | ZIP, RAR, 7z, tar and others open like a folder: sizes, thumbnails, preview, drag or copy out only what you need |
| Zipping and unzipping | Rewritten to use every core. Names with accents or Japanese letters in ZIPs made by Finder come out right, dates stay right, and unpacked files keep macOS's "downloaded" mark |
| Column view | ⌘3. The folders above, the open folder and what is in the selected one, side by side; ← and → move along, and every folder keeps its scroll place |
| Free up space, wider | What is safe to clear and what to look at first are kept apart, and every line opens to its real folders. Lists of downloads, apps, files and build folders not used for 3, 6, 12 or 24 months. Caches of open apps are left alone |
| Paste a path | Search takes a path as Finder, Terminal, a browser or an error message writes it and shows where it leads; if it is gone, things with the same name and the closest folder |
| About | Who makes FiloFinder, and a box to write to them without giving a name |
| Head count | Once a day: one more person, with version, macOS and country, no ID. A switch in Settings turns it off |
| Look | macOS's new window buttons on macOS 26 and later; no more blue on switched-on buttons in the Default theme |
| Small windows | The list keeps all its columns in view, also in split view, and a long path folds its middle folders away behind “…” so the folder you are in is always named |
| Tabs | All windows and tabs come back on launch; ⇧⌘T reopens a closed tab |
| Disk index | Survives a crash, a full disk and being quit half-way, and catches up without starting over |

The counts arrive at `https://filofinder.bipul.site/count` ([landing/src/people.js](../landing/src/people.js)); `npm run people` in `landing/` shows them.

## v0.6.0 (released)

| Area | What |
|---|---|
| Copying pictures | Copying an image file copies the image too, byte for byte in its own format, with PNG and TIFF for apps that ask for those. The card for copied pictures comes up at once, also for a picture file copied in Finder. The preview's Copy button has PNG, JPEG and HEIC beside it |
| SVG drawings | An SVG is treated as a picture: preview, Mark Up, Copy (the drawing, PNG, TIFF and the file), Copy as, Copy SVG Code, Convert in several sizes, the copied-picture card, use as background. The engine draws it with `resvg` (MIT/Apache-2.0): on 202 real files it came close to Safari's engine, where AppKit got 40 visibly wrong. It runs no scripts and opens no other files. Not turned in place, as a drawing has no pixels. Animations show their first moment. |
| Upload state and nothing lost | In the folder of a cloud app (Google Drive, Dropbox, OneDrive, iCloud Drive) each item has a mark: in the cloud, only there, uploading, waiting, or failed with the reason. macOS keeps this for every such app, so nothing is asked of Google. The status bar and the ring at the top count what is left; it is followed over a restart. Deleting an original, or the copy, before the upload is confirmed asks first; so does emptying the Trash, and deleting what a copy is still reading. A move into or out of a cloud folder is a compared copy with the original in the Trash, and a drag copies (⌘ moves). A Google account's own folder takes no files, so it opens on My Drive and pastes go there. Connected accounts: an upload never replaces a file of the same name, and an edit that could not be sent is kept and sent again. Not known: how many percent of a file is up. With Google's "mirror" setting the folder is an ordinary one and has no marks. |
| Markdown preview | Formatted like on GitHub: tables, checklists, notes, footnotes, code, pictures beside the file. Parsed in the engine (pulldown-cmark), shown in a web view with scripts off, which is only started for the first Markdown file. Web pictures load on request; links open in the browser or show the file |
| Folders in the preview | What is in the folder, as small pictures with a count by kind, in place of a big folder icon. A click goes there. Also for folders in archives |
| Music in the preview | Played by FiloFinder itself, with cover, title and artist. Quick Look drew its Play button from another process, where it could not follow the theme and was not seen. Videos have the same clear controls |
| Preview height | The line under the preview is dragged up or down. Pictures and the rest (documents, folders) each keep their own height |
| Split view | The window keeps its size (the toolbar's buttons used to stretch it off the screen when the right pane was in use), the pane under the pointer is the one in use, and the panes' headers and frame follow the theme |
| Google Drive | As a cloud account, any number of them. Sign-in in the browser (PKCE, answered on this Mac), straight to Google, keys in the Keychain. Files with the same name each get a row, Google's documents open in the browser and download as Office files, big uploads go on after a broken connection. Three ways in: Google's own Mac app (free and paid accounts, up to 4, every file), a client ID of one's own (Personal mode, every file), and Quick Sign-In with a client ID of the app's own, given at build time as `FILOFINDER_GOOGLE_CLIENT_ID`. Quick Sign-In asks for `drive.file` only (files added here or chosen on Google's page): Google wants no review for that and sets no limit on people |
| Google Storage | All connected Google accounts together: free space, what takes it (Drive, Trash, the rest), biggest files, emptying the Trash. Uploads can go to whichever account has the most room |
| Several cloud accounts | Switch between them in the page's header, each at the folder it was left at. Copy straight from one to another. Transfers of different accounts run side by side |
| Other cloud apps' folders | What is in `~/Library/CloudStorage` (Google Drive for Desktop, Dropbox, OneDrive, …) is listed under Cloud. Nothing in it is read before it is opened |
| WebDAV | Folders inside an uploaded folder are made on the server; before, their files failed |
| Full screen | The logo stands in the corner the window's buttons leave empty, with a menu of what is otherwise in the hidden menu bar |
| Copied-picture card | A capsule with the whole picture and its size in pixels, in place of a square cut from its middle |

## v1.0.0 (released)

| Area | What |
|---|---|
| License | The app is free for everyone. The code stays public to read, under PolyForm Strict: no reuse, no resale. Up to 0.6.0 it was MIT |
| Credits | The license and the notices of every library are inside the app, opened from About |
| Shortcuts | ⌘P opens and closes the preview pane; Find by Name in This Folder is ⌥⌘P |
| Songs and recordings | A play button on the file itself, as on videos |
| Preview | Stays on a file after it is renamed |
| Website | Shorter, with a 49-second film of the real app ([landing/video](../landing/video)) |

## Next

- SFTP servers, next to S3 and WebDAV.
- Compare two folders and bring them in line.
- More languages.

- Cloud files in Find, like drives.
- Whole-UI zoom; Tab and ⇧Tab move focus between the tree and the list.
- iCloud status badges on rows (today: Get Info and the Download Now / Remove Download commands).

## Not building

Auto-clean, auto-sort, a sync engine, our own drive mounting, sign-ins for Dropbox
or OneDrive (their folders already work), bundled rclone, plugins, an embedded terminal. Each
makes the app heavier or takes decisions away from the user.
