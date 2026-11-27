// Extracted from upstream Status Trio (Apache-2.0) for the Eave port.
import CoreGraphics
import Foundation

/// A plain RGBA colour value used by user-pickable colour settings.
struct IconRGBA: Codable, Equatable, Hashable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let white = Self(red: 1, green: 1, blue: 1, alpha: 1)

    /// Converts the picker's HSB components into a drawable RGB colour. Used by
    /// the icon ring, which paints a concrete colour rather than carrying the
    /// appearance-dependent visibility floor the menu-bar glyph applies.
    static func hsb(hue: Double, saturation: Double, brightness: Double, alpha: Double = 1) -> Self {
        func clamp(_ value: Double) -> Double { value.isFinite ? min(1, max(0, value)) : 0 }
        let h = (clamp(hue) * 6).truncatingRemainder(dividingBy: 6)
        let s = clamp(saturation)
        let v = clamp(brightness)
        let sector = Int(floor(h))
        let f = h - floor(h)
        let p = v * (1 - s)
        let q = v * (1 - s * f)
        let t = v * (1 - s * (1 - f))
        let rgb: (Double, Double, Double) = switch sector % 6 {
        case 0: (v, t, p)
        case 1: (q, v, p)
        case 2: (p, v, t)
        case 3: (p, q, v)
        case 4: (t, p, v)
        default: (v, p, q)
        }
        return Self(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: clamp(alpha))
    }

    func normalized() -> Self {
        func component(_ value: Double, fallback: Double) -> Double {
            value.isFinite ? min(1, max(0, value)) : fallback
        }
        return Self(
            red: component(red, fallback: 1),
            green: component(green, fallback: 1),
            blue: component(blue, fallback: 1),
            alpha: component(alpha, fallback: 1)
        )
    }
}

extension IconRGBA {
    /// The colour as a Core Graphics colour in the device RGB space.
    var cgColor: CGColor {
        CGColor(red: red, green: green, blue: blue, alpha: alpha)
    }
}
