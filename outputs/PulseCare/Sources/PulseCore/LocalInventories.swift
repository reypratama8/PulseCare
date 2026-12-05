import Foundation

extension Scanner {
    static func readPlist(_ url: URL) throws -> [String: Any] {
        let snapshot = try FileSnapshot.capture(url)
        guard !snapshot.directory, !snapshot.dataless, snapshot.bytes <= 1_048_576 else { throw CareError.unsafePath }
        let handle = try openVerified(snapshot)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 1_048_577) ?? Data()
        try verify(handle, snapshot)
        guard data.count == snapshot.bytes,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { throw CareError.unsafePath }
        return plist
    }

    static func bundleMetadata(_ url: URL) throws -> String {
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        guard FileManager.default.fileExists(atPath: infoURL.path) else { return "Bundle metadata unavailable" }
        let info = try readPlist(infoURL)
        let identifier = info["CFBundleIdentifier"] as? String ?? "Unknown identifier"
        let version = info["CFBundleShortVersionString"] as? String ?? "Unknown version"
        return "\(identifier) • \(version)"
    }

    static func backupMetadata(_ url: URL) throws -> String {
        let infoURL = url.appendingPathComponent("Info.plist")
        guard FileManager.default.fileExists(atPath: infoURL.path) else { return "Backup folder without readable Info.plist. Review its contents before making changes." }
        let info = try readPlist(infoURL)
        let name = info["Device Name"] as? String ?? "Unknown device"
        let product = info["Product Type"] as? String ?? "Unknown product"
        let version = info["Product Version"] as? String ?? "Unknown OS"
        let date = (info["Last Backup Date"] as? Date)?.formatted() ?? "Unknown backup date"
        return "\(name) • \(product) • iOS \(version) • \(date). Backup completeness is unverified."
    }

    public func trashInventory(home: URL, limits: ScanLimits) async throws -> ScanReport {
        let root = URL(fileURLWithPath: try canonicalPath(home.path))
        let trash = root.appendingPathComponent(".Trash")
        guard FileManager.default.fileExists(atPath: trash.path) else {
            return ScanReport(kind: .trash, root: root.path, findings: [], examined: 0, skipped: 0,
                              elapsed: 0, partial: false, warnings: ["The user Trash folder was not found."],
                              totalLogicalBytes: 0, totalAllocatedBytes: 0)
        }
        let resolved = try canonicalPath(trash.path)
        guard resolved == trash.path else { throw CareError.unsafePath }
        let report = try await scan(.space, root: trash, limits: limits)
        let findings = report.findings.map {
            Finding(snapshot: $0.snapshot, category: "Trash item", reason: "\(displayBytes($0.bytes)) logical • \(displayBytes($0.measuredAllocated ?? 0)) allocated. Review in Finder's Trash.",
                    recoverable: false, measuredBytes: $0.bytes, measuredAllocated: $0.measuredAllocated)
        }
        return ScanReport(kind: .trash, root: root.path, findings: findings, examined: report.examined,
                          skipped: report.skipped, elapsed: report.elapsed, partial: report.partial,
                          warnings: report.warnings, totalLogicalBytes: report.totalLogicalBytes,
                          totalAllocatedBytes: report.totalAllocatedBytes)
    }

    public func documentVersions(root: URL) async throws -> ScanReport {
        try Task.checkCancellation()
        let started = Date()
        let snapshot = try FileSnapshot.capture(root)
        guard !snapshot.directory, !snapshot.dataless else { throw CareError.unsafePath }
        let versions = NSFileVersion.otherVersionsOfItem(at: root) ?? []
        var findings: [Finding] = []
        var skipped = 0
        var seen = Set<String>()
        for version in versions.prefix(5000) {
            try Task.checkCancellation()
            guard let stored = try? FileSnapshot.capture(version.url), !stored.directory,
                  !stored.dataless, seen.insert(stored.path).inserted else { skipped += 1; continue }
            let date = version.modificationDate?.formatted() ?? "Unknown date"
            findings.append(Finding(snapshot: stored, category: "Saved document version", reason: "\(date) • \(version.localizedName ?? root.lastPathComponent)", recoverable: false))
        }
        return ScanReport(kind: .documentVersions, root: snapshot.path, findings: findings,
                          examined: min(versions.count, 5000), skipped: skipped,
                          elapsed: Date().timeIntervalSince(started), partial: versions.count > 5000,
                          warnings: ["Saved versions reported by macOS for the selected document. Open the document's Revert To menu to restore a version."],
                          totalLogicalBytes: findings.reduce(0) { $0 + $1.bytes },
                          totalAllocatedBytes: findings.reduce(0) { $0 + $1.snapshot.allocated })
    }
}

public enum SnapshotInventory {
    public static func capture() throws -> [String] {
        parse(try SystemCommand.output("/usr/bin/tmutil", ["listlocalsnapshots", "/"], timeout: 15))
    }

    public static func parse(_ output: String) -> [String] {
        let names = output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return Array(Set(names.filter { $0.hasPrefix("com.apple.TimeMachine.") && !$0.contains(" ") })).sorted()
    }
}
