import AppKit
import SwiftUI

public enum PreferencesSection: String, CaseIterable {
    case general
    case away
    case battery

    var title: String {
        switch self {
        case .general:
            return "General"
        case .away:
            return "Away"
        case .battery:
            return "Battery"
        }
    }

    var symbolName: String {
        switch self {
        case .general:
            return "gearshape"
        case .away:
            return DeviceSymbol.available("figure.walk.departure", fallback: "figure.walk")
        case .battery:
            return DeviceSymbol.available("battery.75", fallback: "battery.100")
        }
    }
}

enum PreferencesLayout {
    static let width: CGFloat = 560
}

/// Preferences window with General, Away, and Battery tabs in a toolbar. Each tab sizes the window to fit its content.
public final class PreferencesWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let monitor: IdleMonitor
    private let batteryMonitor: BatteryAlertMonitor
    private let awayMonitor: AwayMonitor
    private let launchAgent: LaunchAgentService
    private let logger: IdleLockLogger
    private let showLog: () -> Void
    private let showRadar: () -> Void
    private let previewAway: () -> Void
    private var window: NSWindow?
    private var tabs: PreferencesTabViewController?

    public init(
        settings: AppSettings,
        monitor: IdleMonitor,
        batteryMonitor: BatteryAlertMonitor,
        awayMonitor: AwayMonitor,
        launchAgent: LaunchAgentService,
        logger: IdleLockLogger,
        showLog: @escaping () -> Void,
        showRadar: @escaping () -> Void,
        previewAway: @escaping () -> Void
    ) {
        self.settings = settings
        self.monitor = monitor
        self.batteryMonitor = batteryMonitor
        self.awayMonitor = awayMonitor
        self.launchAgent = launchAgent
        self.logger = logger
        self.showLog = showLog
        self.showRadar = showRadar
        self.previewAway = previewAway
        super.init()
    }

    public func show(section: PreferencesSection? = nil) {
        let isNew = window == nil
        let window = self.window ?? makeWindow()
        if let section {
            select(section)
        }
        if isNew {
            window.center()
        }

        awayMonitor.beginPreferencesSession()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        tabs?.clearInitialFocus()
    }

    public func windowWillClose(_ notification: Notification) {
        awayMonitor.endPreferencesSession()
    }

    private func select(_ section: PreferencesSection) {
        guard let tabs, let index = PreferencesSection.allCases.firstIndex(of: section) else {
            return
        }
        tabs.selectedTabViewItemIndex = index
    }

    private func makeWindow() -> NSWindow {
        let tabs = PreferencesTabViewController()
        tabs.tabStyle = .toolbar
        for section in PreferencesSection.allCases {
            let pane = makePane(section)
            pane.title = section.title
            let item = NSTabViewItem(viewController: pane)
            item.label = section.title
            item.image = NSImage(systemSymbolName: section.symbolName, accessibilityDescription: section.title)
            tabs.addTabViewItem(item)
        }

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.toolbar?.allowsUserCustomization = false
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.tabs = tabs
        self.window = window
        return window
    }

    private func makePane(_ section: PreferencesSection) -> NSViewController {
        switch section {
        case .general:
            return hosting(GeneralPane(
                settings: settings,
                away: awayMonitor,
                monitor: monitor,
                launchAgent: launchAgent,
                logger: logger,
                showLog: showLog,
                openAway: { [weak self] in
                    self?.select(.away)
                },
                showRadar: showRadar
            ))
        case .away:
            return hosting(AwayPane(settings: settings, away: awayMonitor, monitor: monitor, showRadar: showRadar, previewAway: previewAway))
        case .battery:
            return hosting(BatteryPane(settings: settings, batteryMonitor: batteryMonitor))
        }
    }

    private func hosting<Content: View>(_ rootView: Content) -> NSViewController {
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = [.preferredContentSize]
        return controller
    }
}

private final class PreferencesTabViewController: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        clearInitialFocus()
    }

    /// AppKit focuses the first text field in a newly shown tab. Opening a tab should not highlight a field.
    func clearInitialFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.view.window, window.firstResponder is NSText else {
                return
            }
            window.makeFirstResponder(nil)
        }
    }
}

// MARK: - General

