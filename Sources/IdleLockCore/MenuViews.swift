import AppKit
import SwiftUI

enum MenuLayout {
    static let width: CGFloat = 310
    static let inset: CGFloat = 14
}

/// The run state the menu shows, kept here so the SwiftUI parts of the menu update while it is open.
final class MenuModel: ObservableObject {
    @Published var state: IdleLockRunState = .active
}

/// A menu item view whose height can follow its content while the menu is open.
protocol MenuItemFitting: AnyObject {
    func fitContent()
}

/// Hosts SwiftUI in a menu item at its content's size.
final class MenuItemHostingView<Content: View>: NSHostingView<Content>, MenuItemFitting {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    /// Sizes the view to what its content shows now. An open menu neither reports content changes nor follows a
    /// view's new frame by itself, so this measures a fresh copy and tells the menu the item changed.
    func fitContent() {
        let size = NSHostingView(rootView: rootView).fittingSize
        guard size != frame.size else {
            return
        }
        setFrameSize(size)
        if let item = enclosingMenuItem {
            item.menu?.itemChanged(item)
        }
    }
}

extension NSMenuItem {
    static func hosting<Content: View>(_ view: MenuItemHostingView<Content>) -> NSMenuItem {
        view.fitContent()
        let item = NSMenuItem()
        item.view = view
        return item
    }
}

// MARK: - Status

/// What Lock Anyway is doing right now and the delay that applies, at the top of the menu.
struct MenuStatusHeader: View {
    @ObservedObject var model: MenuModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var away: AwayMonitor

    var body: some View {
        // Refreshes the time left on a pause while the menu stays open.
        TimelineView(.periodic(from: .now, by: 15)) { context in
            header(MenuStatus.current(state: model.state, settings: settings, away: away, now: context.date))
        }
        .frame(width: MenuLayout.width, alignment: .leading)
    }

    private func header(_ status: MenuStatus) -> some View {
        HStack(spacing: 11) {
            MenuIconBadge(symbol: status.symbol, fill: status.tone.color, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(status.title)
                    .font(.system(size: 15, weight: .semibold))
                Text(status.detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, MenuLayout.inset)
        .padding(.top, 7)
        .padding(.bottom, 5)
        .accessibilityElement(children: .combine)
    }
}

extension MenuStatus {
    /// The status from the app's live state.
    @MainActor
    static func current(state: IdleLockRunState, settings: AppSettings, away: AwayMonitor, now: Date = Date()) -> MenuStatus {
        let nearby = away.deviceRows.contains { $0.presence == .here } || away.networkRows.contains(where: \.isConnected)
        return MenuStatus(
            state: state,
            away: away.status,
            nearby: nearby,
            normalDelay: settings.lockDelaySeconds,
            awayDelay: settings.effectiveAwayDelaySeconds,
            pausedUntil: settings.pausedIndefinitely ? nil : settings.pausedUntil,
            now: now
        )
    }
}

extension MenuStatus.Tone {
    /// The tone's color, shared by the menu header badge and the menu bar icon.
    var nsColor: NSColor {
        switch self {
        case .on, .here:
            return .systemGreen
        case .away:
            return .systemOrange
        case .attention:
            return .systemYellow
        case .idle:
            return .systemGray
        case .locking:
            return .systemRed
        }
    }

    var color: Color {
        Color(nsColor: nsColor)
    }

    /// The icon's color in the menu bar. Yellow is hard to see on a light menu bar, so there it turns a darker
    /// mustard that still reads as yellow next to the orange of away.
    var menuBarColor: NSColor {
        guard self == .attention else {
            return nsColor
        }
        return NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
            return match == .darkAqua || match == .vibrantDark ? .systemYellow : NSColor(srgbRed: 0.66, green: 0.53, blue: 0, alpha: 1)
        }
    }
}

/// A symbol in a filled circle, like the device rows in the macOS Bluetooth menu. Without a fill it is drawn quietly.
struct MenuIconBadge: View {
    let symbol: String
    let fill: Color?
    let size: CGFloat

