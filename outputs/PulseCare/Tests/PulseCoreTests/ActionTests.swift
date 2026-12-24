import XCTest
@testable import PulseCore

/// Records commands instead of running them, so no test changes this Mac.
private final class Commands: @unchecked Sendable {
    private let lock = NSLock(); private var calls: [[String]] = []
    var replies: [String: String] = [:]
    var all: [[String]] { lock.withLock { calls } }
    func run(_ tool: String, _ arguments: [String]) throws -> String {
        lock.withLock { calls.append([tool] + arguments) }
        return replies[([tool] + arguments).joined(separator: " ")] ?? ""
    }
}

final class ActionTests: XCTestCase {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-actions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            _ = try? SystemCommand.output("/usr/bin/chflags", ["-R", "nouchg", url.path], timeout: 10)
            try? FileManager.default.removeItem(at: url)
        }
        return URL(fileURLWithPath: try canonicalPath(url.path))
    }
    @discardableResult private func write(_ root: URL, _ path: String, _ text: String = "data") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url); return url
    }
    private func exists(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil }

    // MARK: Trash
    func testDeletingFromTrashRemovesOnlyTheChosenItemAndNeverFollowsLinks() async throws {
        let home = try fixture()
        let outside = try write(home, "Documents/keep.txt")
        try write(home, ".Trash/folder/a"); let other = try write(home, ".Trash/other")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".Trash/folder/link"), withDestinationURL: outside.deletingLastPathComponent())
        let report = try await Scanner().scan(.trash, root: home)
        let folder = try XCTUnwrap(report.findings.first { $0.path.hasSuffix("/folder") })
        try TrashBin.delete(folder.snapshot, home: home)
        XCTAssertFalse(exists(home.appendingPathComponent(".Trash/folder")))
        XCTAssertTrue(exists(other)); XCTAssertTrue(exists(outside))
    }
    func testDeletingRefusesAnythingThatIsNotDirectlyInTheTrash() throws {
        let home = try fixture()
        for path in ["Documents/keep.txt", ".Trash/folder/nested", "Other/.Trash/file"] {
            let url = try write(home, path)
            XCTAssertThrowsError(try TrashBin.delete(FileSnapshot.capture(url), home: home), path)
            XCTAssertTrue(exists(url), path)
        }
    }
    func testDeletingRefusesAReplacedItem() throws {
        let home = try fixture(), url = try write(home, ".Trash/file")
        let snapshot = try FileSnapshot.capture(url)
        try FileManager.default.removeItem(at: url); try write(home, ".Trash/file", "something new")
        XCTAssertThrowsError(try TrashBin.delete(snapshot, home: home))
        XCTAssertTrue(exists(url))
    }
    func testDeletingHandlesALockedItem() throws {
        let home = try fixture(), url = try write(home, ".Trash/folder/locked")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: url.path)
        try TrashBin.delete(FileSnapshot.capture(url.deletingLastPathComponent()), home: home)
        XCTAssertFalse(exists(url.deletingLastPathComponent()))
    }
    func testEmptyingDeletesOnlyTheItemsThatWereConfirmed() throws {
        let home = try fixture()
        for name in ["a", "b", ".hidden"] { try write(home, ".Trash/\(name)") }
        try write(home, ".Trash/.DS_Store")
        let outside = try write(home, "keep")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".Trash/link"), withDestinationURL: outside)
        let confirmed = try TrashBin.items(home: home)
        XCTAssertEqual(Set(confirmed.map(\.lastPathComponent)), ["a", "b", ".hidden", "link"])
        let late = try write(home, ".Trash/arrived-later")
        let result = TrashBin.empty(confirmed, home: home)
        XCTAssertEqual(result.deleted.count, 4); XCTAssertEqual(result.failures, [])
        XCTAssertTrue(exists(late)); XCTAssertTrue(exists(outside))
    }

    // MARK: Cloud
    func testRemoveDownloadRefusesAFileThatIsNotConfirmedAsUploaded() throws {
        let home = try fixture(), url = try write(home, "Library/Mobile Documents/com~apple~CloudDocs/report.pdf")
        let snapshot = try FileSnapshot.capture(url)
        var evicted: [URL] = []
        for state in [CloudState(managed: false, uploaded: true, conflicted: false), CloudState(managed: true, uploaded: false, conflicted: false), CloudState(managed: true, uploaded: true, conflicted: true)] {
            XCTAssertThrowsError(try CloudCopies.removeDownload(snapshot, state: { _ in state }, evict: { evicted.append($0) }))
        }
        XCTAssertThrowsError(try CloudCopies.removeDownload(snapshot), "A plain folder is not managed by a cloud service")
        XCTAssertEqual(evicted, []); XCTAssertTrue(exists(url))
        try CloudCopies.removeDownload(snapshot, state: { _ in CloudState(managed: true, uploaded: true, conflicted: false) }, evict: { evicted.append($0) })
        XCTAssertEqual(evicted.map(\.path), [url.path])
    }

    // MARK: Simulators
    func testDeletingASimulatorUsesItsOwnIdentifierAndRefusesABootedOne() throws {
        let home = try fixture(), id = UUID().uuidString, commands = Commands()
        func device(_ state: Int) throws -> FileSnapshot {
            let url = home.appendingPathComponent("Library/Developer/CoreSimulator/Devices/\(id)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["UDID": id, "name": "Phone", "state": state], format: .xml, options: 0).write(to: url.appendingPathComponent("device.plist"))
            return try FileSnapshot.capture(url)
        }
        XCTAssertThrowsError(try Simulators.delete(device(3), home: home, run: commands.run))
        XCTAssertEqual(commands.all, [])
        try Simulators.delete(device(1), home: home, run: commands.run)
        XCTAssertEqual(commands.all, [["/usr/bin/xcrun", "simctl", "delete", id]])
        let elsewhere = try write(home, "Elsewhere/\(id)/device.plist").deletingLastPathComponent()
        XCTAssertThrowsError(try Simulators.delete(FileSnapshot.capture(elsewhere), home: home, run: commands.run))
        XCTAssertEqual(commands.all.count, 1)
    }

    // MARK: Privacy
    func testPrivacyItemsNeverIncludePasswordsBookmarksOrFirefoxHistory() throws {
        let home = try fixture(), chrome = "Library/Application Support/Google/Chrome/"
        for file in ["History", "History-journal", "Login Data", "Bookmarks", "Web Data", "Network/Cookies", "Sessions/Tabs_1"] { try write(home, chrome + "Profile 2/" + file) }
        try write(home, chrome + "System Profile/History")
        for file in ["places.sqlite", "logins.json", "key4.db", "cookies.sqlite", "cookies.sqlite-wal", "formhistory.sqlite"] { try write(home, "Library/Application Support/Firefox/Profiles/x.default/" + file) }
        try write(home, "Library/Safari/History.db"); try write(home, "Library/Safari/Bookmarks.plist"); try write(home, ".zsh_history")
        let names = Set(PrivacyData.find(home: home).flatMap(\.files).map { String($0.dropFirst(home.path.count + 1)) })
        XCTAssertEqual(names, [chrome + "Profile 2/History", chrome + "Profile 2/History-journal", chrome + "Profile 2/Network/Cookies", chrome + "Profile 2/Sessions",
                               "Library/Application Support/Firefox/Profiles/x.default/cookies.sqlite", "Library/Application Support/Firefox/Profiles/x.default/cookies.sqlite-wal",
                               "Library/Application Support/Firefox/Profiles/x.default/formhistory.sqlite", "Library/Safari/History.db", ".zsh_history"])
    }
    func testPrivacyDataStaysWhileItsBrowserIsOpen() throws {
        let home = try fixture(), history = try write(home, "Library/Application Support/Google/Chrome/Default/History")
        let item = try XCTUnwrap(PrivacyData.find(home: home).first)
        XCTAssertThrowsError(try PrivacyData.remove(item, home: home, isRunning: { $0 == "com.google.Chrome" }))
        XCTAssertTrue(exists(history))
        try PrivacyData.remove(item, home: home, isRunning: { _ in false })
        XCTAssertFalse(exists(history))
    }
    func testADatabaseKeepsItsJournalWhenItCannotBeDeleted() throws {
        let home = try fixture(), history = try write(home, "Library/Application Support/Google/Chrome/Default/History")
        let journal = try write(home, "Library/Application Support/Google/Chrome/Default/History-wal")
        let item = try XCTUnwrap(PrivacyData.find(home: home).first)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: history.path)
        XCTAssertThrowsError(try PrivacyData.remove(item, home: home, isRunning: { _ in false }))
        XCTAssertTrue(exists(history)); XCTAssertTrue(exists(journal))
    }
    func testPrivacyRemovalDoesNotFollowARedirectedProfile() throws {
        let home = try fixture(), real = try write(home, "Elsewhere/History")
        let profile = home.appendingPathComponent("Library/Application Support/Google/Chrome/Default")
        try FileManager.default.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: profile, withDestinationURL: real.deletingLastPathComponent())
        for item in PrivacyData.find(home: home) { try? PrivacyData.remove(item, home: home, isRunning: { _ in false }) }
        XCTAssertTrue(exists(real))
    }

    // MARK: Wi-Fi
    func testSavedNetworksAreParsedAndHostileNamesStayQuoted() throws {
        let commands = Commands()
        commands.replies["/usr/sbin/networksetup -listallhardwareports"] = "\nHardware Port: Ethernet\nDevice: en5\n\nHardware Port: Wi-Fi\nDevice: en0\nEthernet Address: x\n"
        commands.replies["/usr/sbin/networksetup -listpreferredwirelessnetworks en0"] = "Preferred networks on en0:\n\tHome\n\tCafé Wi-Fi \n"
        let saved = try XCTUnwrap(try WiFiNetworks.saved(run: commands.run))
        XCTAssertEqual(saved.device, "en0"); XCTAssertEqual(saved.names, ["Home", "Café Wi-Fi "])
        let hostile = "a'; touch \"$(id)\" \\ `x`"
        // Same script that asks for administrator access, except that the command is printed, then read back by a real shell.
        let script = WiFiNetworks.removalArguments(device: "en0", names: ["Home", hostile]).map { $0 == "do shell script command with administrator privileges" ? "return command" : $0 }
        let command = try SystemCommand.output("/usr/bin/osascript", script, timeout: 15)
        let echoed = try SystemCommand.output("/bin/sh", ["-c", command.replacingOccurrences(of: "/usr/sbin/networksetup", with: "printf '%s\\n'")], timeout: 15)
        XCTAssertEqual(echoed.split(separator: "\n").map(String.init), ["-removepreferredwirelessnetwork", "en0", "Home", "-removepreferredwirelessnetwork", "en0", hostile])
    }

    // MARK: Security
    func testSecurityStatusSeparatesOffFromUnknown() {
        func checks(_ replies: [String: String]) -> [String: SecurityCheck.State] {
            let c = SecurityOverview.checks { tool, _ in
                guard let reply = replies[URL(fileURLWithPath: tool).lastPathComponent] else { throw CareError.unsafePath }
                return reply
            }
            return Dictionary(uniqueKeysWithValues: c.map { ($0.id, $0.state) })
        }
        let on = checks(["spctl": "assessments enabled", "csrutil": "System Integrity Protection status: enabled.", "socketfilterfw": "Firewall is enabled. (State = 1)", "fdesetup": "FileVault is On.", "profiles": "There are no configuration profiles installed for user 'x'"])
        for id in ["gatekeeper", "sip", "firewall", "filevault", "profiles"] { XCTAssertEqual(on[id], .good, id) }
        let off = checks(["spctl": "assessments disabled", "csrutil": "System Integrity Protection status: disabled.", "socketfilterfw": "Firewall is disabled. (State = 0)", "fdesetup": "FileVault is Off.", "profiles": "x[1] attribute: profileIdentifier: org.example"])
        for id in ["gatekeeper", "sip", "firewall", "filevault", "profiles"] { XCTAssertEqual(off[id], .attention, id) }
        let unknown = checks([:])
        for id in ["gatekeeper", "sip", "firewall", "filevault", "profiles"] { XCTAssertEqual(unknown[id], .unknown, id) }
        XCTAssertEqual(checks(["csrutil": "System Integrity Protection status: unknown (Custom Configuration)."])["sip"], .unknown)
    }
    func testSecurityReviewMatchesWholeNamesAndListsBroadExtensions() async throws {
        let home = try fixture()
        try write(home, "Library/LaunchAgents/com.genieo.agent.plist"); try write(home, "Downloads/MacKeeper.dmg")
        try write(home, "Downloads/famous-genieology.txt")
        let extensions = "Library/Application Support/Google/Chrome/Default/Extensions/"
        try write(home, extensions + "aaaa/1.0/manifest.json", #"{"name":"__MSG_appName__","default_locale":"en","host_permissions":["<all_urls>"]}"#)
        try write(home, extensions + "aaaa/1.0/_locales/en/messages.json", #"{"appname":{"message":"Reader"}}"#)
        try write(home, extensions + "bbbb/1.0/manifest.json", #"{"name":"Narrow","host_permissions":["https://example.com/*"]}"#)
        let report = try await Scanner().scan(.securityReview, root: home)
        XCTAssertEqual(Set(report.findings.map { URL(fileURLWithPath: $0.path).lastPathComponent }), ["com.genieo.agent.plist", "MacKeeper.dmg", "aaaa"])
        XCTAssertEqual(report.findings.filter(\.recoverable).map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["MacKeeper.dmg"], "Startup jobs and extensions are review only")
        XCTAssertTrue(report.findings.contains { $0.reason.contains("Reader") })
        XCTAssertTrue(report.warnings.contains { $0.contains("not a virus scan") })
    }

    // MARK: Updates
    func testVersionComparison() {
        for (old, new) in [("1.9", "1.10"), ("1.2", "1.2.1"), ("2.0", "10.0")] {
            XCTAssertTrue(AppUpdates.isOlder(old, new), "\(old) \(new)"); XCTAssertFalse(AppUpdates.isOlder(new, old), "\(new) \(old)")
        }
        XCTAssertFalse(AppUpdates.isOlder("1.2", "1.2.0"))
    }
    func testFeedIgnoresBetaChannelsAndVersionsThisMacCannotRun() throws {
        let feed = Data("""
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:version>300</sparkle:version><sparkle:shortVersionString>3.0</sparkle:shortVersionString><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion><enclosure url="x"/></item>
        <item><sparkle:channel>beta</sparkle:channel><sparkle:version>250</sparkle:version><sparkle:shortVersionString>2.5</sparkle:shortVersionString><enclosure url="x"/></item>
        <item><enclosure url="x" sparkle:version="240" sparkle:shortVersionString="2.4-beta2"/></item>
        <item><enclosure url="x" sparkle:version="200" sparkle:shortVersionString="2.0"/></item>
        </channel></rss>
        """.utf8)
        XCTAssertEqual(AppUpdates.newest(in: feed, installed: "1.0", build: "100", system: "14.0"), "2.0")
        XCTAssertNil(AppUpdates.newest(in: feed, installed: "2.0", build: "200", system: "14.0"))
        XCTAssertEqual(AppUpdates.newest(in: feed, installed: "1.0", build: nil, system: "14.0"), "2.0")
    }
    func testUpdateCheckContactsOnlyDeclaredSecureSourcesAndReportsWhatItCouldNotCheck() async throws {
        let folder = try fixture()
        func app(_ name: String, _ extra: [String: Any], store: Bool = false) throws {
            var info: [String: Any] = ["CFBundleIdentifier": "org.example.\(name)", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1"]
            info.merge(extra) { $1 }
            let contents = folder.appendingPathComponent("\(name).app/Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
            if store { try write(folder, "\(name).app/Contents/_MASReceipt/receipt") }
        }
        try app("store", [:], store: true); try app("feed", ["SUFeedURL": "https://example.com/feed.xml"])
        try app("insecure", ["SUFeedURL": "http://example.com/feed.xml"]); try app("offline", ["SUFeedURL": "https://offline.example/feed.xml"]); try app("plain", [:])
        let asked = Commands()
        let report = await AppUpdates.check(folders: [folder], brews: [], country: "ID") { url in
            _ = try asked.run(url.absoluteString, [])
            switch url.host {
            case "itunes.apple.com": return Data(#"{"results":[{"version":"2.0","trackId":42,"minimumOsVersion":"10.13"}]}"#.utf8)
            case "example.com": return Data(#"<rss><channel><item><enclosure url="x" sparkle:version="2" sparkle:shortVersionString="1.5"/></item></channel></rss>"#.utf8)
            default: throw URLError(.notConnectedToInternet)
            }
        }
        XCTAssertEqual(Set(asked.all.map { $0[0] }), ["https://itunes.apple.com/lookup?bundleId=org.example.store&entity=macSoftware&country=ID", "https://example.com/feed.xml", "https://offline.example/feed.xml"])
        XCTAssertEqual(report.updates.map(\.name), ["feed", "store"]); XCTAssertEqual(report.updates.map(\.latest), ["1.5", "2.0"])
        XCTAssertEqual(report.updates.last?.storePage?.absoluteString, "macappstore://apps.apple.com/app/id42")
        XCTAssertEqual(report.unsupported, ["insecure", "plain"]); XCTAssertEqual(report.failed, ["offline"])
    }
    func testHomebrewUpdatesAreParsedAndUnsafeNamesAreRefused() throws {
        let json = #"Warning: noise {}"# + "\n" + #"{"formulae":[],"casks":[{"name":"firefox","installed_versions":["1.0"],"current_version":"2.0"},{"name":"--evil","installed_versions":["1"],"current_version":"2"}]}"#
        let updates = AppUpdates.brewUpdates(json, brew: "/opt/homebrew/bin/brew")
        XCTAssertEqual(updates.map(\.name), ["firefox"]); XCTAssertEqual(updates.first?.current, "1.0")
    }

    // MARK: Maintenance
    func testMaintenanceRunsOnlyFixedCommands() throws {
        for action in MaintenanceAction.allCases {
            XCTAssertFalse(action.title.isEmpty); XCTAssertFalse(action.explanation.isEmpty)
            for command in action.commands(home: URL(fileURLWithPath: "/nowhere")) { XCTAssertTrue(command.tool.hasPrefix("/"), "\(action)") }
        }
        XCTAssertTrue(MaintenanceAction.cleanNPM.commands(home: URL(fileURLWithPath: "/nowhere")).allSatisfy { !$0.tool.hasPrefix("/nowhere") })
    }
    func testMaintenanceFindsNPMInstalledThroughNVM() throws {
        let home = try fixture()
        for version in ["v9.0.0", "v26.13.1"] {
            let npm = try write(home, ".nvm/versions/node/\(version)/bin/npm")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: npm.path)
        }
        XCTAssertEqual(MaintenanceAction.npm(home: home, shared: []), home.path + "/.nvm/versions/node/v26.13.1/bin/npm")
        XCTAssertNil(MaintenanceAction.npm(home: home.appendingPathComponent("none"), shared: []))
    }

    // MARK: Monitoring
    func testNetworkRateHandlesNormalAndRestartedCounters() {
        XCTAssertEqual(NetworkCounters(received: 3000, sent: 500).rate(since: NetworkCounters(received: 1000, sent: 100), seconds: 2).received, 1000)
        XCTAssertEqual(NetworkCounters(received: 10, sent: 10).rate(since: NetworkCounters(received: 1000, sent: 100), seconds: 2).received, 0)
        XCTAssertEqual(NetworkCounters(received: 10, sent: 10).rate(since: NetworkCounters(received: 0, sent: 0), seconds: 0).sent, 0)
    }
    func testHealthIssuesAndAlertSpacing() {
        func issues(free: Int64 = 500, cpu: [Double] = [10], memory: Double = 0.5, battery: BatteryState? = nil) -> [String] {
            HealthIssue.find(diskFree: free * 1_000_000_000, diskTotal: 1_000_000_000_000, memoryFraction: memory, recentCPU: cpu, battery: battery).map(\.id)
        }
        XCTAssertEqual(issues(), [])
        XCTAssertEqual(issues(free: 12), ["disk"]); XCTAssertEqual(issues(memory: 0.96), ["memory"])
        XCTAssertEqual(issues(cpu: [99]), [], "One busy moment is normal"); XCTAssertEqual(issues(cpu: [95, 96, 97]), ["cpu"])
        XCTAssertEqual(issues(battery: BatteryState(percent: 9, onBattery: true)), ["battery"]); XCTAssertEqual(issues(battery: BatteryState(percent: 9, onBattery: false)), [])
        let issue = HealthIssue(id: "disk", title: "t", detail: "d"), now = Date()
        XCTAssertEqual(HealthIssue.due([issue], lastSent: [:], now: now).count, 1)
        XCTAssertEqual(HealthIssue.due([issue], lastSent: ["disk": now.addingTimeInterval(-3600)], now: now).count, 0)
        XCTAssertEqual(HealthIssue.due([issue], lastSent: ["disk": now.addingTimeInterval(-7 * 3600)], now: now).count, 1)
    }
    func testProcessListAllowsQuittingOnlyYourOwnApps() throws {
        let text = "  10     0  5.0  2048 /System/Library/x/WindowServer\n  11   501 50.5 10240 /Applications/My App.app/Contents/MacOS/My App\n  12   501  1.0  1024 /System/Library/CoreServices/Finder.app/Contents/MacOS/Finder\nbad line\n  13   501  1.0  1024 /Applications/PulseCare.app/Contents/MacOS/PulseCare\n  14   502  1.0  1024 /Applications/Other User.app/Contents/MacOS/Other\n  15     0  1.0  1024 /Library/PrivilegedHelperTools/helper\n"
        let list = ProcessUsage.parse(text, user: 501, current: 13)
        XCTAssertEqual(list.map(\.pid), [10, 11, 12, 13, 14, 15]); XCTAssertEqual(list[1].name, "My App"); XCTAssertEqual(list[1].memoryBytes, 10240 * 1024)
        XCTAssertEqual(list.filter(\.canQuit).map(\.pid), [11])
    }
    func testAProgramStartedThroughALinkCanStillBeQuit() throws {
        let link = try fixture().appendingPathComponent("linked-sleep")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/bin/sleep"))
        let sleeper = Process(); sleeper.executableURL = link; sleeper.arguments = ["30"]
        try sleeper.run(); defer { sleeper.terminate() }
        XCTAssertTrue(ProcessUsage(pid: sleeper.processIdentifier, path: link.path, cpu: 0, memoryBytes: 0, canQuit: true).isSameProgram)
    }
    func testQuitRefusesAReusedProcessNumber() throws {
        let sleeper = Process(); sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep"); sleeper.arguments = ["30"]
        try sleeper.run(); defer { sleeper.terminate() }
        func usage(_ path: String) -> ProcessUsage { ProcessUsage(pid: sleeper.processIdentifier, path: path, cpu: 0, memoryBytes: 0, canQuit: true) }
        XCTAssertThrowsError(try usage("/Applications/Other.app/Contents/MacOS/Other").signal(force: false))
        XCTAssertTrue(sleeper.isRunning)
        try usage("/bin/sleep").signal(force: false); sleeper.waitUntilExit()
        XCTAssertFalse(sleeper.isRunning)
    }
}
