import AppKit
import SwiftUI

/// Colors shared by the away countdown and the away notice card.
enum AwayAlertStyle {
    static let tint = Color(red: 0.86, green: 0.40, blue: 0.04)
    static let pausedTint = Color(red: 0.33, green: 0.40, blue: 0.52)
    static let backTint = Color(red: 0.12, green: 0.55, blue: 0.29)
    static let countdownBlue = Color(red: 0.04, green: 0.19, blue: 0.42)

    static func tint(_ kind: AwayNotice.Kind) -> Color {
        switch kind {
        case .away:
            return tint
        case .paused:
            return pausedTint
        case .back:
            return backTint
        }
    }
}

/// The missing device's symbol in a tinted circle.
struct AwaySymbolBadge: View {
    let symbol: String?
    let size: CGFloat
    var tint: Color = AwayAlertStyle.tint

    var body: some View {
        Circle()
            .fill(tint)
            .overlay(
                Image(systemName: DeviceSymbol.available(symbol ?? AwayNotice.defaultSymbol, fallback: "figure.walk"))
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A card in the top-right corner of every screen that says when a trusted device or network goes missing,
/// when away mode pauses, and when the device is back.
public final class AwayNoticeController {
    fileprivate final class NoticeModel: ObservableObject {
        @Published var notice: AwayNotice

        init(notice: AwayNotice) {
            self.notice = notice
        }
    }

    private enum Layout {
        static let cardWidth: CGFloat = 360
        static let shadowPadding: CGFloat = 18
        static let screenInset: CGFloat = 12
    }

    private struct Panel {
        let window: NSPanel
        let hostingView: NSView
        let screen: NSScreen
    }

    private var panels: [Panel] = []
    private var pendingHide: DispatchWorkItem?
    private let model = NoticeModel(notice: AwayNotice(kind: .away, title: "", detail: "", symbol: AwayNotice.defaultSymbol))

    /// Pause Away Mode on a real notice. A preview only closes.
    public var onPause: (() -> Void)?

    public init() {}

    public var isVisible: Bool {
        !panels.isEmpty
    }

    public func handle(_ event: AwayNoticeEvent) {
        switch event {
        case .show(let notice):
            show(notice)
        case .update(let notice):
            guard isVisible else {
                return
            }
            replace(with: notice)
        case .resolve(let notice):
            guard isVisible else {
                return
            }
            replace(with: notice)
        case .hide:
            hide()
        }
    }

    public func show(_ notice: AwayNotice) {
        if panels.isEmpty {
            model.notice = notice
            buildPanels()
            presentPanels()
        } else {
            replace(with: notice)
        }
        scheduleAutoHide(for: notice)
    }

    public func hide() {
        pendingHide?.cancel()
        pendingHide = nil
        panels.forEach { $0.window.orderOut(nil) }
        panels.removeAll()
    }

    private func replace(with notice: AwayNotice) {
        guard notice != model.notice else {
            return
        }
        withAnimation(.easeInOut(duration: 0.25)) {
            model.notice = notice
        }
        resizePanels()
        scheduleAutoHide(for: notice)
    }

    /// A missing device stays on screen until it is back or the user closes the card. Other cards close on their own.
    private func scheduleAutoHide(for notice: AwayNotice) {
        pendingHide?.cancel()
        pendingHide = nil
        let delay: TimeInterval
        switch notice.kind {
        case .away:
            guard notice.isPreview else {
                return
            }
            delay = 12
        case .paused:
            delay = 20
        case .back:
            delay = 4
        }
        let work = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func pauseTapped() {
        if model.notice.isPreview {
            hide()
        } else {
            onPause?()
        }
    }

    private func buildPanels() {
        panels = NSScreen.screens.map { screen in
            let view = AwayNoticeCardView(
                model: model,
                width: Layout.cardWidth,
                padding: Layout.shadowPadding,
                onPause: { [weak self] in self?.pauseTapped() },
                onDismiss: { [weak self] in self?.hide() }
            )
            // The card sizes the panel to its text, so the hosting view is the panel's content directly.
            let hostingView = FirstMouseHostingView(rootView: view)
            let window = OverlayPanel.make(frame: NSRect(x: 0, y: 0, width: 100, height: 100), screen: screen)
            window.contentView = hostingView
            let panel = Panel(window: window, hostingView: hostingView, screen: screen)
            position(panel)
            return panel
        }
    }

    private func resizePanels() {
        panels.forEach(position)
        // SwiftUI may finish laying out new text on the next pass, so measure once more.
        DispatchQueue.main.async { [weak self] in
            self?.panels.forEach { self?.position($0) }
        }
    }

    /// Keeps the card's top-right corner pinned while its height follows the text.
    private func position(_ panel: Panel) {
        panel.hostingView.layoutSubtreeIfNeeded()
        let size = panel.hostingView.fittingSize
        let visible = panel.screen.visibleFrame
        let frame = NSRect(
            x: visible.maxX - Layout.screenInset - Layout.cardWidth - Layout.shadowPadding,
            y: visible.maxY - Layout.screenInset + Layout.shadowPadding - size.height,
            width: size.width,
            height: size.height
        )
        panel.window.setFrame(frame, display: true)
    }

    private func presentPanels() {
        OverlayPanel.present(panels.map(\.window))
    }
}

private struct AwayNoticeCardView: View {
    @ObservedObject var model: AwayNoticeController.NoticeModel
    let width: CGFloat
    let padding: CGFloat
    let onPause: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let notice = model.notice
        let tint = AwayAlertStyle.tint(notice.kind)

        HStack(alignment: .top, spacing: 12) {
            AwaySymbolBadge(symbol: notice.symbol, size: 38, tint: tint)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(notice.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if notice.isPreview {
                        PreviewBadge()
                    }
                }
                Text(notice.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.black.opacity(0.70))
                    .fixedSize(horizontal: false, vertical: true)

                if notice.kind == .away {
                    Button(action: onPause) {
                        Text("Pause Away Mode")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .frame(height: 26)
                            .background(tint)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Use the normal delay until it\u{2019}s back")
                    .padding(.top, 4)
                }
            }
            .padding(.trailing, 22)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(width: width, alignment: .leading)
        .background(OverlayStyle.cardBackground)
        .overlay(alignment: .leading) {
            tint.frame(width: 5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.black.opacity(0.20), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.62))
                    .frame(width: 22, height: 22)
                    .background(Color.black.opacity(0.07))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Close")
            .accessibilityLabel("Close")
            .padding(8)
        }
        .shadow(color: .black.opacity(0.30), radius: 12, x: 0, y: 6)
        .padding(padding)
        .fixedSize(horizontal: false, vertical: true)
    }
}
