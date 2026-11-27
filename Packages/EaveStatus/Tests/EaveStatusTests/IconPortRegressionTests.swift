import CoreGraphics
import XCTest
@testable import EaveStatus

/// Coverage for the icon-layer changes ported from upstream onto Eave's own
/// icon architecture: the discharging / connected / custom colour roles
/// (#357, #389), split top-gap progress (#205) and the wider top gap that keeps
/// a three-digit value clear of the arc ends.
final class IconPortRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func battery(
        percentage: Int? = 70,
        isPresent: Bool = true,
        isCharging: Bool = false,
        isConnectedToPower: Bool = false
    ) -> BatteryStatus {
        BatteryStatus(rawPercentage: percentage, isPresent: isPresent, isCharging: isCharging,
                      isLowPowerMode: false, isConnectedToPower: isConnectedToPower)
    }

    private func mappedScene(
        _ battery: BatteryStatus,
        options: BatteryIconOptions = .standard
    ) -> IconSceneState {
        let configuration = IconPresentationConfiguration(
            battery: options, connection: .standard, volume: .standard, bluetooth: .standard
        )
        return IconPresentationMapper.scene(
            inputs: IconPresentationInputs(
                snapshot: StatusSnapshot(battery: battery, wifi: .placeholder, volume: .placeholder),
                audioIcon: nil
            ),
            configuration: configuration
        )
    }

    private func ring(_ color: IconColorRole, statusColors: BatteryStatusColors = .standard) -> IconSceneState {
        IconSceneState(
            outerRing: OuterRingState(segments: [RingSegmentState(progress: 1, color: color)], gap: .closed),
            statusColors: statusColors
        )
    }

    // MARK: - Colour roles (#357, #389)

    func testBatteryStateResolvesToMatchingIconColourRole() {
        XCTAssertEqual(mappedScene(battery()).outerRing?.segments.first?.color, .discharging)
        XCTAssertEqual(mappedScene(battery(isCharging: true, isConnectedToPower: true)).outerRing?.segments.first?.color, .powered)
        XCTAssertEqual(mappedScene(battery(isConnectedToPower: true)).outerRing?.segments.first?.color, .connected)
    }

    func testConnectedAndChargingAreSeparateStates() {
        let connected = battery(isConnectedToPower: true)
        XCTAssertEqual(StatusMappings.batteryColorRole(connected), .connected)
        XCTAssertEqual(StatusMappings.batteryColorRole(connected, monochromeCharging: true), .foreground)
        XCTAssertEqual(StatusMappings.batteryColorRole(battery()), .discharging)
        XCTAssertEqual(StatusMappings.batteryColorRole(battery(), monochromeCharging: true), .discharging,
                       "Monochrome charging only covers the on-power states")
    }

    func testDischargingRingStaysMonochromeUntilTheUserOverridesIt() {
        XCTAssertTrue(ring(.discharging).usesOnlyMonochromeRoles)
        XCTAssertTrue(ring(.connected).chromaticRegions.contains(.ringFill))
        XCTAssertTrue(ring(.powered).chromaticRegions.contains(.ringFill))

        // With state colours switched off the on-power ring is the plain label
        // colour again. (A charging battery would still carry the animated
        // effect, which is chromatic by design, so this uses a connected one.)
        var plain = BatteryIconOptions.standard
        plain = BatteryIconOptions(showsChargingEffect: plain.showsChargingEffect,
                                  showsChargingBoltHeartbeat: plain.showsChargingBoltHeartbeat,
                                  usesStatusColors: false)
        let plainConnected = mappedScene(battery(isConnectedToPower: true), options: plain)
        XCTAssertEqual(plainConnected.outerRing?.segments.first?.color, .primary)
        XCTAssertTrue(plainConnected.usesOnlyMonochromeRoles)
        XCTAssertEqual(plainConnected.statusColors, .standard)
    }

    func testCustomRoleIsAlwaysChromatic() {
        let scene = ring(.custom(IconRGBA(red: 0.2, green: 0.4, blue: 0.9, alpha: 1)))
        XCTAssertTrue(scene.chromaticRegions.contains(.ringFill))
        XCTAssertFalse(scene.usesOnlyMonochromeRoles)
    }

    func testSceneCarriesStatusColorsOnlyWhileTheyAreSwitchedOn() {
        let overridden = BatteryStatusColors(discharging: .preset(.mint))
        var options = BatteryIconOptions.standard
        options = BatteryIconOptions(
            showsChargingEffect: options.showsChargingEffect,
            showsChargingBoltHeartbeat: options.showsChargingBoltHeartbeat,
            usesStatusColors: true,
            batteryStatusColors: overridden
        )
        XCTAssertEqual(mappedScene(battery(), options: options).statusColors, overridden)
        XCTAssertEqual(mappedScene(battery(), options: .standard).statusColors, .standard)
    }

    // MARK: - Split top-gap progress (#205)

    func testMapperAppliesSplitGapProgressFromOptions() {
        XCTAssertEqual(mappedScene(battery()).outerRing?.gapProgressMode, .absorbed)
        let split = BatteryIconOptions(splitGapProgress: true)
        XCTAssertEqual(mappedScene(battery(), options: split).outerRing?.gapProgressMode, .split)
    }

    /// In split mode the visible arc spans the whole 0–100% scale, so progress
    /// `p` must fill `p` of the visible arc length.
    func testSplitFillProgressFillsTheVisibleArcEvenly() {
        let width = StatusIconGeometry.batteryChargingBoltTopGapWidth
        let visibleArc = StatusIconGeometry.visibleFraction(forProgress: 1, hasTopGap: true, topGapWidth: width)

        for progress in [0.0, 0.1, 0.25, 0.4, 0.5, 0.6, 0.75, 0.9, 1.0] {
            let drawn = StatusIconGeometry.splitFillProgress(forProgress: progress, hasTopGap: true, topGapWidth: width)
            let covered = StatusIconGeometry.visibleFraction(forProgress: drawn, hasTopGap: true, topGapWidth: width)
            XCTAssertEqual(covered, progress * visibleArc, accuracy: 1e-9)
        }
    }

    /// 51 and 59 used to collapse onto the gap's leading edge; split mode must
    /// give them visibly different arc ends.
    func testSplitFillProgressSeparatesLevelsThatUsedToShareTheGapEdge() {
        let width = StatusIconGeometry.batteryChargingBoltTopGapWidth
        let low = StatusIconGeometry.splitFillProgress(forProgress: 0.51, hasTopGap: true, topGapWidth: width)
        let high = StatusIconGeometry.splitFillProgress(forProgress: 0.59, hasTopGap: true, topGapWidth: width)
        XCTAssertGreaterThan(high - low, 0.01)
    }

    /// At 50% the left visible half is exactly full: the fill reaches the gap's
    /// leading edge and never crosses it.
    func testSplitFillProgressSendsHalfToTheGapEdge() {
        let width = StatusIconGeometry.batteryChargingBoltTopGapWidth
        let visibleArc = StatusIconGeometry.visibleFraction(forProgress: 1, hasTopGap: true, topGapWidth: width)
        let half = StatusIconGeometry.splitFillProgress(forProgress: 0.5, hasTopGap: true, topGapWidth: width)
        XCTAssertEqual(
            StatusIconGeometry.visibleFraction(forProgress: half, hasTopGap: true, topGapWidth: width),
            visibleArc / 2,
            accuracy: 1e-9
        )
        XCTAssertLessThan(half, visibleArc)
    }

    // MARK: - Charging effect per surface

    func testWithChargingEffectEnabledDropsOnlyTheEffect() {
        let scene = mappedScene(battery(isCharging: true, isConnectedToPower: true),
                                options: BatteryIconOptions(splitGapProgress: true))
        XCTAssertNotNil(scene.outerRing?.effect, "A charging battery carries the effect when either surface animates")

        let stripped = scene.withChargingEffectEnabled(false)
        XCTAssertNil(stripped.outerRing?.effect)
        XCTAssertEqual(stripped.outerRing?.segments, scene.outerRing?.segments)
        XCTAssertEqual(stripped.outerRing?.gap, scene.outerRing?.gap)
        XCTAssertEqual(stripped.outerRing?.accessory, scene.outerRing?.accessory)
        XCTAssertEqual(stripped.outerRing?.strokeScale, scene.outerRing?.strokeScale)
        XCTAssertEqual(stripped.outerRing?.gapProgressMode, .split)
        XCTAssertEqual(stripped.center, scene.center)
        XCTAssertEqual(stripped.footer, scene.footer)
        XCTAssertEqual(stripped.statusColors, scene.statusColors)
        XCTAssertEqual(scene.withChargingEffectEnabled(true), scene)
        XCTAssertEqual(ring(.primary).withChargingEffectEnabled(false), ring(.primary),
                       "A scene without an effect is returned unchanged")
    }

    // MARK: - Three-digit value top gap (upstream f7085738)

    /// A three-digit value like "100" is wider than two digits, so its top-gap
    /// arc must open further to keep the glyph ink clear of the arc ends. Narrow
    /// values keep the historical fixed width.
    func testValueTopGapWidensToClearThreeDigitInk() {
        let fixed = StatusIconGeometry.batteryValueTopGapWidth
        let radius: CGFloat = 51.5
        let clearance = StatusIconGeometry.batteryValueTopGapClearance

        // Two digits at the default scale stay on the fixed width.
        XCTAssertEqual(StatusIconGeometry.batteryValueGapWidth(clearingInkWidth: 42.53), fixed, accuracy: 1e-9)

        // Three digits ("100" ≈ 60 units of ink at the default 1.8 scale) open
        // the gap, and the arc ends then clear the ink by the declared amount.
        let threeDigitInk: CGFloat = 59.88
        let widened = StatusIconGeometry.batteryValueGapWidth(clearingInkWidth: threeDigitInk)
        XCTAssertGreaterThan(widened, fixed + 5)

        let halfGapAngle = widened / (2 * radius)
        let endOffsetX = radius * CGFloat(sin(Double(halfGapAngle)))
        XCTAssertGreaterThanOrEqual(endOffsetX, threeDigitInk / 2 + clearance - 1e-6)

        // Wider ink can never produce a narrower gap.
        XCTAssertGreaterThanOrEqual(StatusIconGeometry.batteryValueGapWidth(clearingInkWidth: 72.98), widened)
        // Non-finite or empty ink falls back to the fixed width.
        XCTAssertEqual(StatusIconGeometry.batteryValueGapWidth(clearingInkWidth: 0), fixed)
        XCTAssertEqual(StatusIconGeometry.batteryValueGapWidth(clearingInkWidth: .nan), fixed)
    }

    /// A three-digit battery percentage opens the ring's top gap more than a
    /// two-digit one, while the bolt and closed gaps keep their fixed widths.
    func testThreeDigitPercentageWidensRingTopGap() {
        let twoDigit = StatusIconRenderer.ringTopGapWidth(
            gap: .value, accessory: .text(IconTextState(text: "99", color: .primary, scale: 1.8))
        )
        let threeDigit = StatusIconRenderer.ringTopGapWidth(
            gap: .value, accessory: .text(IconTextState(text: "100", color: .primary, scale: 1.8))
        )
        XCTAssertEqual(twoDigit, StatusIconGeometry.batteryValueTopGapWidth, accuracy: 1e-9)
        XCTAssertGreaterThan(threeDigit, twoDigit)

        XCTAssertEqual(
            StatusIconRenderer.ringTopGapWidth(
                gap: .indicator,
                accessory: .symbol(IconSymbolState(source: .primitive(.bolt), color: .primary, scale: 1.8))
            ),
            StatusIconGeometry.batteryChargingBoltTopGapWidth,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            StatusIconRenderer.ringTopGapWidth(gap: .closed, accessory: nil),
            StatusIconGeometry.batteryValueTopGapWidth,
            accuracy: 1e-9
        )
    }
}
