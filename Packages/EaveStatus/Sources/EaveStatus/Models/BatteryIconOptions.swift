import Foundation

struct BatteryIconOptions: Equatable, Hashable, Sendable {
    /// What the top gap shows while on battery (not on power) — the level
    /// percentage or nothing (#315).
    let onBatteryMarker: BatteryTopMarker
    /// What the top gap shows while charging — percentage / bolt / plug / nothing.
    let chargingMarker: BatteryTopMarker
    /// What the top gap shows while connected to power without charging.
    let connectedMarker: BatteryTopMarker
    /// The decorative marker on a battery-less Mac (plug / bolt / nothing).
    let noBatteryMarker: BatteryTopMarker
    let showsPercentage: Bool
    let showsChargingIndicator: Bool
    let showsChargingEffect: Bool
    let showsChargingBoltHeartbeat: Bool
    /// When the top gap shows content (bolt, plug or percentage), draw the arc so
    /// the left visible half carries 0–50% and the right visible half carries
    /// 50–100%, instead of letting the gap absorb progress (#205). Off by
    /// default so the historical "gap consumes progress" look is preserved.
    let splitGapProgress: Bool
    let usesStatusColors: Bool
    let showsPercentageWhenConnected: Bool
    let criticalThreshold: Int
    /// The level at which the ring counts as full (#105).
    ///
    /// macOS caps a charging battery below 100% when charge limiting is on, so a
    /// ring drawn against a fixed 100% never closes and reads as "still not
    /// full" no matter how long the cable stays in. This threshold rescales the
    /// arc so the configured level is the closed ring; the default keeps the
    /// raw percentage and therefore the previous behaviour.
    let fullThreshold: Int
    let textScale: Double
    let ringStrokeScale: Double
    /// The user's per-role colour overrides. `.standard` selects the system
    /// semantic colours (the #188 baseline).
    let batteryStatusColors: BatteryStatusColors
    /// nil = automatic: black/white on a battery-less Mac, the connected colour
    /// when a battery is present (#309).
    let monochromeCharging: Bool?

    static let defaultTextScale = 1.8
    /// Kept in step with the stroke-style default so tuning the enum cannot
    /// silently desynchronise `.standard`, the previews, and the icon guide.
    static let defaultRingStrokeScale = RingStrokeStyle.regular.scale
    /// Raw percentage: the ring only closes at a genuine 100%.
    static let defaultFullThreshold = 100

    static let standard = BatteryIconOptions(
        showsPercentage: true,
        showsChargingIndicator: true,
        showsChargingEffect: true,
        showsChargingBoltHeartbeat: true,
        usesStatusColors: true,
        criticalThreshold: 20,
        showsPercentageWhenConnected: false,
        fullThreshold: defaultFullThreshold,
        textScale: defaultTextScale,
        ringStrokeScale: defaultRingStrokeScale
    )

    /// Legacy-shaped initializer kept for older call sites (renderers, previews,
    /// tests) that still speak in the two booleans plus the connected-percentage
    /// choice. Passing only the legacy arguments reproduces their previous
    /// behaviour exactly. New call sites (the settings store) pass the marker
    /// arguments directly (#315).
    init(
        showsPercentage: Bool = true,
        showsChargingIndicator: Bool = true,
        showsChargingEffect: Bool = true,
        showsChargingBoltHeartbeat: Bool = true,
        splitGapProgress: Bool = false,
        usesStatusColors: Bool = true,
        criticalThreshold: Int = 20,
        showsPercentageWhenConnected: Bool = false,
        fullThreshold: Int = defaultFullThreshold,
        textScale: Double = defaultTextScale,
        ringStrokeScale: Double = defaultRingStrokeScale,
        batteryStatusColors: BatteryStatusColors = .standard,
        onBatteryMarker: BatteryTopMarker? = nil,
        chargingMarker: BatteryTopMarker? = nil,
        connectedMarker: BatteryTopMarker? = nil,
        noBatteryMarker: BatteryTopMarker? = nil,
        monochromeCharging: Bool? = nil
    ) {
        self.showsPercentage = showsPercentage
        self.showsChargingIndicator = showsChargingIndicator
        self.showsChargingEffect = showsChargingEffect
        self.showsChargingBoltHeartbeat = showsChargingBoltHeartbeat
        self.splitGapProgress = splitGapProgress
        self.usesStatusColors = usesStatusColors
        self.showsPercentageWhenConnected = showsPercentageWhenConnected
        self.criticalThreshold = min(100, max(0, criticalThreshold))
        self.fullThreshold = min(100, max(1, fullThreshold))
        self.textScale = textScale.isFinite ? min(3, max(1, textScale)) : Self.defaultTextScale
        self.ringStrokeScale = ringStrokeScale.isFinite ? min(2.5, max(0.5, ringStrokeScale)) : Self.defaultRingStrokeScale
        self.batteryStatusColors = batteryStatusColors
        self.monochromeCharging = monochromeCharging

        let legacyOnBattery: BatteryTopMarker = showsPercentage ? .percentage : .hidden
        self.onBatteryMarker = onBatteryMarker ?? legacyOnBattery
        self.chargingMarker = chargingMarker
            ?? (showsChargingIndicator ? .bolt : legacyOnBattery)
        let legacyConnected: BatteryTopMarker
        if showsChargingIndicator {
            legacyConnected = showsPercentageWhenConnected && showsPercentage ? .percentage : .plug
        } else {
            legacyConnected = legacyOnBattery
        }
        self.connectedMarker = connectedMarker ?? legacyConnected
        self.noBatteryMarker = noBatteryMarker ?? (showsChargingIndicator ? .plug : .hidden)
    }
}
