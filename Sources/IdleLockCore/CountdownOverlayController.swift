import AppKit
import SwiftUI

public final class CountdownOverlayController {
    fileprivate final class OverlayModel: ObservableObject {
        @Published var title: String
        @Published var detail: String
        @Published var remainingSeconds: Int
        @Published var showsRemaining: Bool
        /// What is missing, such as "AirTag not nearby", for an away countdown. Nil for a normal countdown.
        @Published var awayReason: String?
        @Published var awaySymbol: String?

        init(title: String, detail: String, remainingSeconds: Int, showsRemaining: Bool) {
            self.title = title
            self.detail = detail
            self.remainingSeconds = remainingSeconds
            self.showsRemaining = showsRemaining
        }
    }

    private var panels: [NSPanel] = []
    /// Each panel's card, in SwiftUI's top-left coordinates, for telling whether the pointer is on it.
    private var cardFrames: [ObjectIdentifier: CGRect] = [:]
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?
    private var localMouseMonitor: Any?
    private var globalMouseMonitor: Any?
    private let model = OverlayModel(
        title: "Locking this Mac soon",
        detail: "Move mouse or press any key to stay unlocked.",
        remainingSeconds: 30,
        showsRemaining: true
    )

    public var onSnooze: ((TimeInterval) -> Void)?
    public var onDisable: (() -> Void)?
    public var onDismiss: (() -> Void)?
    public var onEdgeDismiss: (() -> Void)?
    /// Pause Away Mode, shown only on an away countdown.
    public var onPauseAway: (() -> Void)?

    public init() {}

    private static let countdownInstruction = "Move mouse or press any key to stay unlocked, or choose extra time."

    /// Shows the countdown. An away countdown passes what is missing, which becomes the headline.
    public func showCountdown(remainingSeconds: Int, reason: String? = nil, symbol: String? = nil) {
        model.title = "Locking this Mac in \(remainingSeconds) seconds"
        model.detail = Self.countdownInstruction
        model.awayReason = reason.flatMap { $0.isEmpty ? nil : $0 }
        model.awaySymbol = symbol
        model.remainingSeconds = remainingSeconds
        model.showsRemaining = true
        ensurePanels()
        startEventMonitors()
        presentPanels()
    }

    public func updateReason(_ reason: String?, symbol: String? = nil) {
        let reason = reason.flatMap { $0.isEmpty ? nil : $0 }
        guard model.showsRemaining, model.awayReason != reason || model.awaySymbol != symbol else {
            return
        }
        withAnimation(.easeInOut(duration: 0.2)) {
            model.awayReason = reason
            model.awaySymbol = symbol
        }
    }

    public func updateCountdown(remainingSeconds: Int) {
        guard model.remainingSeconds != remainingSeconds else {
            return
        }

        withAnimation(.easeInOut(duration: 0.28)) {
            model.title = "Locking this Mac in \(remainingSeconds) seconds"
            model.remainingSeconds = remainingSeconds
        }
    }

    /// Keeps the away headline and the number's space, so the buttons stay under a cursor already reaching for them.
    public func showPostponed(message: String = "Lock postponed", detail: String = "Choose extra time or let this close automatically.") {
        model.title = message
        model.detail = detail
        model.remainingSeconds = 0
        model.showsRemaining = false
        ensurePanels()
        startEventMonitors()
        presentPanels()
    }

    public func showTestComplete() {
        // A test leaves away mode alone, so it drops the away headline and its Pause Away Mode button.
        model.awayReason = nil
        model.awaySymbol = nil
        showPostponed(message: "Countdown test complete", detail: "The test did not lock this Mac.")
    }

    public func hide() {
        stopEventMonitors()
        panels.forEach { $0.orderOut(nil) }
        panels.removeAll()
        cardFrames.removeAll()
    }

    /// True while the pointer is over the card, so a postponed card waits for someone reaching for extra time.
    public var isPointerOverCard: Bool {
        let mouse = NSEvent.mouseLocation
        return panels.contains { panel in
            cardFrames[ObjectIdentifier(panel)].map { Self.card($0, in: panel.frame, contains: mouse) } ?? false
        }
    }

