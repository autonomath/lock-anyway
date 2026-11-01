import AppKit
import SwiftUI

/// Hosts SwiftUI in an overlay panel and accepts the first click, so a button works without first
/// activating Lock Anyway.
final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

/// The borderless panels the countdown, the battery alerts, and the away card are drawn in.
enum OverlayPanel {
    /// A transparent panel above full-screen apps and on every Space that never takes focus.
    static func make(frame: NSRect, screen: NSScreen) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: frame.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        panel.setFrame(frame, display: true)
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = false
        return panel
    }

    /// Fills the panel with a SwiftUI view that accepts the first click.
    static func host<Content: View>(_ rootView: Content, in panel: NSPanel) {
        let container = NSView(frame: NSRect(origin: .zero, size: panel.frame.size))
        container.autoresizingMask = [.width, .height]
        let hostingView = FirstMouseHostingView(rootView: rootView)
        hostingView.frame = container.bounds
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        panel.contentView = container
    }

    /// Brings the panels to the front, fading in the ones that were hidden unless Reduce Motion is on.
    static func present(_ panels: [NSPanel]) {
        let newlyVisible = panels.filter { !$0.isVisible }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        newlyVisible.forEach { $0.alphaValue = reduceMotion ? 1 : 0 }
        panels.forEach { $0.orderFrontRegardless() }

        guard !reduceMotion, !newlyVisible.isEmpty else {
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.38
            context.allowsImplicitAnimation = true
            newlyVisible.forEach { $0.animator().alphaValue = 1 }
        }
    }
}

enum OverlayStyle {
    /// The warm off-white behind the countdown and every alert card.
    static let cardBackground = Color(red: 0.96, green: 0.96, blue: 0.93)
}

/// Marks an alert shown from a Preview button.
struct PreviewBadge: View {
    var body: some View {
        Text("PREVIEW")
            .font(.system(size: 10, weight: .bold))
            .tracking(0.8)
            .foregroundStyle(Color.black.opacity(0.62))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.08))
            .clipShape(Capsule())
    }
}
