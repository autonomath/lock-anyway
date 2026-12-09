import AppKit
import SwiftUI

/// Opens the trusted-device range editor in its own window.
@MainActor
final class DeviceRangeWindowController: NSObject, NSWindowDelegate {
    private let away: AwayMonitor
    private var window: NSWindow?

    init(away: AwayMonitor) {
        self.away = away
        super.init()
    }

    func show(deviceID: String, showSignal: Bool = false) {
        guard let device = away.deviceRows.first(where: { $0.device.id == deviceID })?.device else {
            return
        }

        // Each request starts with the current settings and the requested chart.
        let hosting = NSHostingView(rootView: DeviceRangeContent(away: away, deviceID: deviceID, showSignal: showSignal))
        let size = hosting.fittingSize
        hosting.sizingOptions = []
        let isNew = window == nil
        let window = self.window ?? makeWindow(size: size)
        window.contentView = hosting
        window.title = "\(device.label.title) Range"
        if isNew {
            window.center()
        } else {
            window.setContentSize(size)
        }
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }

    private func makeWindow(size: NSSize) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false,
            screen: NSScreen.main
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window
        return window
    }
}

private struct DeviceRangeContent: View {
    @ObservedObject var away: AwayMonitor
    let deviceID: String
    let showSignal: Bool

    var body: some View {
        if let device = away.deviceRows.first(where: { $0.id == deviceID })?.device {
            RangeEditor(device: device, away: away, showSignal: showSignal)
        } else {
            Text("This device is no longer trusted.")
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
