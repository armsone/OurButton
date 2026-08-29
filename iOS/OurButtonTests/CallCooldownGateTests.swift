import XCTest
@testable import OurButton

final class CallCooldownGateTests: XCTestCase {
    func testBlocksRepeatedCallsForTenSeconds() {
        let startedAt = Date(timeIntervalSince1970: 1_000)
        var gate = CallCooldownGate(duration: 10)

        XCTAssertTrue(gate.beginIfAvailable(at: startedAt))
        XCTAssertEqual(gate.remainingSeconds(at: startedAt), 10)
        XCTAssertFalse(gate.beginIfAvailable(at: startedAt.addingTimeInterval(9.9)))
        XCTAssertEqual(gate.remainingSeconds(at: startedAt.addingTimeInterval(9.9)), 1)
        XCTAssertTrue(gate.beginIfAvailable(at: startedAt.addingTimeInterval(10)))
    }

    func testResetEndsCooldownImmediately() {
        var gate = CallCooldownGate(duration: 10)
        XCTAssertTrue(gate.beginIfAvailable(at: .now))

        gate.reset()

        XCTAssertEqual(gate.remainingSeconds(at: .now), 0)
    }
}
