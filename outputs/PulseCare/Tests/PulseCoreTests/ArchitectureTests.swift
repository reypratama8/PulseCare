import XCTest
@testable import PulseCore

final class ArchitectureTests: XCTestCase {
    func testMachOHeadersAndMalformedInput() {
        var intel32 = Data([0xce, 0xfa, 0xed, 0xfe, 7, 0, 0, 0])
        intel32.append(Data(repeating: 0, count: 20))
        XCTAssertEqual(BinaryArchitectures.read(intel32).first?.name, "Intel 32-bit")
        var arm64 = Data([0xcf, 0xfa, 0xed, 0xfe, 12, 0, 0, 1])
        arm64.append(Data(repeating: 0, count: 24))
        XCTAssertEqual(BinaryArchitectures.read(arm64).first?.is64Bit, true)
        var fat = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 2])
        fat.append(Data([1, 0, 0, 7]))
        fat.append(Data(repeating: 0, count: 16))
        fat.append(Data([1, 0, 0, 12]))
        fat.append(Data(repeating: 0, count: 16))
        XCTAssertEqual(BinaryArchitectures.read(fat).count, 2)
        XCTAssertTrue(BinaryArchitectures.read(Data(fat.prefix(20))).isEmpty)
        XCTAssertTrue(BinaryArchitectures.read(Data("ordinary file".utf8)).isEmpty)
    }

    func testLocalMailboxViewsUseDecodedExactFolderNames() {
        let labels = ["imap://account/Drafts", "imap://account/Junk", "imap://account/Deleted%20Items", "imap://account/INBOX", "imap://account/Drafts-old"]
        let messages = labels.enumerated().map { index, label in
            LocalMailMessage(indexNumber: 0, rowID: Int64(index), sender: "fixture", subject: "fixture", mailbox: label, date: nil, attachmentCount: 0, newsletterHint: false)
        }
        let report = LocalMailReport(messages: messages, databaseCount: 1, warnings: [])
        XCTAssertEqual(report.messages(for: "email.drafts").map(\.rowID), [0])
        XCTAssertEqual(report.messages(for: "email.spam").map(\.rowID), [1])
        XCTAssertEqual(report.messages(for: "email.archive").map(\.rowID), [2])
        XCTAssertEqual(report.messages(for: "email.preview").count, 5)
    }

    func testApplicationAuditsFindNestedFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Fixture.app/Contents/Resources/en.lproj")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("Fixture.app/Contents/MacOS/fixture")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        var header = Data([0xce, 0xfa, 0xed, 0xfe, 7, 0, 0, 0])
        header.append(Data(repeating: 0, count: 20))
        try header.write(to: executable)
        let language = try await Scanner().scan(.languages, root: root)
        let legacy = try await Scanner().scan(.legacyBinaries, root: root)
        XCTAssertEqual(language.findings.count, 1)
        XCTAssertEqual(legacy.findings.count, 1)
        XCTAssertFalse(try XCTUnwrap(legacy.findings.first).recoverable)
        XCTAssertEqual(try Data(contentsOf: executable), header)
    }
}
