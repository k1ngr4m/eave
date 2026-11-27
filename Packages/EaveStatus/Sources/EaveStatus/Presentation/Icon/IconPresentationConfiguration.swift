import Foundation

/// How the AirPods ring draws, and what replaces it without AirPods.
struct AirPodsRingOptions: Equatable, Sendable {
    /// One arc per earbud instead of a single arc.
    var usesDualLayout = true
    /// The small AirPods glyph in the top gap of a two-arc ring.
    var showsTopSymbol = true
    var fallback: AirPodsRingFallback = .battery
    var leftColor: IconColorRole = .bluetooth
    var rightColor: IconColorRole = .primary
    var singleColor: IconColorRole = .primary

    static let standard = AirPodsRingOptions()
}

struct IconPresentationConfiguration: Equatable, Sendable {
    let battery: BatteryIconOptions
    let connection: ConnectionIconOptions
    let volume: VolumeIconOptions
    let bluetooth: BluetoothAudioIconOptions
    /// What the outer ring reports besides the system battery: a hardware
    /// metric ring (CPU/GPU/memory/temperature/fan/network).
    var outerRingContent: OuterRingContent = .systemBattery
    /// Metric, top marker and colour rules of the hardware ring.
    var hardwareRing: HardwareRingConfiguration = .default
    var airPodsRing: AirPodsRingOptions = .standard
    var hardwareMetricColors: [HardwareMonitorMetric: IconRGBA] = [:]
    /// Throughput caps the speed metrics are scaled against.
    var hardwareSpeedCapsMbps: [HardwareMonitorMetric: Double] = [:]
    /// What the bottom indicator reports, and the metric when it is `.metric`.
    var bottomIndicatorSource: BottomIndicatorSource = .volume
    var bottomIndicatorMetric: BottomIndicatorMetric = .cpuUsage

    static let standard = Self(
        battery: .standard,
        connection: .standard,
        volume: .standard,
        bluetooth: .standard
    )

    /// The ring configuration in effect: `nil` while the ring is the battery's.
    var ringHardwareConfiguration: HardwareRingConfiguration? {
        outerRingContent == .hardwareMonitor ? hardwareRing : nil
    }

    /// Whether the hardware ring stands in while the AirPods ring has no
    /// reading to draw.
    var fallsBackToHardwareRing: Bool {
        outerRingContent == .airPodsBattery && airPodsRing.fallback == .hardwareMonitor
    }

    /// The hardware ring's configuration whenever the icon can show it: as the
    /// selected ring, or as the AirPods ring's stand-in.
    var shownHardwareRingConfiguration: HardwareRingConfiguration? {
        ringHardwareConfiguration ?? (fallsBackToHardwareRing ? hardwareRing : nil)
    }

    /// The sampled metrics the icon needs, so they can be requested by name.
    /// Volume, Wi-Fi signal and battery level come from the status snapshot
    /// instead, so they add no sampling demand. A hardware ring kept only as
    /// the AirPods ring's stand-in is not sampled while AirPods are showing,
    /// so this is the demand with AirPods available.
    var demandedHardwareMetricIDs: Set<HardwareMetricID> {
        demandedHardwareMetricIDs(airPodsAvailable: true)
    }

    func demandedHardwareMetricIDs(airPodsAvailable: Bool) -> Set<HardwareMetricID> {
        var ids: Set<HardwareMetricID> = []
        let hardwareRingIsShown = ringHardwareConfiguration != nil
            || (fallsBackToHardwareRing && !airPodsAvailable)
        if hardwareRingIsShown {
            ids.formUnion(HardwareRingMapper.sampledMetrics(for: hardwareRing))
        }
        if bottomIndicatorSource == .metric {
            if let metric = bottomIndicatorMetric.hardwareMetric {
                ids.insert(metric.metricID)
            } else {
                ids.insert(.memoryPressure)
            }
        }
        return ids
    }

    /// Whether the scene reads the hardware-metrics snapshot at all.
    var usesHardwareMetrics: Bool { !demandedHardwareMetricIDs.isEmpty }
}

struct IconPresentationInputs: Equatable, Sendable {
    let snapshot: StatusSnapshot
    let audioIcon: IconSymbolSource?
    /// The selected input source, already filtered to an enabled, select-capable
    /// source. `nil` whenever the centre slot must fall back to `.network`.
    let inputSource: InputSourceDescriptor?
    /// Whether the system Power Mode switch is in High Power Mode (#235).
    ///
    /// It arrives from the app layer's own reader rather than the IOKit
    /// snapshot, so it is carried alongside the snapshot and drives the battery
    /// ring colour on both the menu bar and the Dock, which share this scene.
    let isHighPowerMode: Bool
    /// Hardware-monitor samples, read only while the ring or the bottom
    /// indicator selects a hardware metric.
    var hardwareMetrics: HardwareMetricsSnapshot = .empty
    /// Debounced warning / critical levels per metric, owned by the surface
    /// that maps the scene (see `HardwareRingStatusTracker`).
    var hardwareRingLevels: [HardwareMonitorMetric: HardwareLoadLevel] = [:]
    /// The instant the samples are judged fresh at.
    var now: Date = .now
    /// The selected AirPods' battery, while one is connected and read.
    var airPodsBattery: AirPodsBatteryIconSnapshot? = nil

    init(
        snapshot: StatusSnapshot,
        audioIcon: IconSymbolSource?,
        inputSource: InputSourceDescriptor? = nil,
        isHighPowerMode: Bool = false,
        hardwareMetrics: HardwareMetricsSnapshot = .empty,
        hardwareRingLevels: [HardwareMonitorMetric: HardwareLoadLevel] = [:],
        now: Date = .now,
        airPodsBattery: AirPodsBatteryIconSnapshot? = nil
    ) {
        self.snapshot = snapshot
        self.audioIcon = audioIcon
        self.inputSource = inputSource
        self.isHighPowerMode = isHighPowerMode
        self.hardwareMetrics = hardwareMetrics
        self.hardwareRingLevels = hardwareRingLevels
        self.now = now
        self.airPodsBattery = airPodsBattery
    }
}
