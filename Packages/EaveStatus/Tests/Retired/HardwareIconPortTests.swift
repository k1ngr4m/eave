import AppKit
import Combine
import XCTest
@testable import EaveStatus

/// Coverage for the system-monitor sources ported onto Eave's own icon layer:
/// a hardware metric can drive the outer ring and the bottom indicator, and
/// hardware metrics are sampled only while the icon shows one.
@MainActor
final class HardwareIconPortTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Helpers

    private func sample(
        _ value: Double?,
        availability: HardwareMetricAvailability = .measured,
        sampledAt: Date? = nil
    ) -> HardwareMetricSample {
        HardwareMetricSample(value: value, unit: .percent, sampledAt: sampledAt ?? now,
                             source: .mach, availability: availability)
    }

    private func snapshot(_ samples: [HardwareMetricID: HardwareMetricSample]) -> HardwareMetricsSnapshot {
        var snapshot = HardwareMetricsSnapshot()
        snapshot.samples = samples
        return snapshot
    }

    private func battery(percent: Int = 70) -> BatteryStatus {
        BatteryStatus(rawPercentage: percent, isPresent: true, isCharging: false,
                      isLowPowerMode: false, isConnectedToPower: false)
    }

    private func status(
        battery: BatteryStatus? = nil,
        wifi: WiFiStatus = .placeholder,
        volume: VolumeStatus = .placeholder
    ) -> StatusSnapshot {
        StatusSnapshot(battery: battery ?? self.battery(), wifi: wifi, volume: volume)
    }

    private func scene(
        _ configuration: IconPresentationConfiguration,
        hardware: HardwareMetricsSnapshot = .empty,
        status: StatusSnapshot = .placeholder
    ) -> IconSceneState {
        IconPresentationMapper.scene(
            inputs: IconPresentationInputs(snapshot: status, audioIcon: nil,
                                           hardwareMetrics: hardware, now: now),
            configuration: configuration
        )
    }

    private func arcFooter(_ scene: IconSceneState) -> ArcState? {
        guard case let .arc(arc)? = scene.footer else { return nil }
        return arc
    }

    /// The standard look, drawn as an arc so the bottom indicator is a plain
    /// progress value.
    private func arcConfiguration() -> IconPresentationConfiguration {
        IconPresentationConfiguration(battery: .standard, connection: .standard,
                                      volume: VolumeIconOptions(displayStyle: .arc), bluetooth: .standard)
    }

    /// The footer's progress, or a value no assertion can mistake for a reading.
    private func footerProgress(_ scene: IconSceneState) -> Double {
        arcFooter(scene)?.progress ?? .nan
    }

    private func ringProgress(_ scene: IconSceneState) -> Double {
        scene.outerRing?.segments.first?.progress ?? .nan
    }

    private var cpuColor: IconColorRole {
        .custom(HardwareRingColorConfiguration.recommendedBaseColor(for: .cpuUsage))
    }

    // MARK: - Outer ring

    func testDefaultConfigurationKeepsTheBatteryRingAndSamplesNothing() {
        let scene = scene(.standard, status: status())

        XCTAssertEqual(ringProgress(scene), 0.7)
        XCTAssertNotNil(scene.footer, "Volume stays the bottom indicator's source")
        XCTAssertFalse(IconPresentationConfiguration.standard.usesHardwareMetrics)
    }

    func testHardwareRingReplacesTheBatteryRing() {
        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)

        let scene = scene(configuration, hardware: snapshot([.cpuUsage: sample(45)]), status: status())

        XCTAssertEqual(scene.outerRing?.segments.count, 1)
        XCTAssertEqual(ringProgress(scene), 0.45, accuracy: 1e-4)
        XCTAssertEqual(scene.outerRing?.segments.first?.color, cpuColor)
        // The automatic top marker names the metric.
        XCTAssertEqual(scene.outerRing?.gap, .indicator)
        guard case let .symbol(symbol)? = scene.outerRing?.accessory,
              case let .symbol(name, _, _) = symbol.source else {
            return XCTFail("Expected the metric's symbol in the top gap")
        }
        XCTAssertEqual(name, "cpu.fill")
    }

    /// An unreadable metric must not invent a reading: the ring keeps its
    /// track, in the inactive colour, with the same top gap.
    func testHardwareRingWithoutASampleKeepsItsTrack() {
        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)

        let empty = scene(configuration, status: status())
        let stale = scene(configuration, hardware: snapshot([.cpuUsage: sample(45, availability: .unsupported)]),
                          status: status())

        for scene in [empty, stale] {
            XCTAssertEqual(ringProgress(scene), 0)
            XCTAssertEqual(scene.outerRing?.segments.first?.color, .inactive)
            XCTAssertEqual(scene.outerRing?.gap, .indicator)
        }
    }

    func testBatteryMetricRingFollowsTheBatteryStatusColour() {
        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .batteryLevel)

        // The battery level rides the status snapshot, so no sample is needed.
        let scene = scene(configuration, status: status(battery: battery(percent: 40)))

        XCTAssertEqual(ringProgress(scene), 0.4, accuracy: 1e-4)
        XCTAssertEqual(scene.outerRing?.segments.first?.color, .discharging,
                       "The arc takes the battery ring's own status colour, not a metric colour")
    }

    // MARK: - Bottom indicator

    func testVolumeStaysTheBottomIndicatorByDefault() {
        let volume = VolumeStatus(scalar: 0.5, isMuted: false, deviceName: nil)

        let arc = arcFooter(scene(arcConfiguration(), status: status(volume: volume)))

        XCTAssertEqual(arc?.progress ?? -1, 0.5, accuracy: 1e-4)
        XCTAssertEqual(arc?.color, .primary)
    }

    func testWiFiBottomIndicatorReusesTheSignalBars() {
        var configuration = arcConfiguration()
        configuration.bottomIndicatorSource = .wifi

        for rssi in [-50, -67, -80] {
            let expected = Double(StatusMappings.wifiBars(rssi: rssi)) / 3
            let scene = scene(configuration, status: status(wifi: WiFiStatus(state: .connected, rssi: rssi)))
            XCTAssertEqual(footerProgress(scene), expected, accuracy: 1e-4, "rssi \(rssi)")
        }
        // No usable reading hides the indicator instead of drawing "no signal".
        XCTAssertNil(scene(configuration, status: status(wifi: WiFiStatus(state: .off, rssi: nil))).footer)
        XCTAssertNil(scene(configuration, status: status(wifi: .placeholder)).footer)
    }

    func testBatteryBottomIndicatorMirrorsTheRingColour() {
        var configuration = arcConfiguration()
        configuration.bottomIndicatorSource = .battery

        let present = scene(configuration, status: status(battery: battery(percent: 40)))
        XCTAssertEqual(footerProgress(present), 0.4, accuracy: 1e-4)
        XCTAssertEqual(arcFooter(present)?.color, .discharging)

        let absent = StatusSnapshot(
            battery: BatteryStatus(rawPercentage: nil, isPresent: false, isCharging: false,
                                   isLowPowerMode: false, isConnectedToPower: true),
            wifi: .placeholder, volume: .placeholder
        )
        XCTAssertNil(scene(configuration, status: absent).footer, "A Mac without a battery has no level to show")
    }

    func testMetricBottomIndicatorReadsTheHardwareSnapshot() {
        var configuration = arcConfiguration()
        configuration.bottomIndicatorSource = .metric

        let measured = scene(configuration, hardware: snapshot([.cpuUsage: sample(45)]))
        XCTAssertEqual(footerProgress(measured), 0.45, accuracy: 1e-4)
        XCTAssertEqual(arcFooter(measured)?.color, cpuColor)
        // No reading, no bar: never a made-up 0%.
        XCTAssertNil(scene(configuration).footer)
    }

    func testHiddenBottomIndicatorDrawsNothing() {
        var configuration = IconPresentationConfiguration.standard
        configuration.bottomIndicatorSource = .hidden

        XCTAssertNil(scene(configuration, status: status(volume: VolumeStatus(
            scalar: 0.9, isMuted: false, deviceName: nil
        ))).footer)
    }

    // MARK: - Rendering

    /// The scene is only useful if Eave's own renderer can draw it: one arc,
    /// the metric colour, and the value in the top gap.
    func testHardwareRingRendersThroughTheSharedRenderer() throws {
        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(
            layout: .single, primaryMetric: .cpuUsage, topContent: .value(.cpuUsage)
        )
        let measured = scene(configuration, hardware: snapshot([.cpuUsage: sample(45)]), status: status())
        let unreadable = scene(configuration, status: status())

        let appearance = NSAppearance(named: .aqua)
        let filled = try XCTUnwrap(StatusIconRenderer.image(scene: measured, size: 18, scale: 2, appearance: appearance))
        let track = try XCTUnwrap(StatusIconRenderer.image(scene: unreadable, size: 18, scale: 2, appearance: appearance))
        XCTAssertEqual(filled.size, NSSize(width: 18, height: 18))
        XCTAssertNotEqual(filled.tiffRepresentation, track.tiffRepresentation,
                          "The coloured arc and its reading must reach the pixels")
        // The placeholder keeps the gap, so the ring keeps its shape.
        XCTAssertEqual(unreadable.outerRing?.gap, measured.outerRing?.gap)
    }

    func testEveryBottomIndicatorSourceRenders() throws {
        var configuration = arcConfiguration()
        let hardware = snapshot([.cpuUsage: sample(45)])
        for (source, status) in [
            (BottomIndicatorSource.volume, status(volume: VolumeStatus(scalar: 0.5, isMuted: false, deviceName: nil))),
            (.wifi, status(wifi: WiFiStatus(state: .connected, rssi: -60))),
            (.battery, status()),
            (.metric, status()),
            (.hidden, status()),
        ] {
            configuration.bottomIndicatorSource = source
            let image = StatusIconRenderer.image(scene: scene(configuration, hardware: hardware, status: status),
                                                 size: 18, scale: 2)
            XCTAssertNotNil(image, "\(source.rawValue) did not render")
        }
    }

    // MARK: - Sampling demand

    func testOnlyTheMetricsOnScreenAreDemanded() {
        var ring = IconPresentationConfiguration.standard
        ring.outerRingContent = .hardwareMonitor
        ring.hardwareRing = HardwareRingConfiguration(
            layout: .single, primaryMetric: .cpuUsage, topContent: .value(.gpuUsage)
        )
        XCTAssertEqual(ring.demandedHardwareMetricIDs, [.cpuUsage, .gpuUsage])

        // Volume, Wi-Fi signal and battery level ride the status snapshot.
        ring.hardwareRing = HardwareRingConfiguration(
            layout: .single, primaryMetric: .cpuUsage, topContent: .value(.volume)
        )
        XCTAssertEqual(ring.demandedHardwareMetricIDs, [.cpuUsage])

        var footer = IconPresentationConfiguration.standard
        footer.bottomIndicatorSource = .metric
        footer.bottomIndicatorMetric = .cpuUsage
        XCTAssertEqual(footer.demandedHardwareMetricIDs, [.cpuUsage])
        footer.bottomIndicatorMetric = .memoryPressure
        XCTAssertEqual(footer.demandedHardwareMetricIDs, [.memoryPressure])
        footer.bottomIndicatorSource = .battery
        XCTAssertTrue(footer.demandedHardwareMetricIDs.isEmpty)
    }

    func testHardwareTicksRepaintOnlyWhileTheIconShowsAMetric() {
        let preferences = CurrentValueSubject<IconPresentationSettings, Never>(
            IconPresentationSettings(configuration: .standard, menuBarSize: 24, testsChargingEffect: false)
        )
        let hardware = CurrentValueSubject<HardwareMetricsSnapshot, Never>(.empty)
        let model = IconPresentationViewModel(
            snapshot: status(),
            settings: preferences.value,
            snapshots: Just(status()).eraseToAnyPublisher(),
            preferences: preferences.eraseToAnyPublisher(),
            hardwareMetrics: hardware.eraseToAnyPublisher(),
            resolveInputs: { IconPresentationInputs(snapshot: $0, audioIcon: nil) }
        )
        var scenes: [IconSceneState] = []
        let subscription = model.$output.sink { scenes.append($0.scene) }
        defer {
            subscription.cancel()
            model.stop()
        }
        model.start()
        XCTAssertTrue(model.hardwareMetricDemand.isEmpty)
        XCTAssertEqual(ringProgress(model.output.scene), 0.7)

        // A battery icon ignores hardware ticks.
        // The view model judges freshness against the real clock.
        let batteryScenes = scenes.count
        hardware.send(snapshot([.cpuUsage: sample(45, sampledAt: Date())]))
        XCTAssertEqual(scenes.count, batteryScenes)

        var configuration = IconPresentationConfiguration.standard
        configuration.outerRingContent = .hardwareMonitor
        configuration.hardwareRing = HardwareRingConfiguration(layout: .single, primaryMetric: .cpuUsage)
        preferences.send(IconPresentationSettings(configuration: configuration, menuBarSize: 24, testsChargingEffect: false))
        XCTAssertEqual(model.hardwareMetricDemand, [.cpuUsage])
        // The sample that arrived earlier is used as soon as the ring needs it.
        XCTAssertEqual(ringProgress(model.output.scene), 0.45, accuracy: 1e-4)

        let ringScenes = scenes.count
        hardware.send(snapshot([.cpuUsage: sample(80, sampledAt: Date())]))
        XCTAssertEqual(scenes.count, ringScenes + 1)
        XCTAssertEqual(ringProgress(model.output.scene), 0.8, accuracy: 1e-4)

        // Back on the battery: demand ends and ticks stop mattering again.
        preferences.send(IconPresentationSettings(configuration: .standard, menuBarSize: 24, testsChargingEffect: false))
        XCTAssertTrue(model.hardwareMetricDemand.isEmpty)
        XCTAssertEqual(ringProgress(model.output.scene), 0.7)
        let restoredScenes = scenes.count
        hardware.send(snapshot([.cpuUsage: sample(10)]))
        XCTAssertEqual(scenes.count, restoredScenes)
    }
}
