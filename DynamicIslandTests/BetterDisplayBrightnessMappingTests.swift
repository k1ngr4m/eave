import XCTest
@testable import Eave

final class BetterDisplayBrightnessMappingTests: XCTestCase {
    private typealias Mapping = BetterDisplayBrightnessMapping

    func testOSDPayloadNormalizesStepCountsAndFractions() {
        XCTAssertEqual(Mapping.normalizedLevel(value: 32, maxValue: 64), 0.5, accuracy: 0.0001)
        XCTAssertEqual(Mapping.normalizedLevel(value: 0.25, maxValue: 1), 0.25, accuracy: 0.0001)
        XCTAssertEqual(Mapping.normalizedLevel(value: 40, maxValue: 100), 0.4, accuracy: 0.0001)
        XCTAssertEqual(Mapping.normalizedLevel(value: 0.7, maxValue: nil), 0.7, accuracy: 0.0001)
    }

    func testOSDPayloadStaysWithinZeroToOne() {
        XCTAssertEqual(Mapping.normalizedLevel(value: 80, maxValue: 64), 1)
        XCTAssertEqual(Mapping.normalizedLevel(value: -4, maxValue: 64), 0)
        XCTAssertEqual(Mapping.normalizedLevel(value: nil, maxValue: 64), 0)
        XCTAssertEqual(Mapping.normalizedLevel(value: 10, maxValue: 0), 0)
        XCTAssertEqual(Mapping.normalizedLevel(value: .nan, maxValue: 64), 0)
    }

    func testCombinedBrightnessReplyKeepsUpscaledLevels() {
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "0.5"), 0.5)
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "1"), 1)
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "1.6\n")!, 1.6, accuracy: 0.0001)
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "0"), 0)
    }

    func testCombinedBrightnessReplyRoundsHalvesToEvenLikeBetterDisplay() {
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "0.375")!, 0.38, accuracy: 0.0001)
        XCTAssertEqual(Mapping.combinedBrightness(fromReply: "0.625")!, 0.62, accuracy: 0.0001)
    }

    func testUnusableCombinedBrightnessRepliesAreRejected() {
        XCTAssertNil(Mapping.combinedBrightness(fromReply: ""))
        XCTAssertNil(Mapping.combinedBrightness(fromReply: "on"))
        XCTAssertNil(Mapping.combinedBrightness(fromReply: "-0.1"))
        XCTAssertNil(Mapping.combinedBrightness(fromReply: "nan"))
        XCTAssertNil(Mapping.combinedBrightness(fromReply: "inf"))
        XCTAssertNil(Mapping.combinedBrightness(fromReply: "1000"))
    }

    func testHUDShowsTruePercentButFillsOnlyToFull() {
        XCTAssertEqual(HUDLevel.percent(0.5), 50)
        XCTAssertEqual(HUDLevel.percent(1), 100)
        XCTAssertEqual(HUDLevel.percent(1.6), 160)
        XCTAssertEqual(HUDLevel.percent(-0.2), 0)
        XCTAssertEqual(HUDLevel.percent(.nan), 0)

        XCTAssertEqual(HUDLevel.fill(0.5), 0.5)
        XCTAssertEqual(HUDLevel.fill(1.6), 1)
        XCTAssertEqual(HUDLevel.fill(-0.2), 0)
        XCTAssertEqual(HUDLevel.fill(.nan), 0)
    }
}
