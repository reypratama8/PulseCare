import XCTest
@testable import PulseCore
final class HealthTests: XCTestCase {
    func testHealthSnapshotHasBoundedValues() async {
        let snapshot = await HealthSnapshot.capture()
        XCTAssertGreaterThan(snapshot.physicalMemory, 0)
        XCTAssertGreaterThanOrEqual(snapshot.cpuPercent, 0)
        XCTAssertLessThanOrEqual(snapshot.cpuPercent, 100)
        XCTAssertGreaterThanOrEqual(snapshot.usedMemory, 0)
        XCTAssertLessThanOrEqual(snapshot.usedMemory, snapshot.physicalMemory)
    }
}
