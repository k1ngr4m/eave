import Foundation

/// Pure mapping from the hardware-ring configuration and a metrics snapshot to
/// the `OuterRingState` / `FooterState` the shared renderer draws.
///
/// Adapted from upstream Status Trio for Eave (2026-11-26), Apache-2.0. Eave's
/// ring is one arc with a single top gap, so only upstream's single-ring layout
/// is kept: one metric drives the arc and the top marker. A stored dual-ring
/// configuration still renders, from its primary metric.
///
/// The mapper never starts sampling, reads defaults or touches the store: the
/// caller supplies the configuration and the already-produced snapshot and
/// debounced levels. It returns a track-only ring (progress 0, inactive colour)
/// when a metric is unsupported/stale/unavailable, so the slot keeps its shape
/// instead of inventing a 0% "live" reading.
enum HardwareRingMapper {
    /// Vertical scale of the top value text, chosen per unit so the string fits
    /// the top gap at menu-bar size. Percentage values use the battery
    /// percentage's own scale (1.8) and are drawn as a plain number, exactly like
    /// the battery percentage — that is why that case is as crisp as the battery.
    /// Values carrying a wider suffix (degree, thousands) get a slightly smaller
    /// scale so they do not overflow the gap.
    static func topValueTextScale(for unit: HardwareMetricUnit) -> Double {
        switch unit {
        case .percent: return 1.8
        case .celsius: return 1.4
        case .rpm: return 1.2
        case .bytesPerSecond: return 1.2
        case .none: return 1.4
        }
    }

    /// Top glyph scale for the single ring. The standard-ring accessory path
    /// sizes symbols from the centre-symbol base point size, so it needs a small
    /// multiplier to match the percentage numerals' height.
    static let singleTopSymbolScale: Double = 0.95

    static func resolve(
        snapshot: HardwareMetricsSnapshot,
        configuration rawConfiguration: HardwareRingConfiguration,
        levels: [HardwareMonitorMetric: HardwareLoadLevel] = [:],
        metricColors: [HardwareMonitorMetric: IconRGBA] = [:],
        speedCapsMbps: [HardwareMonitorMetric: Double] = [:],
        auxiliarySamples: [HardwareMonitorMetric: HardwareMetricSample] = [:],
        battery: BatteryStatus = .placeholder,
        batteryOptions: BatteryIconOptions = .standard,
        batteryArcColor: IconColorRole = .primary,
        now: Date = .now
    ) -> OuterRingState {
        let configuration = rawConfiguration.normalized()
        let accessory = topAccessory(configuration: configuration, snapshot: snapshot,
                                     metricColors: metricColors, auxiliarySamples: auxiliarySamples,
                                     battery: battery, batteryOptions: batteryOptions, now: now)
        let segment = Self.segment(metric: configuration.primaryMetric, snapshot: snapshot,
                                   configuration: configuration, levels: levels, metricColors: metricColors,
                                   speedCapsMbps: speedCapsMbps, auxiliarySamples: auxiliarySamples,
                                   batteryArcColor: batteryArcColor, now: now)
        return OuterRingState(
            segments: [segment],
            gap: singleGapStyle(for: accessory),
            accessory: accessory
        )
    }

    // MARK: - Segments

    private static func segment(
        metric: HardwareMonitorMetric,
        snapshot: HardwareMetricsSnapshot,
        configuration: HardwareRingConfiguration,
        levels: [HardwareMonitorMetric: HardwareLoadLevel],
        metricColors: [HardwareMonitorMetric: IconRGBA],
        speedCapsMbps: [HardwareMonitorMetric: Double],
        auxiliarySamples: [HardwareMonitorMetric: HardwareMetricSample],
        batteryArcColor: IconColorRole,
        now: Date
    ) -> RingSegmentState {
        let options = configuration.options(for: metric)
        let sample = sample(for: metric, in: snapshot, auxiliary: auxiliarySamples)
        let capMbps = speedCapsMbps[metric]
        guard let progress = progress(metric: metric, sample: sample, options: options,
                                      capMbps: capMbps, now: now) else {
            return RingSegmentState(progress: 0, color: .inactive)
        }
        // The battery arc mirrors the system-battery ring: it follows the battery
        // status colour (critical / low power / charging) instead of a per-metric
        // colour, so a low battery still turns red. Its colour is not user-editable
        // here; the battery colour settings live on the system-battery ring.
        if metric == .batteryLevel {
            return RingSegmentState(
                progress: progress,
                color: configuration.color.monochrome ? .primary : batteryArcColor
            )
        }
        // Status-snapshot readings (volume, Wi-Fi signal) have no warning/critical
        // meaning, so they keep their base colour instead of threshold colours.
        let level: HardwareLoadLevel = metric.usesStatusSnapshot
            ? .normal
            : (levels[metric] ?? HardwareRingThresholdEngine.immediateLevel(value: sample.value ?? 0, options: options))
        let baseColor = metricColors[metric]
            ?? HardwareRingColorConfiguration.recommendedBaseColor(for: metric)
        let color = segmentColor(level: level,
                                 monochrome: configuration.color.monochrome,
                                 thresholdColors: configuration.color.thresholdColors,
                                 baseColor: baseColor)
        return RingSegmentState(progress: progress, color: color)
    }