    /// The card frame is measured from the panel's top left; the mouse is in screen points from the bottom left.
    public static func card(_ card: CGRect, in panelFrame: NSRect, contains mouse: NSPoint) -> Bool {
        card.contains(CGPoint(x: mouse.x - panelFrame.minX, y: panelFrame.maxY - mouse.y))
    }

    private func startEventMonitors() {
        startKeyMonitors()
        startMouseMonitors()
    }

    private func stopEventMonitors() {
        stopKeyMonitors()
        stopMouseMonitors()
    }

    private func startKeyMonitors() {
        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard self?.handleKeyDown(event) == true else {
                    return event
                }
                return nil
            }
        }

        if globalKeyMonitor == nil {
            globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
                DispatchQueue.main.async {
                    _ = self?.handleKeyDown(event)
                }
            }
        }
    }

    private func stopKeyMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }

        if let globalKeyMonitor {
            NSEvent.removeMonitor(globalKeyMonitor)
            self.globalKeyMonitor = nil
        }
    }

    private func startMouseMonitors() {
        let mouseEvents: NSEvent.EventTypeMask = [
            .mouseMoved,
            .leftMouseDragged,
            .rightMouseDragged,
            .otherMouseDragged
        ]

        if localMouseMonitor == nil {
            localMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseEvents) { [weak self] event in
                guard self?.handleMouseForEdgeDismiss() == true else {
                    return event
                }
                return nil
            }
        }

        if globalMouseMonitor == nil {
            globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseEvents) { [weak self] _ in
                DispatchQueue.main.async {
                    _ = self?.handleMouseForEdgeDismiss()
                }
            }
        }
    }

    private func stopMouseMonitors() {
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }

        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> Bool {
        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        guard event.modifierFlags.intersection(blockedModifiers).isEmpty,
              let characters = event.charactersIgnoringModifiers,
              let index = Int(characters),
              SnoozeOption.all.indices.contains(index - 1)
        else {
            return false
        }

        onSnooze?(SnoozeOption.all[index - 1].seconds)
        return true
    }

    private func handleMouseForEdgeDismiss() -> Bool {
        guard ScreenEdgeDetector.isAtEdge(
            point: NSEvent.mouseLocation,
            screenFrames: NSScreen.screens.map(\.frame)
        ) else {
            return false
        }

        onEdgeDismiss?()
        return true
    }

    private func presentPanels() {
        OverlayPanel.present(panels)
    }

    private func ensurePanels() {
        guard panels.isEmpty else {
            return
        }

        panels = NSScreen.screens.map { screen in
            let panel = OverlayPanel.make(frame: screen.frame, screen: screen)
            panel.acceptsMouseMovedEvents = true
            OverlayPanel.host(CountdownOverlayView(
                model: model,
                onSnooze: { [weak self] seconds in self?.onSnooze?(seconds) },
                onDisable: { [weak self] in self?.onDisable?() },
                onDismiss: { [weak self] in self?.onDismiss?() },
                onPauseAway: { [weak self] in self?.onPauseAway?() },
                onCardFrame: { [weak self, weak panel] frame in
                    if let panel {
                        self?.cardFrames[ObjectIdentifier(panel)] = frame
                    }
                }
            ), in: panel)
            return panel
        }
    }
}

private struct CountdownOverlayView: View {
    @ObservedObject var model: CountdownOverlayController.OverlayModel
    let onSnooze: (TimeInterval) -> Void
    let onDisable: () -> Void
    let onDismiss: () -> Void
    let onPauseAway: () -> Void
    let onCardFrame: (CGRect) -> Void
    private let buttonColumns = [
        GridItem(.fixed(150), spacing: 10),
        GridItem(.fixed(150), spacing: 10),
        GridItem(.fixed(150), spacing: 10),
        GridItem(.fixed(150), spacing: 10)
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(0.46)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    onDismiss()
                }

