import AppKit
import SwiftUI

/// Control Center uses private symbol names for these three listening modes.
/// Resolve the installed system artwork at runtime; older systems get public fallbacks.
@MainActor
enum AirPodsControlSymbols {
    /// SwiftUI re-evaluates a row's body on every layout pass while the panel is
    /// being measured. Resolving these symbols hits the symbol cache, a palette
    /// configuration and — for the spatial artwork — the Control Center bundle
    /// on disk, so cache the resolved images per name instead of rebuilding them
    /// in `body`. This is what keeps the expand/collapse from stuttering.
    private static var imageCache: [String: NSImage] = [:]
    private static var offImageCache: [String: NSImage] = [:]

    static func offImage(_ name: String, dark: Bool) -> NSImage {
        let key = "\(name)#\(dark ? "dark" : "light")"
        if let cached = offImageCache[key] { return cached }
        let color = dark ? NSColor.white : NSColor.black
        let source = image(name)
        // Stereo artwork puts waves in the primary layer; conversation artwork
        // puts the person there. Explicit palettes keep the person solid in both.
        let dimmed = color.withAlphaComponent(0.35)
        let colors = ["person.spatialaudio.stereo.fill", "person.closed.fill"].contains(name) ? [dimmed, color] : [color, dimmed]
        let result = source.withSymbolConfiguration(.init(paletteColors: colors)) ?? source
        let copy = (result.copy() as? NSImage) ?? result
        copy.isTemplate = false
        offImageCache[key] = copy
        return copy
    }

    static func image(_ name: String) -> NSImage {
        if let cached = imageCache[name] { return cached }
        let resolved = resolveImage(name)
        imageCache[name] = resolved
        return resolved
    }

    private static func resolveImage(_ name: String) -> NSImage {
        if name == "spatialize-stereo-head-tracked",
           let bundle = Bundle(path: "/System/Library/CoreServices/ControlCenter.app"),
           let image = bundle.image(forResource: name)?.copy() as? NSImage {
            image.isTemplate = true
            return image
        }
        if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) { return image }
        let selector = NSSelectorFromString("imageWithPrivateSystemSymbolName:")
        if NSImage.responds(to: selector),
           let image = NSImage.perform(selector, with: name)?.takeUnretainedValue() as? NSImage { return image }
        let fallback: String
        switch name {
        case "spatialize-stereo-head-tracked", "person.spatialaudio.stereo.fill": fallback = "person.fill"
        case "person.open.fill": fallback = "person.and.background.dotted"
        case "person.closed.fill": fallback = "person.crop.circle"
        case "person.and.sparkles.fill": fallback = "person.fill.badge.plus"
        default: fallback = "person.fill"
        }
        return NSImage(systemSymbolName: fallback, accessibilityDescription: nil) ?? NSImage()
    }

    /// Tests and appearance changes can clear the cache; the images themselves
    /// are immutable once configured.
    static func resetCache() {
        imageCache.removeAll()
        offImageCache.removeAll()
    }
}

/// One confirmed value for the current route, owned by SystemStatusStore.
/// No hardware objects, timers, or work survive menu dismissal.
@MainActor
final class AirPodsConversationCache {
    private var route: PanelAudioDeviceID?
    private var value: [AirPodsSystemOption] = []
    private(set) var generation = 0

    func updateRoute(_ route: PanelAudioDeviceID?) {
        guard self.route != route else { return }
        self.route = route
        value = []
        generation += 1
    }

    func options(for route: PanelAudioDeviceID) -> [AirPodsSystemOption] {
        self.route == route ? value : []
    }

    func store(_ options: [AirPodsSystemOption], route: PanelAudioDeviceID, generation: Int) {
        guard self.route == route, self.generation == generation else { return }
        value = options
    }
}

private struct AirPodsConversationCacheKey: EnvironmentKey {
    static let defaultValue: AirPodsConversationCache? = nil
}

extension EnvironmentValues {
    var airPodsConversationCache: AirPodsConversationCache? {
        get { self[AirPodsConversationCacheKey.self] }
        set { self[AirPodsConversationCacheKey.self] = newValue }
    }
}

