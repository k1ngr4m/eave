//
//  MenuBarLayout.swift
//  DynamicIsland
//
//  Where the frontmost app's menus end, so a live activity can stay out of
//  their way.
//

import AppKit
import ApplicationServices
import Combine

/// Tracks the right edge of the frontmost application's menu bar items.
///
/// A live activity draws into the strip of menu bar to the left of the notch,
/// which is the same strip the app's own menus occupy. macOS lays those menus
/// out inside `NSScreen.auxiliaryTopLeftArea` and offers no way to tell it that
/// something else is using part of that space -- both auxiliary areas are
/// read-only and derived from the display hardware. So rather than reserving
/// room, Eave measures what is already there and moves aside.
///
/// The measurement is the accessibility API's view of the menu bar, which is
/// how the geometry is available at all: every menu reports its own position
/// and size.
@MainActor
final class MenuBarLayout: ObservableObject {
    static let shared = MenuBarLayout()

    /// The frontmost app's menus on the screen where they were measured.
    struct MeasuredMenuBar: Equatable {
        let rightEdge: CGFloat
        let origin: CGPoint

        func rightEdge(onScreen screenFrame: CGRect, primaryScreenMaxY: CGFloat) -> CGFloat? {
            let cocoaPoint = CGPoint(x: origin.x + 1, y: primaryScreenMaxY - origin.y - 1)
            return screenFrame.contains(cocoaPoint) ? rightEdge : nil
        }
    }

    @Published private(set) var measuredMenuBar: MeasuredMenuBar?

    var appMenusRightEdge: CGFloat? {
        measuredMenuBar?.rightEdge
    }

    /// Menus change with the frontmost app, and within an app as its windows
    /// change, so a slow poll backs up the activation notice. It runs only
    /// while something actually needs the measurement.
    private static let pollInterval: TimeInterval = 3

    private var observer: NSObjectProtocol?
    private var pollTimer: Timer?
    private var trackers = 0
    private var inFlight = false

    private init() {}

    /// How far right content of `contentWidth`, centred in `screenFrame`, has to
    /// move so its left edge clears menus ending at `menusRightEdge`.
    ///
    /// Zero when nothing is covered. Capped at the room remaining on the right,
    /// because a shift that pushes the content off the far edge has traded one
    /// covered thing for another.
    nonisolated static func clearanceOffset(
        contentWidth: CGFloat,
        screenFrame: CGRect,
        menusRightEdge: CGFloat,
        gap: CGFloat
    ) -> CGFloat {
        guard contentWidth > 0 else { return 0 }
        let contentLeftEdge = screenFrame.midX - contentWidth / 2
        let overlap = (menusRightEdge + gap) - contentLeftEdge
        guard overlap > 0 else { return 0 }
        let rightHeadroom = max(0, screenFrame.maxX - (contentLeftEdge + contentWidth))
        return min(overlap, rightHeadroom)
    }

    /// Breathing room between the last menu and the notch content, so they do
    /// not end up flush against each other.
    nonisolated static let clearanceGap: CGFloat = 8

    /// Begin measuring. Balanced by `stopTracking()`; nested calls are counted,
    /// so several live activities can ask at once without one's disappearance
    /// stopping the others.
    func startTracking() {
        trackers += 1
        guard trackers == 1 else { return }

        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }

        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer

        refresh()
    }

    func stopTracking() {
        guard trackers > 0 else { return }
        trackers -= 1
        guard trackers == 0 else { return }

        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            self.observer = nil
        }
        pollTimer?.invalidate()
        pollTimer = nil
        measuredMenuBar = nil
    }

    func refresh() {
        guard !inFlight else { return }
        guard AXIsProcessTrusted() else {
            measuredMenuBar = nil
            return
        }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else {
            measuredMenuBar = nil
            return
        }

        // Off the main actor: these are cross-process calls, and an app that has
        // stopped answering would otherwise take the notch's UI down with it.
        inFlight = true
        Task.detached(priority: .utility) {
            let measured = Self.measureMenuBar(pid: pid)
            await MainActor.run {
                self.inFlight = false
                guard self.trackers > 0 else { return }
                if self.measuredMenuBar != measured { self.measuredMenuBar = measured }
            }
        }
    }

    /// Longest the whole scan may take. A menu bar with many items could
    /// otherwise reach minutes at the per-element timeout, and until it returns
    /// no further measurement is taken.
    nonisolated private static let scanDeadline: TimeInterval = 1

    /// Per-element messaging timeout. `AXUIElementSetMessagingTimeout` applies
    /// only to the element it is called on -- it does not carry to the children
    /// that element hands back -- so every element messaged here is given its
    /// own, or a hung app would still block on the ones that inherited nothing.
    nonisolated private static let elementTimeout: Float = 0.25

    nonisolated private static func isFullScreen(_ app: AXUIElement) -> Bool {
        var windowValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &windowValue) == .success,
              let windowValue, CFGetTypeID(windowValue) == AXUIElementGetTypeID()
        else { return false }
        let window = unsafeBitCast(windowValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(window, elementTimeout)
        var fullScreenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullScreenValue) == .success
        else { return false }
        return (fullScreenValue as? Bool) ?? false
    }

    /// The frontmost app's menus and display origin, or `nil` when fullscreen or unreadable.
    nonisolated private static func measureMenuBar(pid: pid_t) -> MeasuredMenuBar? {
        let startedAt = Date()
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, elementTimeout)

        // Fullscreen hides the menu bar, even though AX still reports old item frames (#942).
        guard !isFullScreen(app) else { return nil }

        var menuBarValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &menuBarValue) == .success,
              CFGetTypeID(menuBarValue) == AXUIElementGetTypeID()
        else { return nil }
        let menuBar = unsafeBitCast(menuBarValue, to: AXUIElement.self)
        AXUIElementSetMessagingTimeout(menuBar, elementTimeout)

        var childrenValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(menuBar, kAXChildrenAttribute as CFString, &childrenValue) == .success,
              let items = childrenValue as? [AXUIElement], !items.isEmpty
        else { return nil }

        var rightEdge: CGFloat?
        var firstOrigin: CGPoint?
        for item in items {
            guard Date().timeIntervalSince(startedAt) < scanDeadline else { break }
            AXUIElementSetMessagingTimeout(item, elementTimeout)

            var positionValue: CFTypeRef?
            var sizeValue: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, kAXPositionAttribute as CFString, &positionValue) == .success,
                  AXUIElementCopyAttributeValue(item, kAXSizeAttribute as CFString, &sizeValue) == .success
            else { continue }

            var origin = CGPoint.zero
            var size = CGSize.zero
            guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &origin),
                  AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
                  size.width > 0
            else { continue }

            if firstOrigin == nil { firstOrigin = origin }
            rightEdge = max(rightEdge ?? 0, origin.x + size.width)
        }
        guard let rightEdge, let firstOrigin else { return nil }
        return MeasuredMenuBar(rightEdge: rightEdge, origin: firstOrigin)
    }
}
