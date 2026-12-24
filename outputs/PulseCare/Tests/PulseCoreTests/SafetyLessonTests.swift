import XCTest
@testable import PulseCore

/// Each test is a way another cleaner is known to have lost someone's data (Mole's docs/incidents.md).
final class SafetyLessonTests: XCTestCase {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-lessons-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return URL(fileURLWithPath: try canonicalPath(url.path))
    }
    @discardableResult private func write(_ root: URL, _ path: String, _ text: String = "data", daysOld: Double = 30) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -daysOld * 86400)], ofItemAtPath: url.path)
        return url
    }
    private func movable(_ report: ScanReport) -> [String] {
        report.findings.filter(\.recoverable).map { String($0.path.dropFirst(report.root.count + 1)) }.sorted()
    }

    func testCacheFoldersHoldingInstalledSoftwareOrModelsCannotBeMovedFileByFile() async throws {
        let home = try fixture()
        for path in ["Library/Caches/Cypress/13/Cypress/binary", "Library/Caches/camoufox/version.json",
                     "Library/Caches/Coursier/jdk/bin/java", "Library/Caches/pdm/packages/a", "Library/Caches/Buzz/model.bin",
                     "Library/Caches/ms-playwright/chromium/chrome", "Library/Caches/CocoaPods/Pods/a",
                     "Library/Caches/com.example.tool/thumb.db"] { try write(home, path) }
        let report = try await Scanner().scan(.cleanup, root: home)
        XCTAssertEqual(report.findings.count, 8)
        XCTAssertEqual(movable(report), ["Library/Caches/com.example.tool/thumb.db"])
    }
    func testCacheOfARunningAppIsRecognised() {
        let running = [("com.google.Chrome", "Google Chrome"), ("com.example.Editor", "Editor")]
        for path in ["/h/Library/Caches/Google/Chrome/Default/x", "/h/Library/Caches/com.example.Editor/x",
                     "/h/Library/Caches/com.example.Editor.helper/x", "/h/Library/Containers/com.example.Editor/Data/Library/Caches/x",
                     "/h/Library/Application Support/Google/Chrome/Default/Code Cache/x"] {
            XCTAssertNotNil(RunningApps.owner(of: path, running: running), path)
        }
        for path in ["/h/Library/Caches/com.example.EditorPro/x", "/h/Documents/Editor/x",
                     "/h/Library/Application Support/Editor/project.db"] {
            XCTAssertNil(RunningApps.owner(of: path, running: running), path)
        }
    }
    func testFolderWithAnOpenFileIsInUse() throws {
        let home = try fixture()
        let file = try write(home, "cache/open.bin")
        XCTAssertNil(try OpenFiles.holder(of: home.appendingPathComponent("cache").path))
        let handle = try FileHandle(forReadingFrom: file); defer { try? handle.close() }
        XCTAssertNotNil(try OpenFiles.holder(of: home.appendingPathComponent("cache").path))
    }
    func testBuildNamedFolderThatIsItselfASourceProjectIsNotOffered() async throws {
        let home = try fixture()
        try write(home, "ws/Cargo.toml"); try write(home, "ws/target/Cargo.toml"); try write(home, "ws/target/src/lib.rs")
        let report = try await Scanner().scan(.projects, root: home)
        XCTAssertTrue(report.findings.isEmpty)
    }
    func testProjectScanStaysOutOfCloudFolders() async throws {
        let home = try fixture()
        for folder in ["Dropbox", "OneDrive - Work", "Google Drive"] {
            try write(home, "\(folder)/web/package.json"); try write(home, "\(folder)/web/node_modules/a.js")
        }
        let report = try await Scanner().scan(.projects, root: home)
        XCTAssertTrue(report.findings.isEmpty)
    }
    func testBuildFolderUsedByAStartupJobStays() async throws {
        let home = try fixture()
        try write(home, "bot/package.json"); try write(home, "bot/node_modules/a.js")
        let job = try PropertyListSerialization.data(fromPropertyList: ["Label": "x", "ProgramArguments": ["/usr/local/bin/node", home.path + "/bot/index.js"]], format: .xml, options: 0)
        try write(home, "Library/LaunchAgents/x.plist", String(decoding: job, as: UTF8.self))
        let report = try await Scanner().scan(.projects, root: home)
        XCTAssertEqual(report.findings.map(\.recoverable), [false])
    }
    func testFilesSharedWithAnotherCopyOfTheAppAreNotRemovable() async throws {
        let home = try fixture()
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.pulsecare.twin"], format: .xml, options: 0)
        for app in ["Apps/Twin.app", "Apps/Twin Beta.app"] { try write(home, "\(app)/Contents/Info.plist", String(decoding: info, as: UTF8.self)) }
        try write(home, "Library/Preferences/org.pulsecare.twin.plist")
        let report = try await Scanner().applicationResources(app: home.appendingPathComponent("Apps/Twin.app"), home: home, includeBundle: true)
        XCTAssertEqual(report.findings.filter(\.recoverable).map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["Twin.app"])
    }
    func testCloudFilesSayTheyDisappearFromOtherDevices() async throws {
        let home = try fixture()
        try write(home, "Library/Mobile Documents/com~apple~CloudDocs/a.txt")
        let report = try await Scanner().scan(.downloads, root: home.appendingPathComponent("Library/Mobile Documents"))
        XCTAssertTrue(report.findings.first?.reason.contains("other devices") == true)
    }
    func testOpenWithRepairNeverRegistersEveryAppAgain() {
        // Registering everything again makes running VPN network extensions look reinstalled.
        for command in MaintenanceAction.repairOpenWith.commands() { XCTAssertFalse(command.arguments.contains("-r"), "\(command.arguments)") }
        XCTAssertFalse(MaintenanceAction.repairOpenWith.commands().isEmpty)
    }
    func testPermanentRemovalsAreWrittenDown() throws {
        let home = try fixture()
        let store = try RecoveryStore(directory: home.appendingPathComponent("vault"))
        try store.log("Deleted from Trash", items: ["/a", "/b"])
        try store.log("Deleted simulator", items: ["/c"])
        try store.log("Nothing", items: [])
        let history = try store.history()
        XCTAssertEqual(history.map(\.action), ["Deleted simulator", "Deleted from Trash"])
        XCTAssertEqual(history.last?.items, ["/a", "/b"])
    }
}
