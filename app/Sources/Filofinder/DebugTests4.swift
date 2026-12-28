#if DEBUG
import AppKit

/// Checks that the index stays out of the way on a busy disk. Run with
/// FILOFINDER_INDEX_ROOT=<scratch folder> and FILOFINDER_INDEX_DIR=<empty folder>.
///
///   indexbusy   thousands of folders appear while names are searched: the window never stops, and the index ends up right
///   indexloss   the system loses events once, then all the time: what changed is still found, and the disk is not walked again and again
///   indexquit   with a big folder as FILOFINDER_INDEX_ROOT: quitting during the first walk does not wait for it
///   folderbusy  in an empty scratch folder: 20,000 files, and more coming and going all the time
extension DebugTests {
    static func installBusy(_ fm: FileManagerWindowController, env: [String: String]) {
        switch env["FILOFINDER_TEST"] {
        case "indexbusy": after(1.0) { indexBusyTest(fm) }
        case "indexloss": after(1.0) { indexLossTest(fm) }
        case "indexquit": after(1.0) { indexQuitTest() }
        case "folderbusy": after(2.0) { folderBusyTest(fm) }
        default: break
        }
    }

    /// Watches how long the main thread is away.
    final class PauseWatch {
        private(set) var longest = 0.0
        private(set) var over100 = 0
        private var last = CACurrentMediaTime()
        private var timer: Timer?
        init() {
            let t = Timer(timeInterval: 0.004, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = CACurrentMediaTime(), gap = now - self.last
                self.longest = max(self.longest, gap)
                if gap > 0.1 { self.over100 += 1 }
                self.last = now
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        func restart() { longest = 0; over100 = 0; last = CACurrentMediaTime() }
        func stop() { timer?.invalidate() }
    }

    /// How many items are inside a folder, itself included.
    static func itemCount(_ root: String) -> Int { (FileManager.default.enumerator(atPath: root)?.reduce(0) { n, _ in n + 1 } ?? 0) + 1 }

    private static func indexLossTest(_ fm: FileManagerWindowController) {
        var service: IndexService { IndexService.shared }
        let root = service.boot.root, files = FileManager.default
        guard root != "/" else { log("indexloss: set FILOFINDER_INDEX_ROOT to a scratch folder → WRONG"); exit(1) }
        IndexService.patience = .init(replays: 3, window: 600, first: 1, between: 3, longest: 12)
        func add(_ name: String) { files.createFile(atPath: root + "/" + name, contents: Data("x".utf8)) }
        func found(_ text: String) -> Int {
            Int(service.store.search(query: SearchQuery(text: text, foldersOnly: false, filesOnly: false, classes: [], exts: [], minSize: 0, maxSize: 0,
                                                        after: 0, before: 0, under: "", volumes: [], skipBuried: false, sort: nil, limit: 5, boost: [],
                                                        home: "", now: 0)).total)
        }
        var builds = 0, made = 0, usable = true, since = 0.0, during = 0
        var writer: Timer?
        run([
            ("indexloss: (indexed)", { service.ensureBootIndex() }, { service.bootState == .ready && found("report") == 1 }),
            ("indexloss: events lost once are replayed, without walking the disk again", {
                builds = IndexService.debugBuildCount
                EventStream.debugLosses = 1
                add("alpha-1")
            }, { EventStream.debugLosses == 0 && found("alpha") == 1 && IndexService.debugBuildCount == builds }),
            ("indexloss: events lost for 12 seconds on end: the index answers all the time", {
                since = CACurrentMediaTime()
                EventStream.debugLosses = .max
                let t = Timer(timeInterval: 0.1, repeats: true) { _ in
                    made += 1
                    add("beta-\(made)")
                    if !service.bootState.isUsable || found("report") != 1 { usable = false }
                }
                RunLoop.main.add(t, forMode: .common)
                writer = t
            }, { CACurrentMediaTime() - since > 12 && usable }),
            ("indexloss: it was walked again no more than three times in that time", {
                during = IndexService.debugBuildCount - builds
                EventStream.debugLosses = 0
                log("indexloss: \(during) walks while events were lost")
            }, { (1...3).contains(during) }),
            ("indexloss: when the disk is calm again everything is found", { writer?.invalidate() }, { found("beta") == made }),
            ("indexloss: (lost again, and quit before the next walk)", {
                IndexService.patience.first = 600
                EventStream.debugLosses = .max
                add("gamma-1")
                after(3) { service.shutdown(); EventStream.debugLosses = 0; add("gamma-2"); builds = IndexService.debugBuildCount; IndexService.relaunchForTests() }
            }, { EventStream.debugLosses == 0 }),
            ("indexloss: the next start finds what was missed, without a walk", {}, { found("gamma") == 2 && IndexService.debugBuildCount == builds }),
        ], done: {
            let have = service.store.volumes().first.map { Int($0.entries) } ?? 0, real = itemCount(root)
            check("indexloss: the index holds exactly what is on the disk", have == real, "\(have) vs \(real)")
            exit(0)
        })
    }

    private static func indexQuitTest() {
        let service = IndexService.shared
        service.ensureBootIndex()
        guard case .building = service.bootState else { log("indexquit: no walk was started (\(service.bootState)) → WRONG"); exit(1) }
        after(0.7) {
            guard case .building(let items) = service.bootState else { log("indexquit: the walk was over too soon → WRONG"); exit(1) }
            let started = CACurrentMediaTime()
            service.shutdown()
            let took = CACurrentMediaTime() - started
            check(String(format: "indexquit: quitting %d items into the walk took %.0f ms", items, took * 1000), took < 0.5)
            exit(0)
        }
    }

    /// Processor time this app has used, in seconds.
    private static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    private static func folderBusyTest(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default
        guard dir != Tab.home, (try? files.contentsOfDirectory(atPath: dir))?.isEmpty == true else { log("folderbusy: needs an empty scratch folder → WRONG"); exit(1) }
        let watch = PauseWatch()
        var since = 0.0, cpu = 0.0, done = false
        func path(_ n: Int) -> String { dir + String(format: "/file-%05d.txt", n) }
        run([
            ("folderbusy: 20,000 files are listed", {
                for i in 0..<20_000 { files.createFile(atPath: path(i), contents: Data("x".utf8)) }
            }, { fm.activeTab.rows.count == 20_000 }),
            ("folderbusy: (files come and go for 12 seconds)", {
                fm.activeTab.selection = ["file-00010.txt"]
                watch.restart(); since = CACurrentMediaTime(); cpu = cpuSeconds()
                DispatchQueue.global().async {
                    var n = 20_000
                    let end = Date().addingTimeInterval(12)
                    while Date() < end { files.createFile(atPath: path(n), contents: Data("y".utf8)); try? files.removeItem(atPath: path(n - 15_000)); n += 1; usleep(20_000) }
                    DispatchQueue.main.async { done = true }
                }
            }, { done }),
            ("folderbusy: the list ends up right, and the selection stays", {
                let took = CACurrentMediaTime() - since
                log(String(format: "folderbusy: longest pause %.0f ms, %.0f%% of one processor core", watch.longest * 1000, (cpuSeconds() - cpu) / took * 100))
                check("folderbusy: the window never paused for a quarter of a second", watch.longest < 0.25)
            }, { fm.activeTab.rows.count == ((try? files.contentsOfDirectory(atPath: dir))?.count ?? 0) && fm.activeTab.selection == ["file-00010.txt"] }),
        ])
    }

    private static func indexBusyTest(_ fm: FileManagerWindowController) {
        let service = IndexService.shared, root = service.boot.root, files = FileManager.default, panel = fm.searchPanel
        guard root != "/" else { log("indexbusy: set FILOFINDER_INDEX_ROOT to a scratch folder → WRONG"); exit(1) }
        let watch = PauseWatch()
        var made = false, n = 0
        var asking: Timer?
        /// 40 projects of 500 folders with two files each, built outside and moved in whole; then many small ones.
        func fill() {
            DispatchQueue.global(qos: .userInitiated).async {
                let outside = root + "-outside"
                for p in 0..<40 {
                    for d in 0..<500 {
                        let dir = "\(outside)/project-\(p)/part-\(d / 25)/folder-\(d)"
                        try? files.createDirectory(atPath: dir, withIntermediateDirectories: true)
                        for f in 0..<2 { files.createFile(atPath: "\(dir)/report-\(f).txt", contents: Data("x".utf8)) }
                    }
                }
                try? files.moveItem(atPath: outside, toPath: root + "/moved-in")
                for d in 0..<4000 {
                    let dir = "\(root)/one-by-one/\(d / 100)/folder-\(d)"
                    try? files.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    files.createFile(atPath: dir + "/invoice.txt", contents: Data("y".utf8))
                }
                DispatchQueue.main.async { made = true }
            }
        }
        run([
            ("indexbusy: (indexed)", { service.ensureBootIndex() }, { service.bootState == .ready }),
            ("indexbusy: 24,000 folders appear while searching, and all are found", {
                fm.showSearch(nil)
                watch.restart()
                let words = ["report", "rep", "invoice", "inv", "folder-1", "project"]
                let t = Timer(timeInterval: 0.08, repeats: true) { _ in
                    n += 1
                    panel.setText(words[n % words.count])
                    // What a right click on a folder asks.
                    _ = fm.canShowSpace(root)
                }
                RunLoop.main.add(t, forMode: .common)
                asking = t
                fill()
            }, { made && n % 10 == 0 && service.folderSize(root + "/one-by-one")?.files == 4000 && service.folderSize(root + "/moved-in")?.files == 40_000 }),
        ], done: {
            asking?.invalidate()
            log(String(format: "indexbusy: the longest pause of the window was %.0f ms; %d pauses over 0.1 s", watch.longest * 1000, watch.over100))
            check("indexbusy: the window never paused for a quarter of a second", watch.longest < 0.25, String(format: "%.2f s", watch.longest))
            let have = service.store.volumes().first { $0.id == service.boot.id }.map { Int($0.entries) } ?? 0, real = itemCount(root)
            check("indexbusy: the index holds exactly what is on the disk", have == real, "\(have) vs \(real)")
            exit(0)
        })
    }
}
#endif