@MainActor
final class AirPodsSystemControlsModel: ObservableObject {
    @Published private(set) var snapshot = AirPodsSystemSnapshot()
    @Published private(set) var busy = false
    @Published private(set) var errorKey: LocalizationKey?
    private let conversationCache: AirPodsConversationCache?
    private var conversationGeneration: Int = 0
    private let controls: AirPodsSystemControls
    /// Non-nil in the Settings > Bluetooth preview: reads settle to this fixture
    /// and writes mutate the local snapshot, so no hardware or helper is touched.
    private let previewSnapshot: AirPodsSystemSnapshot?
    private var task: Task<Void, Never>?
    private let deviceID: PanelAudioDeviceID
    private let listenerBackend: any BluetoothListeningModePropertyListening
    private let spatialReader: (@MainActor () throws -> [AirPodsSystemOption])?
    private let readSnapshot: Reader?
    private var observation: AirPodsSpatialObservation?
    private var observationGeneration = 0
    private var spatialRevision = 0
    private var spatialWriteGeneration = 0
    private var spatialTask: Task<Void, Never>?
    private var spatialWriteTask: Task<Void, Never>?
    @Published private(set) var spatialWriting = false

    var spatialDisabled: Bool {
        if spatialWriting { return true }
        if case .refresh? = activeChange { return false }
        return busy
    }
    private var spatialDirty = false
    private var activeChange: Change?
    enum Change { case refresh, option(AirPodsSystemControls.Group), adaptive }

    init(deviceID: PanelAudioDeviceID, deviceName: String, snapshot: AirPodsSystemSnapshot = .init(),
         listenerBackend: any BluetoothListeningModePropertyListening = CoreAudioBluetoothListeningModeListenerBackend(),
         spatialReader: (@MainActor () throws -> [AirPodsSystemOption])? = nil,
         readSnapshot: Reader? = nil,
         conversationCache: AirPodsConversationCache? = nil,
         preview: AirPodsSystemSnapshot? = nil) {
        self.conversationCache = conversationCache
        self.conversationGeneration = conversationCache?.generation ?? 0
        self.deviceID = deviceID
        self.listenerBackend = listenerBackend
        self.spatialReader = spatialReader
        self.readSnapshot = readSnapshot
        self.previewSnapshot = preview
        self.snapshot = preview ?? snapshot
        controls = AirPodsSystemControls(target: deviceID, name: deviceName)
        if let conversationCache {
            self.snapshot.conversation = conversationCache.options(for: deviceID)
        }
    }

    private var isPreview: Bool { previewSnapshot != nil }

    /// Preview rows have no live source, so the fixture is the whole state. Only
    /// republish when it actually changes: an unconditional assignment wakes the
    /// panel, which re-measures and resizes while this row is expanding.
    private func publishPreview() {
        guard let previewSnapshot, snapshot != previewSnapshot else { return }
        snapshot = previewSnapshot
    }

