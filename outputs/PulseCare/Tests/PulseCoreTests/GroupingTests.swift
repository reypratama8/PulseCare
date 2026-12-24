import XCTest
@testable import PulseCore

final class GroupingTests: XCTestCase {
    private func finding(_ path: String, _ category: String = "User caches", bytes: Int64 = 1, recoverable: Bool = true) -> Finding {
        Finding(snapshot: FileSnapshot(path: path, device: 1, inode: UInt64(abs(path.hashValue % 1_000_000)), bytes: bytes, allocated: bytes, modifiedSeconds: 0, modifiedNanos: 0, changedSeconds: 0, changedNanos: 0, directory: false, dataless: false),
                category: category, reason: "because", recoverable: recoverable)
    }
    func testOneRowPerAppFolderLargestFirst() {
        let groups = FindingGroup.make([
            finding("/h/Library/Caches/Google/Chrome/Default/a", bytes: 10),
            finding("/h/Library/Caches/Google/b", bytes: 30),
            finding("/h/Library/Caches/com.example.tool/c", bytes: 100),
            finding("/h/Library/Caches/loose.db", bytes: 2),
            finding("/h/Library/Developer/Xcode/DerivedData/App/x.o", "Xcode derived data", bytes: 5),
            finding("/h/.cache/huggingface/hub/model", "AI download cache", bytes: 4, recoverable: false),
            finding("/h/Library/LaunchAgents/x.plist", "Startup item", bytes: 1),
            finding("/Library/LaunchDaemons/y.plist", "Startup item", bytes: 1),
        ], root: "/h")
        // Largest first; equal sizes go by path.
        XCTAssertEqual(groups.map(\.folder), ["/h/Library/Caches/com.example.tool", "/h/Library/Caches/Google", "/h/Library/Developer/Xcode/DerivedData",
                                              "/h/.cache/huggingface", "/h/Library/Caches", "/Library/LaunchDaemons", "/h/Library/LaunchAgents"])
        let google = groups.first { $0.name == "Google" }
        XCTAssertEqual(google?.bytes, 40)
        XCTAssertEqual(google?.findings.map(\.bytes), [30, 10])
        XCTAssertEqual(groups.first?.name, "com.example.tool")
        XCTAssertEqual(groups.first { $0.name == "huggingface" }?.selectableIDs, [])
    }
    func testSmartScanKeepsEveryMatch() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-many-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("Library/Caches/com.example.tool")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = [FileAttributeKey.modificationDate: Date(timeIntervalSinceNow: -30 * 86400)]
        for index in 0..<5_100 {
            let path = folder.appendingPathComponent("f\(index)").path
            XCTAssertTrue(FileManager.default.createFile(atPath: path, contents: Data("x".utf8), attributes: old))
        }
        let report = try await Scanner().smartReview(root: URL(fileURLWithPath: try canonicalPath(base.path)))
        XCTAssertEqual(report.findings.filter { $0.category == "User caches" }.count, 5_100)
        XCTAssertFalse(report.partial)
    }
}
