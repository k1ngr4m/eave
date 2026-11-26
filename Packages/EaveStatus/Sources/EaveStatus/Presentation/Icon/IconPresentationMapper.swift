import Foundation

enum IconPresentationMapper {
    static func scene(
        inputs: IconPresentationInputs,
        configuration: IconPresentationConfiguration
    ) -> IconSceneState {
        // #253: the "charging status inside the ring" middle-icon mode draws the
        // battery/charging status in the centre. The level percentage lives there
        // while on battery, so the top gap closes to keep that number from being
        // drawn twice. While charging / on power the centre shows the bolt or
        // plug instead, so the top gap stays available and keeps the level
        // percentage visible (see `batteryState`).
        let battery = inputs.snapshot.battery
        let chargingStatusCenter = configuration.connection.centerSource == .chargingStatus
            && battery.isPresent
        let closesRing = chargingStatusCenter
            && !battery.isCharging
            && !battery.isConnectedToPower
        return IconSceneState(
            outerRing: batteryState(
                battery,
                isHighPowerMode: inputs.isHighPowerMode,
                options: configuration.battery,
                closesRing: closesRing,
                chargingStatusCenter: chargingStatusCenter
            ),
            center: centerState(inputs: inputs, configuration: configuration),
            footer: footerState(inputs.snapshot.volume, options: configuration.volume,
                                bluetoothOptions: configuration.bluetooth),
            statusColors: configuration.battery.usesStatusColors
                ? configuration.battery.batteryStatusColors : .standard
        )
    }

    private static func batteryState(
        _ battery: BatteryStatus,
        isHighPowerMode: Bool,
        options: BatteryIconOptions,
        closesRing: Bool,
        chargingStatusCenter: Bool
    ) -> OuterRingState {
        // A Mac with no battery has no real level, so its ring is a full
        // decorative circle that never shows the placeholder 100%. Its colour
        // still follows the status palette: a battery-less Mac is always on AC
        // power, so the connected colour applies, and Low/High Power Mode keep
        // their precedence. The top gap may carry the chosen decorative bolt or
        // plug marker (see `batteryGapContent`).
        let isPresent = battery.isPresent
        // nil means automatic: a battery-less Mac defaults to black/white, a
        // present battery keeps the status colours (#309).
        let monochromeCharging = options.monochromeCharging ?? !isPresent
        let role = options.usesStatusColors
            ? StatusMappings.batteryColorRole(
                battery,
                criticalThreshold: options.criticalThreshold,
                isHighPowerMode: isHighPowerMode,
                treatAsConnected: !isPresent,
                monochromeCharging: monochromeCharging
            )
            : .foreground
        let color: IconColorRole = switch role {
        case .foreground: .primary
        case .critical: .critical
        case .lowPower: .lowPower
        case .highPower: .highPower
        case .charging: .powered
        }

        let naturalGapContent = StatusMappings.batteryGapContent(battery, options: options)
        let gapContent: BatteryGapContent
        if closesRing {
            // On battery the level percentage lives in the centre, so the top
            // gap closes and the ring runs the full 0–100% sweep (#253).
            gapContent = naturalGapContent
        } else if chargingStatusCenter {
            // While charging / on power the centre carries the bolt or plug, so
            // the top gap keeps the level percentage and avoids a second glyph.
            let wantsPercentage = options.showsPercentage
                || (!battery.isCharging && battery.isConnectedToPower
                    && options.showsPercentageWhenConnected)
            gapContent = wantsPercentage ? .percentage : .empty
        } else {
            gapContent = naturalGapContent
        }
        let gap: RingGapStyle
        let accessory: RingAccessoryState?
        if closesRing {
            gap = .closed
            accessory = nil
        } else {
            gap = switch gapContent {
            case .empty: .closed
            case .percentage: .value
            case .bolt, .plug: .indicator
            }
            accessory = switch gapContent {
                case .empty: nil
                case .percentage:
                    .text(IconTextState(text: "\(battery.percentage)", color: .primary, scale: options.textScale))
                case .bolt:
                    .symbol(IconSymbolState(
                        source: .primitive(.bolt),
                        color: .primary,
                        scale: options.textScale
                    ))
                case .plug:
                    .symbol(IconSymbolState(
                        source: .primitive(.plug),
                        color: .primary,
                        scale: options.textScale
                    ))
                }
        }
        let effect: RingEffectState? = options.showsChargingEffect
                && battery.isPresent
                && battery.isCharging
                && !battery.isCharged
            ? RingEffectState(
                pulsesAccessory: gapContent == .bolt && options.showsChargingBoltHeartbeat,
                tintsAccessory: gapContent == .bolt
                    && options.showsChargingBoltHeartbeat
                    && options.usesStatusColors
                    && role != .foreground
            )
            : nil

        return OuterRingState(
            segments: [
                RingSegmentState(
                    progress: isPresent
                        ? StatusMappings.batteryProgress(
                            battery,
                            fullThreshold: options.fullThreshold
                        )
                        : 1,
                    color: color
                )
            ],
            gap: gap,
            accessory: accessory,
            effect: effect,
            strokeScale: options.ringStrokeScale
        )
    }

