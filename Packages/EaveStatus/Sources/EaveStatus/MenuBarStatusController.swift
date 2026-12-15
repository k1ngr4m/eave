import AppKit
import Combine

/// Eave supplies its existing power-source readings; the embedded status panel owns no battery monitor.
public struct MenuBarBatteryState: Equatable, Sendable {
    public let rawPercentage: Int?
    public let isPresent: Bool
    public let isCharging: Bool
    public let isCharged: Bool
    public let timeToFullChargeMinutes: Int?
    public let isLowPowerMode: Bool
    public let isConnectedToPower: Bool

    public init(rawPercentage: Int?, isPresent: Bool, isCharging: Bool, isCharged: Bool = false,
                timeToFullChargeMinutes: Int? = nil, isLowPowerMode: Bool, isConnectedToPower: Bool) {
        self.rawPercentage = rawPercentage
        self.isPresent = isPresent
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.timeToFullChargeMinutes = timeToFullChargeMinutes
        self.isLowPowerMode = isLowPowerMode
        self.isConnectedToPower = isConnectedToPower
    }

    var status: BatteryStatus {
        BatteryStatus(rawPercentage: rawPercentage, isPresent: isPresent, isCharging: isCharging,
                      isCharged: isCharged, timeToFullChargeMinutes: timeToFullChargeMinutes,
                      isLowPowerMode: isLowPowerMode, isConnectedToPower: isConnectedToPower)
    }
}

@MainActor
final class HostBatteryMonitor: BatteryMonitoring {
    let updates: AsyncStream<BatteryStatus>
    private let continuation: AsyncStream<BatteryStatus>.Continuation
    private var current = BatteryStatus.placeholder

    init() { (updates, continuation) = MonitorStream.make(of: BatteryStatus.self) }
    func update(_ state: MenuBarBatteryState) { current = state.status; refresh() }
    func start() { refresh() }
    func refresh() { continuation.yield(current) }
    func recover() { refresh() }
    func stop() { continuation.finish() }
}

/// Output writes always cross this boundary into Eave's existing HUD-aware controls.
@MainActor
final class HostAudioOutputController: AudioOutputControlling {
    private let volume: (Double) -> Void
    private let mute: () -> Void
    private let select: (UInt32) -> Void

    init(setVolume: @escaping (Double) -> Void, toggleMute: @escaping () -> Void,
         selectOutputDevice: @escaping (UInt32) -> Void) {
        volume = setVolume; mute = toggleMute; select = selectOutputDevice
    }

    func setVolume(_ scalar: Double) -> Bool {
        guard scalar.isFinite else { return false }
        volume(min(1, max(0, scalar)))
        return true
    }
    func toggleMute() -> Bool { mute(); return true }
    func selectOutputDevice(_ id: UInt32) -> Bool {
        guard id != 0 else { return false }
        select(id)
        return true
    }
}

@MainActor
public final class MenuBarStatusController {
    let settings: SettingsStore
    let store: SystemStatusStore
    let localization: Localization
    let inputSourceController = InputSourceController()
    let legacyChargeLimit: LegacyChargeLimitController
    let chargeToFullNow: ChargeToFullNowController
    private let lowPowerModeSynchronizer = LowPowerModeControlSynchronizer()
    private let hardwareBackgroundDemandController: HardwareBackgroundDemandController
    private let battery = HostBatteryMonitor()
    let iconPresentation: IconPresentationViewModel
    let hardwareRingTracker = HardwareRingStatusTracker()
    private var hardwareRingDemandWiring: IconHardwareDemandWiring?
    private var airPodsDemandWiring: IconAirPodsDemandWiring?
    private var menuBarInstancesRuntime: MenuBarInstancesRuntime?
    private let clock = ChargingEffectClock()
    private let motion = ChargingEffectMotionMonitor()
    private let openSettings: () -> Void
    private let restart: () -> Void
    private var statusBar: StatusBarController?
    private var subscriptions = Set<AnyCancellable>()
    private var isVisible = true
    private var usesTrioIcon = true
    private var stopped = false

