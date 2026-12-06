import XCTest
import CSQLite
@testable import PulseCore

final class LocalServicesTests: XCTestCase {
    func testMailIndexReaderIsReadOnlyAndExtractsHeaderHints() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let index = home.appendingPathComponent("Library/Mail/V10/MailData/Envelope Index")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(index.path, &db), SQLITE_OK)
        defer { sqlite3_close(db); try? FileManager.default.removeItem(at: home) }
        let schema = """
        CREATE TABLE addresses (ROWID INTEGER PRIMARY KEY, addressData TEXT);
        CREATE TABLE subjects (ROWID INTEGER PRIMARY KEY, subject TEXT);
        CREATE TABLE messages (ROWID INTEGER PRIMARY KEY, sender INTEGER, subject INTEGER, mailbox TEXT, date_received REAL);
        CREATE TABLE attachments (ROWID INTEGER PRIMARY KEY, message_id INTEGER);
        INSERT INTO addresses VALUES (1, 'digest@example.test');
        INSERT INTO subjects VALUES (1, 'Weekly newsletter — unsubscribe');
        INSERT INTO messages VALUES (7, 1, 1, 'INBOX', 800000000);
        INSERT INTO messages VALUES (8, 1, 1, 'INBOX/Trash', 800000001);
        INSERT INTO attachments VALUES (1, 7);
        """
        XCTAssertEqual(sqlite3_exec(db, schema, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db); db = nil
        let before = try Data(contentsOf: index)
        let report = try LocalServices.inspectMail(home: home)
        XCTAssertEqual(report.messages.count, 2)
        XCTAssertEqual(report.messages[0].sender, "digest@example.test")
        XCTAssertEqual(report.messages.first { $0.rowID == 7 }?.attachmentCount, 1)
        XCTAssertTrue(report.messages.first { $0.rowID == 7 }?.newsletterHint == true)
        XCTAssertFalse(report.partial)
        XCTAssertEqual(report.messages(for: "email.unsubscribe").map(\.rowID), [8, 7])
        XCTAssertEqual(report.messages(for: "cleanup.mailtrash").map(\.rowID), [8])
        XCTAssertEqual(try Data(contentsOf: index), before)
    }

    func testMailIndexDiscoveryLimitIsReportedInsteadOfShowingEmptyAsComplete() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let index = home.appendingPathComponent("Library/Mail/V10/MailData/Envelope Index")
        try FileManager.default.createDirectory(at: index.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("ignored".utf8).write(to: home.appendingPathComponent("Library/Mail/first"))
        defer { try? FileManager.default.removeItem(at: home) }
        let report = try LocalServices.inspectMail(home: home, maxEntries: 1)
        XCTAssertTrue(report.partial)
        XCTAssertTrue(report.warnings.contains { $0.contains("entry") || $0.contains("limit") })
    }

    func testMailIndexDiscoveryStopsWhenCancelled() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Mail/V10"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let report = try LocalServices.inspectMail(home: home, isCancelled: { true })
        XCTAssertTrue(report.partial)
        XCTAssertEqual(report.databaseCount, 0)
    }

    func testCloudDiscoveryReportsOnlyLocalFileProviderContent() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = home.appendingPathComponent("Library/CloudStorage/Dropbox-test", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("local".utf8).write(to: root.appendingPathComponent("fixture.txt"))
        defer { try? FileManager.default.removeItem(at: home) }
        let report = LocalServices.discoverCloud(home: home)
        let provider = try XCTUnwrap(report.first { $0.name == "Dropbox-test" })
        XCTAssertEqual(provider.visibleItems, 1)
        XCTAssertEqual(provider.localBytes, 5)
        XCTAssertFalse(provider.partial)
        XCTAssertTrue(provider.note.contains("Remote sync state"))
        XCTAssertFalse(provider.note.localizedCaseInsensitiveContains("verified"))
        XCTAssertTrue(FeatureCatalog.all.first { $0.id == "cloud.remote" }?.detail.contains("Remote inventory") == true)
    }

    func testCloudDiscoveryUsesOneSharedFileBudgetAndReportsPartialCoverage() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = home.appendingPathComponent("Library/CloudStorage/Provider", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        for n in 0..<4 { try Data([UInt8(n)]).write(to: storage.appendingPathComponent("\(n).txt")) }
        defer { try? FileManager.default.removeItem(at: home) }
        let report = LocalServices.discoverCloud(home: home, maxFiles: 2)
        let provider = try XCTUnwrap(report.first { $0.name == "Provider" })
        XCTAssertEqual(provider.visibleItems, 2)
        XCTAssertTrue(provider.partial)
        XCTAssertTrue(provider.note.contains("Counts are partial"))
    }

    func testCloudDiscoveryBoundsDirectoryOnlyTraversal() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = home.appendingPathComponent("Library/CloudStorage/Provider")
        defer { try? FileManager.default.removeItem(at: home) }
        for n in 0..<20 {
            try FileManager.default.createDirectory(at: storage.appendingPathComponent("folder\(n)/nested"), withIntermediateDirectories: true)
        }
        let provider = try XCTUnwrap(LocalServices.discoverCloud(home: home, maxEntries: 4).first { $0.name == "Provider" })
        XCTAssertEqual(provider.visibleItems, 0)
        XCTAssertTrue(provider.partial)
        XCTAssertTrue(provider.note.contains("budget"))
    }

    func testCloudDiscoveryRejectsRedirectedRoot() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home); try? FileManager.default.removeItem(at: outside) }
        let source = outside.appendingPathComponent("private.txt")
        try Data("preserve".utf8).write(to: source)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent("Dropbox"), withDestinationURL: outside)
        let provider = try XCTUnwrap(LocalServices.discoverCloud(home: home).first { $0.name == "Dropbox legacy folder" })
        XCTAssertEqual(provider.visibleItems, 0)
        XCTAssertTrue(provider.partial)
        XCTAssertEqual(try Data(contentsOf: source), Data("preserve".utf8))
    }

    func testCloudDiscoveryStopsWhenCancelledAndMarksPartialResults() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let storage = home.appendingPathComponent("Library/CloudStorage/Provider", isDirectory: true)
        try FileManager.default.createDirectory(at: storage, withIntermediateDirectories: true)
        for n in 0..<20 { try Data([UInt8(n)]).write(to: storage.appendingPathComponent("\(n).txt")) }
        defer { try? FileManager.default.removeItem(at: home) }
        var checks = 0
        let report = LocalServices.discoverCloud(home: home, isCancelled: { checks += 1; return checks > 4 })
        let provider = try XCTUnwrap(report.first { $0.name == "Provider" })
        XCTAssertTrue(provider.partial)
        XCTAssertTrue(provider.note.contains("cancelled"))
        XCTAssertLessThan(provider.visibleItems, 20)
    }
}