    private static func centerState(
        inputs: IconPresentationInputs,
        configuration: IconPresentationConfiguration
    ) -> CenterState? {
        let snapshot = inputs.snapshot
        let battery = snapshot.battery
        let connectionOptions = configuration.connection
        let bluetoothOptions = configuration.bluetooth

        // A genuine network outage overrides every selected content source: the
        // centre slot must stay honest about a dead link.
        if connectionOptions.prioritizesNetworkErrors,
           StatusMappings.isNetworkOffline(
               wifi: snapshot.wifi,
               connection: snapshot.connection
           ) {
            return networkState(snapshot: snapshot, options: connectionOptions)
        }

        // #253: the charging status lives in the centre — the bolt or plug while
        // on power, the level percentage while on battery. A battery-less Mac
        // falls back to the network glyph instead of inventing a status.
        if connectionOptions.centerSource == .chargingStatus, battery.isPresent {
            let textScale = connectionOptions.wifiScale
            if battery.isCharging, !battery.isCharged {
                return .symbol(IconSymbolState(source: .primitive(.bolt), color: .primary, scale: textScale))
            }
            if battery.isConnectedToPower {
                return .symbol(IconSymbolState(source: .primitive(.plug), color: .primary, scale: textScale))
            }
            return .text(IconTextState(text: "\(battery.percentage)", color: .primary, scale: textScale))
        }

        // The level numerals move into the ring; a battery-less Mac has no real
        // level to show.
        if connectionOptions.centerSource == .batteryPercentage, battery.isPresent {
            return .text(IconTextState(text: "\(battery.percentage)", color: .primary,
                                       scale: connectionOptions.wifiScale))
        }

        if connectionOptions.centerSource == .inputSource, let inputSource = inputs.inputSource {
            return inputSourceCenterState(inputSource, scale: connectionOptions.wifiScale)
        }

        if connectionOptions.centerSource == .bluetoothDevice,
           StatusMappings.canShowBluetoothIcon(
               currentDevice: snapshot.volume.currentDevice,
               options: bluetoothOptions
           ) {
            let source: IconSymbolSource
            if let override = bluetoothOptions.networkIconSymbolOverride {
                // The explicitly picked Bluetooth device always wins over the
                // global audio glyph, including when that device is inactive.
                source = .symbol(name: override, variableValue: nil, fallback: "dot.radiowaves.left.and.right")
            } else if snapshot.volume.currentDevice?.isBluetoothAudio == true,
                      let selectedSymbol = bluetoothOptions.iconChoice.symbolName {
                source = .symbol(name: selectedSymbol, variableValue: nil, fallback: "headphones")
            } else if let audioIcon = inputs.audioIcon {
                source = audioIcon
            } else {
                source = .symbol(name: "headphones", variableValue: nil, fallback: nil)
            }
            return .symbol(IconSymbolState(source: source, color: .bluetooth, scale: bluetoothOptions.symbolScale))
        }

        return networkState(snapshot: snapshot, options: connectionOptions)
    }

    /// The plain network glyph: Ethernet's port or the Wi-Fi state ladder.
    private static func networkState(
        snapshot: StatusSnapshot,
        options: ConnectionIconOptions
    ) -> CenterState? {
        if snapshot.connection == .ethernet {
            if options.showsWiFiIconForEthernet {
                return wifiSymbol(variableValue: 1, color: .primary, scale: options.wifiScale)
            }
            return .symbol(IconSymbolState(source: .primitive(.wiredPort), color: .primary, scale: 1))
        }

        return wifiState(snapshot.wifi, options: options)
    }