    var body: some View {
        ZStack {
            Circle()
                .fill(fill ?? Color.primary.opacity(0.1))
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(iconColor)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var iconColor: Color {
        guard let fill else {
            return .secondary
        }
        return fill == .yellow ? Color.black.opacity(0.7) : .white
    }
}

// MARK: - Away mode

/// Away mode's switch, its rule, and each trusted device and network with whether it is around.
struct AwayMenuSection: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var away: AwayMonitor
    let setEnabled: (Bool) -> Void
    let pauseAway: () -> Void
    let showDeviceDetails: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Text("Away Mode")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 8)
                Toggle("Away Mode", isOn: Binding(get: { settings.awayModeEnabled }, set: setEnabled))
                    .toggleStyle(MenuSwitchStyle())
                    .labelsHidden()
            }
            Text(caption)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !away.deviceRows.isEmpty || !away.networkRows.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(away.deviceRows) { row in
                        AwayMenuDeviceRow(row: row, isWatching: settings.awayModeEnabled, away: away) {
                            showDeviceDetails(row.id)
                        }
                    }
                    ForEach(away.networkRows) { row in
                        AwayMenuNetworkRow(
                            row: row,
                            isWatching: settings.awayModeEnabled,
                            countsAsAway: away.explanation?.networkAway ?? false
                        )
                    }
                }
                .padding(.top, 2)
            }
            if away.status.isAway {
                Button("Pause Until This Mac Locks", action: pauseAway)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, MenuLayout.inset)
        .padding(.vertical, 6)
        .frame(width: MenuLayout.width, alignment: .leading)
    }

    private var caption: String {
        AwayMenuCaption.text(
            status: away.status,
            devices: settings.trustedDevices.map(\.label.title),
            networks: settings.trustedNetworks.map(\.label),
            rule: settings.awayDeviceRule,
            normalDelay: settings.lockDelaySeconds,
            awayDelay: settings.effectiveAwayDelaySeconds
        )
    }
}

private struct AwayMenuDeviceRow: View {
    let row: TrustedDeviceRow
    let isWatching: Bool
    let away: AwayMonitor
    let showDetails: () -> Void

    var body: some View {
        // Ticks so a tag's "heard 12 s ago" counts up while the menu is open.
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Button(action: showDetails) {
                HStack(spacing: 6) {
                    AwayMenuRow(symbol: row.device.symbol, fill: fill, title: row.device.label.title, detail: detail(now: context.date))
                    Image(systemName: "chart.xyaxis.line")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open signal history and range settings for \(row.device.label.title)")
        }
    }

    private var fill: Color? {
        guard isWatching else {
            return nil
        }
        switch row.presence {
        case .here?:
            return .green
        case .leaving?:
            return .yellow
        case .gone?:
            return .orange
        case .checking?, nil:
            return nil
        }
    }

    /// "Nearby −58 dBm · heard 12 s ago", "Out of range (−84 dBm) · gone in 40 sec", or "Gone · Not connected".
    private func detail(now: Date) -> String {
        guard isWatching else {
            return "Not watched while away mode is off"
        }
        let heard = away.lastHeard(for: row.device).map { " \u{00B7} " + ReportClock.heardText(lastHeard: $0, now: now) } ?? ""
        switch row.presence {
        case .here?:
            return row.statusText + heard
        case .leaving(let remaining)?:
            return "\(row.statusText) \u{00B7} gone \(AwayExplanation.countdown(remaining))"
        case .gone?:
            return "Gone \u{00B7} \(row.statusText)" + heard
        case .checking?, nil:
            return row.statusText
        }
    }
}

private struct AwayMenuNetworkRow: View {
    let row: TrustedNetworkRow
    let isWatching: Bool
    let countsAsAway: Bool

    var body: some View {
        AwayMenuRow(symbol: "wifi", fill: fill, title: row.network.label, detail: detail)
    }

    private var fill: Color? {
        guard isWatching else {
            return nil
        }
        if row.isConnected {
            return .green
        }
        return countsAsAway ? .orange : .yellow
    }

    private var detail: String {
        guard isWatching else {
            return "Not watched while away mode is off"
        }
        return row.isConnected ? "This Mac is on it" : "Not connected"
    }
}

private struct AwayMenuRow: View {
    let symbol: String
    let fill: Color?
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 9) {
            MenuIconBadge(symbol: symbol, fill: fill, size: 26)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A switch that shows the accent color when on. The system switch draws gray in a menu, whose window is never
/// active, which makes on and off hard to tell apart.
private struct MenuSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Color.accentColor : Color.primary.opacity(0.16))
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                    .padding(2)
            }
            .frame(width: 34, height: 20)
            .animation(.easeOut(duration: 0.15), value: configuration.isOn)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
