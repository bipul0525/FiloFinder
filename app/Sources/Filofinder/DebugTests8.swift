#if DEBUG
import AppKit

/// Google Drive (`FILOFINDER_TEST=gdrive`), against scripts/mock_cloud.py on its usual port, in a folder
/// that is empty or holds only what this made. FILOFINDER_CLOUDSTORAGE names a stand-in for
/// ~/Library/CloudStorage with "GoogleDrive-a@example.com", "GoogleDrive-b@example.com" and "Dropbox" in it.
extension DebugTests {
    static func googleDrive(_ fm: FileManagerWindowController) {
        let dir = fm.activeTab.path, files = FileManager.default, page = fm.cloudPage, accounts = CloudAccounts.shared
        func write(_ name: String, _ text: String) { files.createFile(atPath: dir + "/" + name, contents: Data(text.utf8)) }
        try? files.createDirectory(atPath: dir + "/Album/inner/empty", withIntermediateDirectories: true)
        try? files.createDirectory(atPath: dir + "/back", withIntermediateDirectories: true)
        write("notes.txt", "hello")
        write("Album/one.txt", "one")
        write("Album/inner/two.txt", "two")
        func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }
        var pages: [URL] = [], opened = "", link = "", together = false
        /// The browser: Google's page answers at once and sends it back to the app.
        func follow(_ url: URL) { pages.append(url); if url.host == "127.0.0.1" { URLSession.shared.dataTask(with: url).resume() } }
        page.browser = follow
        page.opener = { opened = $0 }
        var mine: CloudAccount? { accounts.accounts.first { $0.owner == "someone@example.com" } }
        var quick: CloudAccount? { accounts.accounts.first { $0.owner == "quick@example.com" } }
        let space = page.googleSpace
        var boss: CloudAccount? { accounts.accounts.first { $0.owner == "boss@company.example" } }
        /// The sidebar's highlighted row is this one.
        func lit(_ path: String) -> Bool { fm.debugTreeRows().split(separator: "\n").contains { $0.hasPrefix("*") && $0.hasSuffix(" " + path) } }
        var job: TransferJob? { Transfers.shared.jobs.last }
        func fill(_ id: String, _ secret: String, name: String = "") {
            page.debugFill(provider: "gdrive", name: name, endpoint: "http://127.0.0.1:18792", key: id, secret: secret)
        }
        debugOnTimeout = {
            log("gdrive: names \(page.debugNames) title \(page.debugTitle) status \(page.debugStatus) message \(page.debugMessage) form \(page.debugFormError) waiting \(page.debugWaiting) "
                + "accounts \(accounts.accounts.map(\.name)) job \(job?.state as Any) \(job?.result.errors ?? []) pages \(pages.count) opened \(opened) tree \(fm.debugTreeRows())")
        }
        borrowClipboard()
        run([
            ("gdrive: both parts of the client ID are asked for", { fm.showCloud(account: nil); fill("TESTCLIENT", ""); page.connect() },
             { page.debugFormError.contains("both needed") && pages.isEmpty }),
            ("gdrive: a wrong secret is told apart, and nothing is saved", { fill("TESTCLIENT", "wrong"); page.connect() },
             { page.debugFormError.contains("does not accept") && accounts.accounts.isEmpty && !page.debugWaiting }),
            ("gdrive: a no at Google connects nothing", { fill("REFUSED", "x"); page.connect() },
             { page.debugFormError.contains("not given") && accounts.accounts.isEmpty }),
            ("gdrive: waiting for the browser can be cancelled", {
                page.browser = { _ in }
                fill("TESTCLIENT", "TESTCLIENTSECRET")
                page.connect()
                after(0.5) { check("gdrive: (it waits)", page.debugWaiting); page.connect(); page.browser = follow; pages = [] }
            }, { !page.debugWaiting && pages.isEmpty && accounts.accounts.isEmpty && page.debugFormError.isEmpty }),
            ("gdrive: with the Drive API still off, it says what to do", { fill("TESTOFF", "TESTCLIENTSECRET", name: "Late"); page.connect() },
             { page.debugFormError.contains("not switched on") && pages.count == 1 }),
            ("gdrive: and the next try needs no second sign-in", { page.connect() }, { page.debugTitle == "Late" && pages.count == 1 && !page.debugFormShown }),
            ("gdrive: signing in lists the Drive, under the account's name", { fm.showCloud(account: nil); fill("TESTCLIENT", "TESTCLIENTSECRET"); page.connect() },
             { page.debugTitle == "someone@example.com" && page.debugNames == ["Shared with me/", "Work/"] && accounts.accounts.map(\.name) == ["Late", "someone@example.com"] }),
            ("gdrive: it says how full the whole Google account is", {}, { page.debugStatus.contains("Gmail and Photos included") && page.debugStatus.contains("left") }),
            ("gdrive: twins, slashes and shortcuts each get a row", { page.debugSelect(["Work"]); page.openSelected() },
             { page.debugNames == ["To the trip/", "Trip/", "Budget", "in:out.txt", "Letter", "Sign-up", "twin (2).txt", "twin.txt"] }),
            ("gdrive: a Google Sheet opens in the browser", { pages = []; page.debugSelect(["Budget"]); page.openSelected() },
             { pages.last?.host == "drive.google.com" && opened.isEmpty }),
            ("gdrive: and downloads as an Excel file", { page.download([page.debugEntry("Budget")!, page.debugEntry("twin (2).txt")!, page.debugEntry("Trip")!], from: mine!, into: dir + "/back") },
             { job?.state == .done && read(dir + "/back/Budget.xlsx")?.contains("spreadsheetml") == true && read(dir + "/back/twin (2).txt") == "second" && read(dir + "/back/Trip/map.txt") == "a map" }),
            ("gdrive: a form says it cannot be downloaded", { page.download([page.debugEntry("Sign-up")!], from: mine!, into: dir + "/back"); after(1.5) { fm.window?.attachedSheet.map { fm.window?.endSheet($0) } } },
             { job?.state == .failed && job?.result.errors.first?.contains("only be opened in the browser") == true && fm.window?.attachedSheet == nil }),
            ("gdrive: a file and a folder upload, with the folders inside it", { page.upload([dir + "/notes.txt", dir + "/Album"]) },
             { job?.state == .done && page.debugNames.contains("notes.txt") && page.debugNames.contains("Album/") }),
            ("gdrive: (into it)", { page.debugSelect(["Album"]); page.openSelected() }, { page.debugNames == ["inner/", "one.txt"] }),
            ("gdrive: an empty folder came along", { page.debugSelect(["inner"]); page.openSelected() }, { page.debugNames == ["empty/", "two.txt"] }),
            ("gdrive: (back)", { page.debugUp(); after(0.6) { page.debugUp() } }, { page.debugTitle == "Work" && page.debugNames.count == 10 }),
            ("gdrive: a file opens from a copy on this Mac", { page.debugSelect(["notes.txt"]); page.openSelected() }, { read(opened) == "hello" }),
            ("gdrive: saving the copy sends the new version, not a twin", {
                try? "hello, edited".write(toFile: opened, atomically: true, encoding: .utf8)
                try? files.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: opened)
                CloudOps.checkOpened(window: fm.window)
                after(1.2) { page.reload() }
            }, { job?.title == "Saved “notes.txt” to “someone@example.com”" && page.debugEntry("notes.txt")?.size == 13 && page.debugNames.count == 10 }),
            ("gdrive: Copy Link gives the item's own link", { page.debugSelect(["notes.txt"]); page.copyShareLink(seconds: 0) { link = $0 ?? "" } },
             { page.debugShareEnabled && link.hasPrefix("https://drive.google.com/") && NSPasteboard.general.string(forType: .string) == link }),
            ("gdrive: rename, and delete to the Trash", { page.rename(page.debugEntry("notes.txt")!, to: "renamed.txt") { page.delete([page.debugEntry("Album")!]) } },
             { page.debugNames.contains("renamed.txt") && !page.debugNames.contains("notes.txt") && !page.debugNames.contains("Album/") }),
            ("gdrive: (tidy)", { page.delete([page.debugEntry("renamed.txt")!]) }, { page.debugNames.count == 8 }),
            ("gdrive: the key is not in the accounts file", {}, {
                let text = read((ProcessInfo.processInfo.environment["FILOFINDER_INDEX_DIR"] ?? "") + "/cloud-accounts.json") ?? ""
                return text.contains("TESTCLIENT") && !text.contains("TESTCLIENTSECRET") && !text.contains("1//")
            }),
            ("gdrive: the Storage page has it", { fm.showStorage(nil) }, { fm.storagePage.debugCloudCards == 2 }),
            ("gdrive: once Google ends the access, it says to sign in again", {
                fm.storagePage.close()
                let a = mine!
                try? googleSignOut(config: CloudAccounts.config(a, secret: accounts.secret(for: a.id)!))
                accounts.add(a, secret: accounts.secret(for: a.id)!) // a connection that remembers nothing
                fm.showCloud(account: a.id)
            }, { page.debugMessage.contains("sign in again") }),
            ("gdrive: and signing in again brings the files back, where it was", { page.signInAgain() }, { page.debugNames.count == 8 && page.debugTitle == "Work" && accounts.accounts.count == 2 }),
            ("gdrive: the same Google account a second time is no second row", { fm.showCloud(account: nil); fill("TESTCLIENT", "TESTCLIENTSECRET"); page.connect() },
             { !page.debugFormShown && page.debugTitle == "Work" && accounts.accounts.count == 2 }),
            ("gdrive: another Google account stands beside it, by its address", { fm.showCloud(account: nil); fill("TESTCOMPANY", "TESTCLIENTSECRET"); page.connect() },
             { page.debugTitle == "boss@company.example" && page.debugNames == ["Shared drives/", "Shared with me/", "Work/"] && accounts.accounts.count == 3
                 && fm.debugTreeRows().contains("cloud:" + mine!.id) && lit("cloud:" + boss!.id) }),
            ("gdrive: nothing can be put in a list that is not a folder", { page.debugSelect(["Shared drives"]); page.openSelected(); link = ""; after(0.8) { page.upload([dir + "/notes.txt"]); link = "tried" } },
             { link == "tried" && page.debugNames == ["Team/"] && Transfers.shared.active.isEmpty && accounts.account(boss!.id)?.inbox == "" }),
            ("gdrive: a shared drive opens", { page.debugSelect(["Team"]); page.openSelected() }, { page.debugNames == ["plan.txt"] }),
            ("gdrive: going to the other account and back keeps both places", { fm.showCloud(account: mine!.id); after(0.8) { link = page.debugTitle; fm.showCloud(account: boss!.id) } },
             { link == "Work" && lit("cloud:" + boss!.id) && page.debugTitle == "Team" && page.debugNames == ["plan.txt"] }),
            ("gdrive: the list of accounts has them all, and a way to add more", {}, {
                let titles = page.accountsMenu().items.map(\.title)
                return zip(titles, ["Late", "someone@example.com", "boss@company.example"]).allSatisfy { $0.hasPrefix($1) } && titles.contains("Add Another Google Drive…")
            }),
            ("gdrive: things go straight from one Drive to the other", {
                fm.showCloud(account: mine!.id)
                after(0.8) { page.copy(CloudDrag(account: mine!, folder: "Work", entries: ["Trip", "twin.txt", "Budget"].compactMap(page.debugEntry)), to: boss!.id) }
            }, { job?.state == .done && job?.title.contains("to “boss@company.example”") == true }),
            ("gdrive: (look there)", { fm.showCloud(account: boss!.id) }, { page.debugNames == ["Trip/", "Budget.xlsx", "plan.txt", "twin.txt"] }),
            ("gdrive: a second copy takes a free name", { page.copy(CloudDrag(account: mine!, folder: "Work", entries: [CloudEntry(name: "twin.txt", isFolder: false, size: 5, modified: 0, online: nil)]), to: boss!.id) },
             { page.debugNames.contains("twin 2.txt") && job?.state == .done }),
            ("gdrive: two Drives take files at the same time", {
                files.createFile(atPath: dir + "/big.bin", contents: Data(count: 60_000_000))
                together = false
                fm.uploadToCloud([dir + "/big.bin"], account: mine!.id)
                fm.uploadToCloud([dir + "/big.bin"], account: boss!.id)
                Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { t in
                    if Transfers.shared.jobs.suffix(2).allSatisfy({ $0.state == .running }) { together = true }
                    if together || Transfers.shared.active.isEmpty { t.invalidate() }
                }
            }, { together && Transfers.shared.jobs.suffix(2).allSatisfy { $0.state == .done } }),
            ("gdrive: (tidy both)", {
                page.delete(["Trip", "Budget.xlsx", "twin.txt", "twin 2.txt", "big.bin"].compactMap(page.debugEntry)) {
                    fm.showCloud(account: mine!.id)
                    after(1) { page.delete([page.debugEntry("big.bin")].compactMap { $0 }) }
                }
            }, { page.debugTitle == "Work" && page.debugNames.count == 8 }),
            ("gdrive: folders of other cloud apps are listed, two accounts told apart", {}, {
                let rows = fm.debugTreeRows()
                return SyncedFolder.all.map(\.name) == ["Dropbox", "Google Drive (a@example.com)", "Google Drive (b@example.com)"] && rows.contains("/GoogleDrive-a@example.com") && rows.contains("/Dropbox")
            }),
            ("gdrive: such a folder opens as a normal folder", { page.close(); fm.navigate(to: SyncedFolder.root + "/Dropbox") },
             { fm.activeTab.path == SyncedFolder.root + "/Dropbox" && !fm.activeTab.loading && page.isHidden && lit(SyncedFolder.root + "/Dropbox") }),
            // Without a key of one's own: Google's app, and the one-click sign-in for chosen files.
            ("gdrive: Google's own app is the first way, and names the accounts it has", { fm.showCloud(account: nil); page.debugWay(.app) },
             { page.debugHelp.contains("a@example.com, b@example.com") && page.debugConnectTitle.contains("Google Drive") }),
            ("gdrive: its button leads to the app or its download", { pages = []; page.connect() }, { pages.count == 1 && (pages[0] == Google.getApp || pages[0] == Google.app) }),
            ("gdrive: quick sign-in needs nothing typed, and sees none of the old files", { fm.showCloud(account: nil); page.debugWay(.quick); page.debugEndpoint("http://127.0.0.1:18792"); page.connect() },
             { page.debugTitle == "quick@example.com" && page.debugNames.isEmpty && page.debugMessage.contains("Nothing here yet") && quick?.chosenOnly == true }),
            ("gdrive: what is uploaded there shows up", { page.upload([dir + "/notes.txt"]) }, { page.debugNames == ["notes.txt"] && job?.state == .done }),
            ("gdrive: so does what is chosen on Google's page", { pages = []; page.chooseFromGoogle() },
             { page.debugNames == ["map.txt", "notes.txt"] && pages.last?.absoluteString.contains("trigger_onepick=true") == true }),
            ("gdrive: a quick sign-in does not take the place of a full one", {}, { mine?.chosenOnly == nil && boss?.chosenOnly == nil }),
            // All of them together.
            ("gdrive: Google Storage adds the accounts up", { fm.showCloud(account: Google.all) },
             { space.rooms.count == 4 && space.rooms.allSatisfy { $0.space != nil } && space.debugHeadline.contains("free in 4 Google accounts") && space.debugDetail.contains("60 GB")
                 && lit("cloud:google") && fm.pageTitle == ["Cloud", "Google Storage"] }),
            ("gdrive: its place is kept in the tab's history", { fm.showCloud(account: mine!.id); after(0.8) { fm.goBack(nil) } },
             { page.shownID == Google.all && lit("cloud:google") }),
            ("gdrive: files go to the account with the most space", {
                files.createFile(atPath: dir + "/fat.bin", contents: Data(count: 3_000_000))
                fm.uploadToCloud([dir + "/fat.bin"], account: Google.all)
            }, { job?.state == .done && job?.title.contains("fat.bin") == true }),
            ("gdrive: the biggest file is on top", { page.googleSpace.load() }, { space.debugBig.first?.hasSuffix(": fat.bin") == true }),
            ("gdrive: into the Trash with it, which then takes the space", {
                let top = space.rooms.first { $0.account.id == boss!.id }!
                space.bin(top.big[0], in: top.account)
            }, { space.rooms.first { $0.account.id == boss!.id }?.space?.trash ?? 0 >= 3_000_000 }),
            ("gdrive: emptying the Trash gives it back", { space.empty(boss!) }, { space.rooms.first { $0.account.id == boss!.id }?.space?.trash == 0 }),
            ("gdrive: disconnecting ends the access at Google too", {
                let a = mine!, config = CloudAccounts.config(a, secret: accounts.secret(for: a.id)!)
                accounts.remove(a.id)
                after(1.5) {
                    CloudOps.run({ try CloudClient(config: config).list(path: "") }) { result in
                        if case .failure(CloudFailure.Denied) = result { link = "ended" }
                    }
                }
            }, { mine == nil && link == "ended" }),
            ("gdrive: (the clipboard is given back)", { giveBack() }, { true }),
        ])
    }
}
#endif
