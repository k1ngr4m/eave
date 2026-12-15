/*
 * Atoll (DynamicIsland)
 * Copyright (C) 2024-2026 Atoll Contributors
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program. If not, see <https://www.gnu.org/licenses/>.
 */

import AppKit
import AudioToolbox
import Combine
import CoreAudio
import Defaults
import Foundation
import os.log

private let perAppVolumeLog = OSLog(subsystem: "com.eave.app", category: "PerAppVolume")

/// One app that CoreAudio knows how to play audio for.
struct AudioApp: Identifiable, Equatable {
    static let otherSystemAudioBundleID = "com.eave.audio.other-system"

    let bundleIdentifier: String
    let name: String
    let isPlaying: Bool
    let processObjectIDs: [AudioObjectID]

    var id: String { bundleIdentifier }
    var isOtherSystemAudio: Bool { bundleIdentifier == Self.otherSystemAudioBundleID }
}

/// Independent volume and mute for each app that is playing audio.
///
/// A tap is only created for an app whose level actually differs from the
/// system default. Apps left at 100% and unmuted keep their normal, untouched
/// path to the output device -- Eave does not insert itself into the audio of
/// every app on the Mac just to show it in a list.
@MainActor
final class PerAppVolumeManager: ObservableObject {
    static let shared = PerAppVolumeManager()

    /// Apps CoreAudio currently has an audio process for, newest state first
    /// refreshed by `refreshApps()`.
    @Published private(set) var apps: [AudioApp] = []

    /// Set when a tap could not be created because macOS refused the request,
    /// which in practice means audio-recording permission has not been granted.
    @Published private(set) var isPermissionBlocked = false

    /// Bumped whenever every stored level is cleared at once. Rows seed their
    /// slider on appear rather than on every rebuild, so that they do not fight
    /// a drag in progress -- which means a reset needs its own signal to tell
    /// them the value underneath them has changed.
    @Published private(set) var resetRevision = 0

    private var taps: [String: AppVolumeTap] = [:]
    /// Apps whose slider crossed 100% while already tapped and playing. Keeping
    /// their tap alive avoids an audible dropout while dragging through 100%;
    /// explicit reset or stopping playback returns them to direct output.
    private var retainedNeutralTaps: Set<String> = []
    private var processListListener: AudioObjectPropertyListenerBlock?
    private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    private var pollTimer: Timer?
    private var pollInterval: TimeInterval?
    private var trackers = 0
    private var featureCancellable: AnyCancellable?

    private init() {
        featureCancellable = Defaults.publisher(.enablePerAppVolume, options: [])
            .sink { [weak self] change in
                Task { @MainActor in
                    guard let self else { return }
                    if change.newValue {
                        self.syncTaps()
                    } else {
                        // Leaving taps up with the feature switched off would
                        // keep apps muted with no UI left to unmute them.
                        self.tearDownAllTaps()
                    }
                }
            }
    }

    // MARK: - Stored levels

    func volume(for bundleIdentifier: String) -> Double {
        Defaults[.perAppVolumeLevels][bundleIdentifier] ?? 1.0
    }

    func setVolume(_ volume: Double, for bundleIdentifier: String) {
        let clamped = Self.clampedVolume(volume)
        var levels = Defaults[.perAppVolumeLevels]

        if Self.isUnityVolume(clamped) {
            levels.removeValue(forKey: bundleIdentifier)
            if let existing = taps[bundleIdentifier], existing.hasHeardAudio {
                retainedNeutralTaps.insert(bundleIdentifier)
            }
        } else {
            levels[bundleIdentifier] = clamped
            retainedNeutralTaps.remove(bundleIdentifier)
        }
        Defaults[.perAppVolumeLevels] = levels

        applyLevel(for: bundleIdentifier)
    }

    func isMuted(for bundleIdentifier: String) -> Bool {
        Defaults[.perAppVolumeMuted].contains(bundleIdentifier)
    }

    func setMuted(_ muted: Bool, for bundleIdentifier: String) {
        var mutedApps = Defaults[.perAppVolumeMuted]

        if muted {
            mutedApps.insert(bundleIdentifier)
        } else {
            mutedApps.remove(bundleIdentifier)
        }
        Defaults[.perAppVolumeMuted] = mutedApps

        applyLevel(for: bundleIdentifier)
    }