    /// `includeAdaptive` is forwarded to the first read. It stays false for every
    /// panel-driven start — passive or expanded — because the panel must never
    /// open the AACP channel on its own (#323); the channel is opened only from
    /// `setAdaptive` when the user drags the strength bar.
    func start(includeAdaptive: Bool = false, read: Reader? = nil) {
        if isPreview {
            // Preview owns no observation and no hardware channel.
            publishPreview()
            return
        }
        guard observation == nil else {
            // Already running (e.g. an inline start). Expanding adds the
            // Adaptive read once; never re-open the channel on every re-appear.
            if includeAdaptive, snapshot.adaptive == nil { refresh(includeAdaptive: true, read: read) }
            return
        }
        if let conversationCache {
            conversationGeneration = conversationCache.generation
            snapshot.conversation = conversationCache.options(for: deviceID)
            snapshot.conversationLoaded = !snapshot.conversation.isEmpty
        }
        observationGeneration += 1
        let token = observationGeneration
        observation = AirPodsSpatialObservation(deviceID: deviceID.id, backend: listenerBackend) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationGeneration == token else { return }
                self.spatialChanged()
            }
        }
        refresh(includeAdaptive: includeAdaptive, read: read)
        spatialChanged()
    }

    private func spatialChanged() {
        spatialDirty = true
        if spatialWriting { return }
        if case .option(.spatial)? = activeChange { return }
        guard spatialTask == nil else { return }
        let token = observationGeneration
        spatialTask = Task { [weak self] in
            await Task.yield() // coalesce notifications from the same HAL update
            guard let self, !Task.isCancelled, self.observationGeneration == token else { return }
            self.spatialTask = nil
            if self.spatialWriting { return }
            if case .option(.spatial)? = self.activeChange { return }
            self.spatialDirty = false
            self.spatialRevision += 1
            let revision = self.spatialRevision
            let writeToken = self.spatialWriteGeneration
            do {
                let options = try self.spatialReader?() ?? self.controls.readSpatial()
                guard self.spatialRevision == revision,
                      self.spatialWriteGeneration == writeToken else { return }
                self.snapshot.spatial = options
                self.snapshot.spatialLoaded = true
            } catch {
                guard self.spatialRevision == revision,
                      self.spatialWriteGeneration == writeToken else { return }
                self.snapshot.spatial = []
                self.snapshot.spatialLoaded = true
                if error as? AirPodsSystemControlError == .routeChanged {
                    self.snapshot = AirPodsSystemSnapshot()
                    self.cacheConversation([])
                    self.errorKey = .airPodsRouteChanged
                    self.stop()
                }
            }
        }
    }

    /// Receives the read scope so a test can assert a passive panel open never
    /// asks for the Adaptive strength value (the AACP-channel-gated read, #323).
    typealias Reader = (_ includeAdaptive: Bool,
                        _ publish: @escaping @MainActor (AirPodsSystemSnapshot) -> Void) async throws -> AirPodsSystemSnapshot

    func refresh(includeAdaptive: Bool = false, read: Reader? = nil) {
        if isPreview {
            publishPreview()
            return
        }
        run(.refresh) {
            let read = read ?? self.readSnapshot
            let revision = self.spatialRevision
            let publish: @MainActor (AirPodsSystemSnapshot) -> Void = { [weak self] snapshot in
                guard !Task.isCancelled else { return }
                guard let self else { return }
                var updated = snapshot
                if !updated.conversationLoaded && !updated.loaded && updated.supportsConversation != false {
                    updated.conversation = self.snapshot.conversation
                    updated.conversationLoaded = self.snapshot.conversationLoaded
                } else {
                    self.cacheConversation(updated.conversation)
                }
                if self.spatialRevision != revision {
                    updated.spatial = self.snapshot.spatial
                    updated.spatialLoaded = self.snapshot.spatialLoaded
                }
                self.snapshot = updated
            }
            let result: AirPodsSystemSnapshot
            if let read { result = try await read(includeAdaptive, publish) }
            else { result = try await self.controls.read(includeAdaptive: includeAdaptive, onUpdate: publish) }
            try Task.checkCancellation()
            publish(result)
        }
    }

    func select(_ title: String, group: AirPodsSystemControls.Group) {
        if isPreview {
            // Preview: move the selection locally; never open a channel or call
            // the helper. The row still shows busy/selected transitions.
            switch group {
            case .conversation:
                snapshot.conversation = selecting(title, in: snapshot.conversation)
                cacheConversation(snapshot.conversation)
            case .spatial:
                snapshot.spatial = selecting(title, in: snapshot.spatial)
            }
            return
        }
        if group == .spatial {
            guard !spatialDisabled else { return }
            let previous = snapshot.spatial
            snapshot.spatial = selecting(title, in: previous)
            writeSpatial(rollback: previous) { try await self.controls.select(title, group: .spatial) }
            return
        }
        run(.option(group)) {
            let options = try await self.controls.select(title, group: group)
            switch group {
            case .conversation:
                self.snapshot.conversation = options
                self.cacheConversation(options)
            case .spatial: self.snapshot.spatial = options
            }
        }
    }

    // Spatial HAL writes are independent of the supplementary Bluetooth read.
    func writeSpatial(rollback: [AirPodsSystemOption]? = nil,
                      _ operation: @escaping @MainActor () async throws -> [AirPodsSystemOption]) {
        guard !spatialDisabled else { return }
        spatialWriting = true
        errorKey = nil
        spatialRevision += 1
        spatialWriteGeneration += 1
        let token = spatialWriteGeneration
        spatialWriteTask = Task { [weak self] in
            guard let self else { return }
            do {
                let options = try await operation()
                try Task.checkCancellation()
                guard spatialWriteGeneration == token else { return }
                spatialRevision += 1
                snapshot.spatial = options
                spatialDirty = false
            } catch {
                guard !Task.isCancelled, spatialWriteGeneration == token else { return }
                snapshot.spatial = rollback ?? snapshot.spatial
                if error as? AirPodsSystemControlError == .routeChanged {
                    snapshot = AirPodsSystemSnapshot()
                    cacheConversation([])
                    errorKey = .airPodsRouteChanged
                    stop()
                    return
                }
                if error as? AirPodsSystemControlError == .unavailable {
                    errorKey = .airPodsUnavailable
                } else {
                    errorKey = .airPodsUnconfirmed
                }
                // A failed write says nothing about the mode now in effect.
                // Re-read it after the rollback so the group shows reality,
                // not just the mode the user had before the tap.
                spatialDirty = true
            }
            guard !Task.isCancelled, spatialWriteGeneration == token else { return }
            snapshot.spatialLoaded = true
            spatialWriting = false
            spatialWriteTask = nil
            if spatialDirty, observation != nil { spatialChanged() }
        }
    }

    func setAdaptive(_ value: Int) {
        if isPreview {
            snapshot.adaptive = value
            return
        }
        run(.adaptive) { self.snapshot.adaptive = try await self.controls.setAdaptive(value) }
    }

    private func selecting(_ title: String, in options: [AirPodsSystemOption]) -> [AirPodsSystemOption] {
        options.map { option in
            AirPodsSystemOption(
                title: option.title,
                selected: option.title == title,
                mode: option.mode,
                symbol: option.symbol,
                dimWaves: option.dimWaves
            )
        }
    }

    private func cacheConversation(_ options: [AirPodsSystemOption]) {
        conversationCache?.store(options, route: deviceID, generation: conversationGeneration)
    }

    func stop() {
        observationGeneration += 1
        spatialWriteGeneration += 1
        observation = nil
        spatialWriteTask?.cancel()
        spatialWriteTask = nil
        spatialWriting = false
        spatialTask?.cancel()
        spatialTask = nil
        spatialDirty = false
        activeChange = nil
        task?.cancel()
        task = nil
        controls.stop()
        busy = false
    }

    func run(_ change: Change, _ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy, !spatialWriting else { return }
        busy = true
        activeChange = change
        errorKey = nil
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await operation()
            } catch is CancellationError {
                guard !Task.isCancelled else { return }
                snapshot = AirPodsSystemSnapshot(loaded: true)
                cacheConversation([])
                errorKey = .airPodsUnavailable
            } catch {
                guard !Task.isCancelled else { return }
                if case .refresh = change { cacheConversation([]) }
                if case .option(.conversation) = change { cacheConversation([]) }
                // Never leave a failed write displaying an earlier confirmed value
                // as if it were current; Refresh obtains a fresh system snapshot.
                switch change {
                case .refresh: snapshot = AirPodsSystemSnapshot(loaded: true)
                case .adaptive: snapshot.adaptive = nil
                case .option(.conversation): snapshot.conversation = []
                case .option(.spatial): snapshot.spatial = []
                }
                if let error = error as? AirPodsSystemControlError, error == .routeChanged {
                    snapshot = AirPodsSystemSnapshot()
                    cacheConversation([])
                }
                switch error as? AirPodsSystemControlError {
                case .routeChanged: errorKey = .airPodsRouteChanged
                case .unconfirmed: errorKey = .airPodsUnconfirmed
                default: errorKey = .airPodsUnavailable
                }
            }
            guard !Task.isCancelled else { return }
            busy = false
            task = nil
            activeChange = nil
            if spatialDirty, observation != nil { spatialChanged() }
        }
    }
}

