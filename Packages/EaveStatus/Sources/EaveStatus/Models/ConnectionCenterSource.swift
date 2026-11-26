import Foundation

/// What the status icon's centre slot draws from.
///
/// One explicit choice replaces the old "automatic decision tree plus a pile of
/// override toggles" (#253): the selected source owns the slot, and a genuine
/// network outage overrides any selection that cannot be honest about it.
enum ConnectionCenterSource: String, CaseIterable, Identifiable, Sendable {
    /// The plain network glyph (Wi-Fi / Ethernet).
    case network
    /// The current Bluetooth audio device's glyph (or a picked override).
    case bluetoothDevice
    /// The currently selected macOS input source, falling back to the network
    /// glyph whenever a source cannot be read or drawn.
    case inputSource
    /// The battery level numerals inside the ring. A battery-less Mac falls
    /// back to the network glyph rather than inventing a number.
    case batteryPercentage
    /// The charging status inside the ring (#253): the bolt or plug while on
    /// power, the level percentage while on battery.
    case chargingStatus

    var id: Self { self }
}
