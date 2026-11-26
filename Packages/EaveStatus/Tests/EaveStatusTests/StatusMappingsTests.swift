import Testing
@testable import EaveStatus

/// Ported from status-trio (#105, #318): the battery arc is measured against
/// the user's charge limit only while the Mac is on power. On battery the
/// limit is irrelevant, so the arc must use the real 100% scale — otherwise a
/// 29% charge drawn against an 80% threshold looks fuller than the number.
struct StatusMappingsTests {
    /// Issue #105: charge limiting holds a plugged-in battery below 100%, so on
    /// power the ring has to close at the level the user picked instead of a
    /// fixed 100%.
    @Test func batteryProgressRescalesAgainstTheFullThreshold() {
        let capped = makeBattery(rawPercentage: 80, connected: true)

        #expect(StatusMappings.batteryProgress(capped, fullThreshold: 100) == 0.8)
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: 60, connected: true), fullThreshold: 80
            ) == 0.75
        )
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: 90, connected: true), fullThreshold: 80
            ) == 1.0
        )
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: nil, connected: true), fullThreshold: 80
            ) == 1.0
        )
    }

    /// Issue #318: on battery the charge limit does not apply, so the arc must
    /// use the real 100% scale and agree with the number.
    @Test func batteryProgressIgnoresFullThresholdWhileOnBattery() {
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: 29, connected: false), fullThreshold: 80
            ) == 0.29
        )
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: 34, connected: false), fullThreshold: 80
            ) == 0.34
        )
        #expect(
            StatusMappings.batteryProgress(
                makeBattery(rawPercentage: 34, connected: true), fullThreshold: 85
            ) == 0.4,
            "On power the same charge is drawn against the chosen cap."
        )
    }

    private func makeBattery(rawPercentage: Int?, connected: Bool = false) -> BatteryStatus {
        BatteryStatus(
            rawPercentage: rawPercentage,
            isPresent: true,
            isCharging: false,
            isLowPowerMode: false,
            isConnectedToPower: connected
        )
    }
}
