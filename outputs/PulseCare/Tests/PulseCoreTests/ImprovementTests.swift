import XCTest
import Darwin
@testable import PulseCore

final class ImprovementTests: XCTestCase {
    private func fixture() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-improve-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock {
            _ = try? SystemCommand.output("/usr/bin/chflags", ["-R", "nouchg", url.path], timeout: 10)
            try? FileManager.default.removeItem(at: url)
        }
        return URL(fileURLWithPath: try canonicalPath(url.path))
    }
    @discardableResult private func write(_ root: URL, _ path: String, _ text: String = "data") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url); return url
    }
    private func git(_ folder: URL, _ arguments: String...) throws {
        _ = try SystemCommand.output("/usr/bin/git", ["-C", folder.path, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "init.defaultBranch=main"] + arguments, timeout: 30)
    }
    private func names(_ report: ScanReport) -> Set<String> { Set(report.findings.map { String($0.path.dropFirst(report.root.count + 1)) }) }

    // MARK: Developer caches
    func testDeveloperCachesListOnlyExactKnownFoldersWithTheirSize() async throws {
        let home = try fixture()
        try write(home, "go/pkg/mod/github.com/x/a.go", String(repeating: "a", count: 9_000))
        try write(home, ".gradle/caches/8/x.bin")
        try write(home, ".gradle/gradle.properties", "secret")
        try write(home, ".cargo/bin/tool")
        try write(home, "go/src/mine/main.go")
        let report = try await Scanner().scan(.devCaches, root: home)
        XCTAssertEqual(names(report), ["go/pkg/mod", ".gradle/caches"])
        let go = try XCTUnwrap(report.findings.first { $0.path.hasSuffix("go/pkg/mod") })
        XCTAssertEqual(go.bytes, 9_000)
        XCTAssertTrue(go.recoverable)
    }
    func testDeveloperCacheBehindALinkIsNotListed() async throws {
        let home = try fixture()
        try write(home, "elsewhere/keep")
        try FileManager.default.createDirectory(at: home.appendingPathComponent(".cache"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".cache/uv"), withDestinationURL: home.appendingPathComponent("elsewhere"))
        // A linked parent folder is as unsafe as a linked cache.
        try write(home, "other-disk/registry/cache/x")
        try FileManager.default.createSymbolicLink(at: home.appendingPathComponent(".cargo"), withDestinationURL: home.appendingPathComponent("other-disk"))
        let report = try await Scanner().scan(.devCaches, root: home)
        XCTAssertTrue(report.findings.isEmpty)
    }
    func testOnlyExactCacheRootsMayBeMovedAsFolders() throws {
        let home = try fixture()
        XCTAssertTrue(DevCaches.isRoot(home.appendingPathComponent("go/pkg/mod"), roots: [home]))
        for other in ["go", "go/pkg", "go/pkg/mod/github.com", "Documents"] {
            XCTAssertFalse(DevCaches.isRoot(home.appendingPathComponent(other), roots: [home]), other)
        }
    }
    func testGradleIsRecognisedAsRunning() {
        XCTAssertTrue(DevCaches.isGradleRunning(["/usr/bin/java -cp x org.gradle.launcher.daemon.bootstrap.GradleDaemon 8.9"]))
        XCTAssertFalse(DevCaches.isGradleRunning(["/bin/zsh", "vim build.gradle"]))
    }

    // MARK: Project build folders
    func testProjectFoldersNeedTheirProjectFileBeforeTheyAreOffered() async throws {
        let home = try fixture()
        try write(home, "web/package.json"); try write(home, "web/node_modules/a/index.js")
        try write(home, "web/node_modules/a/node_modules/b.js")
        try write(home, "rust/Cargo.toml"); try write(home, "rust/target/debug/app")
        try write(home, "py/.venv/pyvenv.cfg"); try write(home, "py/.venv/lib/x")
        try write(home, "photos/target/holiday.jpg")
        try write(home, "notes/node_modules/mine.txt")
        try write(home, "Library/package.json"); try write(home, "Library/node_modules/x")
        let report = try await Scanner().scan(.projects, root: home)
        XCTAssertEqual(names(report), ["web/node_modules", "rust/target", "py/.venv"])
        XCTAssertTrue(report.findings.allSatisfy(\.recoverable))
    }
    func testBuildFolderHoldingFilesTrackedByGitIsReviewOnly() async throws {
        let home = try fixture(), project = home.appendingPathComponent("app")
        try write(project, "Cargo.toml"); try write(project, "target/kept-by-hand.txt")
        try git(project, "init"); try git(project, "add", "."); try git(project, "commit", "-m", "x")
        let report = try await Scanner().scan(.projects, root: home)
        XCTAssertEqual(report.findings.map(\.recoverable), [false])
        XCTAssertFalse(ProjectFolders.mayMove(project.appendingPathComponent("target")))
    }
    func testWorktreeIsOfferedOnlyWhenItHasNoUncommittedWork() async throws {
        let home = try fixture(), main = try fixture()
        try write(main, "a.txt"); try git(main, "init"); try git(main, "add", "."); try git(main, "commit", "-m", "x")
        let clean = home.appendingPathComponent("clean"), dirty = home.appendingPathComponent("dirty")
        try git(main, "worktree", "add", "-b", "one", clean.path)
        try git(main, "worktree", "add", "-b", "two", dirty.path)
        try write(dirty, "not-committed.txt")
        // A repository set to hide new files must not make them look safe to lose.
        try git(main, "config", "status.showUntrackedFiles", "no")
        let report = try await Scanner().scan(.projects, root: home)
        let byName = Dictionary(uniqueKeysWithValues: report.findings.map { (URL(fileURLWithPath: $0.path).lastPathComponent, $0) })
        XCTAssertEqual(byName["clean"]?.recoverable, true)
        XCTAssertEqual(byName["dirty"]?.recoverable, false)
        XCTAssertNil(byName[main.lastPathComponent])
        XCTAssertFalse(ProjectFolders.mayMove(dirty))
        XCTAssertFalse(ProjectFolders.mayMove(main))
    }

    func testHidingAnExcludedFileDoesNotHideItsFolderFromTheSpaceMap() {
        XCTAssertTrue(Exclusions.hides("/h/Docs/x", recoverable: false, kind: .space, by: ["/h/Docs/x"]))
        XCTAssertFalse(Exclusions.hides("/h/Docs", recoverable: false, kind: .space, by: ["/h/Docs/x"]))
        XCTAssertTrue(Exclusions.hides("/h/web/node_modules", recoverable: true, kind: .projects, by: ["/h/web/node_modules/x"]))
    }

    // MARK: Space shared between copies
    func testSharedCopyIsNotCountedAsReclaimableSpace() async throws {
        let home = try fixture()
        let original = try write(home, "a/original.bin", String(repeating: "x", count: 200_000))
        let clone = home.appendingPathComponent("a/clone.bin")
        guard clonefile(original.path, clone.path, 0) == 0 else { throw XCTSkip("This volume cannot clone files.") }
        try write(home, "a/separate.bin", String(repeating: "x", count: 200_000))
        let report = try await Scanner().scan(.duplicates, root: home)
        XCTAssertEqual(report.findings.count, 2)
        // Whichever file is kept, only the one real extra copy takes space.
        XCTAssertEqual(report.candidateBytes, 200_000)
        XCTAssertEqual(report.findings.filter { $0.reason.contains("shares its disk space") }.count,
                       report.findings.filter { $0.bytes == 0 }.count)
    }
    func testFolderSizeCountsSharedDataOnce() async throws {
        let home = try fixture()
        let original = try write(home, "go/pkg/mod/original", String(repeating: "x", count: 200_000))
        guard clonefile(original.path, home.appendingPathComponent("go/pkg/mod/clone").path, 0) == 0 else { throw XCTSkip("This volume cannot clone files.") }
        let report = try await Scanner().scan(.devCaches, root: home)
        let allocated = try XCTUnwrap(report.findings.first?.measuredAllocated)
        XCTAssertLessThan(allocated, 300_000)
    }

    // MARK: Never touch
    func testExcludedPathsCoverTheirContentsAndProtectTheFoldersAroundThem() {
        let list = ["/h/Projects/keep"]
        for path in ["/h/Projects/keep", "/h/Projects/keep/node_modules", "/h/Projects"] { XCTAssertTrue(Exclusions.blocks(path, by: list), path) }
        for path in ["/h/Projects/keeper", "/h/Projects/other", "/h/Proj"] { XCTAssertFalse(Exclusions.blocks(path, by: list), path) }
    }

    // MARK: Put Back
    func testPutBackRefusesToOverwriteOrToMoveADifferentFile() throws {
        let home = try fixture()
        let store = try RecoveryStore(directory: home.appendingPathComponent("vault"))
        let original = try write(home, "docs/file.txt", "one")
        var record = TrashRecord(originals: [original.path])
        record.items[0].remember(try FileSnapshot.capture(original))
        let trashed = home.appendingPathComponent("bin/file.txt")
        try FileManager.default.createDirectory(at: trashed.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: original, to: trashed)
        record.items[0].trashed = trashed.path
        try store.save(record)

        try write(home, "docs/file.txt", "newer")
        XCTAssertThrowsError(try store.putBack(original.path, from: record.id))
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "newer")

        try FileManager.default.removeItem(at: original)
        try FileManager.default.removeItem(at: trashed)
        try write(home, "bin/file.txt", "someone else")
        XCTAssertThrowsError(try store.putBack(original.path, from: record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
    }
    func testPutBackRestoresTheSameFileAndForgetsTheRecord() throws {
        let home = try fixture()
        let store = try RecoveryStore(directory: home.appendingPathComponent("vault"))
        let original = try write(home, "docs/file.txt", "one")
        var record = TrashRecord(originals: [original.path])
        record.items[0].remember(try FileSnapshot.capture(original))
        let trashed = home.appendingPathComponent("docs/moved")
        try FileManager.default.moveItem(at: original, to: trashed)
        record.items[0].trashed = trashed.path
        try store.save(record)
        try store.putBack(original.path, from: record.id)
        XCTAssertEqual(try String(contentsOf: original, encoding: .utf8), "one")
        XCTAssertTrue(try store.trashRecords().isEmpty)
    }

    // MARK: Protected files and app files
    func testLockedFileIsListedButCannotBeSelected() async throws {
        let home = try fixture()
        let file = try write(home, "locked.txt")
        XCTAssertEqual(chflags(file.path, UInt32(UF_IMMUTABLE)), 0)
        let report = try await Scanner().scan(.downloads, root: home)
        XCTAssertEqual(report.findings.map(\.recoverable), [false])
    }
    func testAppFilesAlsoCoverWebStorageAndCookiesByExactBundleID() async throws {
        let home = try fixture()
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.pulsecare.fixture"], format: .xml, options: 0)
        try write(home, "Apps/Fixture.app/Contents/Info.plist", String(decoding: info, as: UTF8.self))
        for path in ["Library/HTTPStorages/org.pulsecare.fixture/a", "Library/WebKit/org.pulsecare.fixture/b",
                     "Library/Application Scripts/org.pulsecare.fixture/c", "Library/Cookies/org.pulsecare.fixture.binarycookies",
                     "Library/WebKit/org.pulsecare.other/d"] { try write(home, path) }
        let report = try await Scanner().applicationResources(app: home.appendingPathComponent("Apps/Fixture.app"), home: home)
        XCTAssertEqual(report.findings.count, 4)
    }
}
