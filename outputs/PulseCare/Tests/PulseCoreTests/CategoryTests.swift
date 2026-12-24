import XCTest
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin
import Security
@testable import PulseCore

final class CategoryTests: XCTestCase {
    func testRegularFileCannotBeUsedAsAScanRoot() async throws {
        let root=try fixture(),url=try file(root,"not-a-folder")
        for kind in [ScanKind.cleanup,.downloads] {
            do { _ = try await Scanner().scan(kind,root:url);XCTFail("Regular file accepted as root for \(kind)") }
            catch { XCTAssertTrue(error is CareError) }
        }
    }
    func testSpecialFilesAreSkippedWithoutOpeningThem() async throws {
        let root=try fixture(),fifo=root.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path,0o600),0)
        _ = try file(root,"normal")
        let report=try await Scanner().scan(.downloads,root:root)
        XCTAssertEqual(report.findings.count,1)
        XCTAssertGreaterThan(report.skipped,0)
    }
    func testWorldWritableRecoveryDirectoryIsRejected() throws {
        let vault=try fixture()
        try FileManager.default.setAttributes([.posixPermissions:0o777],ofItemAtPath:vault.path)
        XCTAssertThrowsError(try RecoveryStore(directory:vault))
    }
    func fixture() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }
    func file(_ root: URL, _ path: String, bytes: Data = Data("data".utf8)) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url); return url
    }
    func testInventoryScansPreserveFilesAndExposeOnlyEligibleActions() async throws {
        let home = try fixture()
        let fixtures: [(ScanKind, String)] = [
            (.privacy,"Library/Application Support/Google/Chrome/Default/History"),
            (.cloud,"Library/CloudStorage/Example/local.txt"),
            (.aiModels,".ollama/models/manifest.json"),
            (.mailAttachments,"Library/Containers/com.apple.mail/Data/Library/Mail Downloads/file.pdf"),
            (.backups,"Library/Application Support/MobileSync/Backup/device/Info.plist"),
            (.trash,".Trash/file.txt")
        ]
        for (kind, path) in fixtures {
            let url = try file(home, path)
            let report = try await Scanner().scan(kind, root: home)
            XCTAssertEqual(report.findings.count, 1, kind.rawValue)
            XCTAssertEqual(report.findings[0].recoverable, kind == .mailAttachments, kind.rawValue)
            XCTAssertEqual(try Data(contentsOf: url), Data("data".utf8))
        }
    }
    func testCleanupListsAIToolFoldersWithoutOfferingThemForRemoval() async throws {
        let home = try fixture()
        let personal = [".cache/huggingface/token", ".cache/huggingface/hub/models--org--model/blobs/abc", ".cache/lm-studio/conversations/chat.json"]
        let disposable = "Library/Caches/org.example/blob"
        for path in personal + [disposable] {
            let url = try file(home, path)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: url.path)
        }
        let report = try await Scanner().smartReview(root: home)
        XCTAssertEqual(report.findings.count, 4)
        XCTAssertEqual(report.findings.filter(\.recoverable).map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["blob"])
    }
    private func aged(_ home: URL, _ path: String, _ count: Int) throws {
        let url = try file(home, path, bytes: Data(repeating: 1, count: count))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -30 * 86400)], ofItemAtPath: url.path)
    }
    func testResultLimitKeepsTheLargestFilesFromEveryCategory() async throws {
        let home = try fixture()
        for n in 0..<30 { try aged(home, "Library/Caches/app/\(n)", 100 + n) }
        try aged(home, "Library/Logs/small.log", 5)
        try aged(home, "Library/Developer/Xcode/DerivedData/Project/large.o", 9000)
        let report = try await Scanner().scan(.cleanup, root: home, limits: ScanLimits(maxResults: 10))
        XCTAssertEqual(report.findings.count, 10)
        XCTAssertTrue(report.partial)
        XCTAssertEqual(report.findings.first?.bytes, 9000)
        XCTAssertEqual(Set(report.findings.map(\.category)), ["User caches", "User logs", "Xcode derived data"])
        XCTAssertEqual(report.findings.filter { $0.category == "User caches" }.map(\.bytes), Array((122...129).reversed()))
        XCTAssertTrue(report.warnings.contains { $0.contains("10 of 32") }, "\(report.warnings)")
    }
    func testFileLimitIsSharedSoALargeFolderCannotHideTheOthers() async throws {
        let home = try fixture()
        for n in 0..<3000 { try aged(home, "Library/Caches/app/\(n)", 1) }
        try aged(home, "Library/Logs/system.log", 50)
        let report = try await Scanner().scan(.cleanup, root: home, limits: ScanLimits(maxFiles: 2000))
        XCTAssertTrue(report.partial)
        XCTAssertEqual(report.examined, 2000)
        XCTAssertTrue(report.findings.contains { $0.category == "User logs" })
    }
    func testDuplicatesAreStillComparedAfterTheFileLimitIsReached() async throws {
        let root = try fixture()
        for n in 1...20 { for copy in ["a", "b"] { _ = try file(root, "\(n)\(copy)", bytes: Data(repeating: 7, count: n)) } }
        let report = try await Scanner().scan(.duplicates, root: root, limits: ScanLimits(maxFiles: 39))
        XCTAssertTrue(report.partial)
        XCTAssertEqual(report.findings.count, 19)
    }
    func testFolderResultsReportTheSizeOfTheirContents() async throws {
        let home = try fixture()
        func plist(_ values: [String: Any]) throws -> Data { try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0) }
        let payload = Data(repeating: 1, count: 300_000)
        let folders: [(ScanKind, String, Data)] = [
            (.backups, "Library/Application Support/MobileSync/Backup/device", try plist(["Device Name": "Phone"])),
            (.xcodeArchives, "Library/Developer/Xcode/Archives/2026/App.xcarchive", try plist([:])),
            (.xcodeDeviceSupport, "Library/Developer/Xcode/iOS DeviceSupport/18.0", try plist([:])),
            (.applications, "Apps/Example.app/Contents", try plist(["CFBundleIdentifier": "org.example.app"]))
        ]
        for (kind, path, info) in folders {
            _ = try file(home, path + "/Info.plist", bytes: info)
            let blob = try file(home, path + "/nested/blob", bytes: payload)
            // A second name for the same file, and a link, take no extra space.
            try FileManager.default.linkItem(at: blob, to: home.appendingPathComponent(path + "/hardlink"))
            try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(path + "/link"), withDestinationURL: blob)
            let report = try await Scanner().scan(kind, root: kind == .applications ? home.appendingPathComponent("Apps") : home)
            XCTAssertEqual(report.findings.map(\.bytes), [Int64(payload.count + info.count)], kind.rawValue)
        }
        let uninstall = try await Scanner().applicationResources(app: home.appendingPathComponent("Apps/Example.app"), home: home, includeBundle: true)
        XCTAssertEqual(uninstall.findings.map(\.bytes), [Int64(payload.count + folders[3].2.count)])
    }
    func testAudioPluginPackagesAppearInReadOnlyInventory() async throws {
        let home = try fixture()
        _ = try file(home, "Library/Audio/Plug-Ins/Components/Example.component/Contents/Info.plist")
        let report = try await Scanner().scan(.plugins, root: home)
        XCTAssertTrue(report.findings.contains { $0.path.hasSuffix("Example.component") })
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable })
    }
    func testInstallerExtensionsAreCaseInsensitiveAndSpecific() async throws {
        let root = try fixture()
        for path in ["one.DMG","two.pkg","three.zip","four.iso","keep.txt"] { _ = try file(root,path) }
        let report = try await Scanner().scan(.installers, root: root)
        XCTAssertEqual(report.findings.count, 4)
        XCTAssertFalse(report.findings.contains { $0.path.hasSuffix("keep.txt") })
    }
    func testLargeThresholdAndOldAccessDate() async throws {
        let root = try fixture()
        let old = try file(root,"old",bytes:Data(repeating:1,count:20))
        _ = try file(root,"small",bytes:Data([0]))
        let large = try await Scanner().scan(.largeFiles,root:root,limits:ScanLimits(largeBytes:10))
        XCTAssertEqual(large.findings.count,1)
        var times = [timeval(tv_sec: Int(Date().timeIntervalSince1970) - 200 * 86400,tv_usec:0),timeval(tv_sec:Int(Date().timeIntervalSince1970),tv_usec:0)]
        XCTAssertEqual(utimes(old.path,&times),0)
        let report = try await Scanner().scan(.oldFiles,root:root)
        XCTAssertEqual(report.findings.count,1)
        XCTAssertTrue(report.findings[0].path.hasSuffix("old"))
    }
    func testStartupPlistsDistinguishMissingAndMalformedPrograms() async throws {
        let root = try fixture()
        let good = try PropertyListSerialization.data(fromPropertyList:["Label":"org.example.missing","ProgramArguments":["/path/that/does/not/exist"]],format:.xml,options:0)
        _ = try file(root,"Library/LaunchAgents/missing.plist",bytes:good)
        _ = try file(root,"Library/LaunchAgents/malformed.plist",bytes:Data("broken".utf8))
        let report = try await Scanner().scan(.startup,root:root)
        XCTAssertEqual(report.findings.count,1)
        XCTAssertEqual(report.findings[0].category,"Broken startup entry")
        XCTAssertGreaterThan(report.skipped,0)
    }
    func testAppleBundlesCannotBeSelectedAndVersionsAreRead() async throws {
        let root = try fixture()
        for (name,id) in [("Apple.app","com.apple.example"),("Other.app","org.example.other")] {
            let data = try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":id,"CFBundleShortVersionString":"2.5"],format:.xml,options:0)
            _ = try file(root,name+"/Contents/Info.plist",bytes:data)
        }
        let report = try await Scanner().scan(.applications,root:root)
        XCTAssertEqual(report.findings.count,2)
        XCTAssertTrue(report.findings.allSatisfy { $0.reason.contains("2.5") })
        XCTAssertFalse(report.findings.first { $0.path.hasSuffix("Apple.app") }!.recoverable)
        XCTAssertTrue(report.findings.first { $0.path.hasSuffix("Other.app") }!.recoverable)
    }
    func testApplicationInventorySkipsMalformedAndOversizedMetadataWithoutSelection() async throws {
        let root = try fixture()
        _ = try file(root, "Malformed.app/Contents/Info.plist", bytes: Data("not a plist".utf8))
        _ = try file(root, "Oversized.app/Contents/Info.plist", bytes: Data(repeating: 0x20, count: 1_048_577))
        let valid = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.valid", "CFBundleShortVersionString": "1.2"], format: .xml, options: 0)
        _ = try file(root, "Valid.app/Contents/Info.plist", bytes: valid)
        let report = try await Scanner().scan(.applications, root: root)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertTrue(report.findings[0].path.hasSuffix("Valid.app"))
        XCTAssertTrue(report.findings[0].recoverable)
        XCTAssertEqual(report.skipped, 2)
        XCTAssertTrue(report.warnings.contains { $0.contains("unreadable or malformed Info.plist") })
    }
    func testApplicationInventoryReportsPartialAtResultLimit() async throws {
        let root = try fixture()
        for index in 0..<3 {
            let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.app\(index)"], format: .xml, options: 0)
            _ = try file(root, "App\(index).app/Contents/Info.plist", bytes: data)
        }
        let report = try await Scanner().scan(.applications, root: root, limits: ScanLimits(maxFiles: 100, maxResults: 2, maxSeconds: 10))
        XCTAssertEqual(report.findings.count, 2)
        XCTAssertTrue(report.partial)
    }
    func testAppLeftoversUsesOnlyExactAbsentBundleIdentifiersAndIsReadOnly() async throws {
        let root = try fixture(), apps = root.appendingPathComponent("Applications"), home = root.appendingPathComponent("Home")
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        func info(_ id: String) throws -> Data { try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0) }
        _ = try file(apps, "Installed.app/Contents/Info.plist", bytes: try info("org.example.installed"))
        let orphan = try file(home, "Library/Caches/org.example.removed/cache", bytes: Data("keep me".utf8))
        let savedState = try file(home, "Library/Saved Application State/org.example.removed.savedState/state", bytes: Data("saved state".utf8))
        _ = try file(home, "Library/Preferences/unrelated.plist", bytes: try info("org.example.removed"))
        _ = try file(home, "Library/Application Support/Acme Vendor/data", bytes: Data("not attributable".utf8))
        _ = try file(home, "Library/Caches/org.example.installed/cache", bytes: Data("installed".utf8))
        let report = try await Scanner().applicationLeftovers(applications: apps, home: home)
        XCTAssertEqual(report.findings.count, 2)
        let paths = report.findings.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path }
        XCTAssertTrue(paths.contains(orphan.deletingLastPathComponent().resolvingSymlinksInPath().path))
        XCTAssertTrue(paths.contains(savedState.deletingLastPathComponent().resolvingSymlinksInPath().path))
        XCTAssertTrue(report.findings.allSatisfy { !$0.recoverable && $0.reason.contains("Ownership and continued use are unverified") })
        XCTAssertEqual(try Data(contentsOf: orphan), Data("keep me".utf8))
    }
    func testLocalCodeSignatureReviewDetectsTamperedSealedResourcesAndStaysReadOnly() async throws {
        let root = try fixture(), app = root.appendingPathComponent("Signed.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Dummy")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Resources"), withIntermediateDirectories: true)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.example.signed", "CFBundleExecutable": "Dummy", "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        _ = try file(root, "Signed.app/Contents/Info.plist", bytes: info)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: executable)
        let signer = Process(); signer.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        signer.arguments = ["--force", "--sign", "-", "--timestamp=none", app.path]
        try signer.run(); signer.waitUntilExit(); XCTAssertEqual(signer.terminationStatus, 0)
        XCTAssertEqual(AppCodeIntegrity.check(app), errSecSuccess)
        let payload = try file(root, "Signed.app/Contents/Resources/payload", bytes: Data("changed after signing".utf8))
        let report = try await Scanner().scan(.appIntegrity, root: root)
        XCTAssertEqual(report.findings.count, 1)
        XCTAssertEqual(report.findings[0].category, "Signature check failed")
        XCTAssertFalse(report.findings[0].recoverable)
        XCTAssertNotEqual(AppCodeIntegrity.check(app), errSecSuccess)
        XCTAssertEqual(try Data(contentsOf: payload), Data("changed after signing".utf8))
    }
    func testSecurityNeverClaimsAMalwareFreeVerdict() async throws {
        let root = try fixture()
        let report = try await Scanner().scan(.security,root:root)
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertTrue(report.warnings.contains { $0.contains("No security verdict") })
    }
    func testSimilarImageSuggestionsAndInvalidImageHandling() async throws {
        let root = try fixture()
        var pixels = [UInt8](repeating:0,count:64*64)
        for y in 0..<64 { for x in 0..<64 { pixels[y*64+x] = UInt8(x*4) } }
        let data = NSMutableData()
        let image = pixels.withUnsafeMutableBytes { buffer -> CGImage in
            let context = CGContext(data:buffer.baseAddress,width:64,height:64,bitsPerComponent:8,bytesPerRow:64,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0)!
            return context.makeImage()!
        }
        let dest = CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil)!
        CGImageDestinationAddImage(dest,image,nil); XCTAssertTrue(CGImageDestinationFinalize(dest))
        _ = try file(root,"one.png",bytes:data as Data); _ = try file(root,"two.png",bytes:data as Data)
        _ = try file(root,"invalid.png",bytes:Data("invalid".utf8))
        let report = try await Scanner().scan(.similarImages,root:root)
        XCTAssertEqual(report.findings.count,1)
        XCTAssertTrue(report.findings[0].recoverable)
        XCTAssertNotNil(report.findings[0].group)
        XCTAssertGreaterThan(report.skipped,0)
    }
    func testNestedResourcesCannotEscapeThroughSymlink() async throws {
        let root = try fixture(), external = try fixture()
        let info = try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":"org.example.app"],format:.xml,options:0)
        _ = try file(root,"Example.app/Contents/Info.plist",bytes:info)
        _ = try file(root,"home/Library/placeholder")
        _ = try file(external,"org.example.app/secret")
        try FileManager.default.createSymbolicLink(at:root.appendingPathComponent("home/Library/Caches"),withDestinationURL:external)
        let report = try await Scanner().applicationResources(app:root.appendingPathComponent("Example.app"),home:root.appendingPathComponent("home"))
        XCTAssertTrue(report.findings.isEmpty)
        XCTAssertGreaterThan(report.skipped,0)
    }
    func testRecoverySurvivesReopeningAndMalformedJournals() throws {
        let root = try fixture(),vault = try fixture()
        let url = try file(root,"original")
        let entry = try RecoveryStore(directory:vault).move(FileSnapshot.capture(url),allowedRoots:[root])
        _ = try file(vault,"bad.json",bytes:Data("bad".utf8))
        let reopened = try RecoveryStore(directory:vault)
        XCTAssertEqual(try reopened.entries().map(\.id),[entry.id])
        try reopened.restore(entry)
        XCTAssertTrue(try reopened.entries().isEmpty)
        XCTAssertEqual(try Data(contentsOf:url),Data("data".utf8))
    }
    func testApplicationBundleMoveAndRestorePreservesContents() throws {
        let root=try fixture(),vault=try fixture(),app=root.appendingPathComponent("Disposable.app")
        let info=try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":"org.pulsecare.disposable"],format:.xml,options:0)
        _ = try file(app,"Contents/Info.plist",bytes:info)
        _ = try file(app,"Contents/Resources/nested/payload",bytes:Data("unique payload".utf8))
        let store=try RecoveryStore(directory:vault)
        let entry=try store.move(FileSnapshot.capture(app),allowedRoots:[root])
        XCTAssertFalse(FileManager.default.fileExists(atPath:app.path))
        XCTAssertEqual(try store.entries().map(\.id),[entry.id])
        try store.restore(entry)
        XCTAssertEqual(try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist")),info)
        XCTAssertEqual(try String(contentsOf:app.appendingPathComponent("Contents/Resources/nested/payload")),"unique payload")
    }
    func testSparseFilesAndUnicodeNamesRoundTripThroughJSON() async throws {
        let root = try fixture()
        let url = try file(root,"測試 space & quote \".bin",bytes:Data())
        let h = try FileHandle(forWritingTo:url); try h.truncate(atOffset:128*1024*1024); try h.close()
        let report = try await Scanner().scan(.largeFiles,root:root)
        XCTAssertEqual(report.findings.count,1)
        XCTAssertEqual(report.totalLogicalBytes,128*1024*1024)
        XCTAssertLessThan(report.totalAllocatedBytes,report.totalLogicalBytes)
        let decoded = try JSONDecoder().decode(ScanReport.self,from:JSONEncoder().encode(report))
        XCTAssertEqual(decoded.findings[0].path,report.findings[0].path)
    }
    func testCrossVolumeRecoveryRefusesWithoutChangingTheSource() throws {
        guard let path=ProcessInfo.processInfo.environment["PULSE_CROSS_VOLUME_ROOT"] else { throw XCTSkip("A disposable mounted test volume is required for this integration check.") }
        let root=URL(fileURLWithPath:path).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let url=try file(root,"keep.txt"),vault=try fixture()
        let snapshot=try FileSnapshot.capture(url)
        XCTAssertNotEqual(snapshot.device,try FileSnapshot.capture(vault).device)
        XCTAssertThrowsError(try RecoveryStore(directory:vault).move(snapshot,allowedRoots:[root])) { error in
            guard case CareError.crossVolume = error else { XCTFail("Wrong refusal: \(error)");return }
        }
        XCTAssertEqual(try Data(contentsOf:url),Data("data".utf8))
        XCTAssertTrue(try RecoveryStore(directory:vault).entries().isEmpty)
    }
}
