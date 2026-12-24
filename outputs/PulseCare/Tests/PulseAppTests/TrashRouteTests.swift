import XCTest
@testable import PulseCore
@testable import PulseCare

/// Exercises the route behind the "Move to Trash" button. Files live on a disposable disk image,
/// so macOS uses that volume's own Trash and the developer's Trash is never touched.
@MainActor final class TrashRouteTests: XCTestCase {
    nonisolated(unsafe) private static var folder: URL?
    nonisolated(unsafe) private static var volume: URL?

    override class func setUp() {
        super.setUp()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("PulseCareTrash-" + UUID().uuidString)
        let mount = folder.appendingPathComponent("mount"), image = folder.appendingPathComponent("image.dmg")
        try? FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        self.folder = folder
        guard hdiutil(["create", "-size", "60m", "-fs", "APFS", "-volname", "PulseCareTrash", image.path]),
              hdiutil(["attach", image.path, "-nobrowse", "-mountpoint", mount.path]) else { return }
        // Scan results use canonical paths (/private/var/…), so fixtures must as well.
        volume = (try? canonicalPath(mount.path)).map { URL(fileURLWithPath: $0) }
    }
    override class func tearDown() {
        var detached = true
        if let volume { detached = hdiutil(["detach", volume.path, "-force"]) }
        // Never remove the folder while the volume is still mounted inside it.
        if detached, let folder { try? FileManager.default.removeItem(at: folder) }
        volume = nil; folder = nil
        super.tearDown()
    }
    nonisolated private static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil"); process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit(); return process.terminationStatus == 0
    }

    private func home() throws -> URL {
        guard let volume = Self.volume else { throw XCTSkip("A disposable disk image could not be mounted, so the Trash route was not exercised.") }
        let home = volume.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }
    @discardableResult private func write(_ home: URL, _ path: String, _ text: String, daysOld: Double = 30) throws -> URL {
        let url = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86400)], ofItemAtPath: url.path)
        return url
    }
    private func model(_ home: URL) -> CareModel {
        CareModel(home: home, recoveryDirectory: home.appendingPathComponent("vault"), preferences: UserDefaults(suiteName: "org.pulsecare.validation." + UUID().uuidString)!)
    }
    private func finish(_ model: CareModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(model.busy, "Work did not complete")
    }
    private func scan(_ model: CareModel, _ id: String, root: URL? = nil) async throws {
        let feature = try XCTUnwrap(FeatureCatalog.all.first { $0.id == id })
        model.navigate(feature.module); model.choose(feature)
        if let root { model.root = root }
        model.scan(); try await finish(model)
    }
    private func trashSelection(_ model: CareModel) async throws {
        XCTAssertFalse(model.chosen.isEmpty, "The test selected nothing")
        model.recoverSelected(toTrash: true); try await finish(model)
    }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func installedApp(_ home: URL) throws -> (app: URL, preferences: URL, data: URL) {
        let app = home.appendingPathComponent("Apps/Fixture.app")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.pulsecare.fixture"], format: .xml, options: 0)
        try write(home, "Apps/Fixture.app/Contents/Info.plist", String(decoding: info, as: UTF8.self))
        return (app, try write(home, "Library/Preferences/org.pulsecare.fixture.plist", "settings"),
                try write(home, "Library/Application Support/org.pulsecare.fixture/data.db", "personal data"))
    }

    func testUninstallLeavesAppDataWhenTheAppCannotBeMoved() async throws {
        let home = try home(), fixture = try installedApp(home), model = model(home)
        // Same refusal as an app installed by an administrator: no write permission on the bundle.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.app.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.app.path) }
        try await scan(model, "applications.uninstall", root: fixture.app)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        XCTAssertEqual(model.chosen.count, 3)
        try await trashSelection(model)

        XCTAssertTrue(exists(fixture.app))
        XCTAssertTrue(exists(fixture.preferences))
        XCTAssertTrue(exists(fixture.data))
        XCTAssertEqual(model.report?.findings.count, 3)
        XCTAssertTrue(model.message.contains("None of its files were moved"), model.message)
    }

    func testUninstallMovesTheAppAndFilesToTrashAndRemembersWhereTheyCameFrom() async throws {
        let home = try home(), fixture = try installedApp(home), model = model(home)
        try await scan(model, "applications.uninstall", root: fixture.app)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        try await trashSelection(model)
        for url in [fixture.app, fixture.preferences, fixture.data] { XCTAssertFalse(exists(url), url.path) }

        // A new model reads the list back from disk, as it would after relaunching the app.
        let reopened = self.model(home)
        reopened.loadRecovery()
        XCTAssertEqual(reopened.trashRecords.count, 1)
        let items = try XCTUnwrap(reopened.trashRecords.first).items
        XCTAssertEqual(Set(items.map(\.original)), Set([fixture.app, fixture.preferences, fixture.data].map(\.path)))
        let data = URL(fileURLWithPath: try XCTUnwrap(items.first { $0.original == fixture.data.path }?.trashed))
        XCTAssertTrue(data.path.contains("/.Trashes/"), data.path)
        XCTAssertEqual(try String(contentsOf: data, encoding: .utf8), "personal data")
    }

    func testSmartCareMovesOnlyTheSelectedFileToTrash() async throws {
        let home = try home(), model = model(home)
        let selected = try write(home, "Library/Caches/selected", "cache"), unselected = try write(home, "Library/Logs/unselected", "log")
        try await scan(model, "smart.quick")
        model.selection = [selected.path]
        try await trashSelection(model)
        XCTAssertFalse(exists(selected))
        XCTAssertTrue(exists(unselected))
        model.loadRecovery()
        XCTAssertEqual(model.trashRecords.flatMap(\.items).map(\.original), [selected.path])
        XCTAssertFalse(model.message.contains("Put Back"), model.message)
    }

    func testNothingMovesWhenTheOriginalLocationCannotBeRecorded() async throws {
        let home = try home(), model = model(home), file = try write(home, "Library/Caches/blob", "cache")
        try await scan(model, "smart.quick")
        model.selection = [file.path]
        try write(home, "vault", "a file where the record folder should be")
        try await trashSelection(model)
        XCTAssertTrue(exists(file))
        XCTAssertEqual(model.report?.findings.count, 1)
    }

    func testFailedMovesAreNotListedAsTrashed() async throws {
        let home = try home(), model = model(home), file = try write(home, "Library/Caches/blob", "cache")
        try await scan(model, "smart.quick")
        model.selection = [file.path]
        try Data("changed".utf8).write(to: file)
        try await trashSelection(model)
        XCTAssertTrue(exists(file))
        model.loadRecovery()
        XCTAssertTrue(model.trashRecords.isEmpty)
    }

    func testOlderRecoveryItemKeepsItsOriginalLocationWhenTrashed() async throws {
        let home = try home(), model = model(home), file = try write(home, "Library/Caches/blob", "cache")
        try await scan(model, "smart.quick")
        model.selection = [file.path]
        model.recoverSelected(); try await finish(model)
        model.trash(try XCTUnwrap(model.recoveryEntries.first))
        let deadline = Date().addingTimeInterval(10)
        while !model.recoveryEntries.isEmpty && Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(model.recoveryEntries.isEmpty, model.message)
        model.loadRecovery()
        let item = try XCTUnwrap(model.trashRecords.first?.items.first)
        XCTAssertEqual(item.original, file.path)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: try XCTUnwrap(item.trashed)), encoding: .utf8), "cache")
    }

    func testClearingTheTrashListLeavesTrashedFilesAlone() async throws {
        let home = try home(), model = model(home), file = try write(home, "Library/Caches/blob", "cache")
        try await scan(model, "smart.quick")
        model.selection = [file.path]
        try await trashSelection(model)
        model.loadRecovery()
        let trashed = URL(fileURLWithPath: try XCTUnwrap(model.trashRecords.first?.items.first?.trashed))
        model.clearTrashRecords()
        XCTAssertTrue(model.trashRecords.isEmpty)
        model.loadRecovery()
        XCTAssertTrue(model.trashRecords.isEmpty)
        XCTAssertTrue(exists(trashed))
    }

    func testDuplicateStaysWhenTheKeptCopyIsDeletedAfterTheScan() async throws {
        let home = try home(), kept = try write(home, "a", "same"), duplicate = try write(home, "b", "same"), model = model(home)
        try await scan(model, "clutter.duplicates", root: home)
        try FileManager.default.removeItem(at: kept)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        XCTAssertEqual(model.chosen.count, 1)
        try await trashSelection(model)
        XCTAssertTrue(exists(duplicate))
        XCTAssertTrue(model.message.contains("copy to keep"), model.message)
    }

    func testDuplicateStaysWhenTheKeptCopyIsEditedAfterTheScan() async throws {
        let home = try home(), kept = try write(home, "a", "same"), duplicate = try write(home, "b", "same"), model = model(home)
        try await scan(model, "clutter.duplicates", root: home)
        try Data("edited".utf8).write(to: kept)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        XCTAssertEqual(model.chosen.count, 1)
        try await trashSelection(model)
        XCTAssertTrue(exists(duplicate))
    }

    func testDeveloperCacheMovesToTrashAndComesBack() async throws {
        let home = try home(), model = model(home)
        let file = try write(home, "go/pkg/mod/module/a.go", "package a")
        try await scan(model, "cleanup.devtools", root: home)
        model.selectAll()
        try await trashSelection(model)
        XCTAssertFalse(exists(home.appendingPathComponent("go/pkg/mod")))
        model.loadRecovery()
        let record = try XCTUnwrap(model.trashRecords.first)
        model.putBack(try XCTUnwrap(record.items.first), from: record)
        XCTAssertTrue(exists(file), model.message)
        XCTAssertTrue(model.trashRecords.isEmpty)
    }
    func testProjectBuildFolderMovesToTrash() async throws {
        let home = try home(), model = model(home)
        try write(home, "web/package.json", "{}"); try write(home, "web/node_modules/a.js", "a")
        try await scan(model, "cleanup.projects", root: home)
        model.selectAll()
        try await trashSelection(model)
        XCTAssertFalse(exists(home.appendingPathComponent("web/node_modules")), model.message)
        XCTAssertTrue(exists(home.appendingPathComponent("web/package.json")))
    }
    func testNeverTouchHidesAnItemAndSurvivesRelaunch() async throws {
        let home = try home()
        let defaults = UserDefaults(suiteName: "org.pulsecare.validation." + UUID().uuidString)!
        func open() -> CareModel { CareModel(home: home, recoveryDirectory: home.appendingPathComponent("vault"), preferences: defaults) }
        let kept = try write(home, "Downloads/keep.zip", "keep"), other = try write(home, "Downloads/other.zip", "other")
        let model = open()
        try await scan(model, "clutter.downloads", root: home.appendingPathComponent("Downloads"))
        model.selectAll()
        model.neverTouch(kept.path)
        XCTAssertEqual(model.report?.findings.map(\.path), [other.path])
        XCTAssertEqual(model.chosen.map(\.path), [other.path])
        let relaunched = open()
        try await scan(relaunched, "clutter.downloads", root: home.appendingPathComponent("Downloads"))
        XCTAssertEqual(relaunched.report?.findings.map(\.path), [other.path])
        relaunched.allowAgain(kept.path)
        try await scan(relaunched, "clutter.downloads", root: home.appendingPathComponent("Downloads"))
        XCTAssertEqual(relaunched.report?.findings.count, 2)
    }
    func testAppNeedingAdminAccessIsHandedToFinderBeforeItsFiles() async throws {
        let home = try home(), fixture = try installedApp(home), model = model(home)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.app.path)
        let parked = home.appendingPathComponent("parked.app")
        // Stands in for Finder, which can move an app that needs a password.
        model.finderTrash = { path in
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
            try FileManager.default.moveItem(atPath: path, toPath: parked.path)
            return parked.path
        }
        model.needsAdministrator = { _ in true }
        try await scan(model, "applications.uninstall", root: fixture.app)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        try await trashSelection(model)
        for url in [fixture.app, fixture.preferences, fixture.data] { XCTAssertFalse(exists(url), "\(url.path) \(model.message)") }
    }
    func testCancellingTheFinderPasswordPromptLeavesEverything() async throws {
        let home = try home(), fixture = try installedApp(home), model = model(home)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: fixture.app.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fixture.app.path) }
        model.finderTrash = { _ in throw ActionError("User canceled.") }
        model.needsAdministrator = { _ in true }
        try await scan(model, "applications.uninstall", root: fixture.app)
        model.selection = Set(try XCTUnwrap(model.report).findings.map(\.id))
        try await trashSelection(model)
        for url in [fixture.app, fixture.preferences, fixture.data] { XCTAssertTrue(exists(url), url.path) }
        XCTAssertTrue(model.message.contains("None of its files were moved"), model.message)
    }

    func testCacheOfARunningAppStaysAndOtherFilesStillMove() async throws {
        let home = try home(), model = model(home)
        let busy = try write(home, "Library/Caches/com.example.Editor/index", "a")
        let idle = try write(home, "Library/Caches/org.example.old/thumb", "b")
        model.runningApps = { [("com.example.Editor", "Editor")] }
        try await scan(model, "cleanup.cache", root: home)
        model.selectAll()
        try await trashSelection(model)
        XCTAssertTrue(exists(busy)); XCTAssertFalse(exists(idle), model.message)
        XCTAssertTrue(model.message.contains("Quit Editor"), model.message)
    }
    func testDeveloperCacheInUseStays() async throws {
        let home = try home(), model = model(home)
        let file = try write(home, "go/pkg/mod/module/a.go", "package a")
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        try await scan(model, "cleanup.devtools", root: home)
        model.selectAll()
        try await trashSelection(model)
        XCTAssertTrue(exists(file)); XCTAssertTrue(model.message.contains("is using this folder"), model.message)
    }

    func testTickingARowSelectsItsFilesAndPutBackAllReturnsThem() async throws {
        let home = try home(), model = model(home)
        let tool = [try write(home, "Library/Caches/com.example.tool/a", "a"), try write(home, "Library/Caches/com.example.tool/deep/b", "bb")]
        let other = try write(home, "Library/Caches/org.example.other/c", "c")
        model.runningApps = { [] }
        try await scan(model, "cleanup.cache", root: home)
        let row = try XCTUnwrap(model.groups.first { $0.name == "com.example.tool" })
        XCTAssertEqual(model.ticked(row), .none)
        model.toggle(row)
        XCTAssertEqual(model.ticked(row), .all)
        XCTAssertEqual(model.chosen.count, 2)
        XCTAssertEqual(model.selectedBytes, 3)
        model.selection.remove(try XCTUnwrap(row.findings.first).id)
        XCTAssertEqual(model.ticked(row), .some)
        model.toggle(row)
        XCTAssertEqual(model.ticked(row), .all)
        try await trashSelection(model)
        XCTAssertFalse(exists(tool[0])); XCTAssertFalse(exists(tool[1])); XCTAssertTrue(exists(other))
        XCTAssertEqual(model.groups.map(\.name), ["org.example.other"])
        model.loadRecovery()
        model.putBackAll(try XCTUnwrap(model.trashRecords.first)); try await finish(model)
        XCTAssertTrue(exists(tool[0])); XCTAssertTrue(exists(tool[1]), model.message)
        XCTAssertTrue(model.trashRecords.isEmpty)
    }
    func testStoppingAMoveKeepsTheRestAndRecordsWhatMoved() async throws {
        let home = try home(), model = model(home), files = 800
        for index in 0..<files { try write(home, "Library/Caches/tool/\(index)", "x") }
        model.runningApps = { [] }
        try await scan(model, "cleanup.cache", root: home)
        model.selectAll()
        func left() -> Int { ((try? FileManager.default.contentsOfDirectory(atPath: home.path + "/Library/Caches/tool")) ?? []).count }
        XCTAssertFalse(model.canStop)
        model.recoverSelected(toTrash: true)
        XCTAssertTrue(model.canStop)
        while left() == files && model.busy { try await Task.sleep(nanoseconds: 1_000_000) }
        model.stop(); try await finish(model)
        let remaining = left()
        XCTAssertGreaterThan(remaining, 0); XCTAssertLessThan(remaining, files)
        XCTAssertTrue(model.message.contains("Stopped. The other \(remaining) item"), model.message)
        XCTAssertEqual(model.report?.findings.count, remaining); XCTAssertFalse(model.canStop); XCTAssertFalse(model.stopping)
        model.loadRecovery()
        XCTAssertEqual(model.trashRecords.first?.items.filter(\.canPutBack).count, files - remaining)
        model.putBackAll(try XCTUnwrap(model.trashRecords.first)); try await finish(model)
        XCTAssertEqual(left(), files); XCTAssertTrue(model.trashRecords.isEmpty, model.message)
    }
    func testManyFailuresWithOneCauseAreReportedOnce() {
        let lines = CareModel.summary(of: [("/a", "Quit Chrome first."), ("/b", "Quit Chrome first."), ("/c", "Changed.")])
        XCTAssertEqual(lines, ["2 items: Quit Chrome first. For example /a", "/c: Changed."])
    }
}
