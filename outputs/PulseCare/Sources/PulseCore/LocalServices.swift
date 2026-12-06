import Foundation
import CSQLite
import Darwin

public struct LocalMailMessage: Codable, Sendable, Identifiable {
    public init(indexNumber: Int, rowID: Int64, sender: String, subject: String, mailbox: String, date: Date?, attachmentCount: Int, newsletterHint: Bool) {
        self.indexNumber = indexNumber; self.rowID = rowID; self.sender = sender; self.subject = subject
        self.mailbox = mailbox; self.date = date; self.attachmentCount = attachmentCount; self.newsletterHint = newsletterHint
    }
    public var id: String { "\(indexNumber):\(rowID)" }
    public let indexNumber: Int
    public let rowID: Int64
    public let sender: String
    public let subject: String
    public let mailbox: String
    public let date: Date?
    public let attachmentCount: Int
    public let newsletterHint: Bool
}

public struct LocalMailReport: Codable, Sendable {
    public init(messages: [LocalMailMessage], databaseCount: Int, warnings: [String], partial: Bool = false) {
        self.messages = messages
        self.databaseCount = databaseCount
        self.warnings = warnings
        self.partial = partial
    }

    public func messages(for feature: String) -> [LocalMailMessage] {
        messages.filter { message in
            let label = message.mailbox.removingPercentEncoding ?? message.mailbox
            let name = label.split(separator: "/").last?.lowercased() ?? ""
            switch feature {
            case "cleanup.mailtrash": return ["trash", "deleted items", "deleted messages", "bin"].contains(name)
            case "email.newsletters", "email.unsubscribe": return message.newsletterHint
            case "email.drafts": return ["draft", "drafts"].contains(name)
            case "email.spam": return ["junk", "spam", "junk e-mail"].contains(name)
            case "email.archive": return ["archive", "all mail", "trash", "deleted items", "deleted messages", "bin"].contains(name)
            default: return true
            }
        }
    }
    public let messages: [LocalMailMessage]
    public let databaseCount: Int
    public let warnings: [String]
    public let partial: Bool
}

public struct LocalCloudProvider: Codable, Sendable, Identifiable {
    public var id: String { path }
    public let name: String
    public let path: String
    public let exists: Bool
    public let visibleItems: Int
    public let localBytes: Int64
    public let note: String
    public let partial: Bool
}

