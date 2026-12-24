import Foundation

/// Generated folders inside code projects, and finished git worktrees.
public enum ProjectFolders {
    private static let needsProjectFile: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"], ".nuxt": ["package.json"], ".turbo": ["package.json"],
        ".svelte-kit": ["package.json"], ".angular": ["package.json"], ".parcel-cache": ["package.json"],
        "target": ["Cargo.toml", "pom.xml"], ".build": ["Package.swift"], "Pods": ["Podfile"],
        "build": ["pubspec.yaml"], ".dart_tool": ["pubspec.yaml"]
    ]
    private static let selfExplaining: Set<String> = ["__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".tox"]
    private static let virtualEnvironments: Set<String> = [".venv", "venv"]

    private static func isNamedLikeOne(_ name: String) -> Bool {
        needsProjectFile[name] != nil || selfExplaining.contains(name) || virtualEnvironments.contains(name)
    }
    private static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    static func isBuildFolder(_ url: URL) -> Bool {
        let name = url.lastPathComponent, parent = url.deletingLastPathComponent().path
        if selfExplaining.contains(name) { return true }
        if virtualEnvironments.contains(name) { return exists(url.path + "/pyvenv.cfg") }
        // A folder with its own project file is source code that happens to share the name.
        if ["target", "build", ".build", "Pods"].contains(name), ["Cargo.toml", "package.json", "pubspec.yaml", "Package.swift"].contains(where: { exists(url.path + "/" + $0) }) { return false }
        return needsProjectFile[name]?.contains { exists(parent + "/" + $0) } ?? false
    }
    /// The folder a linked worktree keeps its git data in.
    private static func worktreeData(_ url: URL) -> String? {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path + "/.git", isDirectory: &directory), !directory.boolValue,
              let text = try? String(contentsOfFile: url.path + "/.git", encoding: .utf8), text.hasPrefix("gitdir:") else { return nil }
        let raw = text.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
        let data = URL(fileURLWithPath: raw, relativeTo: url).standardizedFileURL
        guard data.deletingLastPathComponent().lastPathComponent == "worktrees", exists(data.path) else { return nil }
        return data.path
    }
    private static func git(_ folder: String, _ arguments: [String]) -> String? {
        // Keeps a repository's file watcher and hooks from running during a scan.
        try? SystemCommand.output("/usr/bin/git", ["-C", folder, "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + arguments, timeout: 20)
    }
    /// Why a worktree has to stay, or nil when nothing in it would be lost.
    private static func unfinishedWork(_ url: URL, data: String) -> String? {
        if exists(data + "/locked") { return "It is locked." }
        guard git(url.path, ["symbolic-ref", "-q", "HEAD"]) != nil else { return "It is not on a branch, so its commits could be lost." }
        guard let status = git(url.path, ["status", "--porcelain", "--untracked-files=normal"]) else { return "Git could not check it." }
        return status.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "It has uncommitted changes."
    }
    private static func holdsTrackedFiles(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent()
        while !exists(folder.path + "/.git") {
            if folder.path == "/" { return false }
            folder.deleteLastPathComponent()
        }
        guard let tracked = git(url.deletingLastPathComponent().path, ["ls-files", "--", url.lastPathComponent]) else { return true }
        return !tracked.isEmpty
    }
    /// Checked again right before anything moves.
    static func mayMove(_ url: URL) -> Bool {
        if let data = worktreeData(url) { return unfinishedWork(url, data: data) == nil }
        return isBuildFolder(url) && !holdsTrackedFiles(url)
    }

    static func scan(root: URL, limits: ScanLimits) throws -> ScanReport {
        let started = Date(), root = try canonicalPath(root.path), deadline = started.addingTimeInterval(limits.maxSeconds)
        var findings: [Finding] = [], examined = 0, skipped = 0, partial = false
        func add(_ url: URL, _ category: String, _ reason: String, _ movable: Bool) throws {
            let snapshot = try FileSnapshot.capture(url)
            let age = max(0, Int((Date().timeIntervalSince1970 - Double(snapshot.modifiedSeconds)) / 86_400))
            findings.append(try Scanner.measured(Finding(snapshot: snapshot, category: category, reason: "Changed \(age) days ago. \(reason)", recoverable: movable), deadline: deadline))
        }
        let jobs = StartupJobs.paths(homes: Array(Set([root, FileManager.default.homeDirectoryForCurrentUser.path])))
        var pending = [(URL(fileURLWithPath: root), 0)]
        while let (folder, depth) = pending.popLast() {
            try Task.checkCancellation()
            if examined >= limits.maxFiles || Date() >= deadline { partial = true; break }
            ScanProgress.send("Looking for project folders", done: examined)
            guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]) else { skipped += 1; continue }
            for child in children {
                examined += 1
                let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey])
                guard values?.isDirectory == true, values?.isSymbolicLink != true, values?.isPackage != true else { continue }
                let name = child.lastPathComponent, url = URL(fileURLWithPath: folder.path + "/" + name)
                if isNamedLikeOne(name) {
                    guard isBuildFolder(url) else { continue }
                    let used = jobs.contains { $0.hasPrefix(folder.path + "/") || $0 == folder.path }
                    let problem = used ? "A startup job runs from this project, so it stays." : holdsTrackedFiles(url) ? "Holds files that git tracks, so it stays." : nil
                    try add(url, name, problem ?? "Rebuilt by the project's own tools.", problem == nil)
                    continue
                }
                // Hidden and Library folders hold installed tools and extensions, not your projects.
                if folder.lastPathComponent == ".claude" && name != "worktrees" { continue }
                if name.hasPrefix(".") && ![".claude", ".worktrees"].contains(name) { continue }
                if depth == 0 && ["Library", "Applications"].contains(name) { continue }
                // Walking a synced folder can download it, and removing from it removes it everywhere.
                var info = stat()
                if ["Dropbox", "Google Drive", "Box", "MEGA", "Nextcloud"].contains(name) || name.hasPrefix("OneDrive")
                    || lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0 { continue }
                if let data = worktreeData(url) {
                    let problem = unfinishedWork(url, data: data)
                    try add(url, "Git worktree", problem ?? "No uncommitted changes. Its commits stay in the main repository.", problem == nil)
                    if problem == nil { continue }
                }
                if depth < 8 { pending.append((url, depth + 1)) }
            }
        }
        findings.sort { $0.bytes > $1.bytes }
        return ScanReport(kind: .projects, root: root, findings: findings, examined: examined, skipped: skipped,
                          elapsed: Date().timeIntervalSince(started), partial: partial,
                          warnings: partial ? ["A time or file budget was reached. Choose a narrower folder."] : [],
                          totalLogicalBytes: findings.reduce(0) { $0 + $1.bytes },
                          totalAllocatedBytes: findings.reduce(0) { $0 + ($1.measuredAllocated ?? 0) })
    }
}
