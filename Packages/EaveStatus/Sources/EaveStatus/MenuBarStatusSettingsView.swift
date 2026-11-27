import AppKit
import SwiftUI

/// Embedded in Eave's settings window; application identity and startup remain host-owned.
@MainActor
public struct MenuBarStatusSettingsView: View {
    @State private var previewIsDark = true
    @ObservedObject private var statusStore: SystemStatusStore
    private let controller: MenuBarStatusController
    @ObservedObject private var settings: SettingsStore
    @ObservedObject private var localization: Localization
    @ObservedObject private var inputSourceController: InputSourceController
    /// Live hardware metrics, so the preview shows the reading a metric ring
    /// draws while it is being sampled.
    @ObservedObject private var hardware: HardwareMonitorObservable
    /// The Bluetooth device list and battery levels, so the preview shows the
    /// AirPods ring's current reading.
    @ObservedObject private var bluetooth: BluetoothDeviceController
    @ObservedObject private var helper = PrivilegedHelperManager.shared

    public init(controller: MenuBarStatusController) {
        self.controller = controller
        _statusStore = ObservedObject(wrappedValue: controller.store)
        _settings = ObservedObject(wrappedValue: controller.settings)
        _localization = ObservedObject(wrappedValue: controller.localization)
        _inputSourceController = ObservedObject(wrappedValue: controller.inputSourceController)
        _hardware = ObservedObject(wrappedValue: controller.store.hardwareMetrics.observable)
        _bluetooth = ObservedObject(wrappedValue: controller.store.bluetoothDevices)
    }