/// The output row owns this model while its disclosure is open.
/// Operations are bounded; collapsing the disclosure explicitly cancels them.
struct AirPodsSystemControlsView: View {
    @Environment(\.statusPanelBoldTextEnabled) private var panelBoldText
    @ObservedObject var model: AirPodsSystemControlsModel
    var listeningMode: BluetoothListeningModePresentation? = nil
    var onSelectListeningMode: (BluetoothListeningMode) -> Void = { _ in }
    @EnvironmentObject private var localization: Localization
    @Environment(\.colorScheme) private var colorScheme
    @State private var adaptiveDraft: Double = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let listeningMode, listeningMode.isControllable {
                Divider()
                heading(.bluetoothListeningModeGroup)
                ForEach([BluetoothListeningMode.off, .transparency, .adaptive, .noiseCancellation]
                    .filter { listeningMode.availableModes.contains($0) }, id: \.self) { mode in
                    option(localization.string(mode.titleKey), symbol: symbol(mode), selected: listeningMode.selectedMode == mode, dimWaves: mode == .off) {
                        onSelectListeningMode(mode)
                    }.disabled(listeningMode.isChanging)
                    if mode == .adaptive, listeningMode.selectedMode == mode { adaptiveControl }
                }
                if listeningMode.isChanging { ProgressView().controlSize(.mini) }
                if listeningMode.isFailed {
                    Text(localization.string(.bluetoothListeningModeChangeFailed)).font(.caption)
                }
            }
            if model.snapshot.supportsSpatial != false {
                Divider()
                heading(.airPodsSpatial)
                options(model.snapshot.spatial, group: .spatial, symbol: "person.spatialaudio.stereo.fill")
            }
            if model.snapshot.supportsConversation != false {
                Divider()
                heading(.airPodsConversation)
                options(model.snapshot.conversation, group: .conversation, symbol: "person.wave.2.fill")
            }
            if model.busy || model.spatialWriting {
                ProgressView().controlSize(.mini)
            }
            if let key = model.errorKey {
                Divider()
                Button { model.refresh() } label: {
                    Label(localization.string(.airPodsRetry), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.panelHover)
                .disabled(model.busy || model.spatialWriting)
                .font(.caption)
                Text(localization.string(key))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

        }
        .padding(.vertical, 4)
        .onDisappear { model.stop() }
    }

