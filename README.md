<p align="center"><img src="docs/icon.png" width="128" alt="FiloFinder icon"></p>

<h1 align="center">FiloFinder</h1>

<p align="center"><b>A free Finder alternative for Mac.</b><br>
Find anything as you type, see what fills your disk, free up space safely, and move files the way you expect.</p>

<p align="center"><b><a href="https://filofinder.bipul.site">filofinder.bipul.site</a></b></p>

<p align="center">
  <a href="https://filofinder.bipul.site/get/mac">Download for Mac</a> ·
  <a href="#install">Install</a> ·
  <a href="#what-you-get">Features</a> ·
  <a href="https://github.com/bipul0525/FiloFinder/releases">What's new</a> ·
  <a href="https://github.com/bipul0525/FiloFinder/issues">Report a problem</a>
</p>

<p align="center">
  <a href="https://github.com/bipul0525/FiloFinder/releases/latest"><img src="https://img.shields.io/github/v/release/bipul0525/FiloFinder?label=latest&color=fa3459" alt="Latest release"></a>
  <img src="https://img.shields.io/badge/macOS-13%2B-fa3459" alt="macOS 13 or newer">
  <img src="https://img.shields.io/badge/Apple%20silicon%20%2B%20Intel-universal-fa3459" alt="Apple silicon and Intel">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-free%20to%20use-fa3459" alt="License: free to use"></a>
</p>

<p align="center"><a href="https://filofinder.bipul.site"><img src="landing/public/img/look-filo.webp" alt="FiloFinder, a file manager for Mac, in its Filo theme: a folder tree on the left, pictures and folders in the middle, and a photo of a tram in the preview pane" width="900"></a></p>

## Install

Needs macOS 13 or newer. Works on Apple silicon and Intel. Pick one:

**1. One line in Terminal (easiest)**

```sh
curl -fsSL https://raw.githubusercontent.com/bipul0525/FiloFinder/main/install.sh | bash
```

It downloads the latest release, checks its checksum and signature, puts it in Applications and opens it. You can [read the script first](install.sh).

**2. Homebrew**

```sh
brew install --cask bipul0525/tap/filofinder
```

**3. Download the DMG**

