import Foundation
import Darwin

public struct PrivacyItem: Identifiable, Sendable {
    public var id: String { owner + "|" + title }
    public let owner: String
    /// The app that must be closed first.
    public let bundleID: String?
    public let title: String
    public let detail: String
    /// Each database comes before its journals. The order matters when deleting.
    public let files: [String]
    public let bytes: Int64
}

public enum PrivacyData {
    /// Items left out on purpose: passwords, autofill, bookmarks, and Firefox history, which shares a file with bookmarks.
    public static func find(home: URL, measure: Bool = true) -> [PrivacyItem] {
        let fm = FileManager.default, library = home.appendingPathComponent("Library")
        var items: [PrivacyItem] = []
        func add(_ owner: String, _ bundle: String?, _ title: String, _ detail: String, _ folder: URL, databases: [String] = [], files: [String] = []) {
            let names = databases.flatMap { [$0, $0 + "-journal", $0 + "-wal", $0 + "-shm"] } + files
            let found = names.map { folder.appendingPathComponent($0) }.filter { url in
                var info = stat(); return lstat(url.path, &info) == 0 && [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT)
            }
            guard !found.isEmpty else { return }
            items.append(PrivacyItem(owner: owner, bundleID: bundle, title: title, detail: detail, files: found.map(\.path), bytes: measure ? found.reduce(0) { $0 + size($1) } : 0))
        }
        let signOut = "Signs you out of every website in this profile."
        add("Safari", "com.apple.Safari", "Browsing history", "Websites you visited and the last open windows.", library.appendingPathComponent("Safari"), databases: ["History.db"], files: ["LastSession.plist"])
        add("Safari", "com.apple.Safari", "Download list", "Names of downloaded files. The files stay.", library.appendingPathComponent("Safari"), files: ["Downloads.plist"])
        add("Safari", "com.apple.Safari", "Cookies", "Signs you out of every website.", library, files: ["Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies", "Cookies/Cookies.binarycookies"])

        for (name, bundle, path) in [("Chrome", "com.google.Chrome", "Google/Chrome"), ("Edge", "com.microsoft.edgemac", "Microsoft Edge"), ("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
                                     ("Arc", "company.thebrowser.Browser", "Arc/User Data"), ("Opera", "com.operasoftware.Opera", "com.operasoftware.Opera")] {
            let root = library.appendingPathComponent("Application Support/" + path)
            let profiles = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted()
            for profile in profiles {
                let owner = "\(name) • \(profile)", folder = root.appendingPathComponent(profile)
                add(owner, bundle, "Browsing history and download list", "Websites you visited. Downloaded files stay. History synced to your account is not removed.", folder, databases: ["History"], files: ["Visited Links", "Top Sites", "Top Sites-journal", "Shortcuts", "Shortcuts-journal"])
                add(owner, bundle, "Cookies", signOut, folder, databases: ["Cookies", "Network/Cookies"])
                add(owner, bundle, "Last open tabs", "The browser can no longer reopen the tabs from its last session.", folder, files: ["Sessions", "Current Session", "Last Session", "Current Tabs", "Last Tabs"])
            }
        }
        let firefox = library.appendingPathComponent("Application Support/Firefox/Profiles")
        for profile in ((try? fm.contentsOfDirectory(atPath: firefox.path)) ?? []).sorted() {
            let owner = "Firefox • \(profile)", folder = firefox.appendingPathComponent(profile)
            add(owner, "org.mozilla.firefox", "Cookies", signOut, folder, databases: ["cookies.sqlite"])
            add(owner, "org.mozilla.firefox", "Form entries", "Text you typed into forms and searches. Saved passwords stay.", folder, databases: ["formhistory.sqlite"])
        }
        let shared = library.appendingPathComponent("Application Support/com.apple.sharedfilelist"), recent = "com.apple.LSSharedFileList.ApplicationRecentDocuments"
        let lists = ((try? fm.contentsOfDirectory(atPath: shared.path)) ?? []).filter { $0.contains("Recent") && $0 != recent }.sorted()
            + ((try? fm.contentsOfDirectory(atPath: shared.appendingPathComponent(recent).path)) ?? []).sorted().map { recent + "/" + $0 }
        add("macOS", nil, "Recent items", "Lists of recently opened documents, apps and servers. Log out and in to refresh the Apple menu.", shared, files: lists)
        add("macOS", nil, "Terminal history", "Commands you typed. Close Terminal windows first, or they save their history again.", home, files: [".zsh_history", ".bash_history", ".zsh_sessions"])
        add("macOS", nil, "Quick Look history", "Stored file previews.", library.appendingPathComponent("Application Support"), files: ["Quick Look"])
        return items
    }
    private static func size(_ url: URL) -> Int64 {
        guard let s = try? FileSnapshot.capture(url) else { return 0 }
        guard s.directory else { return s.bytes }
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey])?.prefix(20_000).compactMap { $0 as? URL } ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
    /// Deletes permanently: browsing traces kept in Trash would still be readable.
    public static func remove(_ item: PrivacyItem, home: URL, isRunning: (String) -> Bool) throws {
        if let bundle = item.bundleID, isRunning(bundle) { throw ActionError("\(item.owner): quit the browser first.") }
        // Only files this list would offer again can be deleted.
        let allowed = Set(find(home: home, measure: false).first { $0.id == item.id }?.files ?? [])
        for file in item.files where allowed.contains(file) {
            let url = URL(fileURLWithPath: file)
            close(try RecoveryStore.openDirectory(try canonicalHome(home, parent: url.deletingLastPathComponent().path)))
            // Stops at the first failure. Deleting the journal of a database that stayed would damage it.
            do { try FileManager.default.removeItem(atPath: file) }
            catch { throw ActionError("\(item.owner), \(item.title): \(error.localizedDescription)") }
        }
    }
    /// Resolves links above the home folder only, so a link inside it is still refused.
    private static func canonicalHome(_ home: URL, parent: String) throws -> String {
        guard parent == home.path || parent.hasPrefix(home.path + "/") else { throw CareError.outOfScope }
        return try canonicalPath(home.path) + parent.dropFirst(home.path.count)
    }
}

