import Foundation
import Darwin

// The rules here follow failures other cleaners have recorded (Mole's docs/incidents.md). The code is PulseCare's own.

/// Folders under ~/Library/Caches that hold installed software or downloaded data, where removing some files breaks the rest.
enum KeptCaches {
    private static let owners: Set<String> = ["Cypress", "camoufox", "Coursier", "pdm", "Buzz", "org.Zellij-Contributors.Zellij", "docker-secrets-engine"]

    static func reason(_ path: String) -> String? {
        let parts = path.components(separatedBy: "/Library/Caches/")
        guard parts.count > 1, let folder = parts[1].split(separator: "/").first.map(String.init) else { return nil }
        if DevCaches.roots.contains(where: { $0.path == "Library/Caches/\(folder)" }) {
            return "Part of a developer cache. Move the whole folder from Developer caches instead."
        }
        return owners.contains(folder) ? "\(folder) keeps installed software or downloaded data here, so it is listed for review only." : nil
    }
}

/// Caches must not be moved while their app is using them.
public enum RunningApps {
    private static let vendorFolders = [
        "Google": "com.google.Chrome", "BraveSoftware": "com.brave.Browser", "Microsoft Edge": "com.microsoft.edgemac",
        "Firefox": "org.mozilla.firefox", "Code": "com.microsoft.VSCode", "Slack": "com.tinyspeck.slackmacgap", "discord": "com.hnc.Discord"
    ]
    /// The name of the running app whose cache this is, or nil.
    public static func owner(of path: String, running: [(id: String, name: String)]) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        var folder: String?
        // A sandboxed app's files sit under its container, which is named after the app.
        if let index = parts.firstIndex(of: "Containers"), index + 1 < parts.count, parts.contains("Caches") { folder = parts[index + 1] }
        else if let index = parts.firstIndex(of: "Caches"), index + 1 < parts.count { folder = parts[index + 1] }
        else if let index = parts.firstIndex(of: "Application Support"), index + 1 < parts.count,
                parts.contains(where: { ["Cache", "Code Cache", "GPUCache"].contains($0) }) { folder = parts[index + 1] }
        guard let folder else { return nil }
        return running.first { app in
            folder.caseInsensitiveCompare(app.name) == .orderedSame || folder == app.id || folder.hasPrefix(app.id + ".")
                || vendorFolders[folder] == app.id
        }?.name
    }
}

/// Whether any of your processes has something open inside a folder.
public enum OpenFiles {
    /// Returns the process name, or nil when nothing uses the folder. Throws when that cannot be checked.
    public static func holder(of folder: String) throws -> String? {
        let output = try SystemCommand.output("/usr/sbin/lsof", ["-n", "-P", "-w", "-F", "cn", "-u", String(getuid())], timeout: 60, mergeErrors: false, limit: 64 * 1_048_576)
        var command = "A process"
        // The command comes before its files; output past the size limit is not trusted.
        guard !output.hasSuffix("Output truncated at 1 MiB.") else { throw ActionError("Too many open files to check what is using this folder.") }
        for line in output.split(separator: "\n") {
            if line.hasPrefix("c") { command = String(line.dropFirst()) }
            else if line.hasPrefix("n") {
                let path = line.dropFirst()
                if path == folder || path.hasPrefix(folder + "/") { return command }
            }
        }
        return nil
    }
}

/// Startup jobs run code that no open file shows until they start.
enum StartupJobs {
    static func paths(homes: [String]) -> [String] {
        homes.flatMap { home -> [String] in
            let folder = URL(fileURLWithPath: home + "/Library/LaunchAgents")
            let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return files.flatMap { url -> [String] in
                guard let job = try? Scanner.readPlist(url) else { return [] }
                return (job["ProgramArguments"] as? [String] ?? []) + [job["Program"] as? String, job["WorkingDirectory"] as? String].compactMap { $0 }
            }
        }
    }
}
