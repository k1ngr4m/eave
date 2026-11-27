import Foundation

// Adapted from upstream Status Trio (Apache-2.0) for the Eave port (2026-11-26).

/// The battery reading the AirPods ring draws, for one connected AirPods.
struct AirPodsBatteryIconSnapshot: Equatable, Sendable {
    /// Two paired-device safety-net poll intervals; older reports are treated
    /// as stale instead of displaying a frozen accessory level indefinitely.
    static let freshnessInterval: TimeInterval = 60

    let deviceAddress: String
    let model: AirPodsModel
    let main: Int?
    let left: Int?
    let right: Int?
    let caseLevel: Int?
    let observedAt: Date

    enum Selection: Equatable, Sendable {
        case selected(AirPodsBatteryIconSnapshot)
        /// More than one AirPods is connected and none was picked.
        case needsSelection
        case unavailable
    }

    /// Whether a ring sourced from the AirPods battery has a device to read.
    static func hasConnectedSelection(devices: [BluetoothDevice], selectedAddress: String?) -> Bool {
        let candidates = candidates(devices)
        guard !candidates.isEmpty else { return false }
        guard let selectedKey = normalizedAddress(selectedAddress) else { return candidates.count == 1 }
        return candidates.contains { normalizedAddress($0.id) == selectedKey }
    }

    static func resolve(
        devices: [BluetoothDevice],
        levels: [String: BluetoothBatteryLevel],
        selectedAddress: String?,
        observedAt: Date
    ) -> Self? {
        guard case let .selected(snapshot) = selection(
            devices: devices, levels: levels, selectedAddress: selectedAddress, observedAt: observedAt
        ) else { return nil }
        return snapshot
    }

    /// The connected AirPods the user picked, or the only one connected. A
    /// reading that has not arrived yet is not a selection.
    static func selection(
        devices: [BluetoothDevice],
        levels: [String: BluetoothBatteryLevel],
        selectedAddress: String?,
        observedAt: Date
    ) -> Selection {
        let candidates = candidates(devices)
        guard !candidates.isEmpty else { return .unavailable }

        let device: BluetoothDevice?
        if let selectedKey = normalizedAddress(selectedAddress) {
            device = candidates.first { normalizedAddress($0.id) == selectedKey }
            guard device != nil else { return .unavailable }
        } else if candidates.count == 1 {
            device = candidates[0]
        } else {
            return .needsSelection
        }

        guard let device,
              let address = normalizedAddress(device.id),
              let level = levels[address],
              let model = device.airPodsModel else {
            return .unavailable
        }
        return .selected(Self(
            deviceAddress: address,
            model: model,
            main: level.main,
            left: level.left,
            right: level.right,
            caseLevel: level.caseLevel,
            observedAt: observedAt
        ))
    }

    private static func candidates(_ devices: [BluetoothDevice]) -> [BluetoothDevice] {
        devices.filter { $0.isConnected && $0.airPodsModel != nil }
    }

    private static func normalizedAddress(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = BluetoothBatteryReader.normalizedAddress(value)
        return normalized.isEmpty ? nil : normalized
    }
}