public enum LocalServices {
    private static let mailRoot = "Library/Mail"
    public static func inspectMail(home: URL = FileManager.default.homeDirectoryForCurrentUser, limit: Int = 5000, maxEntries: Int = 100_000, maxSeconds: Double = 20, isCancelled: () -> Bool = { Task.isCancelled }) throws -> LocalMailReport {
        let limit = min(5000, max(1, limit)), maxEntries = max(1, maxEntries), maxSeconds = max(0.1, maxSeconds), started = Date()
        let root = home.appendingPathComponent(mailRoot, isDirectory: true)
        guard FileManager.default.fileExists(atPath: root.path) else {
            return LocalMailReport(messages: [], databaseCount: 0, warnings: ["Apple Mail local store was not found. Importing or connecting an account is outside this offline workflow."])
        }
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: [.skipsPackageDescendants])
        var databases: [URL] = [], inspected = 0, partial = false, warnings: [String] = []
        while let url = enumerator?.nextObject() as? URL {
            if isCancelled() { partial = true; break }
            inspected += 1
            if inspected > maxEntries || Date().timeIntervalSince(started) >= maxSeconds { partial = true; break }
            if url.lastPathComponent.hasSuffix("-wal") || url.lastPathComponent.hasSuffix("-shm") { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true { enumerator?.skipDescendants(); continue }
            if url.lastPathComponent == "Envelope Index" {
                if values?.isSymbolicLink != true, values?.isRegularFile == true { databases.append(url) }
            }
            if databases.count >= 100 { partial = true; break }
        }
        var messages: [LocalMailMessage] = []
        if partial { warnings.append("Mail index discovery reached a time, entry or database limit, or was cancelled. Results may be partial.") }
        for (indexNumber, database) in databases.sorted(by: { $0.path < $1.path }).enumerated() {
            if isCancelled() || Date().timeIntervalSince(started) >= maxSeconds { partial = true; break }
            guard messages.count < limit else { warnings.append("Message listing capped at \(limit) local records."); break }
            do {
                var handle: OpaquePointer?
                guard sqlite3_open_v2(database.path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let handle else {
                    if let handle { sqlite3_close(handle) }
                    warnings.append("A Mail database was unavailable. Close Mail or grant Files and Folders access to inspect it.")
                    partial = true
                    continue
                }
                defer { sqlite3_close(handle) }
                sqlite3_busy_timeout(handle, 500)
                var columns: OpaquePointer?
                var hasMailboxURL = false
                if sqlite3_prepare_v2(handle, "PRAGMA table_info(mailboxes)", -1, &columns, nil) == SQLITE_OK,
                   let columns {
                    defer { sqlite3_finalize(columns) }
                    while sqlite3_step(columns) == SQLITE_ROW {
                        if columnText(columns, 1).lowercased() == "url" { hasMailboxURL = true }
                    }
                }
                let mailboxValue = hasMailboxURL ? "COALESCE(box.url, '')" : "COALESCE(m.mailbox, '')"
                let mailboxJoin = hasMailboxURL ? "LEFT JOIN mailboxes box ON box.ROWID = m.mailbox" : ""
                let sql = """
            SELECT m.ROWID, COALESCE(a.addressData, ''), COALESCE(s.subject, ''), \(mailboxValue), COALESCE(m.date_received, 0),
                   (SELECT COUNT(*) FROM attachments a2 WHERE a2.message_id = m.ROWID)
            FROM messages m
            LEFT JOIN addresses a ON a.ROWID = m.sender
            LEFT JOIN subjects s ON s.ROWID = m.subject
            \(mailboxJoin)
            ORDER BY m.date_received DESC LIMIT ?
            """
                var statement: OpaquePointer?
                guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                    warnings.append("Mail database schema differs from the supported local index. No data was changed.")
                    partial = true
                    continue
                }
                defer { sqlite3_finalize(statement) }
                sqlite3_bind_int(statement, 1, Int32(max(0, limit - messages.count)))
                while sqlite3_step(statement) == SQLITE_ROW {
                    if isCancelled() || Date().timeIntervalSince(started) >= maxSeconds { partial = true; break }
                    let rowID = sqlite3_column_int64(statement, 0)
                    let sender = columnText(statement, 1)
                    let subject = columnText(statement, 2)
                    let mailbox = columnText(statement, 3)
                    let rawDate = sqlite3_column_double(statement, 4)
                    let date = rawDate > 0 ? Date(timeIntervalSinceReferenceDate: rawDate) : nil
                    let attachments = Int(sqlite3_column_int(statement, 5))
                    let combined = (sender + " " + subject).lowercased()
                    let newsletter = combined.contains("unsubscribe") || combined.contains("newsletter") || combined.contains("mailing list")
                    messages.append(LocalMailMessage(indexNumber: indexNumber, rowID: rowID, sender: sender, subject: subject, mailbox: mailbox, date: date, attachmentCount: attachments, newsletterHint: newsletter))
                }
            }
        }
        if messages.count >= limit { warnings.append("Message listing capped at \(limit) local records."); partial = true }
        return LocalMailReport(messages: messages, databaseCount: databases.count, warnings: warnings, partial: partial)
    }

