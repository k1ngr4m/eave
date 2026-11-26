import AppKit
import SwiftUI
import XCTest
@testable import EaveNetworkStats

private struct ProbeDetailView: View {
    @ObservedObject var monitor: MemoryDiskMonitor
    var body: some View {
        ProbePanel(monitor: monitor)
            .frame(width: monitor.panelSize.width, height: monitor.panelSize.height)
            .onAppear { monitor.setVisible(true) }
            .onDisappear { monitor.setVisible(false) }
    }
}

private struct ProbePanel: NSViewRepresentable {
    let monitor: MemoryDiskMonitor
    func makeNSView(context: Context) -> NSView { monitor.panel }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class ZZProbeTests: XCTestCase {
    func testProbeLive() throws {
        _ = NSApplication.shared
        let suite = "app.eave.probe.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        Store.shared = Store(defaults: defaults)
        let disk = MemoryDiskMonitor(module: .disk)
        let popup = disk.popup
        let panel = disk.panel
        disk.setEnabled(true)
        defer { disk.setEnabled(false) }

        let anchor = NSWindow(contentRect: NSRect(x: 400, y: 600, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        anchor.isReleasedWhenClosed = false
        let button = NSButton(frame: NSRect(x: 50, y: 20, width: 100, height: 40))
        button.title = "anchor"
        anchor.contentView?.addSubview(button)
        anchor.orderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        let host = NSHostingView(rootView: ProbeDetailView(monitor: disk))
        let controller = NSViewController()
        controller.view = host
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .semitransient
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        for i in 0..<8 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            describe("t+\(Double(i + 1) * 0.5)s", popup, panel)
        }
        print("PROBE capacity drives=\(disk.capacityReader.value?.count ?? -1) interval=\(disk.capacityReader.interval)")
        popover.close()
        anchor.orderOut(nil)
    }

    private func describe(_ label: String, _ popup: NSView, _ panel: NSView) {
        var line = "PROBE [\(label)] popup=\(short(popup.frame))"
        for v in (popup as? NSStackView)?.arrangedSubviews ?? [] {
            line += " | \(type(of: v)) \(short(v.frame))"
            for s in (v as? NSStackView)?.arrangedSubviews ?? [] {
                line += " { \(type(of: s)) \(short(s.frame)) }"
            }
        }
        if let scroll = panel.subviews.compactMap({ $0 as? NSScrollView }).first {
            line += " | body=\(short(scroll.frame)) clip=\(Int(scroll.contentView.bounds.height)) window=\(panel.window.map { "\(Int($0.frame.height))" } ?? "-")"
        }
        print(line)
    }

    private func short(_ r: NSRect) -> String {
        "\(Int(r.origin.y)),\(Int(r.origin.x)) \(Int(r.width))x\(Int(r.height))"
    }
}