    public init(openSettings: @escaping () -> Void, restart: @escaping () -> Void,
                setVolume: @escaping (Double) -> Void, toggleMute: @escaping () -> Void,
                selectOutputDevice: @escaping (UInt32) -> Void) {
        self.openSettings = openSettings
        self.restart = restart
        let defaults = UserDefaults(suiteName: (Bundle.main.bundleIdentifier ?? "Eave") + ".MenuBarStatus")!
        let settings = SettingsStore(defaults: defaults)
        self.settings = settings
        settings.introduceAudioInputSection(defaults: defaults)
        settings.showsNearbyBluetoothBatteryDevices = false
        settings.previewsBluetoothListeningMode = false
        let localization = Localization(defaults: defaults, preferredLanguages: Bundle.main.preferredLocalizations)
        localization.setPreference(.system)
        self.localization = localization
        let store = SystemStatusStore(
            batteryMonitor: battery,
            wifiMonitor: WiFiMonitor(keepsNameAvailable: true),
            connectionMonitor: NetworkConnectionMonitor(),
            vpnMonitor: VPNMonitor(),
            volumeMonitor: VolumeMonitor(outputController: HostAudioOutputController(
                setVolume: setVolume, toggleMute: toggleMute, selectOutputDevice: selectOutputDevice
            )),
            inputMonitor: AudioInputMonitor(),
            volumeFeedback: nil,
            refreshInterval: settings.refreshInterval(forPluggedIn: false),
            bluetoothDevices: BluetoothDeviceController(
                accessoryBatteryReader: SystemAccessoryBatteryWorker(),
                connectedBatteryFallback: ConnectedBluetoothBatteryFallback(),
                connectionEvents: IOBluetoothConnectionEventMonitor(),
                accessoryBatteryEvents: AccessoryPowerNotifyEventMonitor()
            )
        )
        self.store = store
        self.hardwareBackgroundDemandController = HardwareBackgroundDemandController(store: store, settings: settings)
        let legacyChargeLimit = LegacyChargeLimitController(
            sessionStore: UserDefaultsLegacyChargeLimitSessionStore(defaults: defaults)
        )
        legacyChargeLimit.sleepPolicyProvider = { [settings] in settings.legacySleepPolicy }
        self.legacyChargeLimit = legacyChargeLimit
        self.chargeToFullNow = ChargeToFullNowController(
            backend: PowerUIChargeController(),
            sessionStore: UserDefaultsChargeToFullNowSessionStore(defaults: defaults),
            restoreLimit: { Int(settings.chargeToFullRestoreLimit.rounded()) },
            cancelEnabled: { settings.enablesChargeToFullCancel }
        )

        store.bindInputSettings(settings)
        store.bindLocalIPSettings(settings)
        store.bindApplicationEnergySettings(settings)
        store.bindMobileBatterySettings(settings)
        store.bindLowPowerModeSettings(settings)
        store.bindBluetoothSettings(settings)
        store.bindExternalVolumeSettings(settings)
        store.bindExternalBrightnessSettings(settings)

        let appearance = StatusIconAppearance(settings: settings)
        let hardwareRingTracker = self.hardwareRingTracker
        let inputSourceController = self.inputSourceController
        let registry = BuiltinIconPlugins.makeRegistry()
        iconPresentation = IconPresentationViewModel(
            snapshot: store.snapshot,
            settings: IconPresentationSettings(
                configuration: IconPresentationConfiguration(
                    battery: appearance.batteryOptions,
                    connection: appearance.connectionOptions,
                    volume: appearance.volumeOptions,
                    bluetooth: appearance.bluetoothAudioOptions,
                    iconShape: appearance.iconShape
                ),
                menuBarSize: appearance.iconSize,
                testsChargingEffect: false
            ),
            snapshots: store.$snapshot.eraseToAnyPublisher(),
            preferences: settings.iconPresentationPublisher,
            inputSources: inputSourceController.$state
                .combineLatest(settings.$inputSourceMarkerStyle)
                .map { state, markerStyle in state.iconDescriptor(markerStyle: markerStyle) }
                .removeDuplicates()
                .eraseToAnyPublisher(),
            systemPowers: store.powerSampling.$systemPower
                .removeDuplicates()
                .eraseToAnyPublisher(),
            highPowerModes: store.highPowerMode.$isHighPowerMode
                .removeDuplicates()
                .eraseToAnyPublisher(),
            hardwareMetrics: store.hardwareMetrics.observable.displayPublisher,
            resolveInputs: { [store, settings, hardwareRingTracker] snapshot in
                IconPresentationResourceResolver.menuBarLiveInputs(
                    snapshot: snapshot,
                    settings: settings,
                    liveInputs: IconInstanceLiveInputs(systemStore: store),
                    hardwareRingTracker: hardwareRingTracker
                )
            },
            mapScene: { inputs, _, iconConfiguration, slotBindings in
                let resolution = IconCompositionResolver.resolve(
                    inputs: IconResolutionInputs(system: inputs, sources: inputs.sources),
                    configuration: iconConfiguration,
                    bindings: slotBindings,
                    registry: registry
                )
                return IconSceneMapping(scene: resolution.scene, demand: resolution.demand)
            }
        )
    }

