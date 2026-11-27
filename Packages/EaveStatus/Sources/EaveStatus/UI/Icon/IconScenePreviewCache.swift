import AppKit

/// Keeps the icon rasters that in-app previews draw (the panel's hardware
/// rings). `StatusIconRenderer.image(...)` returns an `NSImage` whose drawing
/// handler re-runs the whole Core Graphics render on every composite, and a ring
/// that tweens its progress asks for a new frame many times a second.
///
/// Each miss rasterizes once into a bitmap and stores it, so drawing a preview
/// costs a blit instead of a render. Ported from upstream's preview cache and
/// keyed for Eave's renderer, which takes an explicit appearance.
@MainActor
final class IconScenePreviewCache {
    static let shared = IconScenePreviewCache()
    static let defaultLimit = 32

    private struct Key: Hashable {
        let scene: IconSceneState
        let size: CGFloat
        let scale: CGFloat
        let appearanceName: String
    }

    private var entries: [Key: NSImage] = [:]
    private var order: [Key] = []
    private let limit: Int

    var entryCount: Int { entries.count }

    init(limit: Int = IconScenePreviewCache.defaultLimit) {
        self.limit = max(1, limit)
    }

    func removeAll() {
        entries.removeAll()
        order.removeAll()
    }

    /// The single place a preview resolves its bitmap. `nil` only when the
    /// scene cannot be rendered, matching `StatusIconRenderer.image`.
    func image(
        scene: IconSceneState,
        size: CGFloat,
        scale: CGFloat,
        appearance: NSAppearance? = nil
    ) -> NSImage? {
        guard size.isFinite, size > 0, scale.isFinite, scale > 0 else { return nil }
        let resolvedAppearance = appearance ?? NSAppearance.currentDrawing()
        let key = Key(
            scene: scene,
            size: size,
            scale: scale,
            appearanceName: resolvedAppearance.name.rawValue
        )
        if let cached = entries[key] { return cached }
        guard let rendered = StatusIconRenderer.image(
            scene: scene, size: size, scale: scale, appearance: resolvedAppearance
        ), let bitmap = Self.rasterize(rendered, size: size, scale: scale) else { return nil }
        entries[key] = bitmap
        order.append(key)
        if order.count > limit {
            let evicted = order.removeFirst()
            entries[evicted] = nil
        }
        return bitmap
    }

    /// Draws the renderer's image once into a bitmap so later draws never
    /// re-run the render.
    private static func rasterize(_ image: NSImage, size: CGFloat, scale: CGFloat) -> NSImage? {
        let pixels = max(1, Int((size * scale).rounded()))
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }
        rep.size = NSSize(width: size, height: size)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
        NSGraphicsContext.restoreGraphicsState()
        let bitmap = NSImage(size: NSSize(width: size, height: size))
        bitmap.addRepresentation(rep)
        return bitmap
    }
}
