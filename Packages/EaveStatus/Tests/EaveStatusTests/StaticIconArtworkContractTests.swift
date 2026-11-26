// Adapted from Status Trio tests for Eave (2026-11-12), Apache-2.0.
import AppKit
import CryptoKit
import CoreGraphics
import XCTest
@testable import EaveStatus

/// Artwork contract: the static scene's exact pixels are pinned per macOS
/// environment, because the SF Symbol raster the icon composes from is only
/// stable within one AppKit variant. An unrecorded environment prints its
/// diagnostics and fails, so a new OS or CI runner cannot silently change the
/// shipped artwork.
@MainActor
final class StaticIconArtworkContractTests: XCTestCase {
    /// The status scene the fingerprint pins: Wi-Fi glyph, battery ring with
    /// charging bolt, volume dots — the pieces every other render shares.
    private static let contractScene = IconSceneState(
        outerRing: OuterRingState(
            segments: [RingSegmentState(progress: 0.62, color: .powered)],
            gap: .indicator,
            accessory: .symbol(IconSymbolState(
                source: .primitive(.bolt), color: .primary, scale: 1.8
            ))
        ),
        center: .symbol(IconSymbolState(
            source: .symbol(name: "wifi.slash", variableValue: 1, fallback: nil),
            color: .primary,
            scale: 1.6
        )),
        footer: .dots(DotsState(count: 4, activeCount: 2, color: .primary))
    )

    func testStaticScenePixelsMatchTheRecordedArtworkVariant() throws {
        let environment = StatusIconRenderEnvironment(
            size: 24,
            scale: NSScreen.screens.first?.backingScaleFactor ?? 2,
            foreground: CGColor(gray: 1, alpha: 1),
            criticalColor: CGColor(gray: 1, alpha: 0),
            statusPalette: .resolved(dark: true)
        )
        guard let image = StatusIconRenderer.render(
            scene: Self.contractScene,
            environment: environment
        ) else {
            return XCTFail("The contract scene did not render")
        }
        let fingerprint = Self.fingerprint(of: image)

        let baselines = staticSymbolRasterBaselineFingerprints()
        if !(baselines?.contains(fingerprint) ?? false)
            || ProcessInfo.processInfo.environment["EAVE_STATIC_ICON_DIAGNOSTICS"] == "1" {
            print(
                "STATIC_ICON_DIAGNOSTIC os=\(ProcessInfo.processInfo.operatingSystemVersionString)"
                    + " screenScales=\(NSScreen.screens.map(\.backingScaleFactor))"
                    + " pixels=\(image.width)x\(image.height) sha256=\(fingerprint)"
            )
            printStaticSymbolRasterDiagnostics()
        }
        let expected = try XCTUnwrap(
            baselines,
            "Unrecorded system symbol metrics; inspect raster diagnostics"
        )
        XCTAssertTrue(
            expected.contains(fingerprint),
            "The static artwork changed on this OS environment (\(fingerprint)). "
                + "If intended, re-record the baseline in StaticSymbolRasterDiagnostics.swift."
        )
    }

    private static func fingerprint(of image: CGImage) -> String {
        let context = CGContext(
            data: nil, width: image.width, height: image.height,
            bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = context.data!
        let hash = SHA256.hash(data: Data(bytes: data, count: image.width * image.height * 4))
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}
