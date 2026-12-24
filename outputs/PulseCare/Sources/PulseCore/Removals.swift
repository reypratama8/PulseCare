import Foundation
import Darwin

public typealias CommandRunner = (_ tool: String, _ arguments: [String]) throws -> String

public struct ActionError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

/// The list actions that do not go through Trash. Each has its own checks right before it runs.
public enum DirectAction: Sendable {
    case deleteFromTrash, removeDownload, deleteSimulator
    public init?(_ kind: ScanKind) {
        switch kind {
        case .trash, .externalTrash: self = .deleteFromTrash
        case .cloud: self = .removeDownload
        case .simulatorDevices: self = .deleteSimulator
        default: return nil
        }
    }
    public func perform(_ snapshot: FileSnapshot, home: URL) throws {
        switch self {
        case .deleteFromTrash: try TrashBin.delete(snapshot, home: home)
        case .removeDownload: try CloudCopies.removeDownload(snapshot)
        case .deleteSimulator: try Simulators.delete(snapshot, home: home, run: SystemCommand.run)
        }
    }
}

/// Permanent deletion, limited to items that sit directly in the user's own Trash folders.
public enum TrashBin {
    public struct EmptyResult: Sendable {
        public var deleted: [String] = []
        public var failures: [String] = []
    }
    private static func folder(home: URL) throws -> String {
        let path = try canonicalPath(home.path) + "/.Trash"
        guard try canonicalPath(path) == path else { throw CareError.unsafePath }
        return path
    }
    /// Everything in the Trash, including links and hidden items, so the user can confirm an exact list.
    public static func items(home: URL) throws -> [URL] {
        let path = try folder(home: home)
        return try FileManager.default.contentsOfDirectory(atPath: path).filter { $0 != ".DS_Store" }.map { URL(fileURLWithPath: path).appendingPathComponent($0) }
    }
    public static func delete(_ snapshot: FileSnapshot, home: URL) throws {
        guard try FileSnapshot.capture(URL(fileURLWithPath: snapshot.path)) == snapshot else { throw CareError.changed }
        try remove(snapshot.path, home: home)
    }
    public static func empty(_ items: [URL], home: URL, isCancelled: () -> Bool = { Task.isCancelled }) -> EmptyResult {
        var result = EmptyResult()
        for item in items {
            if isCancelled() { break }
            do { try remove(item.path, home: home); result.deleted.append(item.path) }
            catch { result.failures.append("\(item.lastPathComponent): \(error.localizedDescription)") }
        }
        return result
    }
    static func isTrashFolder(_ path: String, home: URL) -> Bool {
        if path == (try? folder(home: home)) { return true }
        let parts = path.split(separator: "/")
        return parts.count == 4 && parts[0] == "Volumes" && parts[2] == ".Trashes" && parts[3] == "\(getuid())"
    }
    private static func remove(_ path: String, home: URL) throws {
        let url = URL(fileURLWithPath: path), parent = url.deletingLastPathComponent().path
        guard isTrashFolder(parent, home: home), ![".", "..", "/"].contains(url.lastPathComponent) else { throw CareError.outOfScope }
        // Fails if any folder on the way is a link.
        close(try RecoveryStore.openDirectory(parent))
        do { try FileManager.default.removeItem(atPath: path) }
        catch {
            // One locked or read-only file stops the whole folder, so unlock and try once more. Links are not followed.
            _ = try? SystemCommand.output("/usr/bin/chflags", ["-R", "-P", "nouchg", path], timeout: 120)
            _ = try? SystemCommand.output("/bin/chmod", ["-R", "-P", "u+rwX", path], timeout: 120)
            do { try FileManager.default.removeItem(atPath: path) }
            catch {
                let code = ((error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError)?.code
                if code == Int(ENOENT) { return }
                if code == Int(EPERM) || code == Int(EACCES) { throw ActionError("macOS did not allow it. The item may belong to an administrator or need App Management permission.") }
                if code == Int(EBUSY) { throw ActionError("Another app is using it.") }
                throw error
            }
        }
    }
    /// Finder can also remove items that need an administrator password. It empties every volume's Trash.
    public static func emptyWithFinder() throws {
        do { _ = try SystemCommand.output("/usr/bin/osascript", ["-e", "tell application \"Finder\" to empty trash"], timeout: 600) }
        catch { throw error.localizedDescription.contains("-1743") ? ActionError("Allow PulseCare to control Finder in System Settings > Privacy & Security > Automation, then try again.") : error }
    }
}

/// Finder can move an app that needs an administrator password. It asks for it itself, and the app lands in Trash.
public enum FinderTrash {
    public static func move(_ path: String) throws -> String {
        // The path travels as an argument, so its characters are never read as script.
        let script = ["on run argv", "tell application \"Finder\" to set moved to delete (POSIX file (item 1 of argv) as alias)", "return POSIX path of (moved as alias)", "end run"]
        do {
            let output = try SystemCommand.output("/usr/bin/osascript", script.flatMap { ["-e", $0] } + [path], timeout: 600)
            var moved = output.trimmingCharacters(in: .newlines)
            while moved.count > 1 && moved.hasSuffix("/") { moved.removeLast() }
            return moved
        } catch {
            throw error.localizedDescription.contains("-1743") ? ActionError("Allow PulseCare to control Finder in System Settings > Privacy & Security > Automation, then try again.") : error
        }
    }
}

public struct CloudState: Sendable {
    public let managed: Bool, uploaded: Bool, conflicted: Bool
    public init(managed: Bool, uploaded: Bool, conflicted: Bool) { self.managed = managed; self.uploaded = uploaded; self.conflicted = conflicted }
    public static func read(_ url: URL) throws -> CloudState {
        let v = try url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemIsUploadedKey, .ubiquitousItemHasUnresolvedConflictsKey])
        return CloudState(managed: v.isUbiquitousItem == true, uploaded: v.ubiquitousItemIsUploaded == true, conflicted: v.ubiquitousItemHasUnresolvedConflicts != false)
    }
}
public enum CloudCopies {
    /// Frees the local copy only. The file stays in the cloud and downloads again when opened.
    public static func removeDownload(_ snapshot: FileSnapshot, state: (URL) throws -> CloudState = CloudState.read,
                                      evict: (URL) throws -> Void = { try FileManager.default.evictUbiquitousItem(at: $0) }) throws {
        let url = URL(fileURLWithPath: snapshot.path)
        guard try FileSnapshot.capture(url) == snapshot, !snapshot.directory else { throw CareError.changed }
        let state = try state(url)
        guard state.managed else { throw ActionError("No cloud service reports this file as synced, so it may be the only copy.") }
        guard !state.conflicted else { throw ActionError("This file has sync conflicts. Resolve them first.") }
        guard state.uploaded else { throw ActionError("This file has not finished uploading.") }
        try evict(url)
    }
}

public enum Simulators {
    public static func delete(_ snapshot: FileSnapshot, home: URL, run: CommandRunner) throws {
        let url = URL(fileURLWithPath: snapshot.path), id = url.lastPathComponent
        // simctl works on the real device set, so a look-alike folder elsewhere must not reach it.
        guard UUID(uuidString: id) != nil, url.deletingLastPathComponent().path == (try canonicalPath(home.path)) + "/Library/Developer/CoreSimulator/Devices" else { throw CareError.outOfScope }
        let state = try Scanner.readPlist(url.appendingPathComponent("device.plist"))["state"] as? Int
        guard state == nil || state == 1 else { throw ActionError("Shut down this simulator first.") }
        _ = try run("/usr/bin/xcrun", ["simctl", "delete", id])
    }
}
