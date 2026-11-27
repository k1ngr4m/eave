import SwiftUI
import XCTest
@testable import EaveStatus

/// The Adaptive Audio strength bar steps in tens, like the Control Center bar
/// it replaced, and a group that has nothing to show keeps the room its
/// capsules take so the disclosure does not resize when playback starts.
@MainActor
final class AirPodsStrengthSliderTests: XCTestCase {
    func testStrengthSettlesOnTenPercentSteps() {
        XCTAssertEqual(AirPodsStrengthSlider.stepped(0), 0)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(4.9), 0)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(5), 10)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(44), 40)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(45), 50)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(96), 100)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(140), 100, "Past the end is the end")
        XCTAssertEqual(AirPodsStrengthSlider.stepped(-3), 0)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(.nan), 0)
        XCTAssertEqual(AirPodsStrengthSlider.stepped(.infinity), 0, "An unusable reading is never written to the device")
    }

    func testBarShowsTheStrengthAndStaysTheCapsuleRowHeight() throws {
        let suite = "AirPodsStrengthSliderTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let localization = Localization(defaults: defaults, preferredLanguages: ["en"])
        var snapshot = ListeningModePreview.systemControlSnapshot(localization)
        snapshot.adaptive = 70
        let model = AirPodsSystemControlsModel(
            deviceID: PanelAudioDeviceID(id: 42, uid: "test"), deviceName: "AirPods Pro", preview: snapshot
        )
        let host = NSHostingView(rootView: AirPodsAdaptiveBar(model: model).environmentObject(localization))
        host.frame = NSRect(x: 0, y: 0, width: 286, height: 200)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(host.fittingSize.height, AirPodsControlMetrics.capsuleHeight, accuracy: 0.5)
    }
}
