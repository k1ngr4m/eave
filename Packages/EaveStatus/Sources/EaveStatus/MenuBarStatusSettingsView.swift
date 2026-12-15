import AppKit
import SwiftUI

/// Embedded in Eave's settings window; application identity and startup remain host-owned.
@MainActor
public struct MenuBarStatusSettingsView: View {
    @State private var previewIsDark = true
    @State private var editingInstanceID: UUID?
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
    @ObservedObject private var legacyChargeLimit: LegacyChargeLimitController
    @ObservedObject private var helper = PrivilegedHelperManager.shared

    public init(controller: MenuBarStatusController) {
        self.controller = controller
        _statusStore = ObservedObject(wrappedValue: controller.store)
        _settings = ObservedObject(wrappedValue: controller.settings)
        _localization = ObservedObject(wrappedValue: controller.localization)
        _inputSourceController = ObservedObject(wrappedValue: controller.inputSourceController)
        _hardware = ObservedObject(wrappedValue: controller.store.hardwareMetrics.observable)
        _bluetooth = ObservedObject(wrappedValue: controller.store.bluetoothDevices)
        _legacyChargeLimit = ObservedObject(wrappedValue: controller.legacyChargeLimit)
    }

    public var body: some View {
        Form {
            iconAppearanceSection
            menuBarInstancesSection
            batterySection
            legacyChargeLimitSection
            ringContentSection
            networkCenterSection
            BluetoothSettingsSection(controller: controller)
            bottomIndicatorSection
            hardwareAndPanelExperienceSection
            popupOrderSection
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            iconPreview
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
        }
        .sheet(isPresented: Binding(
            get: { editingInstanceID != nil },
            set: { if !$0 { editingInstanceID = nil } }
        )) {
            if let id = editingInstanceID,
               let binding = instanceBinding(for: id) {
                MenuBarInstanceEditorSheet(
                    instance: binding,
                    settings: settings,
                    statusStore: statusStore,
                    localization: localization,
                    onDismiss: { editingInstanceID = nil }
                )
            }
        }
        .environment(\.layoutDirection, localization.resolvedLanguage.layoutDirection)
        .onAppear { controller.store.setSettingsVisible(true) }
        .onDisappear { controller.store.setSettingsVisible(false) }
    }

    // MARK: - Icon Appearance & Placement

    private var iconAppearanceSection: some View {
        Section(localization.string(.settingsStatusIconTitle)) {
            HStack(spacing: 12) {
                Label(localization.string(.settingsAppIconPlacement), systemImage: "menubar.rectangle").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.appIconPlacement) {
                    Text(localization.string(.settingsAppIconPlacementMenuBar)).tag(AppIconPlacement.menuBar)
                    Text(localization.string(.settingsAppIconPlacementDock)).tag(AppIconPlacement.dock)
                    Text(localization.string(.settingsAppIconPlacementDockOnly)).tag(AppIconPlacement.dockOnly)
                    Text(localization.string(.settingsAppIconPlacementBoth)).tag(AppIconPlacement.both)
                } label: {
                    Label(localization.string(.settingsAppIconPlacement), systemImage: "menubar.rectangle")
                }
                .labelsHidden()
            }
            Text(localization.string(.settingsAppIconPlacementDescription))
                .font(.caption)
                .foregroundStyle(.secondary)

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

            HStack(spacing: 12) {
                Label(localization.string(.settingsRingShape), systemImage: "square.on.circle").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.ringShape) {
                    Text(localization.string(.settingsRingShapeCircle)).tag(IconRingShape.circle)
                    Text(localization.string(.settingsRingShapeRoundedSquare)).tag(IconRingShape.roundedSquare)
                    Text(localization.string(.settingsRingShapeSquare)).tag(IconRingShape.square)
                } label: {
                    Label(localization.string(.settingsRingShape), systemImage: "square.on.circle")
                }
                .labelsHidden()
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
    }

    // MARK: - Menu Bar Multi-Instance & Multi-Ring Icons

