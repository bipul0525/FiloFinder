import Foundation

/// Live refresh: watches one folder for changes made by anything (another
/// app, Finder, a finishing download) and reports them, coalesced, so a
/// burst of changes (npm install, unzipping) causes a single refresh.
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    /// When the burst of changes now being waited out began.
    private var burstStart: CFAbsoluteTime?
    private(set) var path: String?
    private let onChange: () -> Void

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    /// Starts watching `path` (no-op if already watching it).
    func watch(_ path: String?) {
        guard path != self.path else { return }
        stop()
        guard let path, path.hasPrefix("/") else { return }
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        self.path = path
        // Items added, removed or renamed (.write) and the folder itself
        // moving or going away. Not .attrib: that fires for changes to the
        // folder's own metadata, which no row shows.
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                                                            queue: .main)
        src.setEventHandler { [weak self] in self?.schedule() }
        src.setCancelHandler { close(fd) }
        src.resume()
        source = src
    }

    func stop() {
        pending?.cancel()
        pending = nil
        burstStart = nil
        source?.cancel()
        source = nil
        path = nil
    }

    /// Reports 0.3 s after the changes stop. During a long burst (an
    /// install writing thousands of files) it still reports about every 2 s,
    /// so the folder keeps up without being re-read for every file.
    private func schedule() {
        pending?.cancel()
        let now = CFAbsoluteTimeGetCurrent()
        let start = burstStart ?? now
        burstStart = start
        let work = DispatchWorkItem { [weak self] in
            self?.burstStart = nil
            self?.onChange()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, min(0.3, start + 2 - now)), execute: work)
    }
}
