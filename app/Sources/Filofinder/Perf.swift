import Foundation
import QuartzCore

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
        DispatchQueue.main.async { DispatchQueue.main.async { mark("first frame"); printTotals() } }
    }

    // Totals for work done in many small pieces (creating rows and tiles).
    private static var totals: [String: (ms: Double, count: Int)] = [:]

    /// Adds the time `work` takes to the running total for `label`.
    @inline(__always)
    static func measure<T>(_ label: String, _ work: () -> T) -> T {
        guard enabled else { return work() }
        let t = CFAbsoluteTimeGetCurrent()
        let result = work()
        let old = totals[label] ?? (0, 0)
        totals[label] = (old.ms + (CFAbsoluteTimeGetCurrent() - t) * 1000, old.count + 1)
        return result
    }

    /// Marks the moment the drawing done in this turn of the run loop has
    /// been handed to the window server (the frame the user is about to see).
    static func afterNextCommit(_ label: String) {
        guard enabled else { return }
        CATransaction.setCompletionBlock { mark(label) }
    }

    static func printTotals() {
        guard enabled else { return }
        for (label, total) in totals.sorted(by: { $0.key < $1.key }) {
            FileHandle.standardError.write(Data(String(format: "[perf]   %@: %.1f ms in %d calls\n", label, total.ms, total.count).utf8))
        }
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