    public func start() {
        guard statusBar == nil, !stopped else { return }
        installIconInstanceEnvironment()
        iconPresentation.start()
        startHardwareRingDemand()
        startAirPodsDemand()
        startHardwareSamplingSettings()
        hardwareBackgroundDemandController.start()
        lowPowerModeSynchronizer.start(settings: settings, helper: .shared)

        Publishers.CombineLatest3(
            settings.$connectionCenterSource.removeDuplicates(),
            settings.$enabledPopupSections.removeDuplicates(),
            settings.$menuBarInstances.removeDuplicates()
        )
        .sink { [weak self] center, sections, instances in
            guard let self else { return }
            let needsInputSource = center == .inputSource
                || sections.contains(.inputSource)
                || Self.ringInstancesNeedInputSource(instances)
            if needsInputSource {
                inputSourceController.start()
            } else {
                inputSourceController.stop()
            }
        }
        .store(in: &subscriptions)

        let controller = StatusBarController(
            store: store,
            settings: settings,
            iconPresentation: iconPresentation,
            localization: localization,
            isVisible: isVisible && settings.appIconPlacement.showsMenuBarIcon,
            openSettings: openSettings,
            openAppBatterySettings: openSettings,
            quitAction: { NSApplication.shared.terminate(nil) },
            restartAction: restart,
            chargingEffectClock: clock,
            inputSourceController: inputSourceController,
            chargeToFullNow: chargeToFullNow,
            legacyChargeLimit: legacyChargeLimit
        )
        controller.setUsesTrioIcon(usesTrioIcon)
        statusBar = controller

        settings.$appIconPlacement
            .removeDuplicates()
            .sink { [weak self] placement in
                guard let self else { return }
                self.statusBar?.setVisible(self.isVisible && placement.showsMenuBarIcon)
                self.updateChargingEffect()
            }
            .store(in: &subscriptions)

        motion.onChange = { [weak self] _ in self?.updateChargingEffect() }
        motion.start()
        Publishers.CombineLatest3(
            store.$snapshot.map(\.battery).removeDuplicates(),
            settings.$showsMenuBarChargingEffect.removeDuplicates(),
            store.$isDisplayAsleep.removeDuplicates()
        )
        .sink { [weak self] battery, enabled, asleep in
            guard let self else { return }
            clock.update(
                battery: battery,
                enabled: enabled && isVisible && settings.appIconPlacement.showsMenuBarIcon && usesTrioIcon,
                reduceMotion: motion.shouldReduceMotion,
                displayAsleep: asleep
            )
        }
        .store(in: &subscriptions)

        store.bluetoothDevices.setHostMonitoringEnabled(true)
        store.start()

        legacyChargeLimit.onHelperDemandChanged = { required in
            if required {
                PrivilegedHelperManager.shared.ensureSharedHelperRegistered()
            } else {
                PrivilegedHelperManager.shared.releaseSharedHelperDemand()
            }
        }
        legacyChargeLimit.onCommandCompleted = { [weak self] in
            self?.store.refreshBatteryBurst()
        }
        legacyChargeLimit.start(
            batteries: store.$snapshot.dropFirst().map(\.battery)
                .removeDuplicates()
                .eraseToAnyPublisher()
        )

        MenuBarInstancePresetSeeder.ensureBuiltIns(store: settings, localization: localization)
        let runtime = MenuBarInstancesRuntime(
            store: store,
            settings: settings,
            statusBarController: controller,
            localization: localization,
            openSettings: openSettings,
            openMenuBarInstanceSettings: { [weak self] _ in
                self?.openSettings()
            },
            inputSourceChanges: inputSourceController.$state
                .removeDuplicates()
                .eraseToAnyPublisher()
        )
        runtime.start()
        menuBarInstancesRuntime = runtime
    }

