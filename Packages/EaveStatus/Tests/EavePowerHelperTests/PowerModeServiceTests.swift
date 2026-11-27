import XCTest
import PowerHelperProtocol
@testable import EavePowerHelper

final class PowerModeServiceTests: XCTestCase {
    func testWriteOnlySucceedsWhenTheReadbackConfirmsIt() async {
        // The helper answers on a task once the write and the read-back are done.
        for observed in [true, false, nil] as [Bool?] {
            let service = PowerModeService(runner: FixedPmsetRunner(observed: observed))
            let replied = expectation(description: "The helper replies")
            service.setLowPowerMode(true) { value, error in
                XCTAssertEqual(error == nil, observed == true)
                if error == nil { XCTAssertTrue(value) }
                replied.fulfill()
            }
            let result = await XCTWaiter.fulfillment(of: [replied], timeout: 2)
            XCTAssertEqual(result, .completed)
        }
        XCTAssertNil(LowPowerModeCommand.parseEnabled(fromPmsetOutput: "lowpowermode unknown"))
        XCTAssertNil(LowPowerModeCommand.parseEnabled(fromPmsetOutput: "powermode 42"))
        XCTAssertEqual(LowPowerModeCommand.parseEnabled(fromPmsetOutput: "powermode 2"), false)
    }

    func testFailedWriteReturnsAnError() async {
        let service = PowerModeService(runner: FixedPmsetRunner(observed: false, fails: true))
        let replied = expectation(description: "The helper replies")
        service.setLowPowerMode(true) { _, error in
            XCTAssertNotNil(error)
            replied.fulfill()
        }
        let result = await XCTWaiter.fulfillment(of: [replied], timeout: 2)
        XCTAssertEqual(result, .completed)
    }
}

private struct FixedPmsetRunner: PmsetRunning {
    let observed: Bool?
    var fails = false
    func setLowPowerMode(enabled: Bool) async throws {
        if fails { throw PmsetError.nonZeroExit(1, nil) }
    }
    func currentLowPowerMode() async -> Bool? { observed }
}