    public var body: some View {
        Form {
            Section(localization.string(.settingsIconSize)) {
                HStack {
                    HStack(spacing: 12) {
                        Label(localization.string(.settingsIconSize), systemImage: "arrow.left.and.right").accessibilityHidden(true)
                        Spacer(minLength: 12)
                        HStack(spacing: 6) {
                            Slider(value: $settings.iconSize, in: SettingsStore.iconSizeRange, step: 1) {
                                Label(localization.string(.settingsIconSize), systemImage: "arrow.left.and.right")
                            }
                            .labelsHidden()
                            Text("\(Int(settings.iconSize)) pt")
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .padding(.horizontal, 10)
                        .frame(width: 190, height: 34)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }

                }
                HStack(spacing: 12) {
                    Label(localization.string(.settingsRingStrokeStyle), systemImage: "circle.lefthalf.filled").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.ringStrokeStyle) {
                        Text(localization.string(.settingsRingStrokeStyleLight)).tag(RingStrokeStyle.light)
                        Text(localization.string(.settingsRingStrokeStyleRegular)).tag(RingStrokeStyle.regular)
                        Text(localization.string(.settingsRingStrokeStyleBold)).tag(RingStrokeStyle.bold)
                    } label: {
                        Label(localization.string(.settingsRingStrokeStyle), systemImage: "circle.lefthalf.filled")
                    }
                        .labelsHidden()
                }
            }
            Section(localization.string(.settingsBatteryTitle)) {
                lowPowerModeSettings
                markerPicker(title: localization.string(.settingsBatteryTopMarkerOnBattery),
                             selection: $settings.batteryOnBatteryMarker,
                             options: BatteryTopMarker.onBatteryOptions)
                markerPicker(title: localization.string(.settingsBatteryTopMarkerCharging),
                             selection: $settings.batteryChargingMarker,
                             options: BatteryTopMarker.onPowerOptions)
                markerPicker(title: localization.string(.settingsBatteryTopMarkerConnected),
                             selection: $settings.batteryConnectedMarker,
                             options: BatteryTopMarker.onPowerOptions)
                markerPicker(title: localization.string(.settingsBatteryTopMarkerNoBattery),
                             selection: $settings.batteryNoBatteryMarker,
                             options: BatteryTopMarker.noBatteryOptions)
                monochromeChargingPicker
                // Upstream split the one charging-effect switch per surface; the
                // Dock tile and the menu-bar item animate independently.
                Toggle(localization.string(.settingsBatteryMenuBarChargingEffect), systemImage: "battery.100", isOn: $settings.showsMenuBarChargingEffect)
                Toggle(localization.string(.settingsBatteryDockChargingEffect), systemImage: "battery.100", isOn: $settings.showsDockChargingEffect)
                Toggle(localization.string(.settingsBatteryStatusColors), systemImage: "battery.100", isOn: $settings.usesBatteryStatusColors)
                HStack(spacing: 12) {
                    Label(localization.string(.settingsBatteryCriticalThreshold), systemImage: "battery.25").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    HStack(spacing: 6) {
                        Slider(value: $settings.batteryCriticalThreshold, in: SettingsStore.batteryCriticalThresholdRange, step: 1) {
                            Label(localization.string(.settingsBatteryCriticalThreshold), systemImage: "battery.25")
                        }
                        .labelsHidden()
                        Text("\(Int(settings.batteryCriticalThreshold))%")
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 190, height: 34)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
                HStack {
                    HStack(spacing: 12) {
                        Label(localization.string(.settingsBatteryFullThreshold), systemImage: "battery.100").accessibilityHidden(true)
                        Spacer(minLength: 12)
                        HStack(spacing: 6) {
                            Slider(value: $settings.batteryFullThreshold, in: SettingsStore.batteryFullThresholdRange, step: 1) {
                                Label(localization.string(.settingsBatteryFullThreshold), systemImage: "battery.100")
                            }
                            .labelsHidden()
                            Text("\(Int(settings.batteryFullThreshold))%")
                                .font(.system(.callout, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        .padding(.horizontal, 10)
                        .frame(width: 190, height: 34)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                    }

                }
                Text(localization.string(.settingsBatteryFullThresholdDescription)).font(.caption).foregroundStyle(.secondary)
                if settings.canReadSystemChargeLimit {
                    Button(localization.string(.settingsBatteryFullThresholdUseChargeLimit)) {
                        settings.applySystemChargeLimit()
                    }
                }
            }
            Section(localization.string(.settingsRingContentRowTitle)) {
                HStack(spacing: 12) {
                    Label(localization.string(.settingsRingContentRowTitle), systemImage: "chart.bar").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.outerRingContent) {
                        Text(localization.string(.settingsRingContentSystemBattery)).tag(OuterRingContent.systemBattery)
                        Text(localization.string(.settingsRingContentAirPodsBattery)).tag(OuterRingContent.airPodsBattery)
                        Text(localization.string(.settingsRingContentHardwareMonitor)).tag(OuterRingContent.hardwareMonitor)
                    } label: {
                        Label(localization.string(.settingsRingContentRowTitle), systemImage: "chart.bar")
                    }
                        .labelsHidden()
                }
                Text(localization.string(.settingsRingContentRowDescription))
                    .font(.caption).foregroundStyle(.secondary)
                switch settings.outerRingContent {
                case .hardwareMonitor:
                    hardwareRingSettings
                case .airPodsBattery:
                    airPodsRingSettings
                    // The custom ring is what shows without AirPods, so it is
                    // configured here too when it is the fallback.
                    if settings.airPodsRingFallback == .hardwareMonitor {
                        hardwareRingSettings
                    }
                case .systemBattery:
                    EmptyView()
                }
            }
            Section(localization.string(.settingsNetworkConnectionIcons)) {
                LocationSettingsPermissionRow(message: "Optional. Allows displaying the current Wi-Fi network name.")
                HStack(spacing: 12) {
                    Label(localization.string(.settingsNetworkCenterSource), systemImage: "wifi").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.connectionCenterSource) {
                        Text(localization.string(.settingsNetworkCenterSourceNetwork)).tag(ConnectionCenterSource.network)
                        Text(localization.string(.settingsNetworkCenterSourceBluetoothDevice)).tag(ConnectionCenterSource.bluetoothDevice)
                        Text(localization.string(.settingsNetworkCenterSourceInputSource)).tag(ConnectionCenterSource.inputSource)
                        Text(localization.string(.settingsNetworkCenterSourceBatteryPercentage)).tag(ConnectionCenterSource.batteryPercentage)
                        Text(localization.string(.settingsNetworkCenterSourceChargingStatus)).tag(ConnectionCenterSource.chargingStatus)
                    } label: {
                        Label(localization.string(.settingsNetworkCenterSource), systemImage: "wifi")
                    }
                        .labelsHidden()
                }
                if settings.connectionCenterSource == .chargingStatus {
                    Text(localization.string(.settingsNetworkCenterSourceChargingStatusDescription))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if settings.connectionCenterSource != .network {
                    Toggle(localization.string(.settingsNetworkCenterSourceNetworkWarnings), systemImage: "wifi", isOn: $settings.prioritizesNetworkErrors)
                }
                Toggle(localization.string(.settingsPopupOrderInputSource), systemImage: "slider.horizontal.3", isOn: Binding(
                    get: { settings.enabledPopupSections.contains(.inputSource) },
                    set: { settings.setPopupSection(.inputSource, enabled: $0) }
                ))
                Toggle(localization.string(.settingsNetworkShowLocalIP), systemImage: "wifi", isOn: $settings.showsLocalIPAddress)
                Toggle(localization.string(.settingsNetworkWiFiIconForEthernet), systemImage: "wifi", isOn: $settings.showsWiFiIconForEthernet)
                Toggle(localization.string(.settingsNetworkWiFiIconForHotspot), systemImage: "wifi", isOn: $settings.showsWiFiIconForHotspot)
            }
            BluetoothSettingsSection(controller: controller)
            Section(localization.string(.settingsBottomIndicatorTitle)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        Label(localization.string(.settingsBottomIndicatorSource), systemImage: "speaker.wave.2").accessibilityHidden(true)
                        Spacer(minLength: 12)
                        Picker(selection: $settings.bottomIndicatorSource) {
                            ForEach(BottomIndicatorSource.allCases) { source in
                                Text(localization.string(bottomIndicatorSourceKey(source))).tag(source)
                            }
                        } label: {
                            Label(localization.string(.settingsBottomIndicatorSource), systemImage: "speaker.wave.2")
                        }
                            .labelsHidden()
                    }
                    Text(localization.string(.settingsBottomIndicatorDescription))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if settings.bottomIndicatorSource == .metric {
                    HStack(spacing: 12) {
                        Label(localization.string(.settingsBottomIndicatorMetric), systemImage: "speaker.wave.2").accessibilityHidden(true)
                        Spacer(minLength: 12)
                        Picker(selection: $settings.bottomIndicatorMetric) {
                            ForEach(BottomIndicatorMetric.allCases) { metric in
                                Text(localization.string(metric.titleKey)).tag(metric)
                            }
                        } label: {
                            Label(localization.string(.settingsBottomIndicatorMetric), systemImage: "speaker.wave.2")
                        }
                            .labelsHidden()
                    }
                    Text(localization.string(.settingsBottomIndicatorMetricDescription))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 12) {
                    Label(localization.string(.settingsAudioIndicatorStyle), systemImage: "speaker.wave.2").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.volumeDisplayStyle) {
                        Text(localization.string(.settingsAudioIndicatorStyleDots)).tag(VolumeDisplayStyle.dots)
                        Text(localization.string(.settingsAudioIndicatorStyleArc)).tag(VolumeDisplayStyle.arc)
                    } label: {
                        Label(localization.string(.settingsAudioIndicatorStyle), systemImage: "speaker.wave.2")
                    }
                        .labelsHidden()
                }
                Toggle(localization.string(.settingsAudioShowAll), systemImage: "speaker.wave.2", isOn: $settings.alwaysShowsAllOutputDevices)
                Stepper(value: $settings.maxVisibleOutputDevices, in: SettingsStore.outputDeviceLimitRange) {
                    HStack {
                        Label(localization.string(.settingsAudioMaximumVisible), systemImage: "list.bullet")
                        Spacer()
                        Text("\(settings.maxVisibleOutputDevices)").monospacedDigit()
                    }
                }
                // Panel-wide scrolling is now a separate switch: every slider
                // adjusts by scrolling on its own, and this covers the empty areas.
                Toggle(localization.string(.settingsPopupPanelScroll), systemImage: "speaker.wave.2", isOn: $settings.popupPanelScrollAdjustsVolume)
                HStack(spacing: 12) {
                    Label(localization.string(.settingsPopupScrollWheelStep), systemImage: "speaker.wave.2").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    HStack(spacing: 6) {
                        Slider(value: Binding(
                            get: { settings.popupScrollWheelStepPercent },
                            set: { settings.popupScrollWheelStepPercent = ($0 * 2).rounded() / 2 }
                        ), in: SettingsStore.popupScrollWheelStepPercentRange) {
                            Label(localization.string(.settingsPopupScrollWheelStep), systemImage: "speaker.wave.2")
                        }
                        .labelsHidden()
                        Text("\(settings.popupScrollWheelStepPercent.formatted(.number.precision(.fractionLength(0...1)).locale(localization.resolvedLanguage.locale)))%")
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .padding(.horizontal, 10)
                    .frame(width: 190, height: 34)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                }
            }
            Section(localization.string(.settingsPopupOrder)) {
                List {
                    ForEach(settings.popupSectionOrder) { section in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { settings.enabledPopupSections.contains(section) },
                                set: { settings.setPopupSection(section, enabled: $0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(localization.string(section.titleKey))

                            Group {
                                if section == .bluetooth {
                                    BluetoothIcon(size: 16)
                                } else {
                                    Image(systemName: section.systemImage)
                                        .font(.system(size: 13))
                                }
                            }
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                            .accessibilityHidden(true)

                            Text(localization.string(section.titleKey))
                                .font(.system(size: 13))
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Image(systemName: "line.3.horizontal")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .accessibilityHidden(true)
                        }
                        .padding(.vertical, 3)
                    }
                    .onMove { source, destination in
                        settings.movePopupSections(fromOffsets: source, toOffset: destination)
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(height: CGFloat(settings.popupSectionOrder.count) * 32 + 12)
            }
        }

        .safeAreaInset(edge: .top, spacing: 0) {
            iconPreview
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
        }
        .environment(\.layoutDirection, localization.resolvedLanguage.layoutDirection)
        .onAppear { controller.store.setSettingsVisible(true) }
        .onDisappear { controller.store.setSettingsVisible(false) }
    }

    private var iconPreview: some View {
        let resolved = IconPresentationResourceResolver.inputs(
            snapshot: statusStore.snapshot, inputSource: inputSourceController.selectedDescriptor
        )
        let airPods = AirPodsBatteryIconSnapshot.resolve(
            devices: bluetooth.devices, levels: bluetooth.batteryLevels,
            selectedAddress: settings.airPodsIconDeviceAddress,
            observedAt: bluetooth.batteryLevelsUpdatedAt ?? .distantPast
        )
        let scene = IconPresentationMapper.scene(
            inputs: IconPresentationInputs(
                snapshot: resolved.snapshot, audioIcon: resolved.audioIcon,
                inputSource: resolved.inputSource, hardwareMetrics: hardware.snapshot,
                airPodsBattery: airPods
            ),
            configuration: settings.currentIconPresentationConfiguration
        )
        return HStack {
            Text(localization.string(.settingsPreviewHint)).font(.caption)
            Spacer()
            if let image = StatusIconRenderer.image(
                scene: scene, size: settings.iconSize, scale: NSScreen.main?.backingScaleFactor ?? 2,
                appearance: NSAppearance(named: previewIsDark ? .darkAqua : .aqua)
            ) {
                Image(nsImage: image).accessibilityHidden(true)
            }
            Button {
                previewIsDark.toggle()
            } label: {
                Label(localization.string(previewIsDark ? .settingsPreviewDark : .settingsPreviewLight),
                      systemImage: previewIsDark ? "moon.fill" : "sun.max.fill")
            }
            .buttonStyle(.plain)
            .help(localization.string(.settingsPreviewToggleHelp))
        }
        .padding(12)
        .foregroundStyle(previewIsDark ? Color.white : Color.black)
        .background(previewIsDark ? Color.black.opacity(0.8) : Color.white, in: RoundedRectangle(cornerRadius: 8))
    }

    private var lowPowerModeSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(localization.string(.lowPowerModeControl), systemImage: "slider.horizontal.3", isOn: helper.isEnabledBinding)
                .disabled(!helper.isAvailable)
            Text(localization.string(.lowPowerModeControlDescription))
                .font(.caption).foregroundStyle(.secondary)
            if helper.isAvailable {
                Button(localization.string(helper.requiresApproval && !helper.isReady
                    ? .lowPowerModeRequiresApproval : .lowPowerModeOpenLoginItems)) {
                    helper.openLoginItemsSettings()
                }
                .font(.caption)
                if helper.isEnabled {
                    Text(localization.string(helper.isReady ? .lowPowerModeHelperReady : .lowPowerModeHelperUnavailable))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(localization.string(.lowPowerModeSignedBuildRequired))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = helper.lastErrorMessage {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    /// One top-gap marker choice per power state (#315).
    private func markerPicker(
        title: String,
        selection: Binding<BatteryTopMarker>,
        options: [BatteryTopMarker]
    ) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: "battery.100").accessibilityHidden(true)
            Spacer(minLength: 12)
            Picker(selection: selection) {
                ForEach(options) { marker in
                    Text(localization.string(localizationKey(for: marker))).tag(marker)
                }
            } label: {
                Label(title, systemImage: "battery.100")
            }
                .labelsHidden()
        }
    }

    /// The AirPods ring: one arc or one per earbud, its glyph and colours, and
    /// the ring that shows while no AirPods reading exists.
    private var airPodsRingSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(localization.string(.settingsRingAirPodsDualRing), systemImage: "rectangle.split.2x1",
                   isOn: $settings.airPodsRingUsesDualRing)
            Text(localization.string(.settingsRingAirPodsDualRingDescription))
                .font(.caption).foregroundStyle(.secondary)
            if settings.airPodsRingUsesDualRing {
                Toggle(localization.string(.settingsRingAirPodsTopSymbol), systemImage: "airpods",
                       isOn: $settings.showsAirPodsTopSymbolInRing)
            }
            if settings.airPodsRingUsesDualRing {
                arcColorPicker(.settingsRingAirPodsLeftArcColor, selection: $settings.airPodsLeftArcColor)
                arcColorPicker(.settingsRingAirPodsRightArcColor, selection: $settings.airPodsRightArcColor)
            } else {
                arcColorPicker(.settingsRingAirPodsSingleArcColor, selection: $settings.airPodsSingleArcColor)
            }
            HStack(spacing: 12) {
                Label(localization.string(.settingsRingAirPodsFallback), systemImage: "arrow.counterclockwise")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.airPodsRingFallback) {
                    ForEach(AirPodsRingFallback.allCases) { fallback in
                        Text(localization.string(fallback == .battery
                            ? .settingsRingAirPodsFallbackBattery : .settingsRingAirPodsFallbackCustom))
                            .tag(fallback)
                    }
                } label: {
                    Label(localization.string(.settingsRingAirPodsFallback), systemImage: "arrow.counterclockwise")
                }
                    .labelsHidden()
            }
            Text(localization.string(.settingsRingAirPodsFallbackDescription))
                .font(.caption).foregroundStyle(.secondary)
            airPodsDevicePicker
            if !settings.showsBluetoothBatteryLevels {
                Text(localization.string(.settingsRingAirPodsRequirementsHint))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// More than one AirPods connected: the ring waits for a choice.
    @ViewBuilder
    private var airPodsDevicePicker: some View {
        let connected = bluetooth.devices.filter { $0.isConnected && $0.airPodsModel != nil }
        if connected.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 12) {
                    Label(localization.string(.settingsRingAirPodsDevice), systemImage: "airpods")
                        .accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.airPodsIconDeviceAddress) {
                        ForEach(connected, id: \.id) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                    } label: {
                        Label(localization.string(.settingsRingAirPodsDevice), systemImage: "airpods")
                    }
                        .labelsHidden()
                }
                Text(localization.string(.settingsRingAirPodsDeviceDescription))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// Blue, the menu bar's own ink, or a colour of the user's choosing.
    private func arcColorPicker(
        _ title: LocalizationKey,
        selection: Binding<BluetoothIconColorSelection>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Label(localization.string(title), systemImage: "paintpalette").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: selection) {
                    Text(localization.string(.settingsBluetoothIconColorBlue)).tag(BluetoothIconColorSelection.systemBlue)
                    Text(localization.string(.settingsBluetoothIconColorPrimary)).tag(BluetoothIconColorSelection.primary)
                    // The tag must equal the current custom selection for the
                    // picker to show it as chosen.
                    Text(localization.string(.settingsBluetoothIconColorCustom))
                        .tag(BluetoothIconColorSelection.custom(
                            selection.wrappedValue.customComponents ?? BluetoothIconColorSelection.primaryCustomComponents
                        ))
                } label: {
                    Label(localization.string(title), systemImage: "paintpalette")
                }
                    .labelsHidden()
            }
            if case let .custom(components) = selection.wrappedValue {
                ColorPicker(
                    localization.string(title),
                    selection: Binding(
                        get: {
                            Color(hue: components.hue, saturation: components.saturation, brightness: components.brightness)
                        },
                        set: { color in
                            let resolved = NSColor(color).usingColorSpace(.deviceRGB) ?? .white
                            var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
                            resolved.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
                            selection.wrappedValue = .custom(BatteryStatusColorComponents(
                                hue: Double(hue), saturation: Double(saturation), brightness: Double(brightness)
                            ))
                        }
                    ),
                    supportsOpacity: false
                )
            }
        }
    }

    /// Eave draws one arc, so the ring has a single metric; a metric whose
    /// temperature monitoring is off is not offered.
    private var ringMetrics: [HardwareMonitorMetric] {
        HardwareMonitorMetric.allCases.filter { metric in
            settings.hardwareTemperatureMonitoringEnabled
                || (metric != .cpuTemperature && metric != .gpuTemperature)
        }
    }

    private var hardwareRingMetricBinding: Binding<HardwareMonitorMetric> {
        Binding(
            get: { settings.hardwareRingConfiguration.primaryMetric },
            set: { metric in
                var ring = settings.hardwareRingConfiguration
                // A value marker follows the arc it sits on.
                if case .value = ring.topContent {
                    ring.topContent = .value(metric)
                }
                ring.primaryMetric = metric
                settings.hardwareRingConfiguration = ring
            }
        )
    }

    private var hardwareTopContentBinding: Binding<HardwareRingTopContent> {
        Binding(
            get: {
                switch settings.hardwareRingConfiguration.topContent {
                // Legacy glyph choices migrate to the value on load; show that.
                case .automatic, .symbol:
                    return .value(settings.hardwareRingConfiguration.primaryMetric)
                default:
                    return settings.hardwareRingConfiguration.topContent
                }
            },
            set: { content in
                var ring = settings.hardwareRingConfiguration
                ring.topContent = content
                settings.hardwareRingConfiguration = ring
            }
        )
    }

    private func hardwareColorBinding(
        _ keyPath: WritableKeyPath<HardwareRingColorConfiguration, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { settings.hardwareRingConfiguration.color[keyPath: keyPath] },
            set: { value in
                var ring = settings.hardwareRingConfiguration
                ring.color[keyPath: keyPath] = value
                settings.hardwareRingConfiguration = ring
            }
        )
    }

