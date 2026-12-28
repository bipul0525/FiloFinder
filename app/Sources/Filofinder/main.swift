import AppKit

// No storyboard or nib: the app is built entirely in code (no Xcode, PLAN D13).
#if DEBUG
// Test hook: FILOFINDER_WAIT=1 pauses before anything starts, so a profiler
// can attach in time to see the whole launch.
if ProcessInfo.processInfo.environment["FILOFINDER_WAIT"] != nil { usleep(1_500_000) }
#endif
Perf.mark("main")
Prewarm.start()
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
#if DEBUG
// Test hook: FILOFINDER_BACKGROUND=1 stays behind the other apps, so a test never takes the keyboard from whoever is typing.
app.setActivationPolicy(ProcessInfo.processInfo.environment["FILOFINDER_BACKGROUND"] == nil ? .regular : .accessory)
#else
app.setActivationPolicy(.regular)
#endif
app.run()
