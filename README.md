<p align="center"><img src="docs/icon.png" width="128" alt="Filofinder icon"></p>

<h1 align="center">FiloFinder</h1>

<p align="center"><b>A fast, free, open-source Finder alternative for macOS</b> — with real Cut &amp; Paste, split view, instant search of the whole Mac, and a clear view of what is stored where.</p>

<p align="center"><img src="docs/screenshot.png" alt="FiloFinder — a Finder alternative for macOS with a folder tree sidebar, tabs and grid view" width="900"></p>

---

**FiloFinder** is a free **Finder replacement for Mac**. It's a native file manager/file explorer for people who miss Windows Explorer features on macOS, or who just want a faster, more powerful Finder.

- **Native Mac app:** an AppKit interface over a Rust core, smooth at 120 Hz.
- **Large folders:** lists 100,000-item folders in about a tenth of a second.
- **Small:** around 7 MB, free and MIT-licensed, with no account and no telemetry.

## Why use FiloFinder instead of Finder?

| | Finder | FiloFinder |
|---|---|---|
| Cut & Paste files (⌘X / ⌘V) | Hidden (⌘C then ⌥⌘V) | ✓ |
| Dual-pane / split view | ✗ | ✓ |
| Expandable folder tree sidebar | ✗ | ✓ |
| Image previews in the folder tree | ✗ | ✓ |
| Clean ZIP extraction (no `__MACOSX` junk) | ✗ | ✓ |
| Search the whole Mac as you type, and drives that are unplugged | Slow, and no | ✓ |
| See what fills the disk, folder by folder | ✗ | ✓ |
| Pause and cancel a copy; moves checked before the original goes | ✗ | ✓ |
| Cloud buckets (R2, B2, S3, WebDAV) as folders | ✗ | ✓ |
| Tabs, Quick Look, tags, Trash | ✓ | ✓ |
| Open source | ✗ | ✓ |

It's a good fit if you're looking for a **Windows Explorer–style file manager for macOS**, a **dual-pane file manager**, or a free alternative to paid Finder replacements like Path Finder, ForkLift or Commander One.

## Features

<p align="center"><img src="docs/screenshot-split.png" alt="FiloFinder split view — dual-pane file manager for Mac" width="900"></p>


**Find**

- **Find (⌘F)** searches the whole Mac as you type, in a few milliseconds. Plain words are filters: *pdfs in downloads this month*, *videos larger than 1 gb*.
- **Find in This Folder (⌘P)** and **Jump to Folder (⇧⌘J)**.
- **Drives stay searchable when unplugged:** include a drive in search and its files are still found later, marked with when the drive was last seen.
- **Search inside pictures** (optional, off by default): find photos by what is in them. Read on your Mac only.

**See what is stored where**

- **Storage (⇧⌘S):** the Mac's disk, every drive and every cloud account, how full each is, and what fills it.
- **Space view:** what is inside any folder, biggest first. Folder sizes also show in the list view.

**Free up space, safely**

- **Archive:** move big things you have not used for six months to another drive. Each is compared with the original before the original goes to the Trash; *Bring Back* returns it.
- **Clean Up:** caches, build leftovers, logs and old installers go to the Trash after you tick them.
- **Duplicates:** *Share Storage* keeps every copy where it is and stores the bytes once.
- Nothing is chosen for you. Code projects, apps and cloud-only files are never offered.

**Cloud storage**

- Connect **Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, DigitalOcean Spaces, IDrive e2, Storj, MinIO**, or a **WebDAV** server (Hetzner Storage Box, Koofr, Nextcloud). Several accounts of one service are fine.
- Open, upload (drop files in), download, rename, delete, copy share links. Keys stay in your Keychain; files go straight between your Mac and the service.

**Files**

- **Real Cut & Paste** (⌘X → ⌘V moves files), plus copy, duplicate, rename and new folder, with **undo** (⌘Z) and **Undo History** (⌥⌘Z).
- **Copies you can watch:** progress in bytes, pause and cancel; other work carries on meanwhile.
- **Get Info** (⌘I), **rename many at once**, **Smart Rename** (names suggested from what is in the files), **Copy Text** from pictures and PDFs, **Compress**, **Share**.
- **Never overwrites silently:**
  - Name conflicts ask whether to *Keep Both*, *Replace* or *Skip*.
  - Copies are written under a temporary name first, so a crash never leaves a half-copied file.
  - Moves between drives delete the original only after the copy has been compared with it, byte for byte.
- **Split view** (⌘M) for moving files between two folders, and **tabs**.
- **Pinned tabs:** right-click a tab → *Pin Tab* to keep your favourite folders open every time FiloFinder starts.
- **Drag & drop** between folders, panes, the sidebar and other apps.
- **Quick Look** (Space) and a preview pane for every file type macOS can preview.
- **Colour tags:** tag files from the right-click menu, and browse every tagged file from the sidebar.
- **Trash** inside the app, with *Put Back* and *Empty Trash*.
- **Fast, clean ZIP extraction** (double-click a .zip):
  - Parallel, and skips `.DS_Store` / `__MACOSX` junk.
  - Protected against malicious archives.
- **Live refresh:** folders update when files change elsewhere.
- **Quick on network drives:** thumbnails are off there by default, so a NAS folder opens as fast as its file list (turn them on in *View Options*).
- **Copy Path** (⌥⌘C) for any file or folder, handy for pasting into upload windows with ⇧⌘G.
- **Default file browser (optional):** make "Show in Finder" in other apps (browser downloads, editors…) open FiloFinder instead. Turn it on or off from *Filofinder → Default File Browser…*.
- **Grid and list views** with date columns and a sort order remembered per folder, adjustable icon and text size, **workspaces** of tabs, and Finder's keyboard shortcuts.