    // MARK: - Footer

    /// The same metric reading the hardware ring would draw, rendered as the
    /// footer's four-dot / arc bar. Reuses the ring's progress and colour rules
    /// so the bottom indicator never disagrees with the ring about a metric.
    /// Returns `nil` when the sample is stale/unavailable, matching the ring's
    /// "do not invent a live reading" rule.
    static func footerState(
        metric selection: BottomIndicatorMetric,
        snapshot: HardwareMetricsSnapshot,
        configuration: HardwareRingConfiguration,
        levels: [HardwareMonitorMetric: HardwareLoadLevel],
        metricColors: [HardwareMonitorMetric: IconRGBA],
        speedCapsMbps: [HardwareMonitorMetric: Double],
        now: Date,
        style: VolumeDisplayStyle,
        strokeScale: Double
    ) -> FooterState? {
        guard let metric = selection.hardwareMetric else {
            return MemoryPressureFooterMapper.state(reading: snapshot.memoryPressure, now: now,
                                                    style: style, strokeScale: strokeScale)
        }
        let options = configuration.options(for: metric)
        let sample = sample(for: metric, in: snapshot, auxiliary: [:])
        let capMbps = speedCapsMbps[metric]
        guard let progress = progress(metric: metric, sample: sample, options: options,
                                      capMbps: capMbps, now: now) else {
            return nil
        }
        if metric == .batteryLevel {
            return footerBar(progress: progress, color: .primary, style: style, strokeScale: strokeScale)
        }
        let level: HardwareLoadLevel = metric.usesStatusSnapshot
            ? .normal
            : (levels[metric] ?? HardwareRingThresholdEngine.immediateLevel(value: sample.value ?? 0, options: options))
        let baseColor = metricColors[metric]
            ?? HardwareRingColorConfiguration.recommendedBaseColor(for: metric)
        let color = segmentColor(level: level,
                                 monochrome: configuration.color.monochrome,
                                 thresholdColors: configuration.color.thresholdColors,
                                 baseColor: baseColor)
        return footerBar(progress: progress, color: color, style: style, strokeScale: strokeScale)
    }

    private static func footerBar(progress: Double, color: IconColorRole,
                                  style: VolumeDisplayStyle, strokeScale: Double) -> FooterState {
        switch style {
        case .dots:
            return .dots(DotsState(
                count: 4,
                activeCount: StatusMappings.volumeSteps(scalar: progress, isMuted: false) ?? 0,
                color: color,
                strokeScale: strokeScale))
        case .arc:
            return .arc(ArcState(progress: progress, color: color, strokeScale: strokeScale))
        }
    }

    private static func segmentColor(
        level: HardwareLoadLevel,
        monochrome: Bool,
        thresholdColors: Bool,
        baseColor: IconRGBA
    ) -> IconColorRole {
        if monochrome { return .primary }
        guard thresholdColors else { return .custom(baseColor) }
        switch level {
        case .critical:
            return .custom(HardwareRingColorConfiguration.criticalColor)
        case .warning:
            return .custom(HardwareRingColorConfiguration.warningColor)
        case .normal:
            return .custom(baseColor)
        }
    }

    // MARK: - Progress

    static func progress(
        metric: HardwareMonitorMetric,
        sample: HardwareMetricSample,
        options: HardwareMetricRingOptions,
        capMbps: Double? = nil,
        now: Date
    ) -> Double? {
        guard sample.availability == .measured, sample.isFresh(at: now) else { return nil }
        guard let value = sample.value, value.isFinite else { return nil }

        // Share the base progress math with the panel card; the ring only adds
        // its configured display range / RPM cap on top.
        if metric.isPercentageMetric {
            return MetricProgressMapper.percent(sample)
        }
        if metric.isSpeedMetric {
            guard let capMbps, capMbps > 0, capMbps.isFinite else { return nil }
            return MetricProgressMapper.speed(sample, capMbps: capMbps)
        }
        if metric == .fan {
            let maximum = options.displayMaximum > options.displayMinimum
                ? options.displayMaximum
                : sample.metadata.maximum
            return MetricProgressMapper.rpm(sample, maximum: maximum)
        }
        let range = options.displayMinimum...options.displayMaximum
        guard options.displayMaximum > options.displayMinimum else { return nil }
        return MetricProgressMapper.temperature(sample, range: range)
    }

