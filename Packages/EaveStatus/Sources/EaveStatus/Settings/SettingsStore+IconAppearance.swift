import AppKit
import Combine
import Foundation

extension SettingsStore {
    /// Every icon-related setting feeds this one publisher.
    ///
    /// The menu bar and the Dock both subscribe to it, so adding an icon setting
    /// means adding it here once instead of another subscription on each
    /// surface. That is what used to go wrong: a setting no subscription
    /// watched did not redraw the icon until the next status poll arrived, which
    /// the refresh interval spaces seconds apart.
    ///
    /// Each input appears exactly once in the chain. A setting that two option
    /// structs share — the ring stroke width — is folded in at the end, so one
    /// change publishes one fully updated appearance instead of a half-updated
    /// intermediate.
    ///
    /// The value is assembled from the delivered values rather than read back
    /// from the store, because `@Published` publishes before the stored value
    /// changes.
    var iconAppearancePublisher: AnyPublisher<StatusIconAppearance, Never> {
        Publishers.CombineLatest4(
            batteryInputsPublisher,
            connectionOptionsPublisher,
            bluetoothOptionsPublisher,
            $volumeDisplayStyle
        )
        .combineLatest($iconSize) { groups, iconSize in
            IconAppearanceGroups(
                battery: groups.0,
                connection: groups.1,
                bluetooth: groups.2,
                volumeDisplayStyle: groups.3,
                iconSize: iconSize
            )
        }
        .combineLatest($ringStrokeStyle) { groups, style in
            groups.appearance(ringStrokeScale: style.scale)
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    private var batteryInputsPublisher: AnyPublisher<BatteryAppearanceInputs, Never> {
        Publishers.CombineLatest4(
            Publishers.CombineLatest4(
                $batteryOnBatteryMarker,
                $batteryChargingMarker,
                $batteryConnectedMarker,
                $batteryNoBatteryMarker
            ),
            Publishers.CombineLatest4(
                $usesBatteryStatusColors,
                $batteryCriticalThreshold,
                $batterySymbolScale,
                anyChargingEffectPublisher
            ),
            Publishers.CombineLatest($showsChargingBoltHeartbeat, $monochromeChargingRing),
            Publishers.CombineLatest3($batteryStatusColors, $batteryFullThreshold, $batterySplitGapProgress)
        )
        .map { markers, colors, switches, thresholdInputs in
            BatteryAppearanceInputs(
                onBatteryMarker: markers.0,
                chargingMarker: markers.1,
                connectedMarker: markers.2,
                noBatteryMarker: markers.3,
                usesStatusColors: colors.0,
                criticalThreshold: colors.1,
                textScale: colors.2 * BatteryIconOptions.defaultTextScale,
                showsChargingEffect: colors.3,
                showsChargingBoltHeartbeat: switches.0,
                monochromeChargingRing: switches.1,
                batteryStatusColors: thresholdInputs.0,
                fullThreshold: Self.clampedBatteryFullThreshold(thresholdInputs.1),
                splitGapProgress: thresholdInputs.2
            )
        }
        .eraseToAnyPublisher()
    }

    /// The shared scene carries the charging effect when either surface can
    /// animate it. Upstream splits the switch per surface (menu bar and Dock);
    /// each renderer removes the effect again for a surface switched off.
    private var anyChargingEffectPublisher: AnyPublisher<Bool, Never> {
        $showsMenuBarChargingEffect
            .combineLatest($showsDockChargingEffect)
            .map { $0 || $1 }
            .eraseToAnyPublisher()
    }

    private var connectionOptionsPublisher: AnyPublisher<ConnectionIconOptions, Never> {
        Publishers.CombineLatest4(
            $showsWiFiIconForEthernet,
            $showsWiFiIconForHotspot,
            $showsWiFiIconForTemporaryConnection,
            $showsWiFiIconForInternetSharing
        )
        .combineLatest($connectionCenterSource, $prioritizesNetworkErrors, $wifiSymbolScale) {
            values, centerSource, prioritizesNetworkErrors, wifiScale in
            ConnectionIconOptions(
                showsWiFiIconForEthernet: values.0,
                showsWiFiIconForHotspot: values.1,
                showsWiFiIconForTemporaryConnection: values.2,
                showsWiFiIconForInternetSharing: values.3,
                centerSource: centerSource,
                prioritizesNetworkErrors: prioritizesNetworkErrors,
                wifiScale: wifiScale
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    private var bluetoothOptionsPublisher: AnyPublisher<BluetoothAudioIconOptions, Never> {
        Publishers.CombineLatest4(
            $usesBluetoothAudioVolumeColor,
            // Upstream unified the middle-icon size: the Bluetooth glyph shares
            // the Wi-Fi glyph's scale (`bluetoothSymbolScale` is an alias).
            $wifiSymbolScale,
            $bluetoothNetworkIconSymbolName,
            $bluetoothAudioIconChoiceRawValue
        )
        .map { usesVolumeColor, symbolScale, symbolOverride, choiceRawValue in
            BluetoothAudioIconOptions(
                usesVolumeColor: usesVolumeColor,
                symbolScale: symbolScale,
                networkIconSymbolOverride: symbolOverride,
                iconChoice: BluetoothAudioIconChoice.persisted(choiceRawValue) { symbol in
                    NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil
                }
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }
}

/// The battery settings that are not shared with another option group, carried
/// with names so the `CombineLatest` chain never destructures nested tuples.
private struct BatteryAppearanceInputs {
    var onBatteryMarker: BatteryTopMarker
    var chargingMarker: BatteryTopMarker
    var connectedMarker: BatteryTopMarker
    var noBatteryMarker: BatteryTopMarker
    var usesStatusColors: Bool
    var criticalThreshold: Double
    var textScale: Double
    var showsChargingEffect: Bool
    var showsChargingBoltHeartbeat: Bool
    var monochromeChargingRing: Bool?
    var batteryStatusColors: BatteryStatusColors
    var fullThreshold: Double
    var splitGapProgress: Bool

    func options(ringStrokeScale: Double) -> BatteryIconOptions {
        BatteryIconOptions(
            showsChargingEffect: showsChargingEffect,
            showsChargingBoltHeartbeat: showsChargingBoltHeartbeat,
            splitGapProgress: splitGapProgress,
            usesStatusColors: usesStatusColors,
            criticalThreshold: Int(criticalThreshold.rounded()),
            fullThreshold: Int(fullThreshold.rounded()),
            textScale: textScale,
            ringStrokeScale: ringStrokeScale,
            batteryStatusColors: batteryStatusColors,
            onBatteryMarker: onBatteryMarker,
            chargingMarker: chargingMarker,
            connectedMarker: connectedMarker,
            noBatteryMarker: noBatteryMarker,
            monochromeCharging: monochromeChargingRing
        )
    }
}

/// Everything the appearance needs before the shared ring stroke width is known.
private struct IconAppearanceGroups {
    var battery: BatteryAppearanceInputs
    var connection: ConnectionIconOptions
    var bluetooth: BluetoothAudioIconOptions
    var volumeDisplayStyle: VolumeDisplayStyle
    var iconSize: Double

    func appearance(ringStrokeScale: Double) -> StatusIconAppearance {
        StatusIconAppearance(
            iconSize: iconSize,
            batteryOptions: battery.options(ringStrokeScale: ringStrokeScale),
            connectionOptions: connection,
            volumeOptions: VolumeIconOptions(
                displayStyle: volumeDisplayStyle,
                ringStrokeScale: ringStrokeScale
            ),
            bluetoothAudioOptions: bluetooth
        )
    }
}