    /// Returns an app to the system default and drops its tap.
    func reset(_ bundleIdentifier: String) {
        retainedNeutralTaps.remove(bundleIdentifier)
        var levels = Defaults[.perAppVolumeLevels]
        levels.removeValue(forKey: bundleIdentifier)
        Defaults[.perAppVolumeLevels] = levels

        var mutedApps = Defaults[.perAppVolumeMuted]
        mutedApps.remove(bundleIdentifier)
        Defaults[.perAppVolumeMuted] = mutedApps

        applyLevel(for: bundleIdentifier)
    }

    func resetAll() {
        retainedNeutralTaps.removeAll()
        Defaults[.perAppVolumeLevels] = [:]
        Defaults[.perAppVolumeMuted] = []
        tearDownAllTaps()
        resetRevision += 1
        rescheduleReconciliation()
    }

    /// Whether the app has been moved off the system default at all.
    func hasAdjustment(for bundleIdentifier: String) -> Bool {
        Self.needsTap(volume: volume(for: bundleIdentifier), isMuted: isMuted(for: bundleIdentifier))
    }

    // MARK: - Tracking lifecycle

    /// Reference counted so several views can ask for a live app list without
    /// one of them switching polling off while another still needs it.
    func startTracking() {
        trackers += 1
        guard trackers == 1 else { return }

        installListeners()
        refreshApps()
        syncTaps()
        rescheduleReconciliation()
    }

    func stopTracking() {
        trackers = max(0, trackers - 1)
        guard trackers == 0 else { return }

        removeListeners()
        // Taps outlive tracking on purpose: a level the user set should keep
        // applying after the popover closes. Reconciliation therefore has to
        // outlive it too. A tap is bound to the process object IDs it was
        // built with, and only a refresh notices that an app has been replaced
        // by a new process -- so without this, an adjusted app that quits and
        // comes back while the popover is shut returns at full volume, with a
        // tap still holding the setting for a process that no longer exists.
        rescheduleReconciliation()
    }

