import AppKit
import QuartzCore

/// Presents steady animation frames through a single layer attached to the
/// status-bar button, avoiding an `NSStatusBarButton.image` assignment per tick.
@MainActor
final class StatusBarAnimationLayerPresenter {
    enum DisplayResult: Equatable {
        case installed
        case updated
    }

    private weak var hostView: NSView?
    private var contentsLayer: CALayer?
    private var shouldRestoreLayerBacking = false

    func display(
        _ image: CGImage,
        in view: NSView,
        contentSize: CGSize,
        backingScale: CGFloat
    ) -> DisplayResult? {
        guard backingScale.isFinite, backingScale > 0,
              contentSize.width.isFinite, contentSize.height.isFinite,
              contentSize.width > 0, contentSize.height > 0
        else { return nil }

        if hostView !== view || contentsLayer == nil {
            clear()
            let restoreLayerBacking = !view.wantsLayer
            view.wantsLayer = true
            guard let parentLayer = view.layer else {
                if restoreLayerBacking { view.wantsLayer = false }
                return nil
            }

            let layer = CALayer()
            layer.contentsGravity = .resize
            layer.actions = [
                "bounds": NSNull(),
                "contents": NSNull(),
                "position": NSNull()
            ]
            // AppKit can resize the status button after a presentation; keep the
            // coloured layer centred on the same content rect as the template
            // view instead of leaving it at the pre-resize frame (#30).
            layer.autoresizingMask = [.layerMinXMargin, .layerMaxXMargin, .layerMinYMargin, .layerMaxYMargin]
            parentLayer.addSublayer(layer)
            contentsLayer = layer
            hostView = view
            shouldRestoreLayerBacking = restoreLayerBacking
            update(layer, image: image, view: view, contentSize: contentSize, backingScale: backingScale)
            return .installed
        }

        guard let contentsLayer else { return nil }
        update(contentsLayer, image: image, view: view, contentSize: contentSize, backingScale: backingScale)
        return .updated
    }

    var isInstalled: Bool { contentsLayer != nil }
    #if DEBUG
    var frameForDiagnostics: CGRect? { contentsLayer?.frame }
    var contentsScaleForDiagnostics: CGFloat? { contentsLayer?.contentsScale }
    #endif

    func clear() {
        let previousHostView = hostView
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentsLayer?.removeFromSuperlayer()
        CATransaction.commit()
        contentsLayer = nil
        hostView = nil

        if shouldRestoreLayerBacking {
            previousHostView?.wantsLayer = false
        }
        shouldRestoreLayerBacking = false
    }

    private func update(
        _ layer: CALayer,
        image: CGImage,
        view: NSView,
        contentSize: CGSize,
        backingScale: CGFloat
    ) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The status item centres its image in the button, so anchor the overlay
        // to the same centre. Using the icon's own size instead of the button's
        // bounds keeps the two aligned even before AppKit has resized the item.
        layer.frame = StatusIconGeometry.contentFrame(in: view.bounds, contentSize: contentSize)
        layer.contentsScale = backingScale
        layer.contents = image
        CATransaction.commit()
    }
}
