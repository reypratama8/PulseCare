import XCTest
@testable import PulseCore

final class CommandTests: XCTestCase {
    func testCommandFailureIncludesDiagnosticAndBoundedOutput() throws {
        XCTAssertThrowsError(try SystemCommand.output("/usr/bin/python3",["-c","import sys; print('fixture failure'); sys.exit(7)"],timeout:3)) { error in
            XCTAssertTrue(error.localizedDescription.contains("fixture failure"))
        }
        let output=try SystemCommand.output("/usr/bin/python3",["-c","print('x'*2000000)"],timeout:3)
        XCTAssertLessThan(output.utf8.count,1_100_000)
        XCTAssertTrue(output.contains("truncated"))
    }
    func testTimeoutStopsAChildThatIgnoresTermination() {
        let started=Date()
        XCTAssertThrowsError(try SystemCommand.output("/usr/bin/python3",["-c","import signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);print('ready',flush=True);time.sleep(2)"],timeout:0.3)) { error in
            XCTAssertTrue(error.localizedDescription.contains("timed out"))
        }
        XCTAssertLessThan(Date().timeIntervalSince(started),1.5)
    }
}
