import XCTest
@testable import PulseCore

final class CoreTests: XCTestCase {
    func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
    func file(_ root: URL, _ name: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }
    func testSystemInventoriesStayReadOnlyAndWithinSelectedRoot() async throws {
        let root = try fixture()
        _ = try file(root, "Library/Logs/system.log", "fixture")
        _ = try file(root, "Users/Deleted Users/archive.dmg", "fixture")
        for kind in [ScanKind.systemLogs, .deletedUsers] {
            let report = try await Scanner().scan(kind, root: root)
            XCTAssertEqual(report.findings.count, 1)
            XCTAssertFalse(try XCTUnwrap(report.findings.first).recoverable)
            XCTAssertEqual(try String(contentsOfFile: report.findings[0].path), "fixture")
        }
    }

    func testPreferencesReportsMalformedPlistsForReview() async throws {
        let root = try fixture()
        let valid = try file(root, "Library/Preferences/valid.plist", "")
        try PropertyListSerialization.data(fromPropertyList: ["enabled": true], format: .binary, options: 0).write(to: valid)
        let broken = try file(root, "Library/Preferences/broken.plist", "<plist><dict>")
        _ = try file(root, "Library/Preferences/notes.txt", "plain text")
        let original = try Data(contentsOf: broken)
        let report = try await Scanner().scan(.preferences, root: root)
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(finding.path, try FileSnapshot.capture(broken).path)
        XCTAssertFalse(finding.recoverable)
        XCTAssertEqual(try Data(contentsOf: broken), original)
    }