    /// Runs the refresh timer at the cadence the current situation needs, and
    /// not at all when nothing is watching and no tap is attached.
    private func rescheduleReconciliation() {
        // A visible list should feel live; keeping existing taps bound to
        // their apps does not need anything like that rate.
        let interval: TimeInterval? = trackers > 0 ? 1.5 : (taps.isEmpty ? nil : 5)
        // Called from `syncTaps`, so on every refresh -- leave a timer that is
        // already running at the right rate alone rather than restarting it.
        guard interval != pollInterval else { return }

        pollTimer?.invalidate()
        pollTimer = nil
        pollInterval = interval
        guard let interval else { return }

        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshApps() }
        }
    }

    // MARK: - App list

    func refreshApps() {
        guard Defaults[.enablePerAppVolume] else {
            if !apps.isEmpty { apps = [] }
            return
        }

        let runningApplications = NSWorkspace.shared.runningApplications
        let runningIdentifiers = Set(runningApplications.compactMap(\.bundleIdentifier))
        let regularAppIdentifiers = Set(
            runningApplications
                .filter { $0.activationPolicy == .regular }
                .compactMap(\.bundleIdentifier)
        )
        var nameByIdentifier: [String: String] = [:]
        for application in runningApplications {
            if let identifier = application.bundleIdentifier, let name = application.localizedName {
                nameByIdentifier[identifier] = name
            }
        }

        var processesByIdentifier: [String: [AudioObjectID]] = [:]
        var playingIdentifiers: Set<String> = []
        var otherSystemProcesses: [AudioObjectID] = []
        var otherSystemPlaying = false

        let ownPID = ProcessInfo.processInfo.processIdentifier
        for processObject in AudioProcessQuery.processObjectIDs() {
            if AudioProcessQuery.pid(for: processObject) == ownPID { continue }
            let rawIdentifier = AudioProcessQuery.bundleIdentifier(for: processObject)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let isRunning = AudioProcessQuery.isRunningOutput(processObject)

            if rawIdentifier == Bundle.main.bundleIdentifier { continue }
            if Self.isExcludedSystemAudioProcess(rawIdentifier) { continue }

            let canonical = rawIdentifier.isEmpty
                ? ""
                : Self.canonicalBundleIdentifier(rawIdentifier, among: runningIdentifiers)

            let belongsToRegularApp = !canonical.isEmpty
                && (regularAppIdentifiers.contains(canonical) || runningIdentifiers.contains(canonical))

            if belongsToRegularApp {
                processesByIdentifier[canonical, default: []].append(processObject)
                if isRunning {
                    playingIdentifiers.insert(canonical)
                }
            } else if isRunning || hasAdjustment(for: AudioApp.otherSystemAudioBundleID) {
                // Processes with no regular-app owner (such as iOS Simulator or CLI players)
                // roll into one controllable "Other / System Audio" group (#4421).
                otherSystemProcesses.append(processObject)
                if isRunning {
                    otherSystemPlaying = true
                }
            }
        }

        var refreshed = processesByIdentifier.map { identifier, processObjects in
            AudioApp(
                bundleIdentifier: identifier,
                name: nameByIdentifier[identifier] ?? Self.fallbackName(for: identifier),
                isPlaying: playingIdentifiers.contains(identifier),
                processObjectIDs: processObjects.sorted()
            )
        }

        if !otherSystemProcesses.isEmpty {
            refreshed.append(
                AudioApp(
                    bundleIdentifier: AudioApp.otherSystemAudioBundleID,
                    name: String(localized: "Other / System Audio"),
                    isPlaying: otherSystemPlaying,
                    processObjectIDs: otherSystemProcesses.sorted()
                )
            )
        }

        let sorted = Self.sorted(refreshed, adjusted: { [weak self] in self?.hasAdjustment(for: $0) ?? false })
        if sorted != apps {
            apps = sorted
        }

        syncTaps()
    }

    // MARK: - Taps

    private func applyLevel(for bundleIdentifier: String) {
        if let tap = taps[bundleIdentifier] {
            tap.gain = Self.effectiveGain(
                volume: volume(for: bundleIdentifier),
                isMuted: isMuted(for: bundleIdentifier)
            )
        }
        syncTaps()
    }

    /// Brings the set of live taps in line with the stored levels and the apps
    /// that are currently playing.
    private func syncTaps() {
        guard Defaults[.enablePerAppVolume] else {
            tearDownAllTaps()
            return
        }

        guard let deviceID = AudioProcessQuery.defaultOutputDeviceID(),
              let deviceUID = AudioProcessQuery.deviceUID(deviceID) else {
            tearDownAllTaps()
            return
        }

        let appsByIdentifier = Dictionary(
            uniqueKeysWithValues: apps.map { ($0.bundleIdentifier, $0) }
        )

        // Drop taps that are no longer wanted, whose app has gone away, or
        // whose process set or output device has changed underneath them.
        for (identifier, tap) in taps {
            let app = appsByIdentifier[identifier]
            let isRetainedNeutral = retainedNeutralTaps.contains(identifier)
                && (app?.isPlaying == true)
                && tap.hasHeardAudio
            if !isRetainedNeutral {
                retainedNeutralTaps.remove(identifier)
            }
            let stillWanted = hasAdjustment(for: identifier) || isRetainedNeutral
            let processObjects = app?.processObjectIDs
            let unchanged = tap.processObjectIDs == processObjects && tap.outputDeviceUID == deviceUID

            if !stillWanted || processObjects == nil || !unchanged {
                tap.invalidate()
                taps.removeValue(forKey: identifier)
                retainedNeutralTaps.remove(identifier)
            }
        }

        for app in apps {
            let identifier = app.bundleIdentifier
            guard hasAdjustment(for: identifier), taps[identifier] == nil, !app.processObjectIDs.isEmpty else {
                continue
            }

            do {
                let tap = try AppVolumeTap(
                    bundleIdentifier: identifier,
                    processObjectIDs: app.processObjectIDs,
                    outputDeviceUID: deviceUID
                )
                tap.gain = Self.effectiveGain(volume: volume(for: identifier), isMuted: isMuted(for: identifier))
                try tap.activate()
                taps[identifier] = tap
                isPermissionBlocked = false
            } catch {
                os_log(.error, log: perAppVolumeLog, "Could not tap %{public}@: %{public}@",
                       identifier, String(describing: error))
                // A refused tap is almost always the audio-recording prompt not
                // having been accepted, so surface it rather than silently
                // leaving the slider with no effect.
                isPermissionBlocked = true
            }
        }

        // The set of taps just changed, and it is what decides whether
        // reconciliation still needs to run once nothing is watching.
        rescheduleReconciliation()
    }

    private func tearDownAllTaps() {
        retainedNeutralTaps.removeAll()
        for tap in taps.values {
            tap.invalidate()
        }
        taps.removeAll()
    }

    // MARK: - Listeners

    private func installListeners() {
        guard processListListener == nil else { return }

        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        var processListAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let processListBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refreshApps() }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &processListAddress, .main, processListBlock) == noErr {
            processListListener = processListBlock
        }

        var defaultDeviceAddress = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let defaultDeviceBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in
                // Every aggregate is built around a specific output device, so
                // switching output has to rebuild them all.
                self?.tearDownAllTaps()
                self?.syncTaps()
            }
        }
        if AudioObjectAddPropertyListenerBlock(systemObject, &defaultDeviceAddress, .main, defaultDeviceBlock) == noErr {
            defaultDeviceListener = defaultDeviceBlock
        }
    }

    private func removeListeners() {
        let systemObject = AudioObjectID(kAudioObjectSystemObject)

        if let processListListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyProcessObjectList,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, .main, processListListener)
            self.processListListener = nil
        }

        if let defaultDeviceListener {
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemObject, &address, .main, defaultDeviceListener)
            self.defaultDeviceListener = nil
        }
    }

    // MARK: - Pure helpers

    nonisolated static let maximumVolume: Double = 2.0
    nonisolated static let unityTolerance: Double = 0.005

    nonisolated static func clampedVolume(_ volume: Double) -> Double {
        guard volume.isFinite else { return 1.0 }
        return min(max(volume, 0), maximumVolume)
    }

    nonisolated static func isUnityVolume(_ volume: Double) -> Bool {
        abs(clampedVolume(volume) - 1.0) < unityTolerance
    }

    /// Quadratic loudness curve (Vorssaint #4440): 0.5 -> -12 dB (0.25x),
    /// 1.0 -> unity (1.0x), 2.0 -> +12 dB (4.0x, peak-limited by BoostLimiter).
    nonisolated static func effectiveGain(volume: Double, isMuted: Bool) -> Float {
        guard !isMuted else { return 0 }
        let level = clampedVolume(volume)
        if isUnityVolume(level) { return 1.0 }
        return Float(level * level)
    }

    /// Whether this app needs a tap at all. An app at 100% and unmuted
    /// is left alone unless already held through a drag.
    nonisolated static func needsTap(volume: Double, isMuted: Bool) -> Bool {
        isMuted || !isUnityVolume(volume)
    }

    nonisolated static func percentLabel(_ volume: Double) -> String {
        let clamped = clampedVolume(volume)
        let rounded = Int((clamped * 100).rounded())
        if rounded == 100, !isUnityVolume(clamped) {
            return clamped < 1.0 ? "99%" : "101%"
        }
        return "\(rounded)%"
    }

    nonisolated static func isExcludedSystemAudioProcess(_ identifier: String) -> Bool {
        let lower = identifier.lowercased()
        return lower == "coreaudiod"
            || lower == "com.apple.audio.coreaudiod"
            || lower == "com.apple.systemuiserver"
    }

    /// Rolls a helper process up to the app the user actually recognises.
    ///
    /// CoreAudio reports browser and player helpers under their own bundle IDs
    /// -- `com.tidal.desktop.player`, `com.google.Chrome.helper` -- which would
    /// otherwise show up as separate, unrecognisable rows next to the real app.
    nonisolated static func canonicalBundleIdentifier(
        _ identifier: String,
        among runningIdentifiers: Set<String>
    ) -> String {
        if runningIdentifiers.contains(identifier) { return identifier }

        // Longest matching ancestor wins, so `com.foo.bar.helper` prefers
        // `com.foo.bar` over `com.foo` when both are running.
        var components = identifier.split(separator: ".").map(String.init)
        var best: String?

        while components.count > 1 {
            components.removeLast()
            let candidate = components.joined(separator: ".")
            if runningIdentifiers.contains(candidate) {
                best = candidate
                break
            }
        }

        return best ?? identifier
    }

    /// Playing apps first, then apps the user has already adjusted, then the
    /// rest alphabetically -- so the row someone opened the popover to reach is
    /// at the top.
    nonisolated static func sorted(_ apps: [AudioApp], adjusted: (String) -> Bool) -> [AudioApp] {
        apps.sorted { lhs, rhs in
            if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }

            let lhsAdjusted = adjusted(lhs.bundleIdentifier)
            let rhsAdjusted = adjusted(rhs.bundleIdentifier)
            if lhsAdjusted != rhsAdjusted { return lhsAdjusted }

            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Last resort label for an app that is not in `runningApplications`.
    nonisolated static func fallbackName(for identifier: String) -> String {
        identifier.split(separator: ".").last.map(String.init) ?? identifier
    }
}