[Download the newest DMG](https://filofinder.bipul.site/get/mac) (older ones are under [Releases](https://github.com/bipul0525/FiloFinder/releases)), open it and drag **Filofinder** to **Applications**. Then see the next step.

### Your Mac says it is “damaged”? It isn't.

This comes up only after downloading the DMG. Click **Cancel**, paste this in Terminal and press Return. You do it once:

```sh
xattr -dr com.apple.quarantine /Applications/Filofinder.app && open /Applications/Filofinder.app
```

**Without Terminal:** try to open the app once, go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to the Filofinder message and confirm.

**Why it happens:** Apple checks apps only for developers who pay $99 a year, and FiloFinder is a free side project that earns nothing. So macOS stops a downloaded copy the first time. The command removes the "downloaded from the internet" mark from FiloFinder and changes no system setting.

### After installing

**First launch.** FiloFinder asks for **Full Disk Access** so it can show every folder and search the whole Mac. Click **Open Settings**, switch Filofinder on and come back. You do this once. Without it everything else still works.

**Updates.** FiloFinder tells you when a new version is ready and shows what changed. Nothing installs until you agree.

## What you get

### See what fills your disk

<p align="center"><img src="landing/public/img/storage.webp" alt="The Storage page: your files, apps and their data, and macOS, each part explained in a few words" width="900"></p>

- **Storage (⇧⌘S)** splits the disk three ways: your files, apps and their data, macOS. Each part says in plain words what it is, and a click opens it.
- **Grew the most** names the folders that got bigger since last week, so "where did my space go" has an answer.
- **Space view** shows what is inside any folder, biggest first. Folder sizes also show in the list view.
- Drives and cloud accounts appear on the same page, each with how full it is.

### Free up space without fear

<p align="center"><img src="docs/free-up-space.webp" alt="Free Up Space: one total, and a list that says what each kind of clearing costs you" width="900"></p>

- **One number, split by what it costs you:** safe to clear, already in the Trash, duplicates, your own old files, apps you have not opened for six months, iPhone and iPad backups.
- **Clean Up** keeps two lists apart. *Safe to clear*: caches, logs and build leftovers that are made again when needed; what belongs to macOS or to an app that is open is left out. *Look first*: old installers, downloaded AI models, and what removed apps left behind. Open any line to see the folders in it, tick what should go, and it moves to the Trash.
- **Not Used** lists big files, downloads, apps and the build folders (`node_modules`, `target`, …) of projects you have not touched for three months, six months, a year or two years.
- **Duplicates** keeps every copy where it is and stores the bytes once.
- **Archive** moves big things you have not used for six months to another drive, checks each copy against the original, and remembers where it went. *Bring Back* returns it.
- Nothing is chosen for you and nothing is deleted: what you tick goes to the Trash.

### Find anything as you type

- **Find (⌘F)** searches the whole Mac in a few milliseconds. Plain words work as filters: *pdfs in downloads this month*, *videos larger than 1 gb*.
- **Text in Files (⇧⌘F)** finds words written inside the files of a folder: PDFs, Word, Excel and PowerPoint files, notes and code. Each result shows the line, with the page or line number.
- **Paste a path** and it shows where that file or folder is, also as Terminal, a browser or an error message writes it. If it is gone, you get things with the same name and the closest folder.
- One window for all of it, with three choices at the top: **Names**, **Text in Files** and **Folders** (⇥ switches). The field says what it looks through, and where.
- **Only in this folder (⌥⌘P)** and **Jump to Folder (⇧⌘J)**.
- Drives stay searchable after you unplug them, marked with when they were last seen.
- Optional: find pictures by what they show ("beach", "receipt"). Off until you turn it on; pictures are read on your Mac only.

### Know a file at a glance

<img src="landing/public/img/preview.webp" alt="The preview pane: the selected file, what there is to know about it, and what can be done with it" width="300" align="right">

- **The preview pane (⌘P)** also opens with one click on a picture or video. Buttons sit beside what they act on: Rename next to the name, Copy next to the path.
- **A few named buttons** for the kind of file, the rest under More: copy the file, its name or its path, share, zip, archive or upload.
- **Facts you can copy:** dates, where it was downloaded from, dimensions, camera, an app's version, lines and words of a text file.
- **Pictures:** convert, resize, make lighter, rotate, or make a copy without the place it was taken.
- **Checksum** works out a file's SHA-256, to check a download.
- **Smart Rename** suggests a real name for files called `IMG_7731` or `scan0003`, from what is inside them, and says where each name came from. Untick any you would rather keep.
- **Copy Text** from pictures and PDFs, all of it or a part. **Quick Look** with Space.

<br clear="right">

### Pictures, screenshots and video

- **Mark Up:** draw arrows, boxes, text and numbered steps on a picture, crop it, or let **Hide Private Info** cover e-mail addresses and phone numbers. Copy the result or save a copy; the original stays.
- **Copy a picture, get the picture:** ⌘C on an image file copies the image itself, in its own format, so you can paste it into a chat, a document or a website. In a folder it still pastes as the file. The preview's Copy button also copies it as PNG, JPEG or HEIC.
- **SVG drawings too:** the preview shows them sharp at any size, with something light or dark behind a black or white icon so you can see it. Mark them up, copy them as the drawing, as PNG, JPEG or HEIC or as code, and convert them in the size you choose.
- **Copied pictures become files:** copy a screenshot or a picture in a browser and a small card offers Save Here and Mark Up, or paste it in a folder as PNG, JPEG or HEIC. A copied link or text becomes a file too.
- **Folders show what is inside:** small pictures of the files, how many of each kind, and a click takes you there.
- **Music and recordings** play right there, with their cover, title and artist. A play button on the file itself starts them, as on videos.
- **As tall as you like:** drag the line under the preview to read a long PDF or document. Folders and documents keep one height, pictures and music another; a double-click puts it back.
- **Markdown, formatted:** `.md` files show as they are meant to be read, with tables, checklists, code and pictures, and follow the file as you edit it. `</>` shows the plain text. Scripts never run, and pictures from the web load only when you ask.
- **Video:** a play button on each video's thumbnail plays it in the preview pane, with a ring that fills as it goes.
- **Transcribe** writes out what is said in a video or sound file, on your Mac, and saves subtitles (macOS 26 or newer). **Save Sound** keeps a video's sound as its own file.

### Move files the way you expect

- **Real Cut and Paste:** ⌘X then ⌘V moves files. Undo with ⌘Z, and see every step in **Undo History** (⌥⌘Z).
- **Copies you can watch:** progress in bytes, pause and cancel.
- **When something can’t go to the Trash**, FiloFinder lists it with its full path and a Show in Finder button: Finder can ask for your password or Touch ID and remove it there.
- **Nothing is overwritten silently.** A name clash asks: Keep Both, Replace or Skip. A move to another drive removes the original only after the copy has been compared with it.
- **Tabs** that are still there when you open the app again, pinned tabs, workspaces of tabs, ⇧⌘T for a tab closed by mistake, and a **split view** (⌘M) with two folders side by side: the one under the pointer is the one you work in.
- **A folder tree** in the sidebar: folders open under their parent, and one branch stays open at a time. Drag and drop between folders, panes and other apps.
- **Column view** (⌘3), beside the grid (⌘2) and the list (⌘1): walk through folders with the arrow keys, and drop files into any column.
- **Archives open like folders:** double-click a ZIP, RAR, 7z or tar to see what is in it, with folder sizes and picture thumbnails, and drag or copy out only what you need. ZIPs with a password too. Right-click *Look Inside* does the same for `.docx`, `.jar`, `.iso` and others.
- **Fast zipping and unzipping** on every core, without `__MACOSX` and `.DS_Store` junk. On an Apple silicon Mac, 20,000 small files unzip in 0.7 seconds (macOS's own `ditto`: 3.6), and 800 MB of text and video zips in 1.8 seconds (`ditto`: 15).
- **New File** (⌥⌘N), **Open in Terminal** (⌥⌘T), **Copy Path** (⌥⌘C), colour tags, and a Trash with Put Back.

### Cloud storage as folders

- Connect **Google Drive**, several accounts at once if you have them. Google's own documents open in the browser and download as Office files; deleting goes to the Drive's Trash. Connect through Google's own Mac app, or with a free client ID of your own: the app takes you through it.
- **Google Storage** shows all those accounts together, free and paid: what is left, what takes it, the biggest files. Empty their Trash there, or send files to whichever has the most room.
- Connect **Cloudflare R2, Backblaze B2, Amazon S3, Wasabi, DigitalOcean Spaces, IDrive e2, Storj, MinIO**, or a **WebDAV** server (Hetzner Storage Box, Koofr, Nextcloud). Several accounts of one service are fine.
- Open, upload by dropping files in, download, rename, delete and copy share links. Keys stay in your Keychain; files go straight between your Mac and the service.
- **Copy from one account to another**: drag files onto it in the sidebar, or right-click *Copy to*. Each account has its own line of transfers, so one long upload does not hold up the rest.
- Folders of Google Drive for Desktop, Dropbox, OneDrive and Box are in the sidebar too, if you use those apps.
- **See what is really in the cloud.** In those folders and in iCloud Drive a small cloud beside each file says whether it is uploaded, on its way, or could not be sent, and why. FiloFinder warns you before you delete something that has no copy in the cloud yet.
- Dragging into a cloud folder copies; hold ⌘ to move. The original of a move waits in the Trash.

### Make it yours

<table>
  <tr>
    <td><img src="landing/public/img/look-default.webp" alt="FiloFinder in the Default theme, dark, with blue Mac folders"></td>
    <td><img src="landing/public/img/look-glass.webp" alt="The same folder in Night Glass: dark, with folders of frosted glass"></td>
  </tr>
  <tr><td align="center">Default (follows your Mac, light or dark)</td><td align="center">Night Glass</td></tr>
</table>

- **Themes:** Default, Night Glass (dark, frosted glass) or Filo (light, drawn like the icon; the picture at the top). In the last two, folders show the pictures inside them and how many items they hold.
- **Background:** put any picture behind your files. Choose one, drop one in, or paste from the clipboard, then set how blurred and how strong it is.
- **Settings (⌘,):** default file browser, updates, text size, hidden files and more in one window.
- Grid, list and column views, icon and text size, date columns, and a sort order remembered per folder.

### Fast and small

- A native Mac app: AppKit on a Rust core. A folder of 100,000 items lists in about a tenth of a second and scrolls without dropped frames.
- An 11 MB download, 21 MB installed. No account, no ads, no background service.

## FiloFinder and Finder

| | Finder | FiloFinder |
|---|---|---|
| Cut and Paste files (⌘X, ⌘V) | Hidden (⌘C then ⌥⌘V) | ✓ |
| Search the whole Mac as you type, and drives that are unplugged | Slow, and no | ✓ |
| See what fills the disk, folder by folder | ✗ | ✓ |
| Review and clear caches, duplicates and old files | ✗ | ✓ |
| Pause and cancel a copy; moves checked before the original goes | ✗ | ✓ |
| Google Drive and cloud buckets (R2, B2, S3, WebDAV) as folders | ✗ | ✓ |
| Folder tree sidebar and split view | ✗ | ✓ |
| Clean ZIP extraction | ✗ | ✓ |
| Look inside ZIP, RAR and 7z without unpacking | ✗ | ✓ |
| Tabs, Quick Look, tags, Trash | ✓ | ✓ |
| Code you can read | ✗ | ✓ |

FiloFinder runs alongside Finder. It is a free alternative to paid Finder replacements such as Path Finder, ForkLift and Commander One, and a good fit if you miss Windows Explorer on a Mac.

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
| Space · ⌘P | Quick Look · Preview pane |
| ⌘M · ⇥ | Split view · Switch pane |
| ⌘T · ⌘W | New tab · Close window |
| ⌘1 · ⌘2 · ⌘3 | List · Grid · Columns |
| ⌘+ · ⌘− | Zoom icons |
| ⌥⌘+ · ⌥⌘− | Name text size |
| ⌃⌘+ · ⌃⌘− | Sidebar text and icon size |
| ⇧⌘. | Show hidden files |
| ⇧⌘H · ⇧⌘G | Home · Go to folder |
| ⌘F · ⌥⌘P | Find by name · Find by name in this folder |
| ⇧⌘F · ⇧⌘J | Find text in files · Jump to folder |
| ⇧⌘S | Storage |
| ⌥⌘N · ⌥⌘T | New file · Open in Terminal |
| ⌘, | Settings |

## Build from source

Requirements:
- macOS 13+
- the Xcode **Command Line Tools** (`xcode-select --install`; the full Xcode app is not needed)
- [Rust via rustup](https://rustup.rs)

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
./try                             # build what is in your folder now and open it
scripts/build.sh                  # universal release build → build/Filofinder.app
cd core && cargo test             # core test suite
```

The project has three parts:
- `core/` holds the Rust engine: listing, file operations, the disk index and archives.
- `app/` holds the Swift/AppKit interface, connected to the core through [UniFFI](https://github.com/mozilla/uniffi-rs).
- `landing/` is the website, [filofinder.bipul.site](https://filofinder.bipul.site).

See [docs/PLAN.md](docs/PLAN.md) for the design.

## FAQ

**Is FiloFinder a free Finder alternative?** Yes, it's free for everyone, at home and at work. You can read all of its code here; the [license](LICENSE) does not allow reusing it.

**Can I cut and paste files on Mac with it?** Yes. ⌘X then ⌘V moves files, just like Windows.

**Does it replace Finder?** It runs alongside Finder; you can use it as your everyday file browser. Finder stays installed (macOS requires it).

**Can FiloFinder open instead of Finder from other apps?** Yes. Turn it on in *Settings (⌘,)* so "Show in Finder" links open FiloFinder. The system upload/save windows are part of macOS and can't be replaced by any app. Drag files from FiloFinder onto the upload area instead, or copy a path (⌥⌘C) and paste it with ⇧⌘G.

**Does it work on Apple Silicon and Intel?** Yes, it's a universal app for macOS 13 Ventura and newer.

**Does search run in the background?** There is no background service. The index is built the first time you use Find (under a minute for a few million files) and brought up to date when the app starts and while it runs, from the changes macOS records.

**Does anything get deleted automatically?** No. Free Up Space only suggests; what you tick goes to the Trash (or, for duplicates, stays in place and shares storage).

**Why does macOS say the app "is damaged"?** It isn't: see [the fix](#your-mac-says-it-is-damaged-it-isnt). If you can help get FiloFinder notarised by Apple, please [open an issue](https://github.com/bipul0525/FiloFinder/issues).

## Tell me anything

I'm [Bipul](https://bipul.site), and I make FiloFinder alone. What do you use it for? What broke? What is missing? [Write to me on my portfolio](https://bipul.site), or from **FiloFinder → Send an Anonymous Message…**. It goes straight to my Telegram, and you don't have to say who you are.

## Privacy

Filofinder has no account, and it never sends anything about your files. It uses the network for:

- **Updates:** a check against this repository's GitHub Releases.
- **Your cloud storage:** the accounts you connect yourself, straight to that service. Your keys stay in your Keychain.
- **Counting people:** once a day it tells filofinder.bipul.site that one more person used it, with FiloFinder's version, your macOS version and whether it is the first time ever, this week or this month. The country is worked out from the connection when it arrives; the IP address is not stored. No name, no ID. I make this alone, and it is how I learn how many people use it and where. Switch it off in **Settings → General**.
- **Messages you choose to send** from About FiloFinder. They go through bipul.site to my Telegram with what you wrote, FiloFinder's version and your country.

The search index, the archive catalog and what was read from pictures are files on your Mac and never leave it.

Because the app is not notarised by Apple, you are trusting this repository's code and release signature. Both are public: the install script verifies the checksum and signature, and you can build it yourself.

## License

**The app is free for everyone**, at home and at work.

**The code is public to read, not to reuse.** From version 1.0.0 it is under the [PolyForm Strict License](LICENSE): you may not change it, pass it on, sell it, or build a product of your own from it. You may change it to send a pull request. The name and the logo are not licensed.

Versions up to 0.6.0 stay under the [MIT License](LICENSE-MIT). The libraries inside the app keep their own licenses, listed in [License and credits](app/Resources/License%20and%20credits.txt).