    func testDuplicatesAreContentVerifiedAndKeepOneCopy() async throws {
        let root = try fixture()
        _ = try file(root, "a", "same"); _ = try file(root, "b", "same")
        _ = try file(root, "c", "diff"); _ = try file(root, "empty", "")
        let report = try await Scanner().scan(.duplicates, root: root)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(report.findings.first?.bytes, 4)
        XCTAssertTrue(report.findings.first?.reason.contains("checked byte by byte") == true)
    }
    func testNeverFollowsSymlinksOrCountsHardlinksAsDuplicates() async throws {
        let root = try fixture(), outside = try fixture()
        let a = try file(root, "a", "test")
        try FileManager.default.linkItem(at: a, to: root.appendingPathComponent("hard"))
        _ = try file(outside, "secret", "test")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape"), withDestinationURL: outside)
        let report = try await Scanner().scan(.duplicates, root: root)
        XCTAssertTrue(report.findings.isEmpty)
    }
    func testReportsBudgetExhaustion() async throws {
        let root = try fixture()
        for i in 0..<10 { _ = try file(root, "\(i)", "x") }
        let report = try await Scanner().scan(.largeFiles, root: root, limits: ScanLimits(maxFiles: 3, maxResults: 2, largeBytes: 0))
        XCTAssertTrue(report.partial)
        XCTAssertLessThanOrEqual(report.findings.count, 2)
    }
    func testQuarantineAndRestoreDoNotOverwrite() throws {
        let root = try fixture(), vault = try fixture()
        let a = try file(root, "a", "original")
        let snapshot = try FileSnapshot.capture(a)
        let store = try RecoveryStore(directory: vault)
        let entry = try store.move(snapshot, allowedRoots: [root])
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
        _ = try file(root, "a", "replacement")
        XCTAssertThrowsError(try store.restore(entry))
        try FileManager.default.removeItem(at: a)
        try store.restore(entry)
        XCTAssertEqual(try String(contentsOf: a), "original")
    }
    func testChangedFileAndOutsideRootAreRejected() throws {
        let root = try fixture(), outside = try fixture(), vault = try fixture()
        let a = try file(root, "a", "original")
        let old = try FileSnapshot.capture(a)
        try Data("modified and longer".utf8).write(to: a)
        let store = try RecoveryStore(directory: vault)
        XCTAssertThrowsError(try store.move(old, allowedRoots: [root]))
        let other = try file(outside, "a", "secret")
        XCTAssertThrowsError(try store.move(FileSnapshot.capture(other), allowedRoots: [root]))
    }
    func testSymlinkParentSwapIsRejected() throws {
        let root = try fixture(), outside = try fixture(), vault = try fixture()
        let a = try file(root, "parent/a", "x")
        let snapshot = try FileSnapshot.capture(a)
        try FileManager.default.removeItem(at: a.deletingLastPathComponent())
        _ = try file(outside, "a", "x")
        try FileManager.default.createSymbolicLink(at: a.deletingLastPathComponent(), withDestinationURL: outside)
        XCTAssertThrowsError(try RecoveryStore(directory: vault).move(snapshot, allowedRoots: [root]))
    }
    func testCancellationIsObserved() async throws {
        let root = try fixture()
        let task = Task { try await Scanner().scan(.duplicates, root: root) }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
    }
    func testEveryModuleAndFeatureHasHonestStatus() {
        XCTAssertGreaterThan(FeatureCatalog.all.count, 65)
        XCTAssertEqual(Set(FeatureCatalog.all.map(\.id)).count, FeatureCatalog.all.count)
        XCTAssertTrue(FeatureCatalog.all.contains { $0.status == .integrationRequired })
        for module in CareModule.allCases {
            XCTAssertFalse(FeatureCatalog.all.filter { $0.module == module }.isEmpty)
        }
    }
    func testCleanupDoesNotFollowTargetSymlinkOutsideSelectedRoot() async throws {
        let root = try fixture(), outside = try fixture()
        _ = try file(root, "Library/placeholder", "")
        let secret = try file(outside, "old-cache", "only copy")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: secret.path)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("Library/Caches"), withDestinationURL: outside)
        let report = try await Scanner().scan(.cleanup, root: root)
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertFalse(report.warnings.isEmpty)
    }
    func testCleanupUsesAgeThresholdAndExcludesRecentFiles() async throws {
        let root = try fixture()
        let old = try file(root, "Library/Caches/old", "x")
        _ = try file(root, "Library/Caches/new", "y")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: old.path)
        let report = try await Scanner().scan(.cleanup, root: root)
        XCTAssertEqual(report.findings.map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["old"])
    }
    func testDigestRejectsFileChangedAfterSnapshot() throws {
        let root = try fixture(), url = try file(root, "a", "old")
        let snapshot = try FileSnapshot.capture(url)
        try Data("new content".utf8).write(to: url)
        XCTAssertThrowsError(try Scanner.digest(snapshot, deadline: Date().addingTimeInterval(2)))
    }
    func testNonexistentAllowedRootCannotAuthorizeOtherPaths() throws {
        let root = try fixture(), vault = try fixture()
        let file = try file(root, "a", "keep")
        let store = try RecoveryStore(directory: vault)
        XCTAssertThrowsError(try store.move(FileSnapshot.capture(file), allowedRoots: [root.appendingPathComponent("does-not-exist")]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }
    func testApplicationResourcesUseExactBundleIdentifier() async throws {
        let root = try fixture()
        let app = root.appendingPathComponent("Example.app")
        let home = root.appendingPathComponent("home")
        let plist: [String: String] = ["CFBundleIdentifier": "org.example.editor", "CFBundleShortVersionString": "1"]
        let info = try file(app, "Contents/Info.plist", "")
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: info)
        _ = try file(home, "Library/Preferences/org.example.editor.plist", "owned")
        _ = try file(home, "Library/Caches/org.example.editor/data", "cache")
        _ = try file(home, "Library/Caches/org.example.editor-other/data", "unrelated")
        _ = try file(home, "Library/Group Containers/shared/data", "shared")
        let report = try await Scanner().applicationResources(app: app, home: home)
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertTrue(report.findings.allSatisfy { $0.reason.contains("org.example.editor") })
        XCTAssertFalse(report.findings.contains { $0.path.contains("editor-other") || $0.path.contains("Group Containers") })
    }
    func testApplicationResourcesRejectPathShapedBundleIdentifier() async throws {
        let root = try fixture(), app = root.appendingPathComponent("Bad.app")
        let info = try file(app, "Contents/Info.plist", "")
        let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "../../escape"], format: .xml, options: 0)
        try data.write(to: info)
        do { _ = try await Scanner().applicationResources(app: app, home: root); XCTFail("Invalid identifier accepted") }
        catch { XCTAssertTrue(error is CareError) }
    }
    func testSpaceMapAggregatesImmediateFoldersAndPackageContents() async throws {
        let root = try fixture()
        _ = try file(root, "folder/a", "123")
        _ = try file(root, "folder/b", "45")
        _ = try file(root, "Example.app/Contents/data", "1234567")
        let report = try await Scanner().scan(.space, root: root)
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertEqual(report.totalLogicalBytes, 12)
        XCTAssertEqual(report.findings.map(\.bytes), [7, 5])
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
    }
}
