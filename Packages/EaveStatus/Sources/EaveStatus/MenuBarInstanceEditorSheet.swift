import AppKit
import SwiftUI

/// Lightweight sheet editor for both menu-bar ring icon instances and text metric instances.
@MainActor
struct MenuBarInstanceEditorSheet: View {
    @Binding var instance: MenuBarInstance
    let settings: SettingsStore
    let statusStore: SystemStatusStore
    let localization: Localization
    let onDismiss: () -> Void

    @State private var newElementMetric: MenuBarMetricID = .cpuUsage
    @State private var newElementText: String = ""

    private var availableMetrics: [HardwareMonitorMetric] {
        HardwareMonitorMetric.allCases.filter { metric in
            settings.hardwareTemperatureMonitoringEnabled
                || (metric != .cpuTemperature && metric != .gpuTemperature)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(MenuBarInstanceNaming.displayName(for: instance, localization: localization))
                    .font(.headline)
                Spacer()
                Button(localization.string(.menuBarEditorClose)) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            Form {
                Section(localization.string(.menuBarEditorInstances)) {
                    TextField(
                        localization.string(.menuBarEditorUntitled),
                        text: Binding(
                            get: { instance.nameOverride ?? instance.name },
                            set: { value in
                                if instance.isBuiltInPreset {
                                    instance.nameOverride = value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
                                } else {
                                    instance.name = value
                                }
                            }
                        )
                    )
                    Toggle(
                        localization.string(.settingsMenuBarTitle),
                        isOn: $instance.isEnabled
                    )
                }

                switch instance.content {
                case .ring:
                    ringContentSection
                case .lines:
                    linesContentSection
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 460, height: 500)
    }

    private var ringFieldsBinding: Binding<IconLayerFields> {
        Binding(
            get: { instance.content.ring ?? .classic },
            set: { instance.content = .ring($0) }
        )
    }

    @ViewBuilder
    private var ringContentSection: some View {
        let fields = ringFieldsBinding
        Section(localization.string(.settingsStatusIconTitle)) {
            Picker(
                localization.string(.settingsRingShape),
                selection: Binding(
                    get: { fields.wrappedValue.appearance?.ringShape ?? settings.ringShape },
                    set: { shape in
                        var updated = fields.wrappedValue
                        var appearance = updated.appearance ?? IconAppearanceFields.current(settings)
                        appearance.ringShape = shape
                        updated.appearance = appearance
                        fields.wrappedValue = updated
                    }
                )
            ) {
                Text(localization.string(.settingsRingShapeCircle)).tag(IconRingShape.circle)
                Text(localization.string(.settingsRingShapeRoundedSquare)).tag(IconRingShape.roundedSquare)
                Text(localization.string(.settingsRingShapeSquare)).tag(IconRingShape.square)
            }

            HStack {
                Text(localization.string(.settingsIconSize))
                Spacer()
                Slider(
                    value: Binding(
                        get: { fields.wrappedValue.appearance?.iconSize ?? settings.iconSize },
                        set: { size in
                            var updated = fields.wrappedValue
                            var appearance = updated.appearance ?? IconAppearanceFields.current(settings)
                            appearance.iconSize = size
                            updated.appearance = appearance
                            fields.wrappedValue = updated
                        }
                    ),
                    in: SettingsStore.iconSizeRange,
                    step: 1
                )
                .frame(width: 150)
                Text("\(Int(fields.wrappedValue.appearance?.iconSize ?? settings.iconSize)) pt")
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            Picker(
                localization.string(.settingsRingContentRowTitle),
                selection: Binding(
                    get: { fields.wrappedValue.outerRingContent },
                    set: { value in
                        var updated = fields.wrappedValue
                        updated.outerRingContent = value
                        fields.wrappedValue = updated
                    }
                )
            ) {
                Text(localization.string(.settingsRingContentSystemBattery)).tag(OuterRingContent.systemBattery)
                Text(localization.string(.settingsRingContentAirPodsBattery)).tag(OuterRingContent.airPodsBattery)
                Text(localization.string(.settingsRingContentHardwareMonitor)).tag(OuterRingContent.hardwareMonitor)
            }

            if fields.wrappedValue.outerRingContent == .hardwareMonitor {
                Picker(
                    localization.string(.settingsHardwareRingMetric),
                    selection: Binding(
                        get: { fields.wrappedValue.hardwareRingConfiguration.primaryMetric },
                        set: { metric in
                            var updated = fields.wrappedValue
                            if case .value = updated.hardwareRingConfiguration.topContent {
                                updated.hardwareRingConfiguration.topContent = .value(metric)
                            }
                            updated.hardwareRingConfiguration.primaryMetric = metric
                            fields.wrappedValue = updated
                        }
                    )
                ) {
                    ForEach(availableMetrics) { metric in
                        Text(localization.string(metric.titleKey)).tag(metric)
                    }
                }
            }

            Picker(
                localization.string(.settingsMiddleIconSource),
                selection: Binding(
                    get: { fields.wrappedValue.connectionCenterSource },
                    set: { value in
                        var updated = fields.wrappedValue
                        updated.connectionCenterSource = value
                        fields.wrappedValue = updated
                    }
                )
            ) {
                Text(localization.string(.settingsMiddleIconNetwork)).tag(ConnectionCenterSource.network)
                Text(localization.string(.settingsMiddleIconBluetooth)).tag(ConnectionCenterSource.bluetoothDevice)
                Text(localization.string(.settingsMiddleIconInputSource)).tag(ConnectionCenterSource.inputSource)
                Text(localization.string(.settingsMiddleIconBatteryPercentage)).tag(ConnectionCenterSource.batteryPercentage)
                Text(localization.string(.settingsMiddleIconPower)).tag(ConnectionCenterSource.power)
                Text(localization.string(.settingsMiddleIconChargingStatus)).tag(ConnectionCenterSource.chargingStatus)
                Text(localization.string(.settingsMiddleIconHardwareMetric)).tag(ConnectionCenterSource.hardwareMetric)
                Text(localization.string(.settingsMiddleIconCustomIcon)).tag(ConnectionCenterSource.customIcon)
            }

            if fields.wrappedValue.connectionCenterSource == .hardwareMetric {
                Picker(
                    localization.string(.settingsMiddleIconMetric),
                    selection: Binding(
                        get: { fields.wrappedValue.centerMetric ?? settings.connectionCenterMetric },
                        set: { metric in
                            var updated = fields.wrappedValue
                            updated.centerMetric = metric
                            fields.wrappedValue = updated
                        }
                    )
                ) {
                    ForEach(availableMetrics) { metric in
                        Text(localization.string(metric.titleKey)).tag(metric)
                    }
                }
            }

            if fields.wrappedValue.connectionCenterSource == .customIcon {
                TextField(
                    "SF Symbol (e.g. cpu, memorychip, bolt.fill)",
                    text: Binding(
                        get: {
                            if case .sfSymbol(let name) = fields.wrappedValue.centerCustomIcon?.source {
                                return name
                            }
                            if case .character(let ch) = fields.wrappedValue.centerCustomIcon?.source {
                                return ch
                            }
                            return ""
                        },
                        set: { text in
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            var updated = fields.wrappedValue
                            if trimmed.isEmpty {
                                updated.centerCustomIcon = nil
                            } else if NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil {
                                updated.centerCustomIcon = MenuBarIconSpec(source: .sfSymbol(trimmed))
                            } else {
                                updated.centerCustomIcon = MenuBarIconSpec(source: .character(String(trimmed.prefix(2))))
                            }
                            fields.wrappedValue = updated
                        }
                    )
                )
            }

            Picker(
                localization.string(.settingsBottomIndicatorSource),
                selection: Binding(
                    get: { fields.wrappedValue.bottomIndicatorSource },
                    set: { value in
                        var updated = fields.wrappedValue
                        updated.bottomIndicatorSource = value
                        fields.wrappedValue = updated
                    }
                )
            ) {
                Text(localization.string(.settingsBottomIndicatorSourceVolume)).tag(BottomIndicatorSource.volume)
                Text(localization.string(.settingsBottomIndicatorSourceWiFi)).tag(BottomIndicatorSource.wifi)
                Text(localization.string(.settingsBottomIndicatorSourceBattery)).tag(BottomIndicatorSource.battery)
                Text(localization.string(.settingsBottomIndicatorSourceMetric)).tag(BottomIndicatorSource.metric)
                Text(localization.string(.settingsBottomIndicatorSourceHidden)).tag(BottomIndicatorSource.hidden)
            }
        }
    }

    private var linesBinding: Binding<MenuBarLineContent> {
        Binding(
            get: { instance.content.lines ?? MenuBarLineContent(layoutMode: .singleLine, top: MenuBarLine()) },
            set: { instance.content = .lines($0) }
        )
    }

    @ViewBuilder
    private var linesContentSection: some View {
        let lines = linesBinding
        Section(localization.string(.menuBarEditorLayout)) {
            Picker(
                localization.string(.menuBarEditorLayout),
                selection: Binding(
                    get: { lines.wrappedValue.layoutMode },
                    set: { mode in
                        var updated = lines.wrappedValue
                        updated.layoutMode = mode
                        if updated.top == nil { updated.top = MenuBarLine() }
                        if mode != .singleLine, updated.bottom == nil {
                            updated.bottom = MenuBarLine()
                        }
                        lines.wrappedValue = updated
                    }
                )
            ) {
                Text(localization.string(.menuBarEditorSingleLine)).tag(MenuBarLayoutMode.singleLine)
                Text(localization.string(.menuBarEditorDoubleLine)).tag(MenuBarLayoutMode.doubleLine)
                Text(localization.string(.menuBarEditorDoubleLineLargeTop)).tag(MenuBarLayoutMode.doubleLineLargeTop)
                Text(localization.string(.menuBarEditorDoubleLineLargeBottom)).tag(MenuBarLayoutMode.doubleLineLargeBottom)
            }
        }

        Section(localization.string(.menuBarEditorElements)) {
            lineElementsEditor(title: "Top", slot: .top)
            if lines.wrappedValue.layoutMode != .singleLine {
                lineElementsEditor(title: "Bottom", slot: .bottom)
            }
        }
    }

    @ViewBuilder
    private func lineElementsEditor(title: String, slot: MenuBarLineSlot) -> some View {
        let currentLine: MenuBarLine = {
            let content = linesBinding.wrappedValue
            return slot == .top ? (content.top ?? MenuBarLine()) : (content.bottom ?? MenuBarLine())
        }()

        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            if currentLine.elements.isEmpty {
                Text(localization.string(.menuBarEditorNoContent))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(currentLine.elements) { element in
                    HStack {
                        Text(describeElement(element))
                            .font(.callout)
                        Spacer()
                        Button(role: .destructive) {
                            updateLine(slot) { line in
                                line.elements.removeAll { $0.id == element.id }
                            }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            HStack(spacing: 8) {
                Picker("", selection: $newElementMetric) {
                    ForEach(MenuBarMetricID.allCases) { metric in
                        Text(metric.rawValue).tag(metric)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 180)

                Button("+ Metric") {
                    updateLine(slot) { line in
                        line.elements.append(MenuBarElement(content: .metric(newElementMetric)))
                    }
                }
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("Label", text: $newElementText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)

                Button("+ Text") {
                    let text = newElementText
                    guard !text.isEmpty else { return }
                    updateLine(slot) { line in
                        line.elements.append(MenuBarElement(content: .text(text)))
                    }
                    newElementText = ""
                }
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }

    private func updateLine(_ slot: MenuBarLineSlot, mutate: (inout MenuBarLine) -> Void) {
        var content = linesBinding.wrappedValue
        var line = slot == .top ? (content.top ?? MenuBarLine()) : (content.bottom ?? MenuBarLine())
        mutate(&line)
        if slot == .top {
            content.top = line
        } else {
            content.bottom = line
        }
        linesBinding.wrappedValue = content
    }

    private func describeElement(_ element: MenuBarElement) -> String {
        switch element.content {
        case .metric(let metric):
            return metric.rawValue
        case .text(let text):
            return "\"\(text)\""
        case .icon(let spec):
            switch spec.source {
            case .sfSymbol(let name): return "SF: \(name)"
            case .character(let ch): return "Char: \(ch)"
            case .emoji(let emoji): return emoji
            case .asset(let asset): return "Asset: \(asset)"
            }
        }
    }
}
