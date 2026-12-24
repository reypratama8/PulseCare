import XCTest
import PulseCore
@testable import PulseCare

/// Problems found by clicking through the app.
@MainActor final class ClickThroughWorkflowTests: XCTestCase {
    private func model(_ files: [String]) throws -> CareModel {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        let suite = "org.pulsecare.validation." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at: home); preferences.removePersistentDomain(forName: suite) }
        for path in files {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(path.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: url.path)
        }
        return CareModel(home: home, recoveryDirectory: home.appendingPathComponent("vault"), preferences: preferences)
    }
    private func feature(_ id: String) throws -> Feature { try XCTUnwrap(FeatureCatalog.all.first { $0.id == id }) }
    private func finish(_ model: CareModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy, "Work did not complete")
    }

    func testResultsAndTicksAreStillThereAfterVisitingAnotherSection() async throws {
        let model = try model(["Library/Caches/tool/a", "Library/Logs/tool/b"])
        model.navigate(.cleanup); model.choose(try feature("cleanup.cache"))
        model.scan(); try await finish(model)
        model.selectAll()
        let ticked = model.selection
        XCTAssertEqual(ticked.count, 1)

        model.navigate(.space)
        XCTAssertNil(model.report); XCTAssertTrue(model.selection.isEmpty)
        model.navigate(.cleanup)
        XCTAssertEqual(model.feature.id, "cleanup.cache")
        XCTAssertEqual(model.report?.findings.count, 1)
        XCTAssertEqual(model.groups.count, 1)
        XCTAssertEqual(model.selection, ticked)

        model.choose(try feature("cleanup.logs"))
        XCTAssertNil(model.report)
        model.choose(try feature("cleanup.cache"))
        XCTAssertEqual(model.report?.findings.count, 1)
    }
    func testNeverTouchAlsoAppliesToResultsKeptForAnotherSection() async throws {
        let model = try model(["Library/Caches/tool/a"])
        model.navigate(.smart); model.scan(); try await finish(model)
        let path = try XCTUnwrap(model.report?.findings.first { $0.category == "User caches" }).path
        model.navigate(.cleanup)
        model.neverTouch(path)
        model.navigate(.smart)
        XCTAssertNotNil(model.report)
        XCTAssertFalse(try XCTUnwrap(model.report).findings.contains { $0.path == path })
    }
    func testSearchFiltersRowsAndSelectAllFollowsIt() async throws {
        let model = try model(["Library/Caches/com.example.Editor/a", "Library/Caches/org.other/b"])
        model.navigate(.cleanup); model.choose(try feature("cleanup.cache")); model.scan(); try await finish(model)
        XCTAssertEqual(model.shownGroups().count, 2)
        model.search = "editor"
        XCTAssertEqual(model.shownGroups().map(\.name), ["com.example.Editor"])
        model.selectAll()
        XCTAssertEqual(model.chosen.count, 1)
        // The home folder is part of every path, so it must not match everything.
        model.search = model.home.lastPathComponent
        XCTAssertTrue(model.shownGroups().isEmpty)
        model.navigate(.space)
        XCTAssertEqual(model.search, "")
    }
    func testSearchFindsFilesInFlatLists() async throws {
        let model = try model(["Downloads/Invoice.pdf", "Downloads/photo.jpg"])
        model.navigate(.clutter); model.choose(try feature("clutter.downloads")); model.scan(); try await finish(model)
        model.search = "invoice"; model.selectAll()
        XCTAssertEqual(model.chosen.map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["Invoice.pdf"])
    }
    func testSecondScanKnowsHowLongItWillTake() async throws {
        let model = try model((0..<600).map { "Downloads/\($0)" })
        model.navigate(.clutter); model.choose(try feature("clutter.downloads"))
        model.scan(); XCTAssertNil(model.work?.fraction); try await finish(model)
        XCTAssertNil(model.work)
        model.scan(); XCTAssertNotNil(model.work?.expected); try await finish(model)
    }
    func testTimeLeftIsShownOnceItCanBeEstimated() {
        let start = Date(); var work = WorkProgress(ScanProgress(title: "Moving to Trash", total: 100), now: start)
        XCTAssertNil(work.timeLeft(now: start))
        work.update(ScanProgress(title: "Moving to Trash", done: 50, total: 100), now: start.addingTimeInterval(30))
        XCTAssertEqual(work.timeLeft(now: start.addingTimeInterval(30)), "About 30 seconds left")
        XCTAssertFalse(work.mayBeWaiting(now: start.addingTimeInterval(31))); XCTAssertTrue(work.mayBeWaiting(now: start.addingTimeInterval(37)))
        work.update(ScanProgress(title: "Moving to Trash", done: 10, total: 100), now: start.addingTimeInterval(31))
        XCTAssertEqual(work.fraction, 0.5)
    }

    func testMoveConfirmationSaysWhenPutBackWillNotWork() throws {
        let model = try model([".Trash/old"]), trash = model.home.appendingPathComponent(".Trash").path
        for id in ["cleanup.cache", "applications.uninstall"] {
            model.choose(try feature(id))
            XCTAssertFalse(model.moveConfirmation.contains("Full Disk Access"), id)
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: trash)
            let blocked = model.moveConfirmation
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: trash)
            XCTAssertTrue(blocked.contains("Put Back needs Full Disk Access"), "\(id): \(blocked)")
        }
    }
}