    /// The input-source glyph: the source's own icon, then its short label,
    /// then a neutral keyboard symbol. Never returns `nil`, so a selected
    /// source can never blank the centre slot.
    ///
    /// `scale` is the Wi-Fi size the user chose: the input source takes over
    /// the slot the Wi-Fi glyph sits in, so it follows the same control from
    /// the same base — the Wi-Fi symbol's point size and the image's 42-unit
    /// box are calibrated to each other, so both grow together.
    private static func inputSourceCenterState(
        _ source: InputSourceDescriptor,
        scale: Double
    ) -> CenterState {
        if let iconURL = source.iconURL {
            return .symbol(IconSymbolState(
                source: .image(url: iconURL, fallbackSymbol: "keyboard"),
                color: .primary,
                scale: scale
            ))
        }
        if let label = source.shortLabel, !label.isEmpty {
            return .text(IconTextState(text: label, color: .primary, scale: scale))
        }
        return .symbol(IconSymbolState(
            source: .symbol(name: "keyboard", variableValue: nil, fallback: nil),
            color: .primary,
            scale: scale
        ))
    }

    private static func wifiState(_ wifi: WiFiStatus, options: ConnectionIconOptions) -> CenterState {
        switch wifi.state {
        case .connected:
            return connectedWiFi(rssi: wifi.rssi, scale: options.wifiScale)
        case .notAssociated:
            return wifiSymbol(variableValue: 0, color: .primary, scale: options.wifiScale)
        case .off, .unavailable:
            return wifiSymbol(name: "wifi.slash", variableValue: 1, color: .primary, scale: options.wifiScale)
        case .noInternet:
            return wifiSymbol(name: "wifi.exclamationmark", variableValue: 1, color: .primary, scale: options.wifiScale)
        case .hotspot where options.showsWiFiIconForHotspot:
            return connectedWiFi(rssi: wifi.rssi, scale: options.wifiScale)
        case .hotspot:
            return wifiSymbol(name: "personalhotspot", variableValue: 1, color: .primary, scale: options.wifiScale)
        case .temporary where options.showsWiFiIconForTemporaryConnection:
            return connectedWiFi(rssi: wifi.rssi, scale: options.wifiScale)
        case .temporary:
            return .symbol(IconSymbolState(source: .primitive(.screenWedge), color: .primary, scale: options.wifiScale))
        case .shared where options.showsWiFiIconForInternetSharing:
            return connectedWiFi(rssi: wifi.rssi, scale: options.wifiScale)
        case .shared:
            return .symbol(IconSymbolState(source: .primitive(.arrowWedge), color: .primary, scale: options.wifiScale))
        }
    }

    private static func connectedWiFi(rssi: Int?, scale: Double) -> CenterState {
        let bars = StatusMappings.wifiBars(rssi: rssi)
        let variableValue: Double = switch bars {
        case 3: 1
        case 2: 0.66
        case 1: 0.33
        default: 0
        }
        // An associated interface must never render as a faded, disabled glyph.
        // A missing reading means "unknown", not "no signal", so it keeps the
        // full foreground tint; only a genuinely weak-but-known reading uses the
        // muted track. Otherwise a transient invalid `rssiValue()` blanks the
        // connected icon (issue #110).
        let color: IconColorRole = (rssi == nil) ? .primary : (bars == 0 ? .inactive : .primary)
        return wifiSymbol(variableValue: variableValue, color: color, scale: scale)
    }

    private static func wifiSymbol(
        name: String = "wifi",
        variableValue: Double,
        color: IconColorRole,
        scale: Double
    ) -> CenterState {
        .symbol(IconSymbolState(
            source: .symbol(name: name, variableValue: variableValue, fallback: nil),
            color: color,
            scale: scale
        ))
    }

    private static func footerState(
        _ volume: VolumeStatus,
        options: VolumeIconOptions,
        bluetoothOptions: BluetoothAudioIconOptions
    ) -> FooterState {
        let finiteScalar = volume.scalar.flatMap { $0.isFinite ? $0 : nil }
        let mayUseBluetoothColor = bluetoothOptions.usesVolumeColor && volume.currentDevice?.isBluetoothAudio == true

        switch options.displayStyle {
        case .dots:
            let steps = StatusMappings.volumeSteps(scalar: finiteScalar, isMuted: volume.isMuted) ?? 0
            let color: IconColorRole = mayUseBluetoothColor && steps > 0 ? .bluetooth : .primary
            return .dots(DotsState(count: 4, activeCount: steps, color: color,
                                   strokeScale: options.ringStrokeScale))
        case .arc:
            let effectiveProgress = volume.isMuted ? 0 : (finiteScalar ?? 0)
            let color: IconColorRole = mayUseBluetoothColor && effectiveProgress > 0 ? .bluetooth : .primary
            return .arc(ArcState(progress: effectiveProgress, color: color,
                                 strokeScale: options.ringStrokeScale))
        }
    }
}
