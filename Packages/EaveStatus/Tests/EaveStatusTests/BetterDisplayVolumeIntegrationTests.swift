import CoreAudio
import XCTest
@testable import EaveStatus

// Modified for Eave (2026-11-26); upstream Status Trio, Apache-2.0.
//
// Upstream's version of this suite drives external volume from the panel: the
// monitor itself selects the direct DDC or BetterDisplay backend for a route
// CoreAudio cannot write. Eave keeps the host app as the single volume owner,
// so those tests describe routing Eave does not have and were not carried
// over. What remains is the contract the merged monitor has to keep.

private actor IntegrationFramebufferReadCounter {
    private(set) var count = 0
    func read() -> [BetterDisplayFramebufferIdentity] {
        count += 1
        return []
    }
}

@MainActor
final class BetterDisplayVolumeIntegrationTests: XCTestCase {
    func testNativeWritableVolumeWinsWithoutBetterDisplayOrDDCOperations() async {
        let framebufferReads = IntegrationFramebufferReadCounter()
        let device = AudioOutputDevice(
            id: 93,
            name: "BenQ",
            uid: "audio-benq",
            isCurrent: true
        )
        let reader = CoreAudioStatusReader { _ in
            AudioStatusReading(
                volume: VolumeReading(
                    scalar: 0.4,
                    isMuted: false,
                    deviceName: device.name,
                    currentDevice: device,
                    canSetVolume: true,
                    canMute: true
                ),
                outputDevices: [device]
            )
        }
        let output = RecordingExternalAudioOutputController()
        let client = IntegrationBetterDisplayClient()
        let ddc = RecordingIntegrationDDCTransport()
        let monitor = VolumeMonitor(
            statusReader: reader,
            eventMonitor: IntegrationVolumeEventMonitor(),
            outputController: output,
            ddcTransport: ddc,
            betterDisplayClient: client,
            betterDisplaySleep: { _ in },
            betterDisplayReadFramebuffers: { await framebufferReads.read() }
        )
        monitor.setExternalVolumeConfigurations([
            "audio-benq": ExternalVolumeConfiguration(
                backend: .betterDisplay,
                betterDisplayUUID: "display-a"
            )
        ])
        monitor.setDetailsVisible(true)
        let statuses = PublishedVolumeStatuses(monitor)
        monitor.start()
        await assertIntegrationCondition {
            statuses.values.contains { $0.scalar == 0.4 && $0.canSetVolume }
        }
        XCTAssertEqual(statuses.values.last?.controlSource, .native)

        monitor.setVolume(0.7)

        XCTAssertEqual(output.volumeValues, [0.7])
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertEqual(ddc.resolveCount, 0)
        XCTAssertEqual(ddc.writeValues, [])
        let framebufferReadCount = await framebufferReads.count
        XCTAssertEqual(framebufferReadCount, 0)
        monitor.stop()
        statuses.stop()
    }

    /// A route CoreAudio cannot write is the host's to report. The panel never
    /// starts BetterDisplay or its own DDC for it, even when a BetterDisplay
    /// target is configured: the level on screen is the reading the host app
    /// verified and pushed.
    func testUnwritableRouteIsReportedByTheHostAndNeverRoutedByThePanel() async {
        let device = AudioOutputDevice(
            id: 93,
            name: "BenQ",
            uid: "audio-benq",
            isCurrent: true
        )
        let reader = CoreAudioStatusReader { _ in
            AudioStatusReading(
                volume: VolumeReading(
                    scalar: nil,
                    isMuted: false,
                    deviceName: device.name,
                    currentDevice: device,
                    canSetVolume: false,
                    canMute: false
                ),
                outputDevices: [device]
            )
        }
        let client = IntegrationBetterDisplayClient()
        client.responder = { request in
            if request.has("identifiers") {
                return #"[{"UUID":"display-a","deviceType":"Display","name":"BenQ"}]"#
            }
            if request.has("mute") { return "off" }
            if request.commands == ["set"] { return nil }
            return "5,0,10"
        }
        let ddc = RecordingIntegrationDDCTransport()
        let monitor = VolumeMonitor(
            statusReader: reader,
            eventMonitor: IntegrationVolumeEventMonitor(),
            outputController: RecordingExternalAudioOutputController(),
            ddcTransport: ddc,
            betterDisplayClient: client,
            betterDisplaySleep: { _ in }
        )
        monitor.setExternalVolumeConfigurations([
            "audio-benq": ExternalVolumeConfiguration(
                backend: .betterDisplay,
                betterDisplayUUID: "display-a"
            )
        ])
        monitor.setDetailsVisible(true)
        let statuses = PublishedVolumeStatuses(monitor)
        monitor.start()
        await assertIntegrationCondition {
            statuses.values.contains { $0.currentDevice?.uid == "audio-benq" }
        }
        XCTAssertEqual(statuses.values.last?.scalar, nil)
        XCTAssertEqual(statuses.values.last?.canSetVolume, false)
        XCTAssertEqual(statuses.values.last?.controlSource, .unavailable)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(client.startCount, 0)
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertEqual(ddc.resolveCount, 0)
        XCTAssertEqual(ddc.readCount, 0)

        // Published statuses are consumed asynchronously, so each step waits for
        // the value it expects instead of reading the last one straight away.
        monitor.updateDirectDisplayVolume(
            DirectDisplayVolumeState(outputID: 93, uid: "audio-benq", scalar: 0.5, canMute: true)
        )
        await assertIntegrationCondition { statuses.values.last?.scalar == 0.5 }
        XCTAssertEqual(statuses.values.last?.canSetVolume, true)
        XCTAssertEqual(statuses.values.last?.canMute, true)
        XCTAssertEqual(statuses.values.last?.controlSource, .directDDC)

        // A newer reading for the route on screen replaces the old one.
        monitor.updateDirectDisplayVolume(
            DirectDisplayVolumeState(outputID: 93, uid: "audio-benq", scalar: 0.6, canMute: true)
        )
        await assertIntegrationCondition { statuses.values.last?.scalar == 0.6 }
        let ownedGeneration = statuses.values.last?.externalVolumeTransitionGeneration

        // Reading the route again keeps the host's reading and is not a volume
        // transition: advancing the generation would cancel a drag in flight.
        let publishedBeforeRefresh = statuses.values.count
        monitor.refresh()
        await assertIntegrationCondition { statuses.values.count > publishedBeforeRefresh }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(statuses.values.last?.scalar, 0.6)
        XCTAssertEqual(statuses.values.last?.externalVolumeTransitionGeneration, ownedGeneration)
        XCTAssertEqual(statuses.values.filter { $0.scalar == nil }.count, 1,
                       "A host-owned route publishes one status per read, not a bare one first")

        // Writes are the host's as well: nothing goes to BetterDisplay or the display.
        monitor.setVolume(0.8)
        monitor.flushPendingVolume()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(client.requests.isEmpty)
        XCTAssertEqual(ddc.writeValues, [])
        XCTAssertEqual(statuses.values.last?.scalar, 0.6)

        // Withdrawing the reading leaves the slider unavailable.
        monitor.updateDirectDisplayVolume(nil)
        await assertIntegrationCondition { statuses.values.last?.scalar == nil }
        XCTAssertEqual(statuses.values.last?.canSetVolume, false)
        monitor.stop()
        statuses.stop()
    }
}