private struct GeneralPane: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var away: AwayMonitor
    let monitor: IdleMonitor
    let launchAgent: LaunchAgentService
    let logger: IdleLockLogger
    let showLog: () -> Void
    let openAway: () -> Void
    let showRadar: () -> Void

    var body: some View {
        Form {
            Section {
                AwaySummaryCard(settings: settings, status: away.status, open: openAway, showRadar: showRadar)
            }

            Section("Schedule") {
                DurationChoice(
                    title: "Lock after",
                    customTitle: "Custom delay",
                    presets: IdleLockDefaults.delayPresetSeconds,
                    value: settings.lockDelaySeconds,
                    customSeed: settings.customDelaySeconds,
                    parseError: "Could not parse custom delay.",
                    choosePreset: { seconds in
                        settings.setLockDelaySeconds(seconds)
                        monitor.refreshSoon()
                    },
                    chooseCustom: { seconds in
                        settings.setCustomDelaySeconds(seconds)
                        monitor.refreshSoon()
                    }
                )

                Picker("Countdown", selection: countdownBinding) {
                    ForEach(IdleLockDefaults.countdownPresetSeconds, id: \.self) { seconds in
                        Text(DurationFormatter.menuDelayLabel(seconds)).tag(seconds)
                    }
                }
                .pickerStyle(.segmented)

                Toggle("Play a sound when the countdown starts", isOn: soundBinding)

                LabeledContent("Countdown popup") {
                    Button("Preview") {
                        monitor.testCountdown()
                    }
                }
            }

            Section {
                PauseRow(settings: settings, monitor: monitor)
                Toggle("Start at Login", isOn: startAtLoginBinding)
            } footer: {
                HStack {
                    Spacer()
                    Button("Show Log", action: showLog)
                        .buttonStyle(.link)
                        .font(.caption)
                        .help(logger.logURL.path)
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(width: PreferencesLayout.width)
    }

    private var countdownBinding: Binding<TimeInterval> {
        Binding(
            get: { settings.countdownSeconds },
            set: { value in
                settings.setCountdownSeconds(value)
                monitor.refreshSoon()
            }
        )
    }

    private var soundBinding: Binding<Bool> {
        Binding(
            get: { settings.soundEnabled },
            set: { settings.setSoundEnabled($0) }
        )
    }

    private var startAtLoginBinding: Binding<Bool> {
        Binding(
            get: { settings.startAtLogin },
            set: { enabled in
                do {
                    if enabled {
                        try launchAgent.installLaunchAgent(loadNow: false)
                    } else {
                        try launchAgent.disableLaunchAgent()
                    }
                    settings.setStartAtLogin(enabled)
                } catch {
                    settings.setStartAtLogin(false)
                    logger.log("Start at Login change failed: \(error.localizedDescription)")
                    presentErrorAlert(error.localizedDescription)
                }
            }
        )
    }
}

/// Away mode's place on the General tab: what it does, whether it is on, and a way into its tab.
private struct AwaySummaryCard: View {
    @ObservedObject var settings: AppSettings
    let status: AwayStatus
    let open: () -> Void
    let showRadar: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            AwayIcon(size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text("Lock sooner when away")
                    .font(.headline)
                subtitle
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            if status.hasSignals {
                if status.isEnabled {
                    Button(action: showRadar) {
                        Label("Radar", systemImage: RadarSymbol.name)
                    }
                    .help("Open the signal radar")
                }
                Button("Settings\u{2026}", action: open)
            } else {
                Button("Set Up\u{2026}", action: open)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var subtitle: some View {
        let line = AwayStatusLine(
            status: status,
            normalDelay: settings.lockDelaySeconds,
            awayDelay: settings.effectiveAwayDelaySeconds
        )
        switch line.tone {
        case .off:
            Text(line.detail ?? line.title)
                .font(.callout)
                .foregroundStyle(.secondary)
        case .ready:
            AwayStatusLabel(tone: .ready, text: "On, watching \(watchedNames)")
                .font(.callout)
        case .away, .attention:
            AwayStatusLabel(tone: line.tone, text: line.title)
                .font(.callout)
        }
    }

    private var watchedNames: String {
        let names = settings.trustedDevices.map(\.name) + settings.trustedNetworks.map(\.label)
        switch names.count {
        case 0:
            return "nothing yet"
        case 1:
            return names[0]
        case 2:
            return "\(names[0]) and \(names[1])"
        case 3:
            return "\(names[0]), \(names[1]), and \(names[2])"
        default:
            return "\(names[0]), \(names[1]), and \(names.count - 2) more"
        }
    }
}

private struct PauseRow: View {
    @ObservedObject var settings: AppSettings
    let monitor: IdleMonitor

    var body: some View {
        // Refreshes the remaining pause time while the window stays open.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            LabeledContent {
                if settings.isPaused {
                    Button("Resume") {
                        monitor.resume()
                    }
                } else {
                    Menu("Pause for") {
                        Button("30 min") {
                            monitor.pause(for: 1_800)
                        }
                        Button("1 hour") {
                            monitor.pause(for: 3_600)
                        }
                        Button("Until resumed") {
                            monitor.pauseUntilResumed()
                        }
                    }
                    .fixedSize()
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pause")
                    if let description = settings.pauseDescription {
                        Text(description)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
    }
}

// MARK: - Battery

private struct BatteryPane: View {
    @ObservedObject var settings: AppSettings
    let batteryMonitor: BatteryAlertMonitor

    var body: some View {
        Form {
            Section {
                Toggle(isOn: alertsBinding) {
                    Text("Low battery alerts")
                    Text("Alerts at 10%, 5%, and 2%. Each one closes when you plug in.")
                }
                .disabled(!hasBattery)
            } footer: {
                if !hasBattery {
                    Text("This Mac has no battery.")
                }
            }

            Section("Preview") {
                ForEach(BatteryAlertLevel.allCases) { level in
                    LabeledContent {
                        Button("Preview") {
                            batteryMonitor.preview(level)
                        }
                        .accessibilityLabel("Preview the \(level.threshold)% alert")
                    } label: {
                        Text("At \(level.threshold)%")
                        Text(level.coversScreen ? "Dims the screen and plays the alert sound" : "Shows a card in the corner")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(width: PreferencesLayout.width)
    }

    private var hasBattery: Bool {
        batteryMonitor.hasBattery
    }

    private var alertsBinding: Binding<Bool> {
        Binding(
            get: { hasBattery && settings.batteryAlertsEnabled },
            set: { batteryMonitor.setAlertsEnabled($0) }
        )
    }
}

// MARK: - Shared

/// A delay picker with presets and a "Custom" choice that reveals a text field.
struct DurationChoice: View {
    let title: String
    let customTitle: String
    let presets: [TimeInterval]
    let value: TimeInterval
    /// Value to start the text field with when switching from a preset to Custom.
    let customSeed: TimeInterval
    let parseError: String
    let choosePreset: (TimeInterval) -> Void
    let chooseCustom: (TimeInterval) -> Void

    @State private var editingCustom = false
    @State private var text = ""
    @FocusState private var fieldFocused: Bool

    private static let customTag: TimeInterval = -1

    private var isPreset: Bool {
        presets.contains(value)
    }

    var body: some View {
        Picker(title, selection: selection) {
            ForEach(presets, id: \.self) { seconds in
                Text(DurationFormatter.menuDelayLabel(seconds)).tag(seconds)
            }
            Divider()
            Text(isPreset ? "Custom\u{2026}" : "Custom (\(DurationFormatter.menuDelayLabel(value)))")
                .tag(Self.customTag)
        }
        .pickerStyle(.menu)
        .onAppear {
            text = DurationFormatter.compact(isPreset ? customSeed : value)
        }
        .onChange(of: value) { newValue in
            if !presets.contains(newValue) {
                text = DurationFormatter.compact(newValue)
            }
        }

        if editingCustom || !isPreset {
            LabeledContent(customTitle) {
                HStack(spacing: 6) {
                    TextField(customTitle, text: $text, prompt: Text("e.g. 45s, 7m"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                        .focused($fieldFocused)
                        .onSubmit(apply)
                    Button("Apply", action: apply)
                }
            }
        }
    }

    private var selection: Binding<TimeInterval> {
        Binding(
            get: { isPreset && !editingCustom ? value : Self.customTag },
            set: { newValue in
                if newValue == Self.customTag {
                    editingCustom = true
                    if isPreset {
                        text = DurationFormatter.compact(customSeed)
                    }
                    DispatchQueue.main.async {
                        fieldFocused = true
                    }
                } else {
                    editingCustom = false
                    choosePreset(newValue)
                }
            }
        )
    }

    private func apply() {
        guard let seconds = DurationParser.parseSeconds(text) else {
            presentErrorAlert(parseError)
            return
        }
        editingCustom = false
        chooseCustom(seconds)
    }
}

/// The away mode icon: a walking figure on a blue tile.
struct AwayIcon: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
            .fill(LinearGradient(
                colors: [Color(red: 0.24, green: 0.48, blue: 0.93), Color(red: 0.09, green: 0.31, blue: 0.64)],
                startPoint: .top,
                endPoint: .bottom
            ))
            .overlay(
                Image(systemName: PreferencesSection.away.symbolName)
                    .font(.system(size: size * 0.5, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A colored dot with away mode's status and an optional detail line.
struct AwayStatusLabel: View {
    let tone: AwayStatusLine.Tone
    let text: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Circle()
                .fill(tone.color)
                .frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { dimensions in
                    dimensions[.bottom] - 0.5
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

extension AwayStatusLine.Tone {
    var color: Color {
        switch self {
        case .off:
            return Color.secondary
        case .ready:
            return Color.green
        case .away:
            return Color.orange
        case .attention:
            return Color.yellow
        }
    }
}