    public func stop() {
        guard !stopped else { return }
        stopped = true
        legacyChargeLimit.stop()
        menuBarInstancesRuntime?.stop()
        menuBarInstancesRuntime = nil
        IconInstanceSceneBuilder.installedEnvironment = .builtin
        settings.flushPendingPersists()
        statusBar?.stop()
        statusBar = nil
        subscriptions.removeAll()
        hardwareBackgroundDemandController.stop()
        hardwareRingDemandWiring?.stop()
        hardwareRingDemandWiring = nil
        airPodsDemandWiring?.stop()
        airPodsDemandWiring = nil
        store.hardwareMetrics.end(.menuBarArc)
        store.hardwareMetrics.end(.dock)
        lowPowerModeSynchronizer.stop()
        inputSourceController.stop()
        PrivilegedHelperManager.shared.stop()
        motion.onChange = nil
        motion.stop()
        clock.stop()
        store.bluetoothDevices.setHostMonitoringEnabled(false)
        store.stop()
        iconPresentation.stop()
    }

    public func updateBattery(_ state: MenuBarBatteryState) { battery.update(state) }

    public var panelVisibilityPublisher: AnyPublisher<Bool, Never> {
        store.$isPopoverVisible.removeDuplicates().eraseToAnyPublisher()
    }

    public var networkPublisher: AnyPublisher<MenuBarNetworkState, Never> {
        store.$networkState.removeDuplicates().eraseToAnyPublisher()
    }

    public var bluetoothUpdates: AnyPublisher<MenuBarBluetoothState, Never> {
        store.bluetoothDevices.hostStatusPublisher
    }

    public func refreshBluetooth() { store.bluetoothDevices.refresh() }

    /// An explicit anchor also works when the menu bar icon is hidden.
    @discardableResult
    public func showPanel(relativeTo view: NSView) -> Bool {
        guard !stopped else { return false }
        return statusBar?.showPopover(relativeTo: view) ?? false
    }

    public func closePanel() { statusBar?.closePopover() }

    /// Whether the Dock tile may animate its charging effect. Upstream split the
    /// charging effect per surface; the menu-bar item follows its own switch.
    var dockChargingEffectEnabled: AnyPublisher<Bool, Never> {
        settings.$showsDockChargingEffect.removeDuplicates().eraseToAnyPublisher()
    }

    public func setVisible(_ visible: Bool) {
        isVisible = visible
        statusBar?.setVisible(visible && settings.appIconPlacement.showsMenuBarIcon)
        updateChargingEffect()
    }

    public func setUsesTrioIcon(_ enabled: Bool) {
        usesTrioIcon = enabled
        statusBar?.setUsesTrioIcon(enabled)
        updateChargingEffect()
    }

    public func setLanguage(identifier: String?) {
        localization.setPreference(identifier.map { .language(AppLanguage.resolved(preferredLanguages: [$0])) } ?? .system)
    }

    private func installIconInstanceEnvironment() {
        let store = self.store
        let inputSourceController = self.inputSourceController
        IconInstanceSceneBuilder.installedEnvironment = .installed(
            liveInputs: { [weak store, weak inputSourceController] in
                guard let store else { return .empty }
                return IconInstanceLiveInputs(
                    systemStore: store,
                    inputSourceState: inputSourceController?.state,
                    systemPower: store.powerSampling.systemPower,
                    isHighPowerMode: store.highPowerMode.isHighPowerMode
                )
            },
            registry: { BuiltinIconPlugins.makeRegistry() }
        )
    }