    // MARK: - Top marker

    private static func topAccessory(
        configuration: HardwareRingConfiguration,
        snapshot: HardwareMetricsSnapshot,
        metricColors: [HardwareMonitorMetric: IconRGBA],
        auxiliarySamples: [HardwareMonitorMetric: HardwareMetricSample],
        battery: BatteryStatus,
        batteryOptions: BatteryIconOptions,
        now: Date
    ) -> RingAccessoryState? {
        switch configuration.topContent {
        case .hidden:
            return nil
        case .automatic:
            return .symbol(symbolState(name: topMarkerSymbol(for: configuration.primaryMetric),
                                       scale: Self.singleTopSymbolScale * configuration.topMarkerScale))
        case let .symbol(metric):
            return .symbol(symbolState(name: topMarkerSymbol(for: metric),
                                       color: topMarkerColor(for: metric, configuration: configuration,
                                                             metricColors: metricColors),
                                       scale: Self.singleTopSymbolScale * configuration.topMarkerScale))
        case let .value(metric):
            // Geometry is decided by the configuration, not by data availability:
            // a temporarily missing value must keep the top gap (and thus the ring
            // shape) stable and show a placeholder instead of collapsing the gap.
            let sample = sample(for: metric, in: snapshot, auxiliary: auxiliarySamples)
            let scale = topValueTextScale(for: sample.unit) * configuration.topMarkerScale
            let color = topMarkerColor(for: metric, configuration: configuration, metricColors: metricColors)
            if sample.availability == .measured, sample.isFresh(at: now),
               let value = sample.value, value.isFinite {
                return .text(IconTextState(text: formattedValue(value, unit: sample.unit),
                                           color: color, scale: scale))
            }
            return .text(IconTextState(text: "--", color: color, scale: scale))
        case .batteryPercentage:
            // Always the level number, even while charging or on power, mirroring
            // the battery ring's own percentage marker.
            guard battery.isPresent else { return nil }
            let percentScale = topValueTextScale(for: .percent) * configuration.topMarkerScale
            return .text(IconTextState(text: "\(battery.percentage)", color: .primary, scale: percentScale))
        case .chargingIndicator:
            // Reuses the battery ring's own per-state marker choice
            // (`BatteryIconOptions` → `BatteryGapContent`), so the custom ring
            // shows the same bolt / plug / percentage / nothing the user
            // configured on the battery page (#361). A `.hidden` choice returns
            // `nil`, which closes the top gap rather than drawing an empty slot.
            let scale = topValueTextScale(for: .percent) * configuration.topMarkerScale
            return StatusMappings.batteryGapContent(battery, options: batteryOptions)
                .ringAccessory(battery: battery, scale: scale)
        }
    }

    /// Colour of the top marker reading. Top-marker-only metrics (volume, Wi-Fi
    /// signal) honour their shared per-metric colour so the two readings can be
    /// tinted; every other metric keeps the menu bar's own foreground colour.
    private static func topMarkerColor(
        for metric: HardwareMonitorMetric,
        configuration: HardwareRingConfiguration,
        metricColors: [HardwareMonitorMetric: IconRGBA]
    ) -> IconColorRole {
        guard metric.usesStatusSnapshot, !configuration.color.monochrome else { return .primary }
        let base = metricColors[metric]
            ?? HardwareRingColorConfiguration.recommendedBaseColor(for: metric)
        return .custom(base)
    }

    /// Simpler, higher-contrast glyphs for the tiny ring top marker. The list and
    /// card keep the richer `metric.systemImage`; at menu-bar size the detailed
    /// chip/memory outlines turn to mud, so the top gap uses filled variants.
    static func topMarkerSymbol(for metric: HardwareMonitorMetric) -> String {
        switch metric {
        case .cpuUsage: SymbolFallback.name("cpu.fill", "cpu")
        case .gpuUsage: "display"
        case .memoryUsage: SymbolFallback.name("memorychip.fill", "memorychip")
        case .cpuTemperature: "thermometer.medium"
        case .gpuTemperature: "thermometer.medium"
        case .batteryTemperature: SymbolFallback.name("battery.100percent", "battery.100")
        case .fan: SymbolFallback.name("fanblades.fill", "fanblades")
        case .downloadSpeed: "arrow.down.circle.fill"
        case .uploadSpeed: "arrow.up.circle.fill"
        case .volume: SymbolFallback.name("speaker.wave.2.fill", "speaker.wave.2")
        case .wifiSignal: "wifi"
        case .batteryLevel: SymbolFallback.name("battery.100percent", "battery.100")
        }
    }

