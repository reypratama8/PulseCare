import Foundation
import Darwin

public enum ScanKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case firmware, xcodeArchives, simulatorDevices, xcodeDeviceSupport, sharedLaunchJobs
    case deepCaches, chatAttachments, systemCaches, applicationUsage, documentVersions, languages, universalBinaries, legacyBinaries, systemLogs, deletedUsers, slackDownloads, preferences, cleanup, largeFiles, oldFiles, duplicates, similarImages, space, applications, appResources, appLeftovers, appIntegrity, externalTrash, privacy, startup, periodicJobs, cloud, aiModels, mailAttachments, installers, downloads, backups, trash, plugins, security
    public var id: String { rawValue }
}
public struct ScanLimits: Sendable {
    public var maxFiles: Int
    public var maxResults: Int
    public var largeBytes: Int64
    public var maxSeconds: Double
    public init(maxFiles: Int = 100_000, maxResults: Int = 5_000, largeBytes: Int64 = 100 * 1024 * 1024, maxSeconds: Double = 120) {
        self.maxFiles = max(1, maxFiles); self.maxResults = max(1, maxResults)
        self.largeBytes = max(0, largeBytes); self.maxSeconds = max(0.01, maxSeconds)
    }
}
public struct FileSnapshot: Codable, Sendable, Equatable {
    public let path: String
    public let device: UInt64
    public let inode: UInt64
    public let bytes: Int64
    public let allocated: Int64
    public let modifiedSeconds: Int64
    public let modifiedNanos: Int64
    public let changedSeconds: Int64
    public let changedNanos: Int64
    public let directory: Bool
    public let dataless: Bool
    public static func capture(_ url: URL) throws -> FileSnapshot {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (info.st_mode & S_IFMT) == S_IFREG || (info.st_mode & S_IFMT) == S_IFDIR else { throw CareError.unsafePath }
        let parent = try canonicalPath(url.deletingLastPathComponent().path)
        return from(info, path: parent + "/" + url.lastPathComponent)
    }
    static func from(_ s: stat, path: String) -> FileSnapshot {
        FileSnapshot(path: path, device: UInt64(s.st_dev), inode: s.st_ino, bytes: s.st_size,
                     allocated: Int64(s.st_blocks) * 512, modifiedSeconds: Int64(s.st_mtimespec.tv_sec),
                     modifiedNanos: Int64(s.st_mtimespec.tv_nsec), changedSeconds: Int64(s.st_ctimespec.tv_sec),
                     changedNanos: Int64(s.st_ctimespec.tv_nsec), directory: (s.st_mode & S_IFMT) == S_IFDIR, dataless: s.st_flags & UInt32(SF_DATALESS) != 0)
    }
}
public struct Finding: Identifiable, Codable, Sendable {
    public var id: String { snapshot.path }
    public let snapshot: FileSnapshot
    public let category: String
    public let reason: String
    public let recoverable: Bool
    public let group: String?
    public let measuredBytes: Int64?
    public let measuredAllocated: Int64?
    public var path: String { snapshot.path }
    public var bytes: Int64 { measuredBytes ?? snapshot.bytes }
    public init(snapshot: FileSnapshot, category: String, reason: String, recoverable: Bool = true, group: String? = nil, measuredBytes: Int64? = nil, measuredAllocated: Int64? = nil) {
        self.snapshot = snapshot; self.category = category; self.reason = reason
        self.recoverable = recoverable; self.group = group
        self.measuredBytes = measuredBytes; self.measuredAllocated = measuredAllocated
    }
}
public struct ScanReport: Codable, Sendable {
    public let kind: ScanKind
    public let root: String
    public let findings: [Finding]
    public let examined: Int
    public let skipped: Int
    public let elapsed: Double
    public let partial: Bool
    public let warnings: [String]
    public let totalLogicalBytes: Int64
    public let totalAllocatedBytes: Int64
    public func removingFindings(withIDs ids: Set<String>) -> ScanReport {
        ScanReport(kind: kind, root: root, findings: findings.filter { !ids.contains($0.id) },
                   examined: examined, skipped: skipped, elapsed: elapsed, partial: partial,
                   warnings: warnings, totalLogicalBytes: totalLogicalBytes, totalAllocatedBytes: totalAllocatedBytes)
    }
    public var candidateBytes: Int64 { findings.reduce(0) { $0 + $1.bytes } }
}
public enum CareError: LocalizedError {
    case unsafePath, changed, outOfScope, destinationExists, journalFailure, crossVolume
    public var errorDescription: String? { switch self {
    case .unsafePath: return "Refused a symlink, special file, protected path, or unsafe folder."
    case .changed: return "The file changed since the scan. Scan again."
    case .outOfScope: return "The file is outside the explicitly scanned roots."
    case .destinationExists: return "The destination exists. No file was overwritten."
    case .journalFailure: return "Recovery journal could not be saved. No move was attempted."
    case .crossVolume: return "Recovery requires the source and recovery folder on the same volume."
    } }
}
public func displayBytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }

func canonicalPath(_ path: String) throws -> String {
    guard let resolved = realpath(path, nil) else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { free(resolved) }
    return String(cString: resolved)
}