@MainActor
private final class IntegrationBetterDisplayClient: BetterDisplayRequesting {
    struct Request {
        let commands: [String]
        let parameters: [String: String?]

        func has(_ key: String) -> Bool { parameters.keys.contains(key) }
        func string(_ key: String) -> String? { parameters[key] ?? nil }
    }

    var responder: (@MainActor (Request) async throws -> String?)?
    var shouldWait: (@MainActor (Request) -> Bool)?
    private(set) var requests: [Request] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var eventHandler: (@MainActor (BetterDisplayEvent) -> Void)?
    private var continuations: [CheckedContinuation<String?, any Error>] = []

    var pendingContinuationCount: Int { continuations.count }

    func start(onEvent: @escaping @MainActor (BetterDisplayEvent) -> Void) {
        startCount += 1
        eventHandler = onEvent
    }

    func request(commands: [String], parameters: [String: String?]) async throws -> String? {
        let request = Request(commands: commands, parameters: parameters)
        requests.append(request)
        if shouldWait?(request) == true {
            return try await withCheckedThrowingContinuation { continuation in
                continuations.append(continuation)
            }
        }
        return try await responder?(request)
    }

    func stop() {
        stopCount += 1
        eventHandler = nil
    }

    func completeNext(_ result: Result<String?, any Error>) {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume(with: result)
    }
}

@MainActor
private final class RecordingExternalAudioOutputController: AudioOutputControlling {
    private(set) var volumeValues: [Double] = []
    private(set) var muteValues: [Void] = []

    func outputDevices() -> [AudioOutputDevice] { [] }
    func setVolume(_ scalar: Double) -> Bool {
        volumeValues.append(scalar)
        return true
    }
    func toggleMute() -> Bool {
        muteValues.append(())
        return true
    }
    func selectOutputDevice(_ deviceID: AudioDeviceID) -> Bool { true }
}

@MainActor
private final class IntegrationVolumeEventMonitor: VolumeEventMonitoring {
    func start(
        onDefaultDeviceChange: @escaping @MainActor () -> Void,
        onVolumeChange: @escaping @MainActor () -> Void,
        onDeviceListChange: @escaping @MainActor @Sendable () -> Void
    ) {}
    func reconcile() {}
    func recover() {}
    func stop() {}
}

private final class RecordingIntegrationDDCTransport: DDCVolumeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var storedResolveCount = 0
    private var storedReadCount = 0
    private var storedWriteValues: [UInt16] = []

    var resolveCount: Int { lock.withLock { storedResolveCount } }
    var readCount: Int { lock.withLock { storedReadCount } }
    var writeValues: [UInt16] { lock.withLock { storedWriteValues } }

    func resolve(uid: String) -> DDCDisplayTarget? {
        lock.withLock {
            storedResolveCount += 1
            return DDCDisplayTarget(uid: uid, service: nil)
        }
    }

    func read(_ target: DDCDisplayTarget) -> DDCVolumeReadResult {
        lock.withLock {
            storedReadCount += 1
            return .reply(DDCVolumeReply(current: 50, maximum: 100))
        }
    }

    func write(_ target: DDCDisplayTarget, value: UInt16) -> Bool {
        lock.withLock {
            storedWriteValues.append(value)
            return true
        }
    }
}

/// Every status the monitor published. Unlike an `AsyncStream` iterator this
/// never blocks, so a regression fails on its assertion instead of hanging.
@MainActor
private final class PublishedVolumeStatuses {
    private(set) var values: [VolumeStatus] = []
    private var task: Task<Void, Never>?

    init(_ monitor: VolumeMonitor) {
        let updates = monitor.updates
        task = Task { @MainActor in
            for await status in updates {
                values.append(status)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}

@MainActor
private func assertIntegrationCondition(
    timeout: Duration = .seconds(2),
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @escaping @MainActor () -> Bool
) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() {
            XCTAssertTrue(true)
            return
        }
        try? await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(condition(), file: file, line: line)
}
