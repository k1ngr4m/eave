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

import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import os.log

private let volumeTapLog = OSLog(subsystem: "com.eave.app", category: "PerAppVolume")

/// Re-routes one app's audio through Eave so its level can be changed
/// independently of the system volume.
///
/// The mechanism is the one macOS gives us for this: a process tap with
/// `mutedWhenTapped` silences the app's own path to the device, and a private
/// *stacked* aggregate device -- the tap plus the real output device -- gives
/// us an IO callback where we scale the samples and write them back out. The
/// app is therefore never audible except through this callback, which is why
/// the tap has to be torn down carefully rather than just abandoned.
final class AppVolumeTap {
    let bundleIdentifier: String
    let processObjectIDs: [AudioObjectID]
    let outputDeviceUID: String

    /// Linear gain, 0...4 (where 1.0 = 100%, 4.0 = +12 dB at 200% slider).
    /// Read on the realtime thread, written from the main thread.
    nonisolated(unsafe) var gain: Float = 1.0

    /// Gain actually applied to the last sample of the previous buffer.
    nonisolated(unsafe) private var appliedGain: Float = 1.0

    /// Peak limiter keeping boosted (>100%) audio inside full scale without clipping.
    /// Pre-allocated before the realtime callback starts; idle fast-path skips
    /// per-frame envelope work when the gain is at or below unity.
    private let lookaheadLimiter = BoostLookaheadBufferListLimiter(channelCapacity: 16)
    nonisolated(unsafe) private var fallbackLimiter = BoostBufferListLimiter()
    nonisolated(unsafe) private var limiterRelease: Float = BoostLimiter.release(sampleRate: 48_000)

    /// Set by the realtime callback once a non-silent buffer is observed.
    nonisolated(unsafe) var hasHeardAudio: Bool = false

    private var tapID: AudioObjectID = kAudioObjectUnknown
    private var aggregateDeviceID: AudioObjectID = kAudioObjectUnknown
    private var ioProcID: AudioDeviceIOProcID?
    private var isInvalidated = false
    private var isRunning = false
    private var aliveListener: AudioObjectPropertyListenerBlock?

