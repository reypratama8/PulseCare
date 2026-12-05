import Foundation
import Darwin

public struct RecoveryEntry: Identifiable, Codable, Sendable {
    public let id: String
    public let original: FileSnapshot
    public let created: Date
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
