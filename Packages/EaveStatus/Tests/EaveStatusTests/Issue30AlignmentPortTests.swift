// Adapted from Status Trio tests for Eave (2026-11-12), Apache-2.0.
import AppKit
import CoreGraphics
import XCTest
@testable import EaveStatus

/// Regression coverage for the #30 alignment port: the shared content frame
/// for the menu-bar surfaces, the top-gap accessory pinned to the artwork
/// axis, and percentage text centred by glyph *ink* so 1/2/3-digit values
/// share one centre.
@MainActor
final class Issue30AlignmentPortTests: XCTestCase {
    // MARK: contentFrame

    /// Both menu-bar surfaces must use exactly the system's centred rect — the
    /// template view and the coloured layer on one grid (#30 layer drift).
    func testContentFrameCentresOnBounds() {
        let bounds = CGRect(x: 0, y: 0, width: 33, height: 22)
        let frame = StatusIconGeometry.contentFrame(
            in: bounds, contentSize: CGSize(width: 18, height: 18)
        )
        XCTAssertEqual(frame.midX, bounds.midX, accuracy: 0.0001)
        XCTAssertEqual(frame.midY, bounds.midY, accuracy: 0.0001)
        XCTAssertEqual(frame.width, 18, accuracy: 0.0001)
        XCTAssertEqual(frame.height, 18, accuracy: 0.0001)

        // Odd sizes must not force extra rounding: matching the system's own
        // centred rect is what keeps the surfaces aligned.
        let odd = StatusIconGeometry.contentFrame(
            in: CGRect(x: 2, y: 3, width: 31, height: 21),
            contentSize: CGSize(width: 17, height: 17)
        )
        XCTAssertEqual(odd.midX, 17.5, accuracy: 0.0001)
        XCTAssertEqual(odd.midY, 13.5, accuracy: 0.0001)
    }

    // MARK: top-gap accessory axis

    /// The plug (and any fallback glyph) shares the artwork centre axis; only
    /// its vertical position follows the bolt scaling (Issue #30 "插头看着偏左").
    func testBatteryTopIndicatorCenterIsPinnedToTheArtworkAxis() {
        for boltScale: CGFloat in [1.0, 1.2, 1.5, 1.8] {
            XCTAssertEqual(
                StatusIconGeometry.batteryTopIndicatorCenter(boltScale: boltScale).x,
                StatusIconGeometry.artworkCenterX,
                accuracy: 0.0001,
                "boltScale \(boltScale)"
            )
        }
    }

    // MARK: percentage ink centring

    /// Rendering at scale 8 makes pixel quantization negligible (1px = 0.125
    /// SVG units), so the ink-bounds midpoint pins the drawn centre precisely.
    /// 1/2/3-digit values must all share the artwork axis — the old
    /// advance-box centring drifted each value by its own bearings.
    func testPercentageInkSharesTheArtworkAxisForEveryDigitCount() throws {
        for text in ["8", "50", "100"] {
            let midX = try inkBoundsMidX(text: text, supersample: 1)
            XCTAssertEqual(
                midX,
                StatusIconGeometry.artworkCenterX,
                accuracy: 0.5,
                "'\(text)' ink must centre on the artwork axis"
            )
        }
    }

    /// The menu-bar 2× supersampled path must land on the same centre — the
    /// downsample may not move the ink off the artwork axis.
    func testSupersampledPercentageInkStaysOnTheArtworkAxis() throws {
        for text in ["8", "50", "100"] {
            let midX = try inkBoundsMidX(text: text, supersample: 2)
            XCTAssertEqual(
                midX,
                StatusIconGeometry.artworkCenterX,
                accuracy: 0.5,
                "'\(text)' ink at supersample 2 must centre on the artwork axis"
            )
        }
    }

    /// Horizontal ink *bounds* midpoint of the accessory text, in SVG canvas
    /// units (canvas is 120 wide). The fix centres the ink bounds — the mass
    /// centroid legitimately sits off-axis for "100" because "00" carries more
    /// pixels than "1".
    private func inkBoundsMidX(text: String, supersample: Int) throws -> CGFloat {
        let scene = IconSceneState(outerRing: OuterRingState(
            segments: [RingSegmentState(progress: 0, color: .powered)],
            gap: .indicator,
            accessory: .text(IconTextState(text: text, color: .primary, scale: 1.8)),
            effect: nil
        ))
        let environment = StatusIconRenderEnvironment(
            size: StatusIconGeometry.canvas.width,
            scale: 8,
            foreground: CGColor(gray: 0, alpha: 1),
            criticalColor: CGColor(gray: 1, alpha: 1),
            supersample: supersample
        )
        guard let image = StatusIconRenderer.render(
            scene: scene,
            environment: environment,
            phase: nil,
            regions: [.ringAccessory]
        ) else {
            XCTFail("render failed for '\(text)'")
            return .nan
        }
        let buffer = try PixelBuffer(image: image)
        let pixelsPerUnit = CGFloat(buffer.width) / StatusIconGeometry.canvas.width

        var minX = Int.max
        var maxX = Int.min
        for y in 0..<buffer.height {
            for x in 0..<buffer.width {
                guard buffer.rgba(x: x, y: y).alpha > 0 else { continue }
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        XCTAssertLessThan(minX, maxX, "no ink rendered for '\(text)'")
        let midXUnits = (CGFloat(minX) + CGFloat(maxX)) / 2 / pixelsPerUnit
        return midXUnits
    }
}
