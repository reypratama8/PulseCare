import Foundation

/// Results that belong to one app or tool folder, shown as one row.
public struct FindingGroup: Identifiable, Sendable {
    public let folder: String
    public let category: String
    /// Largest first.
    public let findings: [Finding]
    public let bytes: Int64
    /// The files a tick on the row selects.
    public let selectableIDs: Set<String>
    public var id: String { category + "\0" + folder }
    public var name: String { URL(fileURLWithPath: folder).lastPathComponent }

    public static func make(_ findings: [Finding], root: String) -> [FindingGroup] {
        var members: [String: [Finding]] = [:]
        for finding in findings { members[finding.category + "\0" + folder(of: finding.path, root: root), default: []].append(finding) }
        return members.map { key, files in
            FindingGroup(folder: String(key.split(separator: "\0")[1]), category: files[0].category,
                         findings: files.sorted { $0.bytes > $1.bytes }, bytes: files.reduce(0) { $0 + $1.bytes },
                         selectableIDs: Set(files.lazy.filter { $0.recoverable && $0.category != "Git worktree" }.map(\.id)))
        }.sorted { $0.bytes == $1.bytes ? $0.folder < $1.folder : $0.bytes > $1.bytes }
    }

    /// Caches and logs group by the app's folder, Xcode by what it generated, everything else one level down.
    private static func folder(of path: String, root: String) -> String {
        guard path.hasPrefix(root + "/") else { return URL(fileURLWithPath: path).deletingLastPathComponent().path }
        let parts = path.dropFirst(root.count + 1).split(separator: "/")
        var depth = 2
        if parts.first == "Library", parts.count > 1 {
            if ["Caches", "Logs"].contains(parts[1]) { depth = 3 }
            else if parts.count > 2, parts[1] == "Developer", parts[2] == "Xcode" { depth = 4 }
        }
        return ([Substring(root)] + parts.prefix(min(depth, parts.count - 1))).joined(separator: "/")
    }
}