    private var menuBarInstancesSection: some View {
        let instances = settings.menuBarInstances.instances
        let canAdd = instances.count < MenuBarInstancesConfiguration.maximumInstances

        return Section(localization.string(.menuBarEditorInstances)) {
            HStack {
                Text("\(instances.count) / \(MenuBarInstancesConfiguration.maximumInstances)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    addRingInstance()
                } label: {
                    Label("Add Ring Icon", systemImage: "circle.dashed")
                }
                .controlSize(.small)
                .disabled(!canAdd)

                Button {
                    addTextInstance()
                } label: {
                    Label(localization.string(.menuBarEditorNewBlankInstance), systemImage: "plus")
                }
                .controlSize(.small)
                .disabled(!canAdd)
            }

            if instances.isEmpty {
                Text(localization.string(.menuBarEditorNoContent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                List {
                    ForEach(instances) { instance in
                        HStack(spacing: 8) {
                            Toggle("", isOn: Binding(
                                get: { instance.isEnabled },
                                set: { enabled in
                                    updateInstances { list in
                                        guard let idx = list.firstIndex(where: { $0.id == instance.id }) else { return }
                                        list[idx].isEnabled = enabled
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)

                            Image(systemName: instance.content.isRing ? "circle.circle" : "menubar.rectangle")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 18)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(MenuBarInstanceNaming.displayName(for: instance, localization: localization))
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                                Text(instance.content.isRing ? localization.string(.settingsStatusIconTitle) : localization.string(.menuBarEditorTextIcons))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                editingInstanceID = instance.id
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                            }
                            .buttonStyle(.borderless)

                            Menu {
                                Button(localization.string(.menuBarEditorDuplicate)) {
                                    duplicateInstance(instance)
                                }
                                .disabled(!canAdd)

                                if let preset = MenuBarPreset.preset(for: instance.presetID) {
                                    Button(localization.string(.menuBarEditorRestorePreset)) {
                                        updateInstances { list in
                                            guard let idx = list.firstIndex(where: { $0.id == instance.id }) else { return }
                                            list[idx] = preset.restoredInstance(list[idx], localization: localization)
                                        }
                                    }
                                } else {
                                    Button(localization.string(.menuBarEditorDelete), role: .destructive) {
                                        updateInstances { list in
                                            list.removeAll { $0.id == instance.id }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                        }
                        .padding(.vertical, 2)
                    }
                    .onMove { offsets, destination in
                        updateInstances { list in
                            list.move(fromOffsets: offsets, toOffset: destination)
                        }
                    }
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
                .frame(height: min(CGFloat(instances.count) * 38 + 12, 260))
            }
        }
    }

    // MARK: - Battery & Legacy SMC Charge Limit

    private var batterySection: some View {
        Section(localization.string(.settingsBatteryTitle)) {
            lowPowerModeSettings
            Toggle(
                localization.string(.settingsBatteryPowerModeButtons),
                systemImage: "bolt.circle",
                isOn: $settings.showsBatteryPowerModeButtons
            )
            Toggle(
                localization.string(.settingsBatteryEnableChargeToFullCancel),
                systemImage: "bolt.slash.circle",
                isOn: $settings.enablesChargeToFullCancel
            )
            Text(localization.string(.settingsBatteryEnableChargeToFullCancelDescription))
                .font(.caption)
                .foregroundStyle(.secondary)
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
            Text(localization.string(.settingsBatteryFullThresholdDescription)).font(.caption).foregroundStyle(.secondary)
            if settings.canReadSystemChargeLimit {
                Button(localization.string(.settingsBatteryFullThresholdUseChargeLimit)) {
                    settings.applySystemChargeLimit()
                }
            }
        }
    }

    @ViewBuilder
    private var legacyChargeLimitSection: some View {
        let needsHelperApproval = legacyChargeLimit.availability == .unavailable(.helperUnavailable)
        let displayedLimit = legacyChargeLimit.selectedLimit ?? 100

        Section(localization.string(.settingsBatteryLegacyChargeLimitTitle)) {
            Color.clear
                .frame(height: 0)
                .task { await legacyChargeLimit.refreshAvailability() }

            Toggle(
                localization.string(.settingsBatteryLegacyChargeLimitToggle),
                systemImage: "battery.100",
                isOn: Binding(
                    get: { legacyChargeLimit.selectedLimit != nil },
                    set: { enabled in
                        Task { @MainActor in
                            if enabled {
                                await legacyChargeLimit.setLimit(80)
                            } else {
                                await legacyChargeLimit.disable()
                            }
                        }
                    }
                )
            )
            .disabled(legacyChargeLimit.isApplying || !legacyChargeLimit.isAvailable)

            Text(localization.string(.settingsBatteryLegacyChargeLimitDescription))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Label(localization.string(.settingsBatteryLegacyChargeLimitTarget), systemImage: "gauge.medium")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                HStack(spacing: 6) {
                    Slider(
                        value: Binding(
                            get: { Double(displayedLimit) },
                            set: { raw in
                                let limit = Int(raw.rounded())
                                Task { @MainActor in
                                    if limit >= 100 {
                                        await legacyChargeLimit.disable()
                                    } else {
                                        await legacyChargeLimit.setLimit(limit)
                                    }
                                }
                            }
                        ),
                        in: 80...100,
                        step: 5
                    )
                    .labelsHidden()
                    Text("\(displayedLimit)%")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                .padding(.horizontal, 10)
                .frame(width: 190, height: 34)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
                .disabled(legacyChargeLimit.isApplying || !legacyChargeLimit.isAvailable)
            }
            Text(localization.string(.settingsBatteryLegacyChargeLimitTargetSliderNote))
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Label(localization.string(.settingsBatteryLegacyChargeLimitSleepPolicy), systemImage: "moon.zzz.fill")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.legacySleepPolicy) {
                    Text(localization.string(.settingsBatteryLegacyChargeLimitSleepPause))
                        .tag(LegacySleepPolicy.pauseCharging)
                    Text(localization.string(.settingsBatteryLegacyChargeLimitSleepKeepAwake))
                        .tag(LegacySleepPolicy.keepAwakeUntilLimit)
                } label: {
                    Label(localization.string(.settingsBatteryLegacyChargeLimitSleepPolicy), systemImage: "moon.zzz.fill")
                }
                .labelsHidden()
            }

            if legacyChargeLimit.selectedLimit != nil, !needsHelperApproval {
                Toggle(
                    localization.string(.settingsBatteryLegacyChargeLimitShowPanelButton),
                    systemImage: "bolt.badge.clock.fill",
                    isOn: $settings.showsLegacyChargeToFullButton
                )
            }

            if LegacyChargeLimitRecovery.showsRestoreAction(status: legacyChargeLimit.status) {
                Button(localization.string(.settingsBatteryLegacyChargeLimitRestoreOriginal)) {
                    Task { @MainActor in await legacyChargeLimit.disable() }
                }
                .disabled(legacyChargeLimit.isApplying)
            }

            HStack {
                Label(localization.string(.settingsBatteryLegacyChargeLimitStatus), systemImage: "info.circle")
                Spacer()
                if legacyChargeLimit.isApplying {
                    ProgressView().controlSize(.small)
                } else {
                    Text(legacyChargeLimitStatusText(needsHelperApproval: needsHelperApproval))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if needsHelperApproval {
                    Button(localization.string(.settingsBatteryFullThresholdOpenSystemSettings)) {
                        PrivilegedHelperManager.shared.ensureSharedHelperRegistered()
                        helper.openLoginItemsSettings()
                        Task { @MainActor in await legacyChargeLimit.refresh() }
                    }
                    .controlSize(.small)
                }
            }

            HStack {
                Text(localization.string(.settingsBatteryLegacyChargeLimitOptimizedChargingNote))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(localization.string(.settingsBatteryFullThresholdOpenSystemSettings)) {
                    for url in StatusBarController.batterySettingsURLs where NSWorkspace.shared.open(url) {
                        break
                    }
                }
                .controlSize(.small)
            }

            Text(localization.string(.settingsBatteryLegacyChargeLimitBeta))
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .onChange(of: helper.isSharedHelperReady) { ready in
            if ready { Task { @MainActor in await legacyChargeLimit.refresh() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            helper.refreshForApprovalSettings()
            Task { @MainActor in await legacyChargeLimit.refresh() }
        }
    }

    private func legacyChargeLimitStatusText(needsHelperApproval: Bool) -> String {
        if needsHelperApproval {
            return localization.string(.settingsBatteryLegacyChargeLimitHelperRequired)
        }
        switch legacyChargeLimit.status {
        case .notEnabled:
            return localization.string(.settingsBatteryLegacyChargeLimitNotEnabled)
        case .helperApprovalRequired:
            return localization.string(.settingsBatteryLegacyChargeLimitHelperRequired)
        case .checkingHardware:
            return localization.string(.settingsBatteryLegacyChargeLimitChecking)
        case let .holding(limit):
            return localization.format(.settingsBatteryLegacyChargeLimitHolding, limit)
        case .temporarilyChargingToFull:
            return localization.string(.settingsBatteryLegacyChargeLimitTemporaryFull)
        case .unsupported:
            return localization.string(.settingsBatteryLegacyChargeLimitUnsupported)
        case .restoreFailed:
            return localization.string(.settingsBatteryLegacyChargeLimitRestoreFailed)
        case .failed:
            return localization.string(.settingsBatteryLegacyChargeLimitFailed)
        case .externalChange:
            return localization.string(.settingsBatteryLegacyChargeLimitExternalChange)
        case .unverified:
            return localization.string(.settingsBatteryLegacyChargeLimitUnverified)
        }
    }

    // MARK: - Outer Ring Content

    private var ringContentSection: some View {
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
                if settings.airPodsRingFallback == .hardwareMonitor {
                    hardwareRingSettings
                }
            case .systemBattery:
                EmptyView()
            }
        }
    }

    // MARK: - Network & Middle Icon

    private var networkCenterSection: some View {
        Section(localization.string(.settingsNetworkConnectionIcons)) {
            LocationSettingsPermissionRow(message: "Optional. Allows displaying the current Wi-Fi network name.")
            HStack(spacing: 12) {
                Label(localization.string(.settingsMiddleIconSource), systemImage: "wifi").accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.connectionCenterSource) {
                    Text(localization.string(.settingsMiddleIconNetwork)).tag(ConnectionCenterSource.network)
                    Text(localization.string(.settingsMiddleIconBluetooth)).tag(ConnectionCenterSource.bluetoothDevice)
                    Text(localization.string(.settingsMiddleIconInputSource)).tag(ConnectionCenterSource.inputSource)
                    Text(localization.string(.settingsMiddleIconBatteryPercentage)).tag(ConnectionCenterSource.batteryPercentage)
                    Text(localization.string(.settingsMiddleIconPower)).tag(ConnectionCenterSource.power)
                    Text(localization.string(.settingsMiddleIconChargingStatus)).tag(ConnectionCenterSource.chargingStatus)
                    Text(localization.string(.settingsMiddleIconHardwareMetric)).tag(ConnectionCenterSource.hardwareMetric)
                    Text(localization.string(.settingsMiddleIconCustomIcon)).tag(ConnectionCenterSource.customIcon)
                } label: {
                    Label(localization.string(.settingsMiddleIconSource), systemImage: "wifi")
                }
                .labelsHidden()
            }
            if settings.connectionCenterSource == .chargingStatus {
                Text(localization.string(.settingsMiddleIconChargingStatusDescription))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.connectionCenterSource == .hardwareMetric {
                HStack(spacing: 12) {
                    Label(localization.string(.settingsMiddleIconMetric), systemImage: "speedometer").accessibilityHidden(true)
                    Spacer(minLength: 12)
                    Picker(selection: $settings.connectionCenterMetric) {
                        ForEach(ringMetrics) { metric in
                            Text(localization.string(metric.titleKey)).tag(metric)
                        }
                    } label: {
                        Label(localization.string(.settingsMiddleIconMetric), systemImage: "speedometer")
                    }
                    .labelsHidden()
                }
                Text(localization.string(.settingsMiddleIconMetricDescription))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if settings.connectionCenterSource == .customIcon {
                TextField(
                    localization.string(.settingsMiddleIconCustomIconChoose),
                    text: Binding(
                        get: {
                            if case .sfSymbol(let name) = settings.connectionCenterCustomIcon?.source {
                                return name
                            }
                            if case .character(let ch) = settings.connectionCenterCustomIcon?.source {
                                return ch
                            }
                            return ""
                        },
                        set: { value in
                            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                            if trimmed.isEmpty {
                                settings.connectionCenterCustomIcon = nil
                            } else if NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil {
                                settings.connectionCenterCustomIcon = MenuBarIconSpec(source: .sfSymbol(trimmed))
                            } else {
                                settings.connectionCenterCustomIcon = MenuBarIconSpec(source: .character(String(trimmed.prefix(2))))
                            }
                        }
                    )
                )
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
    }

    // MARK: - Bottom Indicator & Audio

    private var bottomIndicatorSection: some View {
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
            Toggle(localization.string(.settingsPopupWheelAdjustsSliders), systemImage: "computermouse", isOn: $settings.popupPanelScrollWheelAdjustsSliders)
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
    }

    // MARK: - Hardware Monitoring & Panel Experience

    private var hardwareAndPanelExperienceSection: some View {
        Section(localization.string(.hardwareMonitorSettingsGroupSpeedUnit)) {
            Toggle(
                localization.string(.hardwareMonitorSettingsIncludePurgeable),
                systemImage: "memorychip",
                isOn: $settings.includesPurgeableInMemoryUsed
            )
            Text(localization.string(.hardwareMonitorSettingsIncludePurgeableDescription))
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(
                localization.string(.hardwareMonitorSettingsTemperatureMonitoring),
                systemImage: "thermometer.medium",
                isOn: $settings.hardwareTemperatureMonitoringEnabled
            )

            HStack(spacing: 12) {
                Label(localization.string(.hardwareMonitorSettingsSpeedUnit), systemImage: "gauge.with.dots.needle.67percent")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.hardwareSpeedUnitStyle) {
                    ForEach(SpeedUnitStyle.allCases) { style in
                        Text(localization.string(style.titleKey)).tag(style)
                    }
                } label: {
                    Label(localization.string(.hardwareMonitorSettingsSpeedUnit), systemImage: "gauge.with.dots.needle.67percent")
                }
                .labelsHidden()
            }

            HStack(spacing: 12) {
                Label(localization.string(.settingsPanelOpenAnimationTitle), systemImage: "sparkles")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.panelOpenAnimation) {
                    Text(localization.string(.settingsPanelOpenAnimationFade)).tag(PanelOpenAnimation.fade)
                    Text(localization.string(.settingsPanelOpenAnimationDrop)).tag(PanelOpenAnimation.drop)
                    Text(localization.string(.settingsPanelOpenAnimationSlide)).tag(PanelOpenAnimation.slide)
                    Text(localization.string(.settingsPanelOpenAnimationQuick)).tag(PanelOpenAnimation.quick)
                    Text(localization.string(.settingsPanelOpenAnimationNone)).tag(PanelOpenAnimation.none)
                } label: {
                    Label(localization.string(.settingsPanelOpenAnimationTitle), systemImage: "sparkles")
                }
                .labelsHidden()
            }

            HStack(spacing: 12) {
                Label(localization.string(.settingsQuickActionsColumns), systemImage: "square.grid.2x2")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.quickActionColumns) {
                    Text(localization.string(.settingsQuickActionsColumnsTwo)).tag(QuickActionColumns.two)
                    Text(localization.string(.settingsQuickActionsColumnsThree)).tag(QuickActionColumns.three)
                    Text(localization.string(.settingsQuickActionsColumnsFour)).tag(QuickActionColumns.four)
                    Text(localization.string(.settingsQuickActionsColumnsFive)).tag(QuickActionColumns.five)
                } label: {
                    Label(localization.string(.settingsQuickActionsColumns), systemImage: "square.grid.2x2")
                }
                .labelsHidden()
            }

            HStack(spacing: 12) {
                Label(localization.string(.settingsQuickActionsHeight), systemImage: "arrow.up.and.down")
                    .accessibilityHidden(true)
                Spacer(minLength: 12)
                Picker(selection: $settings.quickActionTileHeight) {
                    ForEach(QuickActionTileHeight.allCases) { height in
                        Text(localization.string(height.titleKey)).tag(height)
                    }
                } label: {
                    Label(localization.string(.settingsQuickActionsHeight), systemImage: "arrow.up.and.down")
                }
                .labelsHidden()
            }
        }
    }

    // MARK: - Popup Section Order

    private var popupOrderSection: some View {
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

    // MARK: - Live Preview

    private var iconPreview: some View {
        let baseInputs = IconPresentationResourceResolver.menuBarLiveInputs(
            snapshot: statusStore.snapshot,
            settings: settings,
            liveInputs: IconInstanceLiveInputs(
                systemStore: statusStore,
                inputSourceState: inputSourceController.state,
                systemPower: statusStore.powerSampling.systemPower,
                isHighPowerMode: statusStore.highPowerMode.isHighPowerMode
            ),
            hardwareRingTracker: controller.hardwareRingTracker
        )
        let resolution = IconCompositionResolver.resolve(
            inputs: IconResolutionInputs(system: baseInputs, sources: baseInputs.sources),
            configuration: settings.iconConfiguration,
            bindings: settings.iconSlotBindings,
            registry: BuiltinIconPlugins.makeRegistry()
        )
        return HStack {
            Text(localization.string(.settingsPreviewHint)).font(.caption)
            Spacer()
            if let image = StatusIconRenderer.image(
                scene: resolution.scene,
                size: settings.iconSize,
                scale: NSScreen.main?.backingScaleFactor ?? 2,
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

    // MARK: - Instance Helpers

    private func updateInstances(_ mutate: (inout [MenuBarInstance]) -> Void) {
        var config = settings.menuBarInstances
        mutate(&config.instances)
        settings.menuBarInstances = config
    }

    private func instanceBinding(for id: UUID) -> Binding<MenuBarInstance>? {
        guard settings.menuBarInstances.instances.contains(where: { $0.id == id }) else { return nil }
        return Binding(
            get: {
                settings.menuBarInstances.instances.first(where: { $0.id == id }) ?? .default()
            },
            set: { updated in
                updateInstances { list in
                    guard let idx = list.firstIndex(where: { $0.id == id }) else { return }
                    list[idx] = updated
                }
            }
        )
    }

    private func addRingInstance() {
        var fields = IconLayerFields.classic
        fields.outerRingContent = .hardwareMonitor
        let instance = MenuBarInstance(
            name: "Ring \(settings.menuBarInstances.instances.filter { $0.content.isRing }.count + 1)",
            isEnabled: true,
            content: .ring(fields)
        )
        updateInstances { $0.append(instance) }
        editingInstanceID = instance.id
    }

    private func addTextInstance() {
        var instance = MenuBarInstance.default()
        instance.name = "Custom \(settings.menuBarInstances.instances.count + 1)"
        instance.isEnabled = true
        updateInstances { $0.append(instance) }
        editingInstanceID = instance.id
    }

    private func duplicateInstance(_ source: MenuBarInstance) {
        var copy = source
        copy.id = UUID()
        copy.presetID = nil
        copy.nameOverride = nil
        copy.name = MenuBarInstanceNaming.displayName(for: source, localization: localization) + " Copy"
        copy.isEnabled = false
        updateInstances { list in
            guard list.count < MenuBarInstancesConfiguration.maximumInstances else { return }
            list.append(copy)
        }
    }

    // MARK: - Existing Subviews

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