    public static func discoverCloud(home: URL = FileManager.default.homeDirectoryForCurrentUser, maxFiles: Int = 100_000, maxEntries: Int = 100_000, maxSeconds: Double = 30, isCancelled: () -> Bool = { Task.isCancelled }) -> [LocalCloudProvider] {
        let maxFiles = max(1, maxFiles), maxSeconds = max(0.1, maxSeconds), started = Date()
        let roots: [(String, URL, String)] = [
            ("iCloud Drive", home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true), "Local metadata only. Placeholder download state and remote sync completion are not inferred."),
            ("File Provider storage", home.appendingPathComponent("Library/CloudStorage", isDirectory: true), "Inspects provider roots such as Dropbox, Google Drive and OneDrive when present; no provider APIs or network requests."),
            ("Dropbox legacy folder", home.appendingPathComponent("Dropbox", isDirectory: true), "Local folder only. No remote account access."),
        ]
        var remainingEntries = max(1, maxEntries)
        var discoveryPartial = false
        let discovered = roots.flatMap { name, url, note -> [(String, URL, String)] in
            guard name == "File Provider storage" else { return [(name, url, note)] }
            guard !isCancelled(), remainingEntries > 0, Date().timeIntervalSince(started) < maxSeconds else {
                discoveryPartial = true
                return [(name, url, note)]
            }
            guard (try? FileSnapshot.capture(url).directory) == true,
                  let entries = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return [(name, url, note)] }
            var children: [(String, URL, String)] = []
            while !isCancelled(), remainingEntries > 0, Date().timeIntervalSince(started) < maxSeconds,
                  let child = entries.nextObject() as? URL {
                remainingEntries -= 1
                entries.skipDescendants()
                let v = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard v?.isDirectory == true, v?.isSymbolicLink != true else { continue }
                children.append((child.lastPathComponent, child, "Discovered local File Provider root. Remote sync state and online-only items are unknown."))
            }
            discoveryPartial = isCancelled() || remainingEntries == 0 || Date().timeIntervalSince(started) >= maxSeconds
            return children.isEmpty ? [(name, url, note)] : children
        }
        var remaining = maxFiles
        return discovered.map { name, url, note in
            var count = 0, bytes: Int64 = 0, partial = false
            guard !isCancelled(), remaining > 0, remainingEntries > 0, Date().timeIntervalSince(started) < maxSeconds else {
                return LocalCloudProvider(name: name, path: url.path, exists: FileManager.default.fileExists(atPath: url.path), visibleItems: 0, localBytes: 0, note: note + (isCancelled() ? " Scan cancelled before this provider was counted." : " Scan budget exhausted before this provider was counted."), partial: true)
            }
            let exists = FileManager.default.fileExists(atPath: url.path)
            guard (try? FileSnapshot.capture(url).directory) == true else {
                return LocalCloudProvider(name: name, path: url.path, exists: exists, visibleItems: 0, localBytes: 0,
                    note: note + (exists ? " Root is unreadable or redirected; contents were not inspected." : " Local folder was not found."), partial: exists || discoveryPartial)
            }
            if let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
                while !isCancelled(), remaining > 0, remainingEntries > 0, Date().timeIntervalSince(started) < maxSeconds, let item = e.nextObject() as? URL {
                    remainingEntries -= 1
                    let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
                    if values?.isSymbolicLink == true { e.skipDescendants(); continue }
                    guard values?.isRegularFile == true else { continue }
                    count += 1; remaining -= 1; bytes += Int64(values?.fileSize ?? 0)
                }
                partial = discoveryPartial || isCancelled() || remaining == 0 || remainingEntries == 0 || Date().timeIntervalSince(started) >= maxSeconds
            } else { partial = true }
            return LocalCloudProvider(name: name, path: url.path, exists: FileManager.default.fileExists(atPath: url.path), visibleItems: count, localBytes: bytes, note: note + (partial ? (isCancelled() ? " Counts are partial because the scan was cancelled." : " Counts are partial because the shared scan budget was reached.") : ""), partial: partial)
        }
    }

    private static func columnText(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: value)
    }
}