public enum WiFiNetworks {
    public static func saved(run: CommandRunner) throws -> (device: String, names: [String])? {
        let lines = try run("/usr/sbin/networksetup", ["-listallhardwareports"]).components(separatedBy: "\n")
        guard let port = lines.firstIndex(where: { $0 == "Hardware Port: Wi-Fi" || $0 == "Hardware Port: AirPort" }), lines.indices.contains(port + 1), lines[port + 1].hasPrefix("Device: ") else { return nil }
        let device = String(lines[port + 1].dropFirst("Device: ".count))
        // Names are indented by one tab. Spaces can be part of the name.
        let names = try run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", device]).components(separatedBy: "\n").filter { $0.hasPrefix("\t") }.map { String($0.dropFirst()) }
        return (device, names)
    }
    /// Names travel as arguments and AppleScript quotes them, so a network name can never run as a command.
    static func removalArguments(device: String, names: [String]) -> [String] {
        ["on run argv", "set command to \"\"", "repeat with i from 2 to count argv",
         "set command to command & \"/usr/sbin/networksetup -removepreferredwirelessnetwork \" & quoted form of item 1 of argv & \" \" & quoted form of item i of argv & \"; \"",
         "end repeat", "do shell script command with administrator privileges", "end run"].flatMap { ["-e", $0] } + [device] + names
    }
    /// Returns the networks that are still saved afterwards.
    public static func forget(_ names: [String]) throws -> [String] {
        guard let before = try saved(run: SystemCommand.run) else { throw ActionError("No Wi-Fi hardware was found.") }
        let chosen = names.filter(before.names.contains)
        guard !chosen.isEmpty else { return [] }
        _ = try SystemCommand.output("/usr/bin/osascript", removalArguments(device: before.device, names: chosen), timeout: 300)
        let after = try saved(run: SystemCommand.run)?.names ?? []
        return chosen.filter(after.contains)
    }
}
