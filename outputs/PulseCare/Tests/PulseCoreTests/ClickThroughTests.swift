import XCTest
@testable import PulseCore

/// Problems found by clicking through the app.
final class ClickThroughTests: XCTestCase {
    private func fixture(_ files: [(String, String)]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-click-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        for (path, text) in files {
            let file = url.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return URL(fileURLWithPath: try canonicalPath(url.path))
    }

    func testDuplicatesOfferTheNumberedCopyAndKeepTheOriginal() async throws {
        let root = try fixture([("app (1).dmg", "one"), ("app.dmg", "one"), ("photo copy.jpg", "two"), ("photo.jpg", "two"),
                                ("report 2.pdf", "three"), ("report.pdf", "three"),
                                // Not a copy name: nothing here is called "Chapter.txt".
                                ("Chapter 2.txt", "four"), ("Zebra.txt", "four")])
        let report = try await Scanner().scan(.duplicates, root: root)
        XCTAssertEqual(Set(report.findings.map { URL(fileURLWithPath: $0.path).lastPathComponent }), ["app (1).dmg", "photo copy.jpg", "report 2.pdf", "Zebra.txt"])
        XCTAssertEqual(report.findings.first { $0.path.hasSuffix("app (1).dmg") }?.keptCopy?.path, root.path + "/app.dmg")
    }
    func testBatteryLineShowsItsMaximumCapacity() async throws {
        let health = await HealthSnapshot.capture()
        guard health.batteryState != nil else { throw XCTSkip("This Mac has no battery.") }
        XCTAssertTrue(health.battery.contains("Maximum capacity"), health.battery)
    }
    func testBatteryWearUsesWhatTheBatteryReports() {
        XCTAssertEqual(HealthSnapshot.batteryWear(full: 5907, design: 6249, cycles: 187), "Maximum capacity 94% • 187 charge cycles")
        XCTAssertEqual(HealthSnapshot.batteryWear(full: nil, design: 6249, cycles: 1), "1 charge cycle")
        XCTAssertNil(HealthSnapshot.batteryWear(full: nil, design: 0, cycles: nil))
    }
    func testRowsAreNamedByWhatTheyAre() async throws {
        let root = try fixture([(".npm/_cacache/x", "x"), ("shop/package.json", "{}"), ("shop/node_modules/a.js", "a")])
        let cache = try await Scanner().scan(.devCaches, root: root), projects = try await Scanner().scan(.projects, root: root)
        XCTAssertEqual(cache.findings.map { $0.title(in: .devCaches) }, ["npm cache"])
        XCTAssertFalse(try XCTUnwrap(cache.findings.first).reason.contains("_cacache"), "The path has its own line")
        XCTAssertEqual(projects.findings.map { $0.title(in: .projects) }, ["shop • node_modules"])
    }

    private final class Heard: @unchecked Sendable {
        private let lock = NSLock(); private var items: [ScanProgress] = []
        func add(_ value: ScanProgress) { lock.withLock { items.append(value) } }
        var all: [ScanProgress] { lock.withLock { items } }
    }
    func testSmartCareReportsThreeStepsThatNeverGoBackwards() async throws {
        let root = try fixture((0..<1100).map { ("Library/Caches/tool/\($0)", "x") } + [("Library/LaunchAgents/a.plist", "x")]), heard = Heard()
        _ = try await ScanProgress.$handler.withValue({ heard.add($0) }) { try await Scanner().smartReview(root: root) }
        XCTAssertEqual(Set(heard.all.map(\.step)), [1, 2, 3]); XCTAssertEqual(Set(heard.all.map(\.steps)), [3])
        XCTAssertTrue(heard.all.contains { $0.done >= 1024 })
        let bar = heard.all.compactMap { $0.fraction(expected: 1101) }
        XCTAssertEqual(bar, bar.sorted()); XCTAssertEqual(bar.count, heard.all.count)
        XCTAssertNil(heard.all.first?.fraction(expected: nil), "Without an earlier scan the size is unknown")
    }
    func testComparingDuplicatesReportsHowManyAreLeft() async throws {
        let root = try fixture([("a", "same"), ("b", "same"), ("c", "diff")]), heard = Heard()
        _ = try await ScanProgress.$handler.withValue({ heard.add($0) }) { try await Scanner().scan(.duplicates, root: root) }
        XCTAssertEqual(heard.all.filter { $0.step == 2 }.map(\.total), [3, 3, 3])
    }
}
