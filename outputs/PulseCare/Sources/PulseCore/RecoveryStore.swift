import Foundation
import Darwin

public struct RecoveryEntry: Identifiable, Codable, Sendable {
    public let id: String
    public let original: FileSnapshot
    public let created: Date
}

/// Where one cleanup's files came from. Finder's own Put Back record is not reliably written for moves made by apps.
public struct TrashRecord: Identifiable, Codable, Sendable {
    public struct Item: Codable, Sendable {
        public let original: String
        public var trashed: String?
        /// Which file this was, so Put Back never restores something else found under the same name.
        public var device: UInt64?
        public var inode: UInt64?
        public var canPutBack: Bool { trashed != nil && inode != nil }
        public mutating func remember(_ snapshot: FileSnapshot) { device = snapshot.device; inode = snapshot.inode }
    }
    public let id: String
    public let created: Date
    public var items: [Item]
    public init(originals: [String]) {
        id = UUID().uuidString; created = Date()
        items = originals.map { Item(original: $0, trashed: nil) }
    }
}

/// No privileged helper, recursive deletion or shell interpretation is involved.
public final class RecoveryStore {
    public let directory: URL
    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/PulseCare/Recovery")) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        self.directory = URL(fileURLWithPath: try canonicalPath(directory.path))
        let fd = try Self.openDirectory(self.directory.path); defer { close(fd) }
        var s = stat(); guard fstat(fd, &s) == 0, s.st_uid == getuid(), s.st_mode & 0o022 == 0 else { throw CareError.unsafePath }
        guard fchmod(fd, 0o700) == 0 else { throw CareError.unsafePath }
    }
    public func entries() throws -> [RecoveryEntry] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url), data.count < 64_000,
                      let entry = try? JSONDecoder().decode(RecoveryEntry.self, from: data),
                      UUID(uuidString: entry.id) != nil,
                      entry.id == url.deletingPathExtension().lastPathComponent,
                      FileManager.default.fileExists(atPath: directory.appendingPathComponent(entry.id).path)
                else { return nil }
                return entry
            }.sorted { $0.created > $1.created }
    }
    private func recordURL(_ id: String) -> URL { directory.appendingPathComponent(id + ".trashrecord") }
    /// Save before the first move, so an interrupted cleanup still leaves every original path on disk.
    public func save(_ record: TrashRecord) throws {
        do { try JSONEncoder().encode(record).write(to: recordURL(record.id), options: .atomic) }
        catch { throw CareError.journalFailure }
    }
    public func trashRecords() throws -> [TrashRecord] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "trashrecord" }
            .compactMap { url in
                guard let data = try? Data(contentsOf: url), let record = try? JSONDecoder().decode(TrashRecord.self, from: data),
                      UUID(uuidString: record.id) != nil, record.id == url.deletingPathExtension().lastPathComponent else { return nil }
                return record
            }.sorted { $0.created > $1.created }
    }
    /// Drops items that no longer exist because they were deleted from Trash.
    public func forget(trashed paths: Set<String>) throws {
        for record in try trashRecords() where record.items.contains(where: { $0.trashed.map(paths.contains) ?? false }) {
            var record = record
            record.items.removeAll { $0.trashed.map(paths.contains) ?? false }
            if record.items.isEmpty { try remove(record) } else { try save(record) }
        }
    }
    public struct Removal: Codable, Sendable { public let date: Date, action: String, items: [String] }
    private var logURL: URL { directory.appendingPathComponent("activity.log") }
    /// Keeps a list of what was removed for good, which Trash cannot show.
    public func log(_ action: String, items: [String]) throws {
        guard !items.isEmpty else { return }
        let kept = Array(([Removal(date: Date(), action: action, items: Array(items.prefix(500)))] + (try history())).prefix(100))
        try JSONEncoder().encode(kept).write(to: logURL, options: .atomic)
    }
    /// Newest first.
    public func history() throws -> [Removal] {
        guard let data = try? Data(contentsOf: logURL) else { return [] }
        return try JSONDecoder().decode([Removal].self, from: data)
    }
    public func putBack(_ original: String, from recordID: String) throws {
        if let failure = try putBack([original], from: recordID).first { throw failure.error }
    }
    /// Restores what it can and keeps the rest listed. The record is read and written once, however many items there are.
    /// `shouldContinue` hears how many items were tried so far, and can stop the rest.
    @discardableResult public func putBack(_ originals: [String], from recordID: String, shouldContinue: (Int) -> Bool = { _ in true }) throws -> [(path: String, error: Error)] {
        guard var record = try trashRecords().first(where: { $0.id == recordID }) else { throw CareError.changed }
        var items: [String: TrashRecord.Item] = [:]
        for item in record.items { items[item.original] = item }
        var restored = Set<String>(), failures: [(path: String, error: Error)] = []
        for (index, original) in originals.enumerated() {
            guard shouldContinue(index) else { break }
            do {
                guard let item = items[original] else { throw CareError.changed }
                try Self.restore(item); restored.insert(original)
            } catch { failures.append((original, error)) }
        }
        record.items.removeAll { restored.contains($0.original) }
        if record.items.isEmpty { try remove(record) } else { try save(record) }
        return failures
    }
    private static func restore(_ item: TrashRecord.Item) throws {
        guard item.canPutBack, let trashed = item.trashed else { throw CareError.changed }
        let original = item.original
        try validate(original)
        let source = URL(fileURLWithPath: trashed), target = URL(fileURLWithPath: original)
        // Only the Trash folder itself is opened: an external disk's .Trashes parent cannot be read.
        let sourceFD = open(try canonicalPath(source.deletingLastPathComponent().path), O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard sourceFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(sourceFD) }
        let targetFD = try openDirectory(target.deletingLastPathComponent().path); defer { close(targetFD) }
        var found = stat()
        guard fstatat(sourceFD, source.lastPathComponent, &found, AT_SYMLINK_NOFOLLOW) == 0,
              found.st_ino == item.inode, UInt64(found.st_dev) == item.device else { throw CareError.changed }
        guard renameatx_np(sourceFD, source.lastPathComponent, targetFD, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST || errno == ENOTEMPTY { throw CareError.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    /// Forgets the record only. The files it describes are not touched.
    public func remove(_ record: TrashRecord) throws { try FileManager.default.removeItem(at: recordURL(record.id)) }
    /// Returns the item's new location in Trash.
    @discardableResult public static func moveToTrash(_ snapshot: FileSnapshot, allowedRoots: [URL]) throws -> URL? {
        let path = snapshot.path
        guard allowedRoots.contains(where: { root in
            guard let canonical = try? canonicalPath(root.path) else { return false }
            return contains(path, root: canonical)
        }) else { throw CareError.outOfScope }
        try validate(path)
        let url = URL(fileURLWithPath: path)
        if snapshot.directory {
            let isApp = url.pathExtension == "app"
                && FileManager.default.fileExists(atPath: path + "/Contents/Info.plist")
            if !(isApp || isXcodeTrashDirectory(url, allowedRoots: allowedRoots)
                || isDeviceBackupTrashDirectory(url, allowedRoots: allowedRoots)) {
                // Generated folders are moved whole, so nothing may be running from inside them.
                guard DevCaches.isRoot(url, roots: allowedRoots) || ProjectFolders.mayMove(url) else { throw CareError.unsafePath }
                if let holder = try OpenFiles.holder(of: path) { throw CareError.inUse(holder) }
            }
        }
        let parent = try openDirectory(url.deletingLastPathComponent().path)
        defer { close(parent) }
        var current = stat()
        guard fstatat(parent, url.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              FileSnapshot.from(current, path: path) == snapshot else { throw CareError.changed }
        var trashed: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
        return trashed as URL?
    }

    static func isDeviceBackupTrashDirectory(_ url: URL, allowedRoots: [URL]) -> Bool {
        allowedRoots.contains { root in
            guard let canonical = try? canonicalPath(root.path) else { return false }
            let backupRoot = URL(fileURLWithPath: canonical)
                .appendingPathComponent("Library/Application Support/MobileSync/Backup").path
            return url.deletingLastPathComponent().path == backupRoot
                && Self.hasDeviceBackupMetadata(url)
        }
    }

    static func hasDeviceBackupMetadata(_ url: URL) -> Bool {
        guard let info = try? Scanner.readPlist(url.appendingPathComponent("Info.plist")),
              let name = info["Device Name"] as? String else { return false }
        return !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func isXcodeTrashDirectory(_ url: URL, allowedRoots: [URL]) -> Bool {
        for root in allowedRoots {
            guard let canonical = try? canonicalPath(root.path) else { continue }
            let xcode = URL(fileURLWithPath: canonical).appendingPathComponent("Library/Developer/Xcode").path
            let parent = url.deletingLastPathComponent().path
            if url.pathExtension.lowercased() == "xcarchive",
               contains(url.path, root: xcode + "/Archives") {
                return true
            }
            if parent == xcode + "/iOS DeviceSupport" || parent == xcode + "/watchOS DeviceSupport" {
                return true
            }
        }
        return false
    }

    public func move(_ snapshot: FileSnapshot, allowedRoots: [URL]) throws -> RecoveryEntry {
        let path = snapshot.path
        guard allowedRoots.contains(where: { Self.contains(path, root: $0.standardizedFileURL.path) || Self.contains(path, root: (try? canonicalPath($0.path)) ?? "") }) else { throw CareError.outOfScope }
        try Self.validate(path)
        guard !Self.contains(path, root: directory.path), !Self.contains(directory.path, root: path) else { throw CareError.unsafePath }
        if snapshot.directory {
            guard path.hasSuffix(".app"), FileManager.default.fileExists(atPath: path + "/Contents/Info.plist") else { throw CareError.unsafePath }
        }
        let source = URL(fileURLWithPath: path)
        let sourceFD = try Self.openDirectory(source.deletingLastPathComponent().path); defer { close(sourceFD) }
        let vaultFD = try Self.openDirectory(directory.path); defer { close(vaultFD) }
        var current = stat(), vault = stat()
        guard fstatat(sourceFD, source.lastPathComponent, &current, AT_SYMLINK_NOFOLLOW) == 0,
              FileSnapshot.from(current, path: path) == snapshot else { throw CareError.changed }
        guard fstat(vaultFD, &vault) == 0, vault.st_dev == current.st_dev else { throw CareError.crossVolume }
        let entry = RecoveryEntry(id: UUID().uuidString, original: snapshot, created: Date())
        let journal = directory.appendingPathComponent(entry.id + ".json")
        // Persist intent first: a crash after rename still leaves a recoverable entry.
        do { try JSONEncoder().encode(entry).write(to: journal, options: .atomic) }
        catch { throw CareError.journalFailure }
        guard renameatx_np(sourceFD, source.lastPathComponent, vaultFD, entry.id, UInt32(RENAME_EXCL)) == 0 else {
            try? FileManager.default.removeItem(at: journal)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var moved = stat()
        guard fstatat(vaultFD, entry.id, &moved, AT_SYMLINK_NOFOLLOW) == 0,
              moved.st_ino == current.st_ino, moved.st_dev == current.st_dev else {
            _ = renameatx_np(vaultFD, entry.id, sourceFD, source.lastPathComponent, UInt32(RENAME_EXCL))
            throw CareError.changed
        }
        return entry
    }
    public func restore(_ entry: RecoveryEntry) throws {
        guard UUID(uuidString: entry.id) != nil else { throw CareError.unsafePath }
        let journal = directory.appendingPathComponent(entry.id + ".json")
        let recorded = try JSONDecoder().decode(RecoveryEntry.self, from: Data(contentsOf: journal))
        guard recorded.original == entry.original, recorded.id == entry.id else { throw CareError.changed }
        try Self.validate(entry.original.path)
        let target = URL(fileURLWithPath: entry.original.path)
        let targetFD = try Self.openDirectory(target.deletingLastPathComponent().path); defer { close(targetFD) }
        let vaultFD = try Self.openDirectory(directory.path); defer { close(vaultFD) }
        var stored = stat()
        guard fstatat(vaultFD, entry.id, &stored, AT_SYMLINK_NOFOLLOW) == 0,
              stored.st_ino == entry.original.inode, UInt64(stored.st_dev) == entry.original.device,
              (stored.st_mode & S_IFMT) == (entry.original.directory ? S_IFDIR : S_IFREG) else { throw CareError.changed }
        guard renameatx_np(vaultFD, entry.id, targetFD, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { throw CareError.destinationExists }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try FileManager.default.removeItem(at: journal)
    }
    static func contains(_ path: String, root: String) -> Bool {
        guard root.hasPrefix("/") else { return false }
        return path.hasPrefix(root == "/" ? "/" : root + "/")
    }
    private static func validate(_ path: String) throws {
        guard path.hasPrefix("/"), !path.contains("/../"), !["/System", "/usr", "/bin", "/sbin", "/Library", "/private"].contains(where: { path == $0 || ($0 != "/private" && path.hasPrefix($0 + "/")) }) else { throw CareError.unsafePath }
        // /private/var/folders is permitted for disposable test fixtures only; SIP paths remain excluded.
        if path.hasPrefix("/private/") && !path.hasPrefix("/private/var/folders/") && !path.hasPrefix("/private/tmp/") { throw CareError.unsafePath }
    }
    static func openDirectory(_ path: String) throws -> Int32 {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CareError.unsafePath }
        for component in path.split(separator: "/") {
            guard component != ".." else { close(fd); throw CareError.unsafePath }
            let next = openat(fd, String(component), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Cannot open directory component \(component): \(String(cString: strerror(errno)))"]) }
            fd = next
        }
        return fd
    }
}