## Install

Requires **macOS 13 Ventura or newer**, on Apple Silicon or Intel.

### Option 1 — One-line install (recommended)

Open **Terminal** (⌘Space → type *Terminal*) and paste:

```sh
curl -fsSL https://raw.githubusercontent.com/bipul0525/FiloFinder/main/install.sh | bash
```

This downloads the latest release, **verifies its checksum and signature**, installs it in `/Applications`, removes the download quarantine and opens it. Nothing else needed. You're welcome to [read the script first](install.sh).

### Option 2 — Homebrew

```sh
brew install --cask bipul0525/tap/filofinder
```

### Option 3 — Install from the DMG

1. Download **`Filofinder-x.y.z.dmg`** from [Releases](https://github.com/bipul0525/FiloFinder/releases/latest).
2. Double-click the DMG and drag **Filofinder** onto **Applications**.
3. Eject the DMG.
4. **Allow it to run (once).** FiloFinder is free and isn't notarised by Apple (that needs a paid $99/year developer account), so macOS blocks the first launch and may say the app *"is damaged"* or *"can't be verified"*. It isn't damaged. Open **Terminal** and paste:

   ```sh
   xattr -dr com.apple.quarantine /Applications/Filofinder.app && open /Applications/Filofinder.app
   ```

   This only removes the "downloaded from the internet" flag from FiloFinder; it doesn't change any system security setting.

   **Without Terminal:** try to open the app once, then go to **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the Filofinder message, and confirm.

You only do this once. Later updates install from inside the app, when you agree to them.

### First launch

Filofinder asks for **Full Disk Access** so it can show every folder (including the Trash) without macOS asking again and again, and so Find can cover the whole Mac. Click **Open Settings**, switch Filofinder on, and come back; the window closes by itself. You only do this once, because the permission stays across updates. Without it everything else still works; Find and Storage say what they need when you open them.

### Updates

Filofinder checks for updates every 6 hours. When one is ready it tells you and shows what changed; it installs only when you agree. You can also use **Filofinder → Check for Updates…**. Every update is cryptographically signed and verified before it installs.

## Keyboard

| Keys | Action |
|---|---|
| Return / ⌘↓ | Open |
| ⌘[ · ⌘] · ⌘↑ | Back · Forward · Enclosing folder |
| ⌘C · ⌘X · ⌘V | Copy · Cut · Paste |
| ⌥⌘C | Copy path |
| ⌘D · F2 | Duplicate · Rename |
| ⌫ / Del | Move to Trash (asks first) |
| ⌘⌫ | Delete immediately (asks first) |
| ⌘Z | Undo |
| Space | Quick Look |
| ⌘M · ⇥ | Split view · Switch pane |
| ⌘T · ⌘W | New tab · Close window |
| ⌘1 · ⌘2 | List · Grid |
| ⌘+ · ⌘− | Zoom icons |
| ⌥⌘+ · ⌥⌘− | Name text size |
| ⇧⌘. | Show hidden files |
| ⇧⌘H · ⇧⌘G | Home · Go to folder |

## Build from source

Requirements:
- macOS 13+
- the Xcode **Command Line Tools** (`xcode-select --install`; the full Xcode app is not needed)
- [Rust via rustup](https://rustup.rs)

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
scripts/build.sh --debug --run    # fast native build, then launch
scripts/build.sh                  # universal release build → build/Filofinder.app
cd core && cargo test             # core test suite
```

The project has two halves:
- `core/` holds the Rust engine: listing, file operations and ZIP.
- `app/` holds the Swift/AppKit interface, connected to the core through [UniFFI](https://github.com/mozilla/uniffi-rs).

See [docs/PLAN.md](docs/PLAN.md) for the design.

## FAQ

**Is FiloFinder a free Finder alternative?** Yes, it's completely free and open source (MIT).

**Can I cut and paste files on Mac with it?** Yes. ⌘X then ⌘V moves files, just like Windows.

**Does it replace Finder?** It runs alongside Finder; you can use it as your everyday file browser. Finder stays installed (macOS requires it).

**Can FiloFinder open instead of Finder from other apps?** Yes. Use *Filofinder → Default File Browser…* so "Show in Finder" links open FiloFinder. The system upload/save windows are part of macOS and can't be replaced by any app. Drag files from FiloFinder onto the upload area instead, or copy a path (⌥⌘C) and paste it with ⇧⌘G.

**Does it work on Apple Silicon and Intel?** Yes, it's a universal app for macOS 13 Ventura and newer.

**Does search run in the background?** There is no background service. The index is built the first time you use Find (under a minute for a few million files) and brought up to date when the app starts and while it runs, from the changes macOS records.

**Does anything get deleted automatically?** No. Archive, Clean Up and Duplicates only suggest; what you tick goes to the Trash (or, for duplicates, stays in place and shares storage).

**Why does macOS say the app "is damaged"?** It isn't notarised by Apple, because that requires a paid developer account. See [Install](#install) for the one-time fix.

## Privacy

Filofinder has no account and no telemetry. It uses the network for two things only: the update check against this repository's GitHub Releases, and the cloud storage accounts you connect yourself (straight to that service, with your keys, which stay in your Keychain). The search index, the archive catalog and what was read from pictures are files on your Mac and never leave it.

Because the app is not notarised by Apple, you are trusting this repository's code and release signature. Both are open: the install script verifies the checksum and signature, and you can build it yourself.

## License

[MIT](LICENSE)
