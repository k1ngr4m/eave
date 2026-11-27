import Combine
import Foundation

typealias IconSceneMapper = @MainActor (
    IconPresentationInputs,
    IconPresentationConfiguration
) -> IconSceneState

@MainActor
protocol IconPresentationScheduling: AnyObject {
    func schedule(after delay: Duration, action: @escaping @MainActor () -> Void)
    func cancel()
}

@MainActor
private final class TaskIconPresentationScheduler: IconPresentationScheduling {
    private var task: Task<Void, Never>?

    func schedule(after delay: Duration, action: @escaping @MainActor () -> Void) {
        cancel()
        task = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            action()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

struct IconPresentationSettings: Equatable, Sendable {
    let configuration: IconPresentationConfiguration
    let menuBarSize: Double
    let testsChargingEffect: Bool
}

struct IconPresentationOutput: Equatable, Sendable {
    let scene: IconSceneState
    var menuBarTestScene: IconSceneState? = nil
    let menuBarSize: Double
}

@MainActor
final class IconPresentationViewModel: ObservableObject {
    static let snapshotDebounceInterval: Duration = .milliseconds(500)

    @Published private(set) var output: IconPresentationOutput
    /// The hardware metrics the current configuration needs sampled. Published
    /// separately from the scene, because a metric can be demanded before its
    /// first sample changes any pixel.
    @Published private(set) var hardwareMetricDemand: Set<HardwareMetricID> = []

    private let snapshots: AnyPublisher<StatusSnapshot, Never>
    private let preferences: AnyPublisher<IconPresentationSettings, Never>
    private let inputSources: AnyPublisher<InputSourceDescriptor?, Never>
    private let highPowerModes: AnyPublisher<Bool, Never>
    /// Hardware-metric ticks repaint the icon only while a hardware ring or a
    /// metric bottom indicator is selected.
    private let hardwareMetrics: AnyPublisher<HardwareMetricsSnapshot, Never>
    /// The selected AirPods' battery reading, or `nil` while the ring has none
    /// to draw. A reading repaints the ring it is the source of.
    private let airPodsBatteries: AnyPublisher<AirPodsBatteryIconSnapshot?, Never>
    /// Debounces warning / critical crossings for the hardware ring's colours.
    private let hardwareTracker = HardwareRingStatusTracker()
    private let resolveInputs: @MainActor (StatusSnapshot) -> IconPresentationInputs
    private let mapScene: IconSceneMapper
    private let snapshotScheduler: any IconPresentationScheduling
    private var snapshotSubscription: AnyCancellable?
    private var preferencesSubscription: AnyCancellable?
    private var inputSourcesSubscription: AnyCancellable?
    private var highPowerModesSubscription: AnyCancellable?
    private var hardwareMetricsSubscription: AnyCancellable?
    private var airPodsBatteriesSubscription: AnyCancellable?
    private var latestSnapshot: StatusSnapshot
    private var latestHardwareMetrics = HardwareMetricsSnapshot.empty
    private var latestAirPodsBattery: AirPodsBatteryIconSnapshot?
    private var latestSettings: IconPresentationSettings
    private var latestInputSource: InputSourceDescriptor?
    private var latestHighPowerMode = false
    private var receivedSnapshotForStart = false
    private var receivedSettingsForStart = false
    private var receivedInputSourceForStart = false
    private var synchronizedStart = false

    init(
        snapshot: StatusSnapshot,
        settings: IconPresentationSettings,
        snapshots: AnyPublisher<StatusSnapshot, Never>,
        preferences: AnyPublisher<IconPresentationSettings, Never>,
        inputSources: AnyPublisher<InputSourceDescriptor?, Never> = Empty<InputSourceDescriptor?, Never>().eraseToAnyPublisher(),
        highPowerModes: AnyPublisher<Bool, Never> = Empty<Bool, Never>().eraseToAnyPublisher(),
        hardwareMetrics: AnyPublisher<HardwareMetricsSnapshot, Never> = Empty<HardwareMetricsSnapshot, Never>().eraseToAnyPublisher(),
        airPodsBatteries: AnyPublisher<AirPodsBatteryIconSnapshot?, Never> = Empty<AirPodsBatteryIconSnapshot?, Never>().eraseToAnyPublisher(),
        resolveInputs: @escaping @MainActor (StatusSnapshot) -> IconPresentationInputs,
        mapScene: @escaping IconSceneMapper = { inputs, configuration in
            IconPresentationMapper.scene(inputs: inputs, configuration: configuration)
        },
        snapshotScheduler: any IconPresentationScheduling = TaskIconPresentationScheduler()
    ) {
        self.snapshots = snapshots
        self.preferences = preferences
        self.inputSources = inputSources
        self.highPowerModes = highPowerModes
        self.hardwareMetrics = hardwareMetrics
        self.airPodsBatteries = airPodsBatteries
        self.resolveInputs = resolveInputs
        self.mapScene = mapScene
        self.snapshotScheduler = snapshotScheduler
        self.latestSnapshot = snapshot
        self.latestSettings = settings
        // No reading has arrived yet, so a stand-in hardware ring is what shows.
        self.hardwareMetricDemand = settings.configuration.demandedHardwareMetricIDs(airPodsAvailable: false)
        // Every stored property is set, so the scene can be mapped for real.
        self.output = IconPresentationOutput(
            scene: IconSceneState(outerRing: nil, center: nil),
            menuBarSize: settings.menuBarSize
        )
        self.output = output(
            snapshot: snapshot,
            settings: settings,
            inputSource: nil,
            isHighPowerMode: false
        )
    }

    func start() {
        guard snapshotSubscription == nil, preferencesSubscription == nil else { return }
        receivedSnapshotForStart = false
        receivedSettingsForStart = false
        receivedInputSourceForStart = false
        synchronizedStart = false

        snapshotSubscription = snapshots.sink { [weak self] deliveredSnapshot in
            MainActor.assumeIsolated {
                self?.receive(deliveredSnapshot)
            }
        }
        preferencesSubscription = preferences.sink { [weak self] deliveredSettings in
            MainActor.assumeIsolated {
                self?.receive(deliveredSettings)
            }
        }
        inputSourcesSubscription = inputSources.sink { [weak self] deliveredInputSource in
            MainActor.assumeIsolated {
                self?.receive(deliveredInputSource)
            }
        }
        highPowerModesSubscription = highPowerModes.sink { [weak self] isHighPowerMode in
            MainActor.assumeIsolated {
                self?.receive(highPowerMode: isHighPowerMode)
            }
        }
        hardwareMetricsSubscription = hardwareMetrics.sink { [weak self] snapshot in
            MainActor.assumeIsolated {
                self?.receive(hardwareMetrics: snapshot)
            }
        }
        airPodsBatteriesSubscription = airPodsBatteries.sink { [weak self] snapshot in
            MainActor.assumeIsolated {
                self?.receive(airPodsBattery: snapshot)
            }
        }
    }

    func stop() {
        snapshotScheduler.cancel()
        snapshotSubscription?.cancel()
        preferencesSubscription?.cancel()
        inputSourcesSubscription?.cancel()
        highPowerModesSubscription?.cancel()
        hardwareMetricsSubscription?.cancel()
        airPodsBatteriesSubscription?.cancel()
        snapshotSubscription = nil
        preferencesSubscription = nil
        inputSourcesSubscription = nil
        highPowerModesSubscription = nil
        hardwareMetricsSubscription = nil
        airPodsBatteriesSubscription = nil
        receivedSnapshotForStart = false
        receivedSettingsForStart = false
        receivedInputSourceForStart = false
        synchronizedStart = false
    }

    private func receive(_ snapshot: StatusSnapshot) {
        latestSnapshot = snapshot
        if !receivedSnapshotForStart {
            receivedSnapshotForStart = true
            publishWhenStartInputsAreReady()
            return
        }
        guard synchronizedStart else { return }

        snapshotScheduler.schedule(after: Self.snapshotDebounceInterval) { [weak self] in
            self?.publishLatestOutput()
        }
    }

    private func receive(_ settings: IconPresentationSettings) {
        latestSettings = settings
        applyHardwareDemand(settings.configuration)
        if !receivedSettingsForStart {
            receivedSettingsForStart = true
            publishWhenStartInputsAreReady()
            return
        }
        guard synchronizedStart else { return }

        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    /// Input-source changes land immediately, like settings and unlike the
    /// debounced network/battery snapshots: the user just pressed a key or
    /// clicked a row, and the icon is the only feedback they get.
    ///
    /// The first delivery does not gate the start handshake: callers with no
    /// input-source publisher (the default) keep the shipped two-publisher
    /// startup, and a publisher that replays its current value still lands in
    /// the first mapped output.
    private func receive(_ inputSource: InputSourceDescriptor?) {
        latestInputSource = inputSource
        if !receivedInputSourceForStart {
            receivedInputSourceForStart = true
            if synchronizedStart {
                publishLatestOutput()
            }
            return
        }
        guard synchronizedStart else { return }

        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    /// High Power Mode changes repaint immediately: the user just moved the
    /// Power Mode control and the icon colour is the feedback (#235).
    private func receive(highPowerMode: Bool) {
        latestHighPowerMode = highPowerMode
        guard synchronizedStart else { return }
        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    /// A hardware-metric tick repaints right away, but only while the scene
    /// reads hardware metrics: the hardware ring or a metric bottom indicator.
    /// Ticks from the status panel must not re-resolve a battery icon.
    private func receive(hardwareMetrics snapshot: HardwareMetricsSnapshot) {
        latestHardwareMetrics = snapshot
        guard synchronizedStart, usesHardwareMetrics() else { return }
        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    /// An AirPods reading arriving or going away changes the ring's source, so
    /// it repaints at once while the AirPods ring is selected; otherwise the
    /// icon never shows it and the reading is only kept for later.
    private func receive(airPodsBattery snapshot: AirPodsBatteryIconSnapshot?) {
        latestAirPodsBattery = snapshot
        guard synchronizedStart else { return }
        applyHardwareDemand(latestSettings.configuration)
        guard latestSettings.configuration.outerRingContent == .airPodsBattery else { return }
        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    /// Whether the scene reads hardware samples right now. The hardware ring
    /// kept as the AirPods ring's stand-in only reads them while it is shown.
    private func usesHardwareMetrics() -> Bool {
        !latestSettings.configuration
            .demandedHardwareMetricIDs(airPodsAvailable: latestAirPodsBattery != nil).isEmpty
    }

    /// Keeps the sampling demand in step with what the scene shows. A scene
    /// that stops reading hardware metrics also forgets its threshold history,
    /// so a later ring does not start from stale warning / critical levels.
    private func applyHardwareDemand(_ configuration: IconPresentationConfiguration) {
        let demand = configuration.demandedHardwareMetricIDs(airPodsAvailable: latestAirPodsBattery != nil)
        if demand != hardwareMetricDemand {
            hardwareMetricDemand = demand
        }
        if demand.isEmpty {
            hardwareTracker.reset()
            latestHardwareMetrics = .empty
        }
    }

    private func publishWhenStartInputsAreReady() {
        guard receivedSnapshotForStart, receivedSettingsForStart else { return }
        synchronizedStart = true
        snapshotScheduler.cancel()
        publishLatestOutput()
    }

    private func publishLatestOutput() {
        let next = output(
            snapshot: latestSnapshot,
            settings: latestSettings,
            inputSource: latestInputSource,
            isHighPowerMode: latestHighPowerMode
        )
        guard output != next else { return }
        output = next
    }

    private func output(
        snapshot: StatusSnapshot,
        settings: IconPresentationSettings,
        inputSource: InputSourceDescriptor?,
        isHighPowerMode: Bool
    ) -> IconPresentationOutput {
        let now = Date()
        let levels = settings.configuration
            .demandedHardwareMetricIDs(airPodsAvailable: latestAirPodsBattery != nil).isEmpty
            ? [:]
            : hardwareTracker.levels(
                snapshot: latestHardwareMetrics,
                configuration: settings.configuration.shownHardwareRingConfiguration ?? .default,
                now: now
            )
        let scene = mapScene(
            resolvedInputs(
                snapshot: snapshot,
                inputSource: inputSource,
                isHighPowerMode: isHighPowerMode,
                hardwareRingLevels: levels,
                now: now
            ),
            settings.configuration
        )
        let menuBarTestScene: IconSceneState?
        if settings.testsChargingEffect {
            let projected = ChargingEffectTestMode.snapshot(snapshot, enabled: true)
            menuBarTestScene = mapScene(
                resolvedInputs(
                    snapshot: projected,
                    inputSource: inputSource,
                    isHighPowerMode: isHighPowerMode,
                    hardwareRingLevels: levels,
                    now: now
                ),
                settings.configuration
            )
        } else {
            menuBarTestScene = nil
        }
        return IconPresentationOutput(
            scene: scene,
            menuBarTestScene: menuBarTestScene,
            menuBarSize: settings.menuBarSize
        )
    }

    /// The view model owns the input-source field so the publisher's value is
    /// the single truth, independent of what `resolveInputs` captured. It is
    /// resolved for drawing here rather than by the caller's closure, because
    /// the closure only ever sees a status snapshot: a missing icon file has to
    /// degrade to the source's short label on the live icon exactly as it does
    /// in the settings previews.
    private func resolvedInputs(
        snapshot: StatusSnapshot,
        inputSource: InputSourceDescriptor?,
        isHighPowerMode: Bool,
        hardwareRingLevels: [HardwareMonitorMetric: HardwareLoadLevel],
        now: Date
    ) -> IconPresentationInputs {
        let inputs = resolveInputs(snapshot)
        return IconPresentationInputs(
            snapshot: inputs.snapshot,
            audioIcon: inputs.audioIcon,
            inputSource: inputSource?.resolvedForDrawing(),
            isHighPowerMode: isHighPowerMode,
            hardwareMetrics: latestHardwareMetrics,
            hardwareRingLevels: hardwareRingLevels,
            now: now,
            airPodsBattery: latestAirPodsBattery
        )
    }
}
