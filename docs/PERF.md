# Speed budgets

FiloFinder has to feel instant. A release doesn't ship if it misses one of these.

| What | Budget | How to measure |
|---|---|---|
| Listing a 100,000-item folder (Rust core) | under 150 ms | `scripts/perf.sh` |
| Launch to the first folder drawn on screen | under 300 ms | `FILOFINDER_PERF=1 build/Filofinder.app/Contents/MacOS/Filofinder` prints each launch step; read `first commit` on the second run or later |
| Scrolling a large folder | 0 dropped frames at the display's refresh rate | Debug build: `FILOFINDER_TEST=scroll build/Filofinder.app/Contents/MacOS/Filofinder <folder>`. By hand: View → Show Frame Monitor (⌥⌘F), then scroll |
| CPU while idle, including while a download writes into the open folder | 0% | Activity Monitor |
| A search of the whole disk (3.5 million items) | under 20 ms per keystroke | `FILOFINDER_TEST=indexboot` (debug build, with `FILOFINDER_INDEX_DIR=<scratch folder>`) |
| First index of the disk | under a minute for 3.5 million items | same |
| Memory in a normal session | under 120 MB; the open index adds under 60 MB | Activity Monitor; `indexboot` prints the figure |
| App size | 12 MB or less | `du -sh build/Filofinder.app` (release build) |

## Rules that keep it fast

- Nothing that touches the disk runs on the main thread. That includes reading tags, icons for
  network files, and listing a folder to expand the tree.
- Only rows on screen ask for anything (tags, thumbnails, previews).
- Work for rows that scrolled away is cancelled or dropped.
- No background service. The disk index is one file per drive, read in place (not loaded), built
  the first time it is needed and brought up to date from the changes macOS records: at launch
  for what happened while the app was closed, then as they happen. Nothing runs when the app is
  not open.
- Opening a folder never waits for the index. If the index is busy, folder sizes follow a moment later.
- Catching up the index starts a second after launch, so it does not compete with the first window.
- Copies, uploads and anything that reads many files run on their own queues at low priority.

## Measurements

Run `scripts/perf.sh` and record the result here with the date, machine and commit.

| Date | Commit | Machine | 100k listing (bulk, median) | Notes |
|---|---|---|---|---|
| 2026-12-02 | v0.1.3, after the fixes | Apple M2, macOS 15.4.1 | 119 ms | Launch to first listing: about 385 ms warm in a debug build (over budget; v0.1.3 work) |
| 2026-12-02 | v0.1.3, after the speed work | Apple M2, macOS 15.4.1 | 98 ms | Warm launch, release build: window with files at about 305 ms, first drawn frame at about 445 ms (over budget). 7.6 MB |
| 2026-12-02 | v0.1.3, as released | Apple M2, macOS 15.4.1, 60 Hz display | 102 ms | Warm launch, release build: window at about 230 ms, first drawn frame at about 305 ms. First launch after a rebuild: about 1.2 s. Scrolling 100,000 items at 6,000 pt/s for 5 s: 0 dropped frames in list and grid. 7.7 MB |
| 2026-12-05 | v0.2, as built | Apple M2, macOS 27.2.1, 60 Hz display | 103 ms | Whole-disk index: 3.5 million items in 26 s, 170 MB on disk; searches 4 to 7 ms, 15 ms when nothing matches. App memory 70 to 90 MB at rest, about 125 MB after the first index was built in the same session (the walk's memory is handed back only under pressure). Launch, release build, interleaved with a 0.1.3 release build on the same day: window shown at about 280 ms (0.1.3: 260 ms), first drawn frame at about 660 ms (0.1.3: 650 ms). On this macOS the time from window to first frame is about 390 ms for both versions, where it was about 75 ms on macOS 15: both are now over the 300 ms budget and it is not something 0.2 added. Scrolling 100,000 items: 0 dropped frames. 10.8 MB |
| 2026-12-07 | v0.2, release candidate | Apple M2, macOS 27.2.1, 60 Hz display | not re-measured | Scrolling 100,000 items in grid view, debug build: 301 frames, 0 dropped, worst frame 16.8 ms; the same with a background picture on. Universal release build: 11.3 MB |
| 2026-12-29 | v0.5, before release | Apple M2, macOS 27.2, 60 Hz display | not re-measured | Universal release build: 14.3 MB, over the 12 MB budget. What came in: archives, text search, column view. App memory at rest in a small folder: 70 MB. Scrolling 3,000 items in grid view, debug build: 301 frames, 0 dropped, worst frame 16.8 ms |
| 2026-12-30 | v0.6, before release | Apple M2, macOS 27.2, 60 Hz display | not re-measured | Universal release build: 21 MB (download 11 MB), well over the 12 MB budget. What came in: Google Drive, SVG drawing, Markdown |