    private func heading(_ key: LocalizationKey) -> some View {
        Text(localization.string(key)).font(.callout.weight(panelBoldText ? .semibold : .regular))
            .padding(.top, 6)
            .padding(.bottom, 4)
    }

    @ViewBuilder private var adaptiveControl: some View {
        if let value = model.snapshot.adaptive {
            VStack(alignment: .trailing, spacing: 4) {
                AirPodsStrengthSlider(
                    value: $adaptiveDraft,
                    accessibilityLabel: localization.string(.airPodsAdaptive),
                    isEnabled: !(model.busy || model.spatialWriting)
                )
                .onAppear { adaptiveDraft = Double(value) }
                .onChange(of: value) { adaptiveDraft = Double($0) }
                .help(localization.string(.airPodsLessNoise) + " – " + localization.string(.airPodsMoreNoise))
                if Int(adaptiveDraft) != value {
                    Button(localization.string(.airPodsApply)) { model.setAdaptive(Int(adaptiveDraft)) }
                        .disabled(model.busy || model.spatialWriting)
                        .controlSize(.small)
                }
            }
            .padding(.leading, 30)
        } else if !model.snapshot.loaded {
            loadingIndicator.padding(.leading, 30)
        } else {
            Text(localization.string(.airPodsAdaptiveUnavailable))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 30)
        }
    }

    private func options(_ values: [AirPodsSystemOption], group: AirPodsSystemControls.Group,
                         symbol: String) -> some View {
        let loaded = group == .spatial
            ? model.snapshot.spatialLoaded
            : model.snapshot.conversationLoaded
        return VStack(alignment: .leading, spacing: 0) {
            if !loaded, values.isEmpty {
                // Reserve the final row count while loading so progressive
                // publishes only swap content instead of growing the panel and
                // shrinking it again. The plan's synthetic preview defines the
                // expected shape of each section.
                loadingPlaceholderRows(Self.expectedOptionCount(group))
            } else if values.isEmpty {
                option(localization.string(.airPodsNotAvailable), symbol: symbol, selected: false) {}
                    .disabled(true)
            } else {
                ForEach(values) { value in
                    option(value.title, symbol: value.symbol ?? symbol, selected: value.selected, dimWaves: value.dimWaves) {
                        if !value.selected { model.select(value.title, group: group) }
                    }.disabled(group == .spatial ? model.spatialDisabled : (model.busy || model.spatialWriting))
                }
            }
        }
    }

    /// The number of option rows each section settles on for a supported model.
    /// Matches `ListeningModePreview.systemControlSnapshot`.
    static func expectedOptionCount(_ group: AirPodsSystemControls.Group) -> Int {
        group == .spatial ? 3 : 2
    }

    /// Skeleton rows that occupy the same height as the real option rows while
    /// the async read is in flight, so loading only replaces content. They are
    /// visually a placeholder, never a blank pretend feature.
    private func loadingPlaceholderRows(_ count: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<max(count, 1), id: \.self) { _ in
                HStack(spacing: 8) {
                    Color.clear.frame(width: 16)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.12))
                        .frame(width: 20, height: 20)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.12))
                        .frame(maxWidth: 120)
                        .frame(height: 10)
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .font(.body)
                .padding(.vertical, 2)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(localization.string(.batteryDetailsLoading))
    }

    private var loadingIndicator: some View {
        ProgressView().controlSize(.small)
            .accessibilityLabel(localization.string(.batteryDetailsLoading))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }

    private func option(_ title: String, symbol: String, selected: Bool, dimWaves: Bool = false,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.body.weight(.semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                    .opacity(selected ? 1 : 0).frame(width: 16)
                    .accessibilityHidden(true)
                Image(nsImage: dimWaves ? AirPodsControlSymbols.offImage(symbol, dark: colorScheme == .dark) : AirPodsControlSymbols.image(symbol))
                    .renderingMode(dimWaves ? .original : .template).resizable().scaledToFit()
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color.black)
                    .frame(width: 20, height: 20).accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.body)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.panelHover)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func symbol(_ mode: BluetoothListeningMode) -> String {
        switch mode {
        case .transparency: return "person.open.fill"
        case .adaptive: return "person.and.sparkles.fill"
        case .noiseCancellation: return "person.closed.fill"
        case .off: return "person.closed.fill"
        }
    }
}

