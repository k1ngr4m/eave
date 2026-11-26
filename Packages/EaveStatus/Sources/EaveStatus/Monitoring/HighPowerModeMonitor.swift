import Combine
import Foundation

/// Read-only High Power Mode state (#235).
///
/// macOS exposes the Power Mode switch only through `pmset`, so this monitor
/// shells out to `/usr/bin/pmset -g` on a utility queue — never the main
/// thread, the same lesson the configd reads taught — parses the answer, and
/// publishes it on the main actor. A failed read keeps the last known state
/// instead of flapping the ring colour.
@MainActor
final class HighPowerModeMonitor: ObservableObject {
    @Published private(set) var isHighPowerMode = false

    private var timer: DispatchSourceTimer?
    private var isRunning = false

    func start(interval: TimeInterval = 10) {
        guard !isRunning else { return }
        isRunning = true
        let queue = DispatchQueue(label: "eave.highpowermode.monitor", qos: .utility)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: interval)
        // @Sendable keeps this closure off the main actor: it runs on the
        // utility queue, and a MainActor-inferred closure executing there trips
        // the runtime's dispatch-queue assertion (an instant launch crash).
        timer.setEventHandler { @Sendable [weak self] in
            // A failed read keeps the last known state instead of flapping.
            guard let enabled = HighPowerModeReader.read() else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isHighPowerMode != enabled else { return }
                self.isHighPowerMode = enabled
            }
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        isRunning = false
    }
}

enum HighPowerModeReader {
    /// `nil` means unknown: the read failed or `pmset` printed no power-mode
    /// key, so callers keep their previous answer instead of treating it as off.
    static func read(timeout: TimeInterval = 3) -> Bool? {
        run(["-g"], timeout: timeout).flatMap(parseEnabled(fromPmsetOutput:))
    }

    /// Ported from status-trio's `HighPowerModeCommand.parseEnabled`. A single
    /// high value on any profile is enough: the switch is system-wide.
    static func parseEnabled(fromPmsetOutput output: String) -> Bool? {
        var sawPowerModeKey = false
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count >= 2 else { continue }
            switch fields[0] {
            case "highpowermode":
                sawPowerModeKey = true
                if fields[1] == "1" { return true }
            case "powermode":
                sawPowerModeKey = true
                // 0 = Automatic, 1 = Low Power, 2 = High Power.
                if fields[1] == "2" { return true }
            default:
                continue
            }
        }
        return sawPowerModeKey ? false : nil
    }

    private static func run(_ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do {
            try process.run()
        } catch {
            return nil
        }
        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in semaphore.signal() }
        guard semaphore.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(data: data, encoding: .utf8)
    }
}