    init(bundleIdentifier: String, processObjectIDs: [AudioObjectID], outputDeviceUID: String) throws {
        self.bundleIdentifier = bundleIdentifier
        self.processObjectIDs = processObjectIDs
        self.outputDeviceUID = outputDeviceUID

        let description = CATapDescription(stereoMixdownOfProcesses: processObjectIDs)
        description.uuid = UUID()
        description.muteBehavior = .mutedWhenTapped
        description.isPrivate = true
        description.name = "Eave volume tap for \(bundleIdentifier)"

        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr else {
            throw AppVolumeTapError.tapCreationFailed(status)
        }

        let aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Eave-\(bundleIdentifier)",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceClockDeviceKey: outputDeviceUID,
            // Private keeps it out of Sound settings; stacked is what makes the
            // aggregate render to the real device rather than just capture.
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: true,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputDeviceUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: false,
                kAudioSubTapUIDKey: description.uuid.uuidString
            ]]
        ]

        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateDeviceID)
        guard status == noErr else {
            // The tap is already live at this point and would keep the app
            // muted with nothing rendering it, so tear down before throwing.
            invalidate()
            throw AppVolumeTapError.aggregateCreationFailed(status)
        }
    }

    deinit {
        invalidate()
    }

    /// Creates the IO callback and starts it once the aggregate is usable.
    ///
    /// The aggregate is not necessarily ready the instant it is created -- it
    /// has to bring its sub-devices up first, and starting the IOProc before
    /// then yields silent buffers. Because the tap has *already* muted the app
    /// at source by this point, that silence is not harmless: it is the app
    /// dropping out entirely until something restarts it.
    ///
    /// So the start hangs off a `kAudioDevicePropertyDeviceIsAlive` listener
    /// and happens on the transition, rather than blocking to wait for it. In
    /// the common case the device is alive already and this costs one extra
    /// property read.
    func activate() throws {
        let queue = DispatchQueue(label: "com.eave.pervolume.\(bundleIdentifier)", qos: .userInteractive)

        let status = AudioDeviceCreateIOProcIDWithBlock(&ioProcID, aggregateDeviceID, queue) {
            [weak self] _, inputData, _, outputData, _ in
            self?.render(inputData, outputData)
        }
        guard status == noErr, let ioProcID else {
            invalidate()
            throw AppVolumeTapError.ioProcCreationFailed(status)
        }

        if Self.isAlive(aggregateDeviceID) {
            try start(ioProcID)
        } else {
            observeAliveTransition()
        }
    }

    private func start(_ ioProcID: AudioDeviceIOProcID) throws {
        limiterRelease = BoostLimiter.release(sampleRate: Self.nominalSampleRate(aggregateDeviceID))
        let status = AudioDeviceStart(aggregateDeviceID, ioProcID)
        guard status == noErr else {
            invalidate()
            throw AppVolumeTapError.deviceStartFailed(status)
        }
        isRunning = true
    }

    private static func nominalSampleRate(_ deviceID: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyNominalSampleRate,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var rate: Float64 = 48_000
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &rate) == noErr,
              rate.isFinite, rate >= 8_000 else {
            return 48_000
        }
        return rate
    }

    private static var isAliveAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func isAlive(_ deviceID: AudioObjectID) -> Bool {
        guard deviceID != kAudioObjectUnknown else { return false }
        var address = isAliveAddress
        var isAlive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &isAlive)
        return status == noErr && isAlive == 1
    }

    /// Listens on the main queue so the callback shares a serial context with
    /// the manager that owns this tap -- no lock is needed around `ioProcID`
    /// and `isRunning`, which are only ever touched from there.
    private func observeAliveTransition() {
        var address = Self.isAliveAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self, !self.isInvalidated, !self.isRunning,
                  let ioProcID = self.ioProcID,
                  Self.isAlive(self.aggregateDeviceID) else { return }
            do {
                try self.start(ioProcID)
            } catch {
                os_log(.error, log: volumeTapLog, "Could not start %{public}@ once alive: %{public}@",
                       self.bundleIdentifier, String(describing: error))
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(aggregateDeviceID, &address, DispatchQueue.main, listener)
        guard status == noErr else {
            // Without the listener nothing else will start the IOProc, so fall
            // back to starting now: silent buffers are recoverable on the next
            // reconciliation, a permanently stopped tap is not.
            os_log(.error, log: volumeTapLog, "Could not observe readiness for %{public}@ (%d)",
                   bundleIdentifier, status)
            if let ioProcID { try? start(ioProcID) }
            return
        }
        aliveListener = listener
    }

    /// Stops rendering and destroys the tap, unmuting the app's own path.
    ///
    /// Safe to call more than once, and called from `deinit`, so an owner that
    /// simply drops the tap still restores the app's audio.
    func invalidate() {
        guard !isInvalidated else { return }
        isInvalidated = true

        if let aliveListener {
            var address = Self.isAliveAddress
            AudioObjectRemovePropertyListenerBlock(aggregateDeviceID, &address, DispatchQueue.main, aliveListener)
            self.aliveListener = nil
        }
        if let ioProcID {
            AudioDeviceStop(aggregateDeviceID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateDeviceID, ioProcID)
            self.ioProcID = nil
            isRunning = false
        }
        if aggregateDeviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateDeviceID)
            aggregateDeviceID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    // MARK: - Realtime

    /// Runs on CoreAudio's realtime thread: no allocation, no locks, no logging.
    private func render(_ inputData: UnsafePointer<AudioBufferList>, _ outputData: UnsafeMutablePointer<AudioBufferList>) {
        let inputBuffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        let outputBuffers = UnsafeMutableAudioBufferListPointer(outputData)

        let rawTarget = gain
        let target: Float = rawTarget.isFinite ? min(max(rawTarget, 0), 4.0) : 1.0
        let start = appliedGain
        appliedGain = target

        var frameCount = 0

        for index in 0..<outputBuffers.count {
            guard index < inputBuffers.count,
                  let outputBytes = outputBuffers[index].mData,
                  let inputBytes = inputBuffers[index].mData else { continue }

            let sampleCount = min(
                Int(outputBuffers[index].mDataByteSize),
                Int(inputBuffers[index].mDataByteSize)
            ) / MemoryLayout<Float>.size
            guard sampleCount > 0 else { continue }

            let channels = max(1, Int(outputBuffers[index].mNumberChannels))
            let bufferFrames = sampleCount / channels
            if bufferFrames > 0 {
                frameCount = frameCount == 0 ? bufferFrames : min(frameCount, bufferFrames)
            }

            let output = outputBytes.assumingMemoryBound(to: Float.self)
            let input = inputBytes.assumingMemoryBound(to: Float.self)

            if !hasHeardAudio {
                var peak: Float = 0
                vDSP_maxmgv(input, 1, &peak, vDSP_Length(sampleCount))
                if peak > 1e-5 {
                    hasHeardAudio = true
                }
            }

            if start == 1.0 && target == 1.0 {
                if inputBytes != outputBytes {
                    memcpy(outputBytes, inputBytes, sampleCount * MemoryLayout<Float>.size)
                }
            } else if start == 0.0 && target == 0.0 {
                vDSP_vclr(output, 1, vDSP_Length(sampleCount))
            } else if start == target {
                var scalar = target
                vDSP_vsmul(input, 1, &scalar, output, 1, vDSP_Length(sampleCount))
            } else {
                // Ramp across the buffer so a slider drag does not click.
                var value = start
                var step = (target - start) / Float(sampleCount)
                vDSP_vrampmul(input, 1, &value, &step, output, 1, vDSP_Length(sampleCount))
            }
        }

        // Only engage the lookahead peak limiter while boosting above unity or
        // while its envelope is still recovering from an earlier peak.
        if frameCount > 0 && (start > 1.0 || target > 1.0 || !lookaheadLimiter.isIdle) {
            if !lookaheadLimiter.process(outputBuffers, frames: frameCount, release: limiterRelease) {
                fallbackLimiter.process(outputBuffers, frames: frameCount, release: limiterRelease)
            }
        }
    }
}

enum AppVolumeTapError: Error, CustomStringConvertible {
    case tapCreationFailed(OSStatus)
    case aggregateCreationFailed(OSStatus)
    case ioProcCreationFailed(OSStatus)
    case deviceStartFailed(OSStatus)

    var description: String {
        switch self {
        case .tapCreationFailed(let status):
            return "AudioHardwareCreateProcessTap failed (\(status))"
        case .aggregateCreationFailed(let status):
            return "AudioHardwareCreateAggregateDevice failed (\(status))"
        case .ioProcCreationFailed(let status):
            return "AudioDeviceCreateIOProcIDWithBlock failed (\(status))"
        case .deviceStartFailed(let status):
            return "AudioDeviceStart failed (\(status))"
        }
    }
}
