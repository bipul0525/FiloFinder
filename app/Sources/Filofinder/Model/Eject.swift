import AppKit

/// Ejecting a drive, and saying what is in the way when it will not go.
enum Eject {
    /// Apps and tools that have files open on the volume at `root`.
    /// Asks the system (`lsof`): off the main thread.
    static func blockers(of root: String) -> [String] {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        p.arguments = ["-F", "pc", "--", root]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var names: [String] = []
        var pid: pid_t = 0
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if line.hasPrefix("p") { pid = pid_t(line.dropFirst()) ?? 0; continue }
            guard line.hasPrefix("c"), pid != ProcessInfo.processInfo.processIdentifier else { continue }
            // The app's own name where it is an app ("Preview"), else the tool's ("tail").
            let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? String(line.dropFirst())
            if !names.contains(name) { names.append(name) }
        }
        return names
    }

    /// "Preview", "Preview and Terminal", "Preview, Terminal and 2 more"
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    /// Ejects the drive. `done` gets nil when it went, or the reason it did not.
    static func eject(_ drive: Drive, done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: drive.root))
                DispatchQueue.main.async { done(nil) }
            } catch {
                let busy = blockers(of: drive.root)
                let why = busy.isEmpty ? "“\(drive.name)” could not be ejected: \(error.localizedDescription)"
                    : "“\(drive.name)” is in use by \(list(busy)). Close \(busy.count == 1 ? "it" : "them") and eject again."
                DispatchQueue.main.async { done(why) }
            }
        }
    }
}