    private static func symbolState(name: String, color: IconColorRole = .primary,
                                    scale: Double) -> IconSymbolState {
        IconSymbolState(
            source: .symbol(name: name, variableValue: nil, fallback: "chart.bar.fill"),
            color: color,
            scale: scale
        )
    }

    private static func singleGapStyle(for accessory: RingAccessoryState?) -> RingGapStyle {
        switch accessory {
        case .none: return .closed
        case .symbol: return .indicator
        case .text: return .value
        }
    }

    // MARK: - Helpers

    static func sample(for metric: HardwareMonitorMetric, in snapshot: HardwareMetricsSnapshot,
                       auxiliary: [HardwareMonitorMetric: HardwareMetricSample] = [:]) -> HardwareMetricSample {
        if let extra = auxiliary[metric] { return extra }
        switch metric {
        case .fan: return snapshot.fanSummarySample
        default: return snapshot[metric.metricID]
        }
    }

    /// Compact accessory text. Percentage values render as a plain number, like
    /// the battery percentage in the same gap; temperature shows °C; RPM uses a
    /// compact "1.2k".
    static func formattedValue(_ value: Double, unit: HardwareMetricUnit) -> String {
        switch unit {
        case .percent:
            return "\(Int(value.rounded()))"
        case .celsius:
            return "\(Int(value.rounded()))°"
        case .rpm:
            if value >= 1000 {
                return String(format: "%.1fk", value / 1000)
            }
            return "\(Int(value.rounded()))"
        case .bytesPerSecond:
            return NetworkSpeedFormatter.compact(bytesPerSecond: value)
        case .none:
            return "\(Int(value.rounded()))"
        }
    }

    /// The status-snapshot readings the ring and the bottom indicator can show
    /// without the hardware sampler: volume, Wi-Fi signal and battery level.
    ///
    /// Freshness is "now" because this is rebuilt on every icon tick (any
    /// volume/Wi-Fi change re-triggers icon resolution).
    ///
    /// A manual system mute leaves the output scalar at its previous level, so
    /// the raw percentage would make the ring arc and top marker look "on" while
    /// the Mac is silent. Mirror the footer's mute handling (#393) and read as
    /// silent: value 0, no arc fill. The scalar itself is untouched.
    static func auxiliarySamples(from snapshot: StatusSnapshot, now: Date) -> [HardwareMonitorMetric: HardwareMetricSample] {
        var samples: [HardwareMonitorMetric: HardwareMetricSample] = [:]

        let volumePercent: Double? = snapshot.volume.scalar.map { scalar in
            snapshot.volume.isMuted ? 0 : min(100, max(0, (scalar * 100).rounded()))
        }
        samples[.volume] = HardwareMetricSample(
            value: volumePercent,
            unit: .percent,
            sampledAt: now,
            source: .mach,
            availability: volumePercent == nil ? .temporarilyUnavailable : .measured,
            sensorLabel: snapshot.volume.deviceName
        )

        let signalPercent: Double? = snapshot.wifi.state.isNetworkAssociated
            ? snapshot.wifi.rssi.map { wifiSignalPercent(rssi: $0) }
            : nil
        samples[.wifiSignal] = HardwareMetricSample(
            value: signalPercent,
            unit: .percent,
            sampledAt: now,
            source: .network,
            availability: signalPercent == nil ? .temporarilyUnavailable : .measured
        )

        let battery = snapshot.battery
        let batteryPercent: Double? = battery.isPresent ? Double(battery.percentage) : nil
        samples[.batteryLevel] = HardwareMetricSample(
            value: batteryPercent,
            unit: .percent,
            sampledAt: now,
            source: .powerIO,
            availability: batteryPercent == nil ? .unsupported : .measured
        )

        return samples
    }

    /// Maps an RSSI (dBm) onto a 0–100% reading: −50 dBm or better is 100%,
    /// −100 dBm or worse is 0%.
    static func wifiSignalPercent(rssi: Int) -> Double {
        let clamped = min(-50, max(-100, rssi))
        return (Double(clamped) + 100) / 50 * 100
    }

    /// The hardware-sampled metrics a configuration reads. Volume, Wi-Fi signal
    /// and battery level come from the status snapshot instead, so they add no
    /// sampling demand.
    static func sampledMetrics(for configuration: HardwareRingConfiguration) -> Set<HardwareMetricID> {
        let normalized = configuration.normalized()
        var metrics = Set(normalized.referencedMetrics.filter { !$0.usesStatusSnapshot })
        if !normalized.primaryMetric.usesStatusSnapshot {
            metrics.insert(normalized.primaryMetric)
        }
        return Set(metrics.map(\.metricID))
    }
}