    private func bottomIndicatorSourceKey(_ source: BottomIndicatorSource) -> LocalizationKey {
        switch source {
        case .volume: .settingsBottomIndicatorSourceVolume
        case .wifi: .settingsBottomIndicatorSourceWiFi
        case .battery: .settingsBottomIndicatorSourceBattery
        case .metric: .settingsBottomIndicatorSourceMetric
        case .hidden: .settingsBottomIndicatorSourceHidden
        }
    }

    /// The metric the hardware ring draws, its top marker, and its colours.
    private var hardwareRingSettings: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Label(localization.string(.settingsHardwareRingMetric), systemImage: "speedometer").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: hardwareRingMetricBinding) {
                    ForEach(ringMetrics) { metric in
                        Text(localization.string(metric.titleKey)).tag(metric)
                    }
                } label: {
                    Label(localization.string(.settingsHardwareRingMetric), systemImage: "speedometer")
                }
                    .labelsHidden()
            }
            HStack(spacing: 12) {
                Label(localization.string(.settingsHardwareRingTopContent), systemImage: "arrow.up.circle").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: hardwareTopContentBinding) {
                    Text(localization.string(.settingsHardwareRingTopValue))
                        .tag(HardwareRingTopContent.value(settings.hardwareRingConfiguration.primaryMetric))
                    Text(localization.string(.settingsHardwareRingTopBatteryPercentage))
                        .tag(HardwareRingTopContent.batteryPercentage)
                    Text(localization.string(.settingsHardwareRingTopChargingIndicator))
                        .tag(HardwareRingTopContent.chargingIndicator)
                    Text(localization.string(.settingsHardwareRingTopHidden))
                        .tag(HardwareRingTopContent.hidden)
                } label: {
                    Label(localization.string(.settingsHardwareRingTopContent), systemImage: "arrow.up.circle")
                }
                    .labelsHidden()
            }
            if case .chargingIndicator = settings.hardwareRingConfiguration.topContent {
                Text(localization.string(.settingsHardwareRingTopChargingIndicatorHint))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle(localization.string(.settingsHardwareRingMonochrome), systemImage: "circle.lefthalf.filled",
                   isOn: hardwareColorBinding(\.monochrome))
            Toggle(localization.string(.settingsHardwareRingThresholdColors), systemImage: "exclamationmark.triangle",
                   isOn: hardwareColorBinding(\.thresholdColors))
        }
    }

    /// nil = automatic: black/white on a battery-less Mac, the connected colour
    /// otherwise (#309).
    private var monochromeChargingPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Label(localization.string(.settingsBatteryMonochromeCharging), systemImage: "circle.lefthalf.filled")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: monochromeChargingBinding) {
                    Text(localization.string(.settingsBatteryMonochromeChargingAutomatic)).tag(Bool?.none)
                    Text(localization.string(.settingsBatteryMonochromeChargingOff)).tag(Bool?.some(false))
                    Text(localization.string(.settingsBatteryMonochromeChargingOn)).tag(Bool?.some(true))
                } label: {
                    Label(localization.string(.settingsBatteryMonochromeCharging), systemImage: "circle.lefthalf.filled")
                }
                .labelsHidden()
            }
            Text(localization.string(.settingsBatteryMonochromeChargingDescription))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var monochromeChargingBinding: Binding<Bool?> {
        Binding(
            get: { settings.monochromeChargingRing },
            set: { settings.monochromeChargingRing = $0 }
        )
    }

    private func localizationKey(for marker: BatteryTopMarker) -> LocalizationKey {
        switch marker {
        case .percentage: .settingsBatteryTopMarkerPercentage
        case .bolt: .settingsBatteryTopMarkerBolt
        case .plug: .settingsBatteryTopMarkerPlug
        case .hidden: .settingsBatteryTopMarkerHidden
        }
    }

}