    private func startHardwareRingDemand() {
        let wiring = IconHardwareDemandWiring(
            demand: iconPresentation.demand,
            placement: settings.appIconPlacement,
            apply: { [weak self] demands in
                guard let self else { return }
                if let menuBar = demands.menuBar {
                    self.store.hardwareMetrics.begin(.menuBarArc, metrics: menuBar)
                } else {
                    self.store.hardwareMetrics.end(.menuBarArc)
                }
                if let dock = demands.dock {
                    self.store.hardwareMetrics.begin(.dock, metrics: dock)
                } else {
                    self.store.hardwareMetrics.end(.dock)
                }
            }
        )
        hardwareRingDemandWiring = wiring
        wiring.start(
            demands: iconPresentation.$demand.eraseToAnyPublisher(),
            placements: settings.$appIconPlacement.eraseToAnyPublisher()
        )
    }

    private func startAirPodsDemand() {
        let wiring = IconAirPodsDemandWiring(
            settings: settings,
            bluetooth: store.bluetoothDevices,
            onBluetoothDemandChange: { [weak self] active in
                self?.store.setIconBluetoothDemand(active)
            },
            onRefresh: { [weak self] in
                self?.iconPresentation.refresh()
            }
        )
        airPodsDemandWiring = wiring
        wiring.start()
    }

    private func startHardwareSamplingSettings() {
        store.hardwareMetrics.cadenceProvider = { [weak self] collector, context in
            guard let settings = self?.settings else { return 0 }
            return TimeInterval(settings.hardwareCadenceSeconds(for: collector, context: context))
        }
        store.hardwareMetrics.observable.setDisplayInterval(
            TimeInterval(settings.hardwareUIRefreshIntervalSeconds)
        )
        settings.$hardwareUIRefreshIntervalSeconds
            .removeDuplicates()
            .sink { [weak self] seconds in
                self?.store.hardwareMetrics.observable.setDisplayInterval(TimeInterval(seconds))
            }
            .store(in: &subscriptions)
        settings.samplingCadencePublisher
            .debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.store.hardwareMetrics.cadenceDidChange()
            }
            .store(in: &subscriptions)
        applyHardwareSamplingSettings(
            temperatureEnabled: settings.hardwareTemperatureMonitoringEnabled,
            cpuRingCenterContent: settings.cpuRingCenterContent
        )
        store.hardwareMetrics.includesPurgeableInMemoryUsed = settings.includesPurgeableInMemoryUsed
        settings.$includesPurgeableInMemoryUsed
            .removeDuplicates()
            .sink { [weak self] include in
                self?.store.hardwareMetrics.includesPurgeableInMemoryUsed = include
            }
            .store(in: &subscriptions)
        Publishers.CombineLatest(
            settings.$hardwareTemperatureMonitoringEnabled,
            settings.$cpuRingCenterContent
        )
        .removeDuplicates { lhs, rhs in
            lhs.0 == rhs.0 && lhs.1 == rhs.1
        }
        .sink { [weak self] enabled, content in
            self?.applyHardwareSamplingSettings(
                temperatureEnabled: enabled,
                cpuRingCenterContent: content
            )
        }
        .store(in: &subscriptions)
    }

    private func applyHardwareSamplingSettings(
        temperatureEnabled: Bool,
        cpuRingCenterContent: HardwareRingCenterContent
    ) {
        store.hardwareMetrics.temperatureMonitoringEnabled = temperatureEnabled
        store.hardwareMetrics.wantsRingCPUFrequency =
            !temperatureEnabled || cpuRingCenterContent == .frequency
    }

    nonisolated static func ringInstancesNeedInputSource(_ configuration: MenuBarInstancesConfiguration) -> Bool {
        configuration.instances.contains { instance in
            guard instance.isEnabled, let fields = instance.content.ring else { return false }
            return fields.connectionCenterSource == .inputSource
        }
    }

    private func updateChargingEffect() {
        clock.update(
            battery: store.snapshot.battery,
            enabled: statusBar != nil
                && settings.showsMenuBarChargingEffect
                && isVisible
                && settings.appIconPlacement.showsMenuBarIcon
                && usesTrioIcon,
            reduceMotion: motion.shouldReduceMotion,
            displayAsleep: store.isDisplayAsleep
        )
    }
}
