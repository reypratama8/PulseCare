import XCTest
@testable import PulseCore

final class LocalInventoryTests: XCTestCase {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func write(_ root: URL, _ path: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    func testTrashRejectsChangedFileBeforeMovingIt() throws {
        let root = try fixture()
        let file = try write(root, "fixture.txt", Data("original".utf8))
        let snapshot = try FileSnapshot.capture(file)
        let replacement = Data("changed content".utf8)
        try replacement.write(to: file)
        XCTAssertThrowsError(try RecoveryStore.moveToTrash(snapshot, allowedRoots: [root])) { error in
            guard case CareError.changed = error else { return XCTFail("Unexpected error: \(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: file), replacement)
    }

    func testDeveloperAndSharedLaunchInventories() async throws {
        let root = try fixture()
        let plist = try PropertyListSerialization.data(fromPropertyList: [
            "Label": "org.fixture.job", "name": "Fixture simulator", "runtime": "Fixture runtime"
        ], format: .xml, options: 0)
        let cases: [(ScanKind, String, String, Data)] = [
            (.firmware, "Library/iTunes/iPad Software Updates/tablet.ipsw", "tablet.ipsw", Data("firmware".utf8)),
            (.xcodeArchives, "Library/Developer/Xcode/Archives/2026/Test.xcarchive/Info.plist", "Test.xcarchive", plist),
            (.simulatorDevices, "Library/Developer/CoreSimulator/Devices/00000000-0000-0000-0000-000000000001/device.plist", "00000000-0000-0000-0000-000000000001", plist),
            (.xcodeDeviceSupport, "Library/Developer/Xcode/watchOS DeviceSupport/Test/Symbols/file", "Test", Data("symbols".utf8)),
            (.sharedLaunchJobs, "System/Library/LaunchDaemons/org.fixture.job.plist", "org.fixture.job.plist", plist)
        ]
        _ = try write(root, "Library/iTunes/iPad Software Updates/personal.zip", Data("keep".utf8))
        _ = try write(root, "Library/Developer/CoreSimulator/Devices/device_set.plist", plist)
        for (kind, path, name, bytes) in cases {
            let original = try write(root, path, bytes)
            let report = try await Scanner().scan(kind, root: root)
            XCTAssertEqual(report.findings.count, 1, kind.rawValue)
            let finding = try XCTUnwrap(report.findings.first, kind.rawValue)
            XCTAssertEqual(URL(fileURLWithPath: finding.path).lastPathComponent, name)
            XCTAssertEqual(finding.recoverable, [.firmware, .xcodeArchives, .xcodeDeviceSupport].contains(kind))
            if kind == .xcodeArchives || kind == .xcodeDeviceSupport {
                XCTAssertTrue(RecoveryStore.isXcodeTrashDirectory(URL(fileURLWithPath: finding.path), allowedRoots: [root]))
                XCTAssertFalse(RecoveryStore.isXcodeTrashDirectory(URL(fileURLWithPath: report.root).appendingPathComponent("Documents/Test.xcarchive"), allowedRoots: [root]))
            }
            XCTAssertEqual(try Data(contentsOf: original), bytes)
            if kind == .firmware {
                let store = try RecoveryStore(directory: root.appendingPathComponent("Fixture Recovery"))
                let entry = try store.move(finding.snapshot, allowedRoots: [root])
                XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
                try store.restore(entry)
                XCTAssertEqual(try Data(contentsOf: original), bytes)
            }
            if kind == .simulatorDevices { XCTAssertTrue(finding.reason.contains("Fixture simulator")) }
        }
    }

    func testChatAttachmentReviewPreservesFilesAndExcludesMessageStores() async throws {
        let root = try fixture()
        let paths = ["Library/Group Containers/group.net.whatsapp.WhatsApp.shared/Message/Media/chat/photo.jpg", "Library/Group Containers/group.net.whatsapp.WhatsAppSMB.shared/Message/Media/chat/video.mp4", "Downloads/Telegram Desktop/audio.ogg", "Library/Messages/Attachments/message/file.pdf", "Library/Application Support/Signal/attachments.noindex/blob", "Documents/Zoom/session/recording.mp4"]
        for path in paths { _ = try write(root, path, Data("keep".utf8)) }
        _ = try write(root, "Library/Group Containers/group.net.whatsapp.WhatsApp.shared/ChatStorage.sqlite", Data("private".utf8))
        _ = try write(root, "Library/Messages/chat.db", Data("private".utf8))
        let report = try await Scanner().scan(.chatAttachments, root: root)
        XCTAssertEqual(report.findings.count, 6)
        XCTAssertFalse(report.partial)
        XCTAssertTrue(report.findings.allSatisfy { $0.recoverable })
        XCTAssertTrue(report.findings.contains { $0.category == "WhatsApp • Photo" })
        for path in paths { XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent(path)), Data("keep".utf8)) }
        let limited = try await Scanner().scan(.chatAttachments, root: root, limits: ScanLimits(maxFiles: 1))
        XCTAssertTrue(limited.partial)
    }

    func testAdditionalBrowserProfilesAreReadOnly() async throws {
        let root = try fixture()
        for name in ["Microsoft Edge", "BraveSoftware/Brave-Browser", "Arc/User Data", "com.operasoftware.Opera"] {
            _ = try write(root, "Library/Application Support/" + name + "/Default/History", Data("private".utf8))
        }
        let report = try await Scanner().scan(.privacy, root: root)
        XCTAssertEqual(Set(report.findings.map(\.category)), Set(["Edge", "Brave", "Arc", "Opera"]))
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
    }

    func testDeepCacheRejectsRedirectedTargetWithinHome() async throws {
        let root = try fixture().resolvingSymlinksInPath()
        let secret = try write(root, "Documents/private/secret.txt", Data("keep".utf8))
        let support = root.appendingPathComponent("Library/Application Support/Slack")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: support.appendingPathComponent("Cache"), withDestinationURL: secret.deletingLastPathComponent())
        let report = try await Scanner().scan(.deepCaches, root: root)
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertTrue(report.warnings.contains { $0.contains("redirected") })
        XCTAssertEqual(try Data(contentsOf: secret), Data("keep".utf8))
    }

    func testSandboxedCacheScanExcludesContainerDocumentsAndSettings() async throws {
        let root = try fixture()
        let base = "Library/Containers/org.example.app/Data/"
        let cache = try write(root, base + "Library/Caches/blob", Data("cache".utf8))
        let document = try write(root, base + "Documents/important.txt", Data("keep".utf8))
        _ = try write(root, base + "Library/Preferences/settings", Data("settings".utf8))
        let report = try await Scanner().scan(.deepCaches, root: root)
        XCTAssertEqual(report.findings.map(\.path), [try FileSnapshot.capture(cache).path])
        XCTAssertEqual(report.findings.first?.recoverable, true)
        XCTAssertEqual(try Data(contentsOf: document), Data("keep".utf8))
    }

    func testDeepCachesIncludeNumberedProfilesWithoutSessionData() async throws {
        let root = try fixture()
        let profile = "Library/Application Support/Google/Chrome/Profile 2/"
        _ = try write(root, profile + "GPUCache/blob", Data("cache".utf8))
        _ = try write(root, profile + "Local Storage/session", Data("keep".utf8))
        _ = try write(root, "Library/Application Support/Google/Chrome/Not a profile/Cache/blob", Data("ignore".utf8))

        let report = try await Scanner().scan(.deepCaches, root: root)
        XCTAssertEqual(report.findings.map(\.category), ["Chrome profile cache"])
        XCTAssertTrue(report.findings.first?.path.hasSuffix("Profile 2/GPUCache/blob") == true)
    }

    func testDeepCachesExcludeNeighboringAppDataAndPreserveFiles() async throws {
        let root = try fixture()
        let cache = try write(root, "Library/Application Support/Slack/Cache/blob", Data("cache".utf8))
        let session = try write(root, "Library/Application Support/Slack/Local Storage/session", Data("keep".utf8))
        let report = try await Scanner().scan(.deepCaches, root: root)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(report.findings.first?.category, "Slack cache")
        XCTAssertTrue(report.findings.allSatisfy { $0.recoverable })
        XCTAssertEqual(try Data(contentsOf: cache), Data("cache".utf8))
        XCTAssertEqual(try Data(contentsOf: session), Data("keep".utf8))
    }

    func testBackupDeviceMetadataAndMalformedFolderAreReported() async throws {
        let root = try fixture()
        let info = try PropertyListSerialization.data(fromPropertyList: ["Device Name": "Fixture phone", "Product Version": "18", "Product Type": "iPhone"], format: .binary, options: 0)
        let source = try write(root, "Library/Application Support/MobileSync/Backup/device/Info.plist", info)
        _ = try write(root, "Library/Application Support/MobileSync/Backup/broken/Info.plist", Data("broken".utf8))
        let report = try await Scanner().scan(.backups, root: root)
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertTrue(report.findings.contains { $0.reason.contains("Fixture phone") })
        XCTAssertTrue(report.findings.contains { $0.reason.contains("Malformed") })
        let candidate = try XCTUnwrap(report.findings.first(where: { $0.recoverable }))
        XCTAssertTrue(candidate.path.hasSuffix("/device"))
        XCTAssertTrue(RecoveryStore.isDeviceBackupTrashDirectory(URL(fileURLWithPath: candidate.path), allowedRoots: [root]))
        XCTAssertEqual(report.findings.filter(\.recoverable).count, 1)
        XCTAssertEqual(try Data(contentsOf: source), info)
    }

    func testTrashAggregatesFoldersAndFilesWithoutMovingAnything() async throws {
        let root = try fixture()
        let data = Data("fixture".utf8)
        let source = try write(root, ".Trash/folder/a", data)
        _ = try write(root, ".Trash/file", data)
        let report = try await Scanner().scan(.trash, root: root)
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertEqual(report.totalLogicalBytes, 14)
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
        XCTAssertEqual(try Data(contentsOf: source), data)
    }

    func testExternalTrashReviewIsBoundToTheCurrentUserAndReadOnly() async throws {
        let home = try fixture(), volume = home.resolvingSymlinksInPath()
        let source = try write(volume, ".Trashes/501/folder/file", Data("keep".utf8))
        _ = try write(volume, ".Trashes/502/other", Data("other user".utf8))
        let report = try await Scanner().externalTrashInventory(mountedVolumes: [volume], userID: "501")
        XCTAssertEqual(report.kind, .externalTrash)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertFalse(try XCTUnwrap(report.findings.first).recoverable)
        XCTAssertEqual(try Data(contentsOf: source), Data("keep".utf8))
        XCTAssertTrue(report.findings.first?.reason.contains("using Finder") == true)
    }

    func testExternalTrashRejectsRedirectedPerUserFolder() throws {
        let volume = try fixture(), outside = try fixture()
        try FileManager.default.createDirectory(at: volume.appendingPathComponent(".Trashes"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside.appendingPathComponent("501"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: volume.appendingPathComponent(".Trashes/501"), withDestinationURL: outside.appendingPathComponent("501"))
        XCTAssertFalse(Scanner.isSafeExternalTrashRoot(volume.appendingPathComponent(".Trashes/501")))
    }

    func testPeriodicJobReviewListsOnlyDeclaredLaunchdSchedules() async throws {
        let root = try fixture()
        let jobs = root.appendingPathComponent("Library/LaunchDaemons")
        try FileManager.default.createDirectory(at: jobs, withIntermediateDirectories: true)
        let scheduled = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.fixture.periodic", "StartInterval": 3600, "ProgramArguments": ["/usr/bin/true"]], format: .xml, options: 0)
        let unscheduled = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.fixture.on-demand", "ProgramArguments": ["/usr/bin/true"]], format: .xml, options: 0)
        let calendar = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.fixture.calendar", "StartCalendarInterval": ["Hour": 2, "Minute": 30]], format: .xml, options: 0)
        let malformed = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.fixture.bad", "StartInterval": "often"], format: .xml, options: 0)
        try scheduled.write(to: jobs.appendingPathComponent("scheduled.plist"))
        try unscheduled.write(to: jobs.appendingPathComponent("on-demand.plist"))
        try calendar.write(to: jobs.appendingPathComponent("calendar.plist"))
        try malformed.write(to: jobs.appendingPathComponent("malformed.plist"))
        let report = try await Scanner().scan(.periodicJobs, root: root)
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertTrue(report.findings.contains { $0.reason.contains("3600 seconds") })
        XCTAssertTrue(report.findings.contains { $0.reason.contains("Hour=2, Minute=30") })
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
    }

    func testInventoryRecognizesModelsDownloadsPluginsAndCaches() async throws {
        let root = try fixture()
        let data = Data("fixture".utf8)
        _ = try write(root, ".lmstudio/models/local.gguf", data)
        _ = try write(root, ".lmstudio/models/ignore.txt", data)
        _ = try write(root, "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/file.PDF", data)
        _ = try write(root, "Library/Caches/shared/file", data)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.fixture.plugin", "CFBundleShortVersionString": "2.0"], format: .binary, options: 0)
        _ = try write(root, "Library/Audio/Plug-Ins/Components/Test.component/Contents/Info.plist", info)
        let model = try await Scanner().scan(.aiModels, root: root)
        XCTAssertEqual(model.findings.count, 1)
        XCTAssertTrue(model.findings[0].category.contains("gguf"))
        let attachment = try await Scanner().scan(.mailAttachments, root: root)
        XCTAssertEqual(attachment.findings.first?.category, "Mail download: pdf")
        let cache = try await Scanner().scan(.systemCaches, root: root)
        XCTAssertEqual(cache.findings.count, 1)
        let plugin = try await Scanner().scan(.plugins, root: root)
        XCTAssertTrue(try XCTUnwrap(plugin.findings.first).reason.contains("org.fixture.plugin • 2.0"))
        XCTAssertEqual(attachment.findings.first?.recoverable, true)
        for report in [model, cache, plugin] {
            XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
        }
    }

    func testApplicationUsageIncludesExplicitUnknownState() async throws {
        let root = try fixture()
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.fixture.app", "CFBundleShortVersionString": "1.0"], format: .binary, options: 0)
        _ = try write(root, "Fixture.app/Contents/Info.plist", info)
        let report = try await Scanner().scan(.applicationUsage, root: root)
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertTrue(finding.reason.contains("Last observed use:"))
        XCTAssertFalse(finding.recoverable)
    }

    func testDocumentVersionsPreserveDocumentAndRejectFolders() async throws {
        let root = try fixture()
        let data = Data("fixture".utf8)
        let document = try write(root, "document.txt", data)
        let report = try await Scanner().scan(.documentVersions, root: document)
        XCTAssertEqual(report.kind, .documentVersions)
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
        XCTAssertEqual(try Data(contentsOf: document), data)
        do { _ = try await Scanner().scan(.documentVersions, root: root); XCTFail("Folder accepted") }
        catch { XCTAssertTrue(error is CareError) }
    }

    func testDocumentVersionReadsAnActualSavedRevision() async throws {
        let root = try fixture()
        let document = try write(root, "document.txt", Data("current".utf8))
        let previous = try write(root, "previous.txt", Data("previous".utf8))
        let version = try NSFileVersion.addOfItem(at: document, withContentsOf: previous, options: [])
        defer { try? version.remove() }
        let report = try await Scanner().scan(.documentVersions, root: document)
        XCTAssertFalse(report.findings.isEmpty)
        XCTAssertTrue(try report.findings.contains { try Data(contentsOf: URL(fileURLWithPath: $0.path)) == Data("previous".utf8) })
        XCTAssertEqual(try Data(contentsOf: document), Data("current".utf8))
    }

    func testSnapshotParsingDeduplicatesNamesAndIgnoresHeader() {
        let name = "com.apple.TimeMachine.2026-12-05-120000.local"
        XCTAssertEqual(SnapshotInventory.parse("Snapshots for disk /:\n\(name)\n\(name)\n"), [name])
        XCTAssertEqual(SnapshotInventory.parse("Snapshots for disk /:"), [])
    }
}
