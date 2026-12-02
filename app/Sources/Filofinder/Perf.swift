import Foundation

/// Launch timing for the speed budgets (docs/PERF.md). Off unless the app is
/// started with FILOFINDER_PERF=1, so it costs nothing normally.
enum Perf {
    private static let enabled = ProcessInfo.processInfo.environment["FILOFINDER_PERF"] != nil
    private static var reported = false

    /// Call when the first folder's rows have been handed to the views.
    static func firstListingShown() {
        guard enabled, !reported else { return }
        reported = true
        mark("first listing")
        // Two turns of the run loop later the window has drawn with it.
        DispatchQueue.main.async { DispatchQueue.main.async { mark("first frame") } }
    }

    /// Prints the time since the process was created (not since `main`, so
    /// loading the binary and its libraries is included).
    static func mark(_ label: @autoclosure () -> String) {
        guard enabled else { return }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return }
        let start = info.kp_proc.p_starttime
        var now = timeval()
        gettimeofday(&now, nil)
        let ms = Double(now.tv_sec - start.tv_sec) * 1000 + Double(now.tv_usec - start.tv_usec) / 1000
        FileHandle.standardError.write(Data(String(format: "[perf] %@ %.0f ms after launch\n", label(), ms).utf8))
    }
}
