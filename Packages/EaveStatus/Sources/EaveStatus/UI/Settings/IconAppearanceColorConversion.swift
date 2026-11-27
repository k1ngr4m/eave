// Extracted from upstream Status Trio (Apache-2.0) for the Eave port. Only the
// colour conversion half is kept; the per-slot editing half belongs to the icon
// designer, which Eave does not carry.
import AppKit
import SwiftUI

enum IconAppearanceColorConversion {
    static func color(from value: IconRGBA) -> Color {
        let color = value.normalized()
        return Color(
            .sRGB,
            red: color.red,
            green: color.green,
            blue: color.blue,
            opacity: color.alpha
        )
    }

    static func iconRGBA(from color: Color) -> IconRGBA {
        let source = NSColor(color)
        guard let normalized = source.usingColorSpace(.sRGB) else {
            return .white
        }
        return IconRGBA(
            red: Double(normalized.redComponent),
            green: Double(normalized.greenComponent),
            blue: Double(normalized.blueComponent),
            alpha: Double(normalized.alphaComponent)
        ).normalized()
    }
}
