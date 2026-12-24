import Foundation

public enum MaintenanceAction: String, CaseIterable, Identifiable, Sendable {
    case verifyDisk, flushDNS, reindexSpotlight, freeMemory, repairOpenWith, resetQuickLook, clearFontCache, thinSnapshots, cleanHomebrew, cleanNPM, removeOldSimulators, pruneDocker
    public struct Command: Sendable { public let tool: String, arguments: [String]; public var environment: [String: String]? = nil }
    public var id: String { rawValue }
    public var title: String { switch self {
    case .verifyDisk: return "Verify startup disk"
    case .flushDNS: return "Flush DNS cache"
    case .reindexSpotlight: return "Rebuild Spotlight index"
    case .freeMemory: return "Free inactive memory"
    case .repairOpenWith: return "Repair the Open With menu"
    case .resetQuickLook: return "Reset Quick Look"
    case .clearFontCache: return "Clear font caches"
    case .thinSnapshots: return "Delete local Time Machine snapshots"
    case .cleanHomebrew: return "Clean up Homebrew"
    case .cleanNPM: return "Clear the npm cache"
    case .removeOldSimulators: return "Delete unavailable simulators"
    case .pruneDocker: return "Clean up Docker"
    } }
    public var explanation: String { switch self {
    case .verifyDisk: return "Runs read-only disk verification. No repair or removal is performed."
    case .flushDNS: return "Clears resolver caches. macOS will ask for administrator authorization."
    case .reindexSpotlight: return "Rebuilds the startup volume's Spotlight index. Indexing can use substantial CPU for hours. macOS will ask for administrator authorization."
    case .freeMemory: return "Drops cached files from memory. macOS does this by itself when needed, and the Mac can feel slower for a moment afterwards. Asks for an administrator password."
    case .repairOpenWith: return "Removes outdated entries. Helps when Open With shows apps that are gone."
    case .resetQuickLook: return "Reloads the preview tools and clears stored thumbnails. macOS creates them again when needed."
    case .clearFontCache: return "Clears your font caches, which helps when fonts look wrong. It can also reset fonts you turned off and collections in Font Book. Log out and in afterwards."
    case .thinSnapshots: return "Permanently deletes local snapshots to free space. You can no longer restore files from them. Backups on your Time Machine disk stay. Asks for an administrator password."
    case .cleanHomebrew: return "Permanently deletes old versions and downloads kept by Homebrew. Installed packages stay."
    case .cleanNPM: return "Permanently deletes npm's downloaded packages. npm downloads them again when needed."
    case .removeOldSimulators: return "Permanently deletes simulators that your Xcode version no longer supports, with the apps and data inside them."
    case .pruneDocker: return "Permanently deletes stopped containers, unused networks, untagged images and the build cache. Data stored only in a stopped container is lost. Volumes stay."
    } }
    /// Fixed commands only. An empty list means the tool is not installed.
    public func commands(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Command] {
        func admin(_ command: String) -> [Command] { [Command(tool: "/usr/bin/osascript", arguments: ["-e", "do shell script \"\(command)\" with administrator privileges"])] }
        switch self {
        case .verifyDisk: return [Command(tool: "/usr/sbin/diskutil", arguments: ["verifyVolume", "/"])]
        case .flushDNS: return admin("/usr/bin/dscacheutil -flushcache && /usr/bin/killall -HUP mDNSResponder")
        case .reindexSpotlight: return admin("/usr/bin/mdutil -E /")
        case .freeMemory: return admin("/usr/sbin/purge")
        case .thinSnapshots: return admin("/usr/bin/tmutil thinlocalsnapshots / 999999999999 4")
        case .repairOpenWith:
            let tool = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            // No "-r": registering every app again makes running VPN extensions look reinstalled.
            return [Command(tool: tool, arguments: ["-gc"])]
        case .resetQuickLook: return [Command(tool: "/usr/bin/qlmanage", arguments: ["-r"]), Command(tool: "/usr/bin/qlmanage", arguments: ["-r", "cache"])]
        case .clearFontCache: return [Command(tool: "/usr/bin/atsutil", arguments: ["databases", "-removeUser"])]
        case .cleanHomebrew: return AppUpdates.installedBrews.map { Command(tool: $0, arguments: ["cleanup", "-s", "--prune=all"]) }
        case .cleanNPM:
            // npm is a script that needs the node program next to it.
            return Self.npm(home: home).map { [Command(tool: $0, arguments: ["cache", "clean", "--force"], environment: ["PATH": URL(fileURLWithPath: $0).deletingLastPathComponent().path + ":/usr/bin:/bin"])] } ?? []
        case .removeOldSimulators: return FileManager.default.fileExists(atPath: "/Applications/Xcode.app") ? [Command(tool: "/usr/bin/xcrun", arguments: ["simctl", "delete", "unavailable"])] : []
        case .pruneDocker:
            let tool = ["/usr/local/bin/docker", "/opt/homebrew/bin/docker", home.path + "/.docker/bin/docker", home.path + "/.orbstack/bin/docker"].first { FileManager.default.isExecutableFile(atPath: $0) }
            return tool.map { [Command(tool: $0, arguments: ["system", "prune", "-f"])] } ?? []
        }
    }
    static func npm(home: URL, shared: [String] = ["/opt/homebrew/bin/npm", "/usr/local/bin/npm"]) -> String? {
        let versions = home.path + "/.nvm/versions/node"
        let nvm = ((try? FileManager.default.contentsOfDirectory(atPath: versions)) ?? []).sorted { AppUpdates.isOlder($1, $0) }.map { "\(versions)/\($0)/bin/npm" }
        return (nvm + [home.path + "/.volta/bin/npm"] + shared).first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public func run() async throws -> String {
        let commands = commands(), name = title
        guard !commands.isEmpty else { throw ActionError("\(name): the tool is not installed.") }
        return try await Task.detached(priority: .utility) {
            try commands.map { try SystemCommand.output($0.tool, $0.arguments, timeout: 900, environment: $0.environment) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
