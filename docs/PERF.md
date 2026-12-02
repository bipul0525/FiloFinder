# Speed budgets

FiloFinder has to feel instant. A release doesn't ship if it misses one of these.

| What | Budget | How to measure |
|---|---|---|
| Listing a 100,000-item folder (Rust core) | under 150 ms | `scripts/perf.sh` |
| Launch to the first folder drawn on screen | under 300 ms | `FILOFINDER_PERF=1 build/Filofinder.app/Contents/MacOS/Filofinder` prints each launch step; read `first commit` on the second run or later |
| Scrolling a large folder | 0 dropped frames at the display's refresh rate | Debug build: `FILOFINDER_TEST=scroll build/Filofinder.app/Contents/MacOS/Filofinder <folder>`. By hand: View → Show Frame Monitor (⌥⌘F), then scroll |
| CPU while idle, including while a download writes into the open folder | 0% | Activity Monitor |
| Memory in a normal session | under 80 MB | Activity Monitor |
| App size | 10 MB or less | `du -sh build/Filofinder.app` (release build) |

## Rules that keep it fast

- Nothing that touches the disk runs on the main thread. That includes reading tags, icons for
  network files, and listing a folder to expand the tree.
- Only rows on screen ask for anything (tags, thumbnails, previews).
- Work for rows that scrolled away is cancelled or dropped.
- No background service and no index that grows on disk.

## Measurements

Run `scripts/perf.sh` and record the result here with the date, machine and commit.

| Date | Commit | Machine | 100k listing (bulk, median) | Notes |
|---|---|---|---|---|
| 2026-12-02 | v0.1.3, after the fixes | Apple M2, macOS 15.4.1 | 119 ms | Launch to first listing: about 385 ms warm in a debug build (over budget; v0.1.3 work) |
| 2026-12-02 | v0.1.3, after the speed work | Apple M2, macOS 15.4.1 | 98 ms | Warm launch, release build: window with files at about 305 ms, first drawn frame at about 445 ms (over budget). 7.6 MB |
| 2026-12-02 | v0.1.3, as released | Apple M2, macOS 15.4.1, 60 Hz display | 102 ms | Warm launch, release build: window at about 230 ms, first drawn frame at about 305 ms. First launch after a rebuild: about 1.2 s. Scrolling 100,000 items at 6,000 pt/s for 5 s: 0 dropped frames in list and grid. 7.7 MB |