/// A compact Adaptive Audio strength bar shown under the listening-mode row
/// whenever the Adaptive mode is selected. It never reads the device itself:
/// the model owns the write and the read-back, and nothing is written until the
/// user lets go of the thumb.
struct AirPodsAdaptiveBar: View {
    @ObservedObject var model: AirPodsSystemControlsModel
    @EnvironmentObject private var localization: Localization
    @State private var draft: Double = 50

    /// `alignsWithDisclosure`: the row ends with the listening-mode row's
    /// chevron, so the bar keeps that space free.
    var alignsWithDisclosure = false

    var body: some View {
        AirPodsStrengthSlider(
            value: $draft,
            accessibilityLabel: localization.string(.airPodsAdaptive),
            isEnabled: !(model.busy || model.spatialWriting),
            reservesDisclosureSpace: alignsWithDisclosure
        ) { target in
            // This is the one place the AACP channel is opened: only a user's
            // own adjustment, never a passive panel open or an expansion.
            model.setAdaptive(Int(target))
        }
        .onAppear { if let value = model.snapshot.adaptive { draft = Double(value) } }
        .onChange(of: model.snapshot.adaptive) { value in
            if let value { draft = Double(value) }
        }
        .help(localization.string(.airPodsLessNoise) + " – " + localization.string(.airPodsMoreNoise))
    }
}

/// The Adaptive Audio strength control, drawn with the panel's own slider so it
/// belongs with the volume and microphone rows: a leading glyph, a slim track,
/// and the strength as a percentage.
///
/// The strength moves in steps of 10%, like the Control Center bar it stands in
/// for. It is handed to `onCommit` once, when the gesture ends and the thumb
/// has settled on a step different from the current one; nothing is written
/// while the thumb is dragged.
struct AirPodsStrengthSlider: View {
    /// Strength in percent. A multiple of `step` whenever no gesture is active.
    @Binding var value: Double
    let accessibilityLabel: String
    var isEnabled: Bool = true
    /// Keeps the trailing space the listening-mode row's chevron occupies, so
    /// the percentage ends where the capsules end.
    var reservesDisclosureSpace = false
    var onCommit: (Double) -> Void = { _ in }

    static let step: Double = 10

    /// Where the thumb is while a gesture is active; `nil` otherwise.
    @State private var dragged: Double?

    private var shown: Double { dragged ?? value }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(nsImage: AirPodsControlSymbols.image("person.and.sparkles.fill"))
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 15, height: 15)
                .frame(width: PanelSummaryActionMetrics.leadingGlyphSlot)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            PanelLevelSlider(
                value: Binding(
                    get: { shown / 100 },
                    set: { dragged = $0 * 100 }
                ),
                isEnabled: isEnabled,
                accessibilityLabel: accessibilityLabel,
                accessibilityValue: "\(Int(value))%",
                onEditingChanged: { editing in
                    if editing {
                        dragged = value
                        return
                    }
                    // The slider reports where the thumb was let go just before
                    // the gesture ends, so the drag position is final here.
                    guard let dragged else { return }
                    self.dragged = nil
                    let settled = Self.stepped(dragged)
                    guard settled != value else { return }
                    value = settled
                    onCommit(settled)
                },
                height: PanelLevelSliderMetrics.compactSlotHeight,
                barHeight: PanelLevelSliderMetrics.compactBarHeight
            )
            Text("\(Int(Self.stepped(shown)))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 34, alignment: .trailing)
                .accessibilityHidden(true)
            if reservesDisclosureSpace {
                Color.clear.frame(width: 24, height: 1)
            }
        }
    }

    /// The step a strength in percent settles on, within 0...100.
    static func stepped(_ percent: Double) -> Double {
        guard percent.isFinite else { return 0 }
        return min(100, max(0, (percent / step).rounded() * step))
    }
}
