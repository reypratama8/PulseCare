import XCTest
import AppKit
import SwiftUI
import PulseCore
@testable import PulseCare

@MainActor final class AppWorkflowTests: XCTestCase {
    func testProbeDurationIsBoundedAndRejectsInvalidValues() {
        XCTAssertEqual(AppDelegate.probeDuration([]),10)
        XCTAssertEqual(AppDelegate.probeDuration(["--probe-seconds","60"]),60)
        for value in ["nan","inf","-1","0","301","bad"] { XCTAssertEqual(AppDelegate.probeDuration(["--probe-seconds",value]),10) }
    }
    func testApplicationFeaturesChooseAppropriateDefaultRoots() throws {
        let (root,vault,preferences)=try fixture()
        let model=CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.applications)
        model.choose(FeatureCatalog.all.first { $0.id == "applications.plugins" }!)
        XCTAssertEqual(model.root,root)
        model.choose(FeatureCatalog.all.first { $0.id == "applications.installers" }!)
        XCTAssertEqual(model.root,root.appendingPathComponent("Downloads"))
        model.choose(FeatureCatalog.all.first { $0.id == "applications.inventory" }!)
        XCTAssertEqual(model.root.path,"/Applications")
        model.choose(FeatureCatalog.all.first { $0.id == "applications.leftovers" }!)
        XCTAssertEqual(model.root.path,"/Applications")
        model.navigate(.protection)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "protection.malware" }))
        XCTAssertEqual(model.root.path, "/Applications")
        model.navigate(.cleanup)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.externaltrash" }))
        XCTAssertEqual(model.root.path, "/Volumes")
        model.navigate(.performance)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "performance.periodic" }))
        XCTAssertEqual(model.root.path, "/")
    }
    func testCleanupFeatureScansOnlyItsDeclaredCategory() async throws {
        let (root,vault,preferences)=try fixture()
        for path in ["Library/Caches/cache","Library/Logs/log"] {
            let url=root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data("data".utf8).write(to:url)
            try FileManager.default.setAttributes([.modificationDate:Date(timeIntervalSinceNow:-10*86400)],ofItemAtPath:url.path)
        }
        let model=CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.cleanup)
        model.choose(FeatureCatalog.all.first { $0.id == "cleanup.logs" }!)
        model.scan();try await waitForWork(model)
        XCTAssertEqual(model.report?.findings.count,1)
        XCTAssertEqual(model.report?.findings.first?.category,"User logs")
    }
    func fixture() throws -> (URL, URL, UserDefaults) {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "org.pulsecare.validation." + UUID().uuidString
        let preferences = UserDefaults(suiteName:suite)!
        addTeardownBlock { try? FileManager.default.removeItem(at:root); preferences.removePersistentDomain(forName:suite) }
        return (root,root.appendingPathComponent("vault"),preferences)
    }
    func waitForWork(_ model: CareModel) async throws {
        let deadline = Date().addingTimeInterval(10)
        while model.busy && Date() < deadline { try await Task.sleep(nanoseconds:10_000_000) }
        XCTAssertFalse(model.busy,"Work did not complete")
    }
    func testScanSelectRecoverRestoreAndExportWorkflow() async throws {
        let (root,vault,preferences) = try fixture()
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        try Data("same".utf8).write(to:a);try Data("same".utf8).write(to:b)
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.clutter);model.choose(FeatureCatalog.all.first { $0.id == "clutter.duplicates" }!);model.root=root
        model.scan();try await waitForWork(model)
        XCTAssertEqual(model.report?.findings.count,1)
        XCTAssertTrue(model.selection.isEmpty)
        let reportURL = root.appendingPathComponent("report.json")
        try model.exportReport(to:reportURL)
        XCTAssertEqual(try JSONDecoder().decode(ScanReport.self,from:Data(contentsOf:reportURL)).findings.count,1)
        model.selection.insert(model.report!.findings[0].id)
        XCTAssertEqual(model.chosen.count,1)
        model.recoverSelected();try await waitForWork(model)
        XCTAssertTrue(FileManager.default.fileExists(atPath:a.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath:b.path))
        XCTAssertTrue(model.selection.isEmpty)
        model.loadRecovery();XCTAssertEqual(model.recoveryEntries.count,1)
        model.restore(model.recoveryEntries[0])
        XCTAssertEqual(try Data(contentsOf:b),Data("same".utf8))
        XCTAssertTrue(model.recoveryEntries.isEmpty)
    }
    func testSnapshotInspectionCompletesThroughAppModel() async throws {
        let (home, vault, preferences) = try fixture()
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.performance)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "performance.snapshots" }))
        model.inspectSnapshots()
        try await waitForWork(model)
        XCTAssertNotNil(model.snapshotNames, model.message)
        XCTAssertTrue(model.snapshotNames?.allSatisfy { $0.hasPrefix("com.apple.TimeMachine.") } == true)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "performance.dns" }))
        XCTAssertNil(model.snapshotNames)
    }

    func testLocalInventoryRoutesAndDocumentScan() async throws {
        let (home, vault, preferences) = try fixture()
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.cleanup)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.systemcache" }))
        XCTAssertEqual(model.root.path, "/")
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.backups" }))
        XCTAssertEqual(model.root, home)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.versions" }))
        let document = home.appendingPathComponent("document.txt")
        try Data("current".utf8).write(to: document)
        model.root = document
        model.scan()
        try await waitForWork(model)
        XCTAssertEqual(model.report?.kind, .documentVersions)
        model.navigate(.applications)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "applications.unused" }))
        XCTAssertEqual(model.root.path, "/Applications")
    }
    func testAppLeftoversReviewRoutesToInjectedRootsAndCannotSelectResults() async throws {
        let (home, vault, preferences) = try fixture()
        let applications = home.appendingPathComponent("Applications")
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let cache = home.appendingPathComponent("Library/Caches/org.example.removed/cache")
        try FileManager.default.createDirectory(at: cache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("still here".utf8).write(to: cache)
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.applications)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "applications.leftovers" }))
        model.root = applications
        model.scan()
        try await waitForWork(model)
        XCTAssertEqual(model.report?.findings.count, 1)
        XCTAssertFalse(try XCTUnwrap(model.report?.findings.first).recoverable)
        XCTAssertTrue(model.chosen.isEmpty)
        XCTAssertEqual(try Data(contentsOf: cache), Data("still here".utf8))
    }
    func testAssistantIsClearlyLocalTaskSearchWithoutInferenceService() throws {
        let feature = try XCTUnwrap(FeatureCatalog.all.first { $0.id == "assistant.eney" })
        XCTAssertEqual(feature.status, .partial)
        XCTAssertTrue(feature.detail.contains("no model or network connection"))
        XCTAssertTrue(FeatureCatalog.all.contains { ($0.title + " " + $0.detail).localizedCaseInsensitiveContains("duplicates") })
    }
    func testVoiceSearchRequiresOnDeviceRecognitionAndExplicitPermissions() throws {
        let feature = try XCTUnwrap(FeatureCatalog.all.first { $0.id == "assistant.voice" })
        XCTAssertEqual(feature.status, .partial)
        XCTAssertTrue(feature.detail.contains("only when the current language supports offline operation"))
        XCTAssertTrue(feature.detail.contains("permission are requested only after you press the button"))
    }

    func testMailReviewTabsKeepTheLoadedIndex() throws {
        let (home, vault, preferences) = try fixture()
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.email)
        model.localMail = LocalMailReport(messages: [], databaseCount: 2, warnings: [])
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "email.drafts" }))
        XCTAssertEqual(model.localMail?.databaseCount, 2)
        model.navigate(.clutter)
        XCTAssertNil(model.localMail)
    }
    func testCleanupMailTrashUsesReadOnlyLocalIndexWorkflow() throws {
        let (home,vault,preferences) = try fixture()
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.cleanup)
        let feature = try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.mailtrash" })
        XCTAssertEqual(feature.status, .implemented)
        model.localMail = LocalMailReport(messages: [
            LocalMailMessage(indexNumber: 0, rowID: 1, sender: "sender", subject: "keep", mailbox: "INBOX", date: nil, attachmentCount: 0, newsletterHint: false),
            LocalMailMessage(indexNumber: 0, rowID: 2, sender: "sender", subject: "trash", mailbox: "INBOX/Trash", date: nil, attachmentCount: 0, newsletterHint: false)
        ], databaseCount: 1, warnings: [])
        model.choose(feature)
        XCTAssertEqual(model.localMail?.messages(for: feature.id).map(\.rowID), [2])
        XCTAssertEqual(model.feature.id, "cleanup.mailtrash")
    }

    func testSpaceMapMovesAndRestoresSelectedFile() async throws {
        let (home, vault, preferences) = try fixture()
        let file = home.appendingPathComponent("fixture.txt")
        let folder = home.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Data("fixture".utf8)
        try data.write(to: file)
        try data.write(to: folder.appendingPathComponent("keep"))
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.space)
        model.scan()
        try await waitForWork(model)
        let findings = try XCTUnwrap(model.report?.findings)
        model.selection = Set(findings.map(\.id))
        XCTAssertEqual(model.chosen.count, 1)
        XCTAssertEqual(model.chosen.first?.path, try FileSnapshot.capture(file).path)
        model.recoverSelected()
        try await waitForWork(model)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("keep")), data)
        model.restore(try XCTUnwrap(model.recoveryEntries.first))
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testSmartCareReviewsStartupAndRecoversOnlySelectedCleanup() async throws {
        let (home, vault, preferences) = try fixture()
        let selected = home.appendingPathComponent("Library/Caches/selected")
        let unselected = home.appendingPathComponent("Library/Logs/unselected")
        let startup = home.appendingPathComponent("Library/LaunchAgents/fixture.plist")
        for file in [selected, unselected, startup] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let data = Data("fixture".utf8)
        for file in [selected, unselected] {
            try data.write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: file.path)
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.pulsecare.fixture", "Program": "/usr/bin/true"], format: .xml, options: 0)
        try plist.write(to: startup)

        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.smart)
        model.scan()
        try await waitForWork(model)
        let findings = try XCTUnwrap(model.report?.findings)
        XCTAssertEqual(findings.count, 3)
        XCTAssertTrue(model.selection.isEmpty)
        let startupFinding = try XCTUnwrap(findings.first { $0.path.hasSuffix("/fixture.plist") })
        XCTAssertFalse(startupFinding.recoverable)
        let cleanupFinding = try XCTUnwrap(findings.first { $0.path.hasSuffix("/selected") })
        model.selection = [cleanupFinding.id, startupFinding.id]
        XCTAssertEqual(model.chosen.map(\.id), [cleanupFinding.id])
        model.recoverSelected()
        try await waitForWork(model)

        XCTAssertFalse(FileManager.default.fileExists(atPath: selected.path))
        XCTAssertEqual(try Data(contentsOf: unselected), data)
        XCTAssertEqual(try Data(contentsOf: startup), plist)
        let entry = try XCTUnwrap(model.recoveryEntries.first)
        XCTAssertEqual(model.recoveryEntries.count, 1)
        model.restore(entry)
        XCTAssertEqual(try Data(contentsOf: selected), data)
    }

    func testUninstallerMovesAndRestoresBundleAndFiles() async throws {
        try await exerciseUninstaller(changeFile: false)
    }

    func testUninstallerLeavesBundleWhenSelectedFileChanges() async throws {
        try await exerciseUninstaller(changeFile: true)
    }

    private func exerciseUninstaller(changeFile: Bool) async throws {
        let (home, vault, preferences) = try fixture()
        let app = home.appendingPathComponent("Fixture.app")
        let info = app.appendingPathComponent("Contents/Info.plist")
        let resource = home.appendingPathComponent("Library/Preferences/org.pulsecare.fixture.plist")
        for file in [info, resource] {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.pulsecare.fixture"], format: .xml, options: 0)
        try plist.write(to: info)
        let original = Data("original".utf8)
        try original.write(to: resource)

        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.applications)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "applications.uninstall" }))
        model.root = app
        model.scan()
        try await waitForWork(model)
        let findings = try XCTUnwrap(model.report?.findings)
        XCTAssertEqual(findings.count, 2)
        XCTAssertTrue(model.selection.isEmpty)
        model.selection = Set(findings.map(\.id))
        let changed = Data("changed after scanning".utf8)
        if changeFile { try changed.write(to: resource) }
        model.recoverSelected()
        try await waitForWork(model)

        if changeFile {
            XCTAssertTrue(model.message.contains("app bundle stayed"))
            XCTAssertEqual(model.report?.findings.count, 2)
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.path))
            XCTAssertEqual(try Data(contentsOf: resource), changed)
        } else {
            XCTAssertTrue(model.recovering)
            XCTAssertEqual(model.recoveryEntries.count, 2)
            XCTAssertFalse(FileManager.default.fileExists(atPath: app.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: resource.path))
            for entry in model.recoveryEntries { model.restore(entry) }
            XCTAssertEqual(try Data(contentsOf: info), plist)
            XCTAssertEqual(try Data(contentsOf: resource), original)
        }
    }

    func testSelectAllFollowsTheReviewedCategoryAndSkipsReviewOnlyItems() async throws {
        let (home, vault, preferences) = try fixture()
        for path in ["Library/Caches/a", "Library/Caches/b", "Library/Logs/c", ".cache/huggingface/token"] {
            let url = home.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("data".utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -10 * 86400)], ofItemAtPath: url.path)
        }
        func names() -> Set<String> { Set(model.selection.map { URL(fileURLWithPath: $0).lastPathComponent }) }
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.smart); model.scan(); try await waitForWork(model)
        XCTAssertTrue(model.selection.isEmpty)
        model.selectAll(in: "User caches")
        XCTAssertEqual(names(), ["a", "b"])
        model.selectAll()
        XCTAssertEqual(names(), ["a", "b", "c"])
    }
    func testSelectAllIsNotOfferedForAppsOrDeviceBackups() async throws {
        let (home, vault, preferences) = try fixture()
        let info = home.appendingPathComponent("Library/Application Support/MobileSync/Backup/device/Info.plist")
        try FileManager.default.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Device Name": "Phone"], format: .xml, options: 0).write(to: info)
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.cleanup)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.backups" }))
        model.scan(); try await waitForWork(model)
        XCTAssertEqual(model.report?.findings.filter(\.recoverable).count, 1)
        XCTAssertFalse(model.canSelectAll)
        model.selectAll()
        XCTAssertTrue(model.selection.isEmpty)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "cleanup.cache" }))
        XCTAssertTrue(model.canSelectAll)
        model.navigate(.applications)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "applications.inventory" }))
        XCTAssertFalse(model.canSelectAll)
    }
    func testLastUseReviewReportsLastUse() async throws {
        let (home, vault, preferences) = try fixture()
        let info = home.appendingPathComponent("Example.app/Contents/Info.plist")
        try FileManager.default.createDirectory(at: info.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.app"], format: .xml, options: 0).write(to: info)
        let model = CareModel(home: home, recoveryDirectory: vault, preferences: preferences)
        model.navigate(.applications)
        model.choose(try XCTUnwrap(FeatureCatalog.all.first { $0.id == "applications.unused" }))
        XCTAssertEqual(model.root.path, "/Applications")
        model.root = home
        model.scan(); try await waitForWork(model)
        let finding = try XCTUnwrap(model.report?.findings.first)
        XCTAssertTrue(finding.reason.contains("Last observed use:"), finding.reason)
        XCTAssertFalse(finding.recoverable)
    }

    func testCancellationAndNavigationDiscardOldResults() async throws {
        let (root,vault,preferences) = try fixture()
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.clutter);model.choose(FeatureCatalog.all.first { $0.id == "clutter.duplicates" }!);model.root=root
        model.scan();model.cancel();model.navigate(.space)
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(model.busy);XCTAssertNil(model.report);XCTAssertEqual(model.module,.space)
    }
    func testFavoritesUseOnlyInjectedPreferences() throws {
        let (root,vault,preferences) = try fixture()
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.space);model.toggleFavorite()
        let reopened = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        XCTAssertTrue(reopened.favorites.contains("space"))
        reopened.navigate(.space);reopened.toggleFavorite();XCTAssertFalse(reopened.favorites.contains("space"))
    }
    func testLocalCloudInspectionDoesNotExposeItemsForRecovery() async throws {
        let (root,vault,preferences) = try fixture()
        let cloud = root.appendingPathComponent("Library/CloudStorage/Example/a")
        try FileManager.default.createDirectory(at:cloud.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data("only copy".utf8).write(to:cloud)
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.cloud);model.inspectLocalCloud();try await waitForWork(model)
        XCTAssertTrue(model.report == nil)
        XCTAssertTrue(model.localCloud.contains { $0.name == "Example" && $0.visibleItems == 1 })
        model.recoverSelected();XCTAssertFalse(model.busy)
        XCTAssertTrue(FileManager.default.fileExists(atPath:cloud.path))
    }
    func testCloudInspectionIsCancelledAndCannotPublishAfterNavigation() async throws {
        let (root,vault,preferences) = try fixture()
        let storage = root.appendingPathComponent("Library/CloudStorage/Provider", isDirectory: true)
        try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true)
        for n in 0..<300 { try Data([UInt8(n % 255)]).write(to:storage.appendingPathComponent("\(n).txt")) }
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.cloud);model.inspectLocalCloud();model.navigate(.space)
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertFalse(model.busy);XCTAssertTrue(model.localCloud.isEmpty);XCTAssertEqual(model.module,.space)
    }
    func testDiskDrillDownUsesTheNewRoot() async throws {
        let (root,vault,preferences) = try fixture()
        let folder = root.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        try Data("data".utf8).write(to:folder.appendingPathComponent("a"))
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        model.navigate(.space);model.drill(folder);try await waitForWork(model)
        XCTAssertEqual(model.report?.findings.count,1)
        XCTAssertEqual(model.root,folder)
        XCTAssertEqual(model.report?.kind,.space)
    }
    func testScreenCleaningEscapeClosesItsWindow() {
        _ = NSApplication.shared;ScreenCleaning.open()
        let window = ScreenCleaning.window!
        let event = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        window.keyDown(with:event)
        XCTAssertNil(ScreenCleaning.window)
    }
    func testRenderedNativeNavigationAccessibilityAction() async throws {
        let (root,vault,preferences) = try fixture()
        let model = CareModel(home:root,recoveryDirectory:vault,preferences:preferences)
        _ = NSApplication.shared
        let window = NSWindow(contentRect:NSRect(x:100,y:100,width:1160,height:790),styleMask:[.titled,.closable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView = NSHostingView(rootView:CareView(model:model))
        window.makeKeyAndOrderFront(nil)
        defer { window.close();window.contentView=nil }
        try await Task.sleep(nanoseconds:300_000_000)
        var seen = Set<ObjectIdentifier>()
        func elements(_ object:NSObject,depth:Int=0)->[NSObject] {
            guard depth<25,seen.count<2000,seen.insert(ObjectIdentifier(object)).inserted else { return [] }
            let selector=NSSelectorFromString("accessibilityChildren")
            guard object.responds(to:selector),let children=object.perform(selector)?.takeUnretainedValue() as? [NSObject] else { return [object] }
            return [object]+children.flatMap { elements($0,depth:depth+1) }
        }
        func text(_ object:NSObject,_ name:String)->String {
            let selector=NSSelectorFromString(name)
            guard object.responds(to:selector) else { return "" }
            return object.perform(selector)?.takeUnretainedValue() as? String ?? ""
        }
        let nodes=elements(window)
        let names=nodes.map { text($0,"accessibilityLabel")+" "+text($0,"accessibilityTitle") }
        guard nodes.count>10 else {
            throw XCTSkip("This XCTest host exposes only the native window frame, not the SwiftUI accessibility hierarchy. Full desktop click-through remains unverified.")
        }
        let press=NSSelectorFromString("accessibilityPerformPress")
        guard let button=nodes.first(where:{ text($0,"accessibilityLabel")=="Applications" && $0.responds(to:press) }) else { XCTFail("Applications control missing: \(names)");return }
        typealias Action = @convention(c) (AnyObject,Selector)->Bool
        let perform=unsafeBitCast(button.method(for:press),to:Action.self)
        XCTAssertTrue(perform(button,press))
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertEqual(model.module,.applications)
    }
    func testRecoveryWorkCannotBeReplacedByNavigation() {
        let model = CareModel()
        model.busy = true
        model.navigate(.clutter)
        XCTAssertEqual(model.module, .smart)
        XCTAssertTrue(model.busy)
    }
    func testAssociatedResourceFolderDoesNotLeakIntoAppInventory() {
        let model = CareModel()
        model.navigate(.applications)
        model.choose(FeatureCatalog.all.first { $0.id == "applications.related" }!)
        model.root = URL(fileURLWithPath: "/Applications/Example.app")
        model.choose(FeatureCatalog.all.first { $0.id == "applications.inventory" }!)
        XCTAssertEqual(model.root.path, "/Applications")
    }
    func testScreenCleaningAcceptsKeyboardAndReusesOneWindow() {
        _ = NSApplication.shared
        ScreenCleaning.open()
        let first = ScreenCleaning.window
        XCTAssertNotNil(first)
        XCTAssertTrue(first?.canBecomeKey == true)
        ScreenCleaning.open()
        XCTAssertTrue(ScreenCleaning.window === first)
        first?.close()
        XCTAssertNil(ScreenCleaning.window)
    }
}
