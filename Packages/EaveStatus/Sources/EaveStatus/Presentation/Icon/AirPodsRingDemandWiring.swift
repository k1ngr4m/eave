import Combine
import Foundation

// Adapted from upstream Status Trio (Apache-2.0) for the Eave port (2026-11-26).

/// Keeps the Bluetooth claims an AirPods battery ring needs while it is on
/// screen, and publishes the reading the ring draws.
///
/// The icon is always visible, so a ring sourced from the AirPods battery needs
/// the accessory level read in the background; the read the panel does while it
/// is open is not enough. Reading levels in the background is an opt-in, which
/// is the "show Bluetooth battery levels" switch: with it off the ring has
/// nothing to show and falls back, so the settings say so.
///
/// Reconciling is coalesced to one pass per main-actor turn. `@Published`
/// delivers from `willSet`, so a pass in the same turn would judge a write that
/// is still settling, and a burst of settings writes that ends on another ring
/// must never claim anything.
@MainActor
final class AirPodsRingDemandWiring {
    static let token = "eave.icon.airPodsRing"

    private let settings: SettingsStore
    private let bluetooth: BluetoothDeviceController
    private var cancellables = Set<AnyCancellable>()
    private var isReconcileScheduled = false
    private var started = false
    private(set) var isMonitorClaimed = false
    private(set) var isLevelsClaimed = false

    init(settings: SettingsStore, bluetooth: BluetoothDeviceController) {
        self.settings = settings
        self.bluetooth = bluetooth
    }

    /// The AirPods the ring shows, whenever the device list, a level or the
    /// selection changes. `observedAt` is when the levels were last read, so an
    /// old reading can be told from a fresh one.
    var airPodsBattery: AnyPublisher<AirPodsBatteryIconSnapshot?, Never> {
        Publishers.CombineLatest3(bluetooth.$devices, bluetooth.$batteryLevels, bluetooth.$batteryLevelsUpdatedAt)
            .combineLatest(settings.$airPodsIconDeviceAddress)
            .map { reading, selectedAddress in
                AirPodsBatteryIconSnapshot.resolve(
                    devices: reading.0, levels: reading.1, selectedAddress: selectedAddress,
                    observedAt: reading.2 ?? .distantPast
                )
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Whether the icon needs the Bluetooth monitor. The ring is sourced from a
    /// Bluetooth device, so the device list has to be read even for the ring to
    /// know that there is nothing to show.
    var isMonitorRequested: Bool {
        settings.outerRingContent == .airPodsBattery
    }

    /// Whether a level can be read for the ring right now: an AirPods is
    /// connected and the user opted in to background battery reads.
    var isReadingRequested: Bool {
        isMonitorRequested
            && settings.showsBluetoothBatteryLevels
            && AirPodsBatteryIconSnapshot.hasConnectedSelection(
                devices: bluetooth.devices, selectedAddress: settings.airPodsIconDeviceAddress
            )
    }

    func start() {
        guard !started else { return }
        started = true
        Publishers.MergeMany([
            settings.$outerRingContent.map { _ in () }.eraseToAnyPublisher(),
            settings.$showsBluetoothBatteryLevels.map { _ in () }.eraseToAnyPublisher(),
            settings.$airPodsIconDeviceAddress.map { _ in () }.eraseToAnyPublisher(),
            bluetooth.$devices.map { _ in () }.eraseToAnyPublisher(),
            bluetooth.$authorizationStatus.map { _ in () }.eraseToAnyPublisher(),
        ])
        .sink { [weak self] in self?.scheduleReconcile() }
        .store(in: &cancellables)
        scheduleReconcile()
    }

    func stop() {
        guard started else { return }
        started = false
        cancellables.removeAll()
        isReconcileScheduled = false
        releaseLevels()
        if isMonitorClaimed {
            isMonitorClaimed = false
            bluetooth.releaseActivation(Self.token)
        }
    }

    private func scheduleReconcile() {
        guard !isReconcileScheduled else { return }
        isReconcileScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isReconcileScheduled = false
            guard self.started else { return }
            self.reconcile()
        }
    }

    /// Claims what the ring needs, or lets go of it. Reads the stored settings
    /// rather than delivered values (see the type comment).
    func reconcile() {
        if isMonitorRequested {
            // A source-demand claim never raises the permission prompt; until
            // Bluetooth is allowed there is nothing this can read.
            if !isMonitorClaimed, bluetooth.requestActivation(Self.token) {
                isMonitorClaimed = true
            }
        } else if isMonitorClaimed {
            releaseLevels()
            isMonitorClaimed = false
            bluetooth.releaseActivation(Self.token)
            return
        }

        if isReadingRequested {
            // Levels are read through the activated controller, so the monitor
            // claim has to be in place first; the next device list reconciles.
            guard isMonitorClaimed, !isLevelsClaimed else { return }
            bluetooth.requestBackgroundBatteryLevels(Self.token)
            isLevelsClaimed = true
        } else if isLevelsClaimed {
            releaseLevels()
        }
    }

    private func releaseLevels() {
        guard isLevelsClaimed else { return }
        isLevelsClaimed = false
        bluetooth.releaseBackgroundBatteryLevels(Self.token)
    }
}
