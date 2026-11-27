import Combine

/// The hardware-ring and bottom-indicator settings the icon scene reads, in the
/// state that produced a publication. Reading them off the live store inside a
/// sink would lag one edit behind, because `@Published` delivers from `willSet`.
@MainActor
private struct IconContentInputs: Equatable {
    var outerRingContent: OuterRingContent = .systemBattery
    var ring: HardwareRingConfiguration = .default
    var metricColors: [HardwareMonitorMetric: IconRGBA] = [:]
    var downloadCapMbps: Double = SettingsStore.defaultHardwareDownloadCapMbps
    var uploadCapMbps: Double = SettingsStore.defaultHardwareUploadCapMbps
    var bottomIndicatorSource: BottomIndicatorSource = .volume
    var bottomIndicatorMetric: BottomIndicatorMetric = .cpuUsage
    var airPodsRing: AirPodsRingOptions = .standard
}

extension IconContentInputs {
    init(current settings: SettingsStore) {
        outerRingContent = settings.outerRingContent
        ring = settings.hardwareRingConfiguration
        metricColors = settings.hardwareMonitorMetricColors
        downloadCapMbps = settings.hardwareDownloadCapMbps
        uploadCapMbps = settings.hardwareUploadCapMbps
        bottomIndicatorSource = settings.bottomIndicatorSource
        bottomIndicatorMetric = settings.bottomIndicatorMetric
        airPodsRing = AirPodsRingOptions(
            usesDualLayout: settings.airPodsRingUsesDualRing,
            showsTopSymbol: settings.showsAirPodsTopSymbolInRing,
            fallback: settings.airPodsRingFallback,
            leftColor: settings.airPodsLeftArcColor.iconColorRole,
            rightColor: settings.airPodsRightArcColor.iconColorRole,
            singleColor: settings.airPodsSingleArcColor.iconColorRole
        )
    }
}

extension SettingsStore {
    /// The icon configuration as the settings stand right now. For views that
    /// map a scene outside the publisher chain, such as the settings preview.
    var currentIconPresentationConfiguration: IconPresentationConfiguration {
        IconPresentationConfiguration(
            battery: batteryIconOptions,
            connection: connectionIconOptions,
            volume: volumeIconOptions,
            bluetooth: bluetoothAudioIconOptions
        ).applying(IconContentInputs(current: self))
    }

    var iconPresentationPublisher: AnyPublisher<IconPresentationSettings, Never> {
        Publishers.CombineLatest3(
            iconAppearancePublisher,
            $testsChargingEffect,
            hardwareIconInputsPublisher
        )
        .map { appearance, testsChargingEffect, hardware in
            IconPresentationSettings(
                configuration: IconPresentationConfiguration(
                    battery: appearance.batteryOptions,
                    connection: appearance.connectionOptions,
                    volume: appearance.volumeOptions,
                    bluetooth: appearance.bluetoothAudioOptions
                ).applying(hardware),
                menuBarSize: appearance.iconSize,
                testsChargingEffect: testsChargingEffect
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }

    private var hardwareIconInputsPublisher: AnyPublisher<IconContentInputs, Never> {
        Publishers.CombineLatest4(
            Publishers.CombineLatest4(
                $outerRingContent,
                $hardwareRingConfiguration,
                $hardwareMonitorMetricColors,
                $hardwareDownloadCapMbps
            ),
            Publishers.CombineLatest4(
                $hardwareUploadCapMbps,
                $bottomIndicatorSource,
                $bottomIndicatorMetric,
                $airPodsRingUsesDualRing
            ),
            Publishers.CombineLatest3(
                $showsAirPodsTopSymbolInRing,
                $airPodsRingFallback,
                $airPodsLeftArcColor
            ),
            $airPodsRightArcColor.combineLatest($airPodsSingleArcColor)
        )
        .map { first, second, third, colours in
            IconContentInputs(
                outerRingContent: first.0,
                ring: first.1,
                metricColors: first.2,
                downloadCapMbps: first.3,
                uploadCapMbps: second.0,
                bottomIndicatorSource: second.1,
                bottomIndicatorMetric: second.2,
                airPodsRing: AirPodsRingOptions(
                    usesDualLayout: second.3,
                    showsTopSymbol: third.0,
                    fallback: third.1,
                    leftColor: third.2.iconColorRole,
                    rightColor: colours.0.iconColorRole,
                    singleColor: colours.1.iconColorRole
                )
            )
        }
        .removeDuplicates()
        .eraseToAnyPublisher()
    }
}

private extension IconPresentationConfiguration {
    /// The same appearance with the hardware ring and bottom indicator inputs.
    func applying(_ hardware: IconContentInputs) -> Self {
        var configuration = self
        configuration.outerRingContent = hardware.outerRingContent
        configuration.hardwareRing = hardware.ring
        configuration.hardwareMetricColors = hardware.metricColors
        configuration.hardwareSpeedCapsMbps = [
            .downloadSpeed: hardware.downloadCapMbps,
            .uploadSpeed: hardware.uploadCapMbps
        ]
        configuration.bottomIndicatorSource = hardware.bottomIndicatorSource
        configuration.bottomIndicatorMetric = hardware.bottomIndicatorMetric
        configuration.airPodsRing = hardware.airPodsRing
        return configuration
    }
}