            VStack(spacing: 18) {
                VStack(spacing: 10) {
                    if let reason = model.awayReason {
                        HStack(spacing: 12) {
                            AwaySymbolBadge(symbol: model.awaySymbol, size: 40)
                            Text(reason)
                                .font(.system(size: 30, weight: .bold))
                                .foregroundStyle(.black)
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                        }
                        AnimatedCountdownTitle(
                            title: model.title,
                            animatesNumber: model.showsRemaining,
                            size: 20,
                            color: Color.black.opacity(0.72)
                        )
                    } else {
                        AnimatedCountdownTitle(
                            title: model.title,
                            animatesNumber: model.showsRemaining
                        )
                    }
                    // Hidden instead of removed: removing it moved the buttons about 50 points mid-click.
                    AnimatedCountdownNumber(
                        value: model.remainingSeconds,
                        color: model.awayReason == nil ? AwayAlertStyle.countdownBlue : AwayAlertStyle.tint
                    )
                    .opacity(model.showsRemaining ? 1 : 0)
                    .accessibilityHidden(!model.showsRemaining)
                    Text(model.detail)
                        .font(.system(size: 16, weight: .regular))
                        .foregroundStyle(Color.black.opacity(0.74))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LazyVGrid(columns: buttonColumns, spacing: 10) {
                    ForEach(SnoozeOption.all) { option in
                        Button {
                            onSnooze(option.seconds)
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(option.key)")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(Color(red: 0.05, green: 0.26, blue: 0.64))
                                    .frame(width: 36, height: 36)
                                    .background(Color.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                                Text(option.title)
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.horizontal, 10)
                            .frame(width: 150, height: 64)
                            .background(Color(red: 0.05, green: 0.26, blue: 0.64))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(Color.white.opacity(0.24), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 10) {
                    if model.awayReason != nil {
                        Button {
                            onPauseAway()
                        } label: {
                            Text("Pause Away Mode")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 180, height: 42)
                                .background(AwayAlertStyle.tint)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color.white.opacity(0.24), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Use the normal delay until it\u{2019}s back")
                    }

                    Button("Disable Locking") {
                        onDisable()
                    }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color(red: 0.14, green: 0.18, blue: 0.24))
                    .frame(width: 180, height: 42)
                    .background(Color(red: 0.89, green: 0.92, blue: 0.95))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.black.opacity(0.16), lineWidth: 1)
                    )
                    .buttonStyle(.plain)
                }
            }
            .padding(28)
            .frame(width: 720)
            .background(OverlayStyle.cardBackground)
            .overlay(alignment: .top) {
                if model.awayReason != nil {
                    AwayAlertStyle.tint.frame(height: 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color.black.opacity(0.20), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.45), radius: 26, x: 0, y: 14)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { onCardFrame($0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private struct AnimatedCountdownTitle: View {
    let title: String
    let animatesNumber: Bool
    var size: CGFloat = 28
    var color: Color = .black

    @ViewBuilder
    var body: some View {
        if #available(macOS 14.0, *), animatesNumber {
            titleText
                .contentTransition(.numericText(countsDown: true))
        } else {
            titleText
                .id(title)
                .transition(.opacity)
        }
    }

    private var titleText: some View {
        Text(title)
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(color)
    }
}

private struct AnimatedCountdownNumber: View {
    let value: Int
    let color: Color

    @ViewBuilder
    var body: some View {
        if #available(macOS 14.0, *) {
            numberText
                .contentTransition(.numericText(countsDown: true))
        } else {
            ZStack {
                numberText
                    .id(value)
                    .transition(.opacity)
            }
        }
    }

    private var numberText: some View {
        Text("\(value)")
            .font(.system(size: 76, weight: .bold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(color)
    }
}

private struct SnoozeOption: Identifiable {
    static let all = [
        SnoozeOption(key: 1, seconds: 900, title: "15 minutes"),
        SnoozeOption(key: 2, seconds: 1_800, title: "30 minutes"),
        SnoozeOption(key: 3, seconds: 3_600, title: "1 hour"),
        SnoozeOption(key: 4, seconds: 7_200, title: "2 hours")
    ]

    let key: Int
    let seconds: TimeInterval
    let title: String

    var id: TimeInterval {
        seconds
    }
}
