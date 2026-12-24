import XCTest
import AppKit
import SwiftUI
@testable import PulseCore
@testable import PulseCare

@MainActor final class ActionWorkflowTests: XCTestCase {
    private func setup() throws -> (home: URL, model: CareModel) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-ui-\(UUID().uuidString)")
        let home = base.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let suite = "pulse-ui-\(UUID().uuidString)"
        addTeardownBlock { try? FileManager.default.removeItem(at: base); UserDefaults.standard.removePersistentDomain(forName: suite) }
        let resolved = URL(fileURLWithPath: realPath(home.path))
        return (resolved, CareModel(home: resolved, recoveryDirectory: base.appendingPathComponent("vault"), preferences: UserDefaults(suiteName: suite)!))
    }
    private func realPath(_ path: String) -> String { let p = realpath(path, nil)!; defer { free(p) }; return String(cString: p) }
    @discardableResult private func write(_ home: URL, _ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("data".utf8).write(to: url); return url
    }
    private func wait(_ done: @escaping @MainActor () -> Bool) async throws {
        for _ in 0..<600 where !done() { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(done())
    }
    private func open(_ model: CareModel, _ id: String) throws {
        let feature = try XCTUnwrap(FeatureCatalog.all.first { $0.id == id })
        model.navigate(feature.module); model.choose(feature)
    }

    func testTrashReviewDeletesSelectedItemsAndEmptiesTheRestAfterListingThem() async throws {
        let (home, model) = try setup()
        for name in ["a", "b", "c"] { try write(home, ".Trash/\(name)") }
        try open(model, "cleanup.trash"); model.scan(); try await wait { !model.busy }
        XCTAssertEqual(model.directAction.map { "\($0)" }, "deleteFromTrash")
        XCTAssertTrue(model.directChosen.isEmpty, "Nothing is preselected")
        model.selection = [try XCTUnwrap(model.report?.findings.first { $0.path.hasSuffix("/a") }).id]
        XCTAssertTrue(model.chosen.isEmpty, "Trash items must never reach the Move to Trash route")
        model.performDirectAction(); try await wait { !model.busy }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path + "/.Trash/a"))
        XCTAssertEqual(model.report?.findings.count, 2)
        model.prepareToEmptyTrash(); try await wait { model.trashToEmpty != nil }
        XCTAssertEqual(model.trashToEmpty?.count, 2)
        model.emptyTrash(try XCTUnwrap(model.trashToEmpty)); try await wait { !model.busy }
        XCTAssertEqual(try TrashBin.items(home: home), [])
        model.loadRecovery()
        XCTAssertEqual(model.removals.map(\.action), ["Emptied Trash", "Deleted from Trash"])
        XCTAssertEqual(model.removals.last?.items.map { URL(fileURLWithPath: $0).lastPathComponent }, ["a"])
        XCTAssertTrue(model.message.contains("Permanently deleted 2 of 2"), model.message)
    }
    func testSelectionIsNotActionableOnReadOnlyReviews() async throws {
        let (home, model) = try setup()
        try write(home, "Library/LaunchAgents/com.example.plist")
        try open(model, "performance.login"); model.scan(); try await wait { !model.busy }
        XCTAssertNil(model.directAction)
        model.selectAll(); XCTAssertTrue(model.selection.isEmpty)
    }
    func testCloudScanOffersRemoveDownloadAndKeepsUnsyncedFiles() async throws {
        let (home, model) = try setup()
        let file = try write(home, "Library/Mobile Documents/com~apple~CloudDocs/notes.txt")
        try open(model, "cloud.evict"); model.scan(); try await wait { !model.busy }
        model.selectAll(); XCTAssertEqual(model.directChosen.count, 1)
        model.performDirectAction(); try await wait { !model.busy }
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(model.message.contains("local copy of 0 of 1"), model.message)
    }
    func testPrivacyPanelListsDeletesAndForgetsOnNavigation() async throws {
        let (home, model) = try setup()
        let history = try write(home, ".zsh_history")
        try open(model, "protection.recent"); model.findPrivacyItems(); try await wait { !model.busy }
        model.selection = [try XCTUnwrap(model.privacyItems?.first).id]
        model.removePrivacyItems(); try await wait { !model.busy }
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path))
        XCTAssertEqual(model.privacyItems?.count, 0)
        model.navigate(.cleanup)
        XCTAssertNil(model.privacyItems)
    }
    func testSmartCareReportsSecurityFindingsOnce() async throws {
        let (home, model) = try setup()
        try write(home, "Library/LaunchAgents/com.genieo.agent.plist")
        model.scan(); try await wait { !model.busy && !model.securityChecks.isEmpty }
        let found = try XCTUnwrap(model.report?.findings.filter { $0.path.hasSuffix("com.genieo.agent.plist") })
        XCTAssertEqual(found.map(\.category), ["Name of known adware"])
    }
    func testDeletedTrashItemsLeaveTheRecoveryList() async throws {
        let (home, model) = try setup()
        let vault = model.recoveryDirectory
        let store = try RecoveryStore(directory: vault)
        let trashed = try write(home, ".Trash/report.txt")
        var record = TrashRecord(originals: [home.path + "/Documents/report.txt"])
        record.items[0].trashed = trashed.path
        try store.save(record)
        model.emptyTrash([trashed]); try await wait { !model.busy }
        XCTAssertEqual(try store.trashRecords().count, 0)
    }
    func testHealthKeepsTheLastReadingForTheNetworkRate() async throws {
        let (_, model) = try setup()
        try open(model, "dashboard.network")
        model.refreshHealth(); try await wait { !model.busy }
        XCTAssertNil(model.networkRate)
        model.refreshHealth(); try await wait { !model.busy }
        XCTAssertNotNil(model.networkRate)
        XCTAssertFalse(try XCTUnwrap(model.health).topProcesses.isEmpty)
    }
    func testCancellingClearsTheWorkingMessage() async throws {
        let (_, model) = try setup()
        try open(model, "cloud.icloud"); model.inspectLocalCloud(); model.cancel()
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.message, "")
    }
    func testEveryFeatureScreenRenders() async throws {
        let (_, model) = try setup()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: CareView(model: model))
        defer { window.contentView = nil; window.close() }
        for feature in FeatureCatalog.all {
            model.navigate(feature.module); model.choose(feature)
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testSelectAllLeavesGitWorktreesForYouToPick() async throws {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pulse-select-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: home.appendingPathComponent("web/node_modules"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["web/package.json", "web/node_modules/a"] { try Data("x".utf8).write(to: home.appendingPathComponent(name)) }
        let model = CareModel(home: home, recoveryDirectory: home.appendingPathComponent("vault"), preferences: UserDefaults(suiteName: "org.pulsecare.validation." + UUID().uuidString)!)
        let main = home.appendingPathComponent(".hidden/main")
        try FileManager.default.createDirectory(at: main, withIntermediateDirectories: true)
        let git = ["-C", main.path, "-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        _ = try SystemCommand.output("/usr/bin/git", git + ["init", "-b", "main"], timeout: 30)
        _ = try SystemCommand.output("/usr/bin/git", git + ["commit", "--allow-empty", "-m", "x"], timeout: 30)
        _ = try SystemCommand.output("/usr/bin/git", git + ["worktree", "add", "-b", "side", home.appendingPathComponent("side").path], timeout: 30)
        model.report = try await Scanner().scan(.projects, root: home)
        XCTAssertEqual(model.report?.findings.filter(\.recoverable).count, 2)
        let folder = try XCTUnwrap(model.report?.findings.first { $0.category == "node_modules" })
        model.selectAll()
        XCTAssertEqual(model.selection, [folder.id])
    }
}
