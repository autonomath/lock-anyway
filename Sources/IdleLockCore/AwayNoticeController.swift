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
final class AwayNoticeController {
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
    var onPause: (() -> Void)?
    var onWaitLonger: ((AwayNotice.WaitLonger) -> Bool)?
    var onLowerSensitivity: ((String, Int) -> Bool)?
    var onShowDeviceDetails: ((String, Bool) -> Void)?

    init() {}

    var isVisible: Bool {
        !panels.isEmpty
    }

    func handle(_ event: AwayNoticeEvent) {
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

    func show(_ notice: AwayNotice) {
        if panels.isEmpty {
            model.notice = notice
            buildPanels()
            presentPanels()
        } else {
            replace(with: notice)
        }
        scheduleAutoHide(for: notice)
    }

    func hide() {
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
                onWaitLonger: { [weak self] offer in self?.onWaitLonger?(offer) ?? false },
                onLowerSensitivity: { [weak self] id, threshold in self?.onLowerSensitivity?(id, threshold) ?? false },
                onShowDeviceDetails: { [weak self] id, showSignal in self?.onShowDeviceDetails?(id, showSignal) },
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
    let onWaitLonger: (AwayNotice.WaitLonger) -> Bool
    let onLowerSensitivity: (String, Int) -> Bool
    let onShowDeviceDetails: (String, Bool) -> Void
    let onDismiss: () -> Void
    /// Brief confirmation of the value just saved.
    @State private var savedAdjustment: String?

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
                    VStack(alignment: .leading, spacing: 6) {
                        Button(action: onPause) {
                            Text("Pause Away Mode")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .frame(height: 26)
                                .background(tint)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(CardButtonStyle())
                        .fixedSize()
                        .help("Use the normal delay until it\u{2019}s back")

                        if let advice = notice.deviceAdvice {
                            HStack(spacing: 6) {
                                if let savedAdjustment {
                                    savedLabel(savedAdjustment)
                                } else if let threshold = advice.weakSignal?.suggestedThreshold {
                                    let value = SignalFormatter.dBm(threshold)
                                    outlineButton("Lower to \(value)", tint: tint) {
                                        if onLowerSensitivity(advice.deviceID, threshold) {
                                            showSaved(value)
                                        }
                                    }
                                    .help("Lower sensitivity so weaker signals count as nearby")
                                    .accessibilityLabel("Lower range sensitivity to \(value)")
                                } else if let offer = advice.waitLonger {
                                    outlineButton(offer.buttonTitle, tint: tint) {
                                        if onWaitLonger(offer) {
                                            showSaved(DurationFormatter.menuDelayLabel(offer.longer))
                                        }
                                    }
                                    .help("Set \(offer.name)'s wait to \(DurationFormatter.menuDelayLabel(offer.longer))")
                                }
                                outlineButton("Device Details\u{2026}", tint: tint) {
                                    onShowDeviceDetails(advice.deviceID, advice.weakSignal != nil)
                                }
                                .help("Open this device's signal history and range settings")
                            }
                        }
                    }
                    .padding(.top, 4)
                } else if notice.kind == .back, let savedAdjustment {
                    savedLabel(savedAdjustment)
                }
            }
            .padding(.trailing, 22)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 14)
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .frame(width: width, alignment: .leading)
        .cornerCard(tint: tint, onClose: onDismiss)
        .padding(padding)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func outlineButton(_ title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(tint, lineWidth: 1.5)
                )
        }
        .buttonStyle(CardButtonStyle())
        .fixedSize()
    }

    private func savedLabel(_ value: String) -> some View {
        Label(value, systemImage: "checkmark")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(AwayAlertStyle.backTint)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .fixedSize()
            .accessibilityLabel("Saved \(value)")
    }

    private func showSaved(_ value: String) {
        withAnimation(.easeOut(duration: 0.15)) {
            savedAdjustment = value
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation(.easeIn(duration: 0.2)) {
                savedAdjustment = nil
            }
        }
    }
}

/// Dims and shrinks a card button while it is held, so a click visibly lands.
private struct CardButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
    }
}
