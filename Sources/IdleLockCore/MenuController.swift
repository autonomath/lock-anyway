import AppKit
import Foundation

public final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let settings: AppSettings
    private let monitor: IdleMonitor
    private let lockService: LockService
    private let awayMonitor: AwayMonitor
    private let showPreferences: (PreferencesSection?) -> Void
    private let showRadar: () -> Void
    private let showLog: () -> Void
    private var state: IdleLockRunState = .active
    private weak var awayMenu: NSMenu?

    public init(
        settings: AppSettings,
        monitor: IdleMonitor,
        lockService: LockService,
        awayMonitor: AwayMonitor,
        showPreferences: @escaping (PreferencesSection?) -> Void,
        showRadar: @escaping () -> Void,
        showLog: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.settings = settings
        self.monitor = monitor
        self.lockService = lockService
        self.awayMonitor = awayMonitor
        self.showPreferences = showPreferences
        self.showRadar = showRadar
        self.showLog = showLog
        super.init()
        statusItem.length = NSStatusItem.squareLength
        update(state: .active)
    }

    public func update(state: IdleLockRunState) {
        self.state = state
        updateStatusButton()
        rebuildMenu()
    }

    /// Rebuilds the menu after away mode changes without a change in run state.
    public func refresh() {
        update(state: state)
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else {
            return
        }
        button.imagePosition = .imageOnly
        button.image = statusIcon(for: state)
        button.image?.isTemplate = true
        button.title = ""
        button.toolTip = "Lock Anyway: \(state.displayName)"
    }

    private func statusIcon(for state: IdleLockRunState) -> NSImage? {
        let name: String
        switch state {
        case .active:
            name = "lock.circle"
        case .paused:
            name = "pause.circle"
        case .countdown:
            name = "timer"
        case .locking:
            name = "lock.rotation"
        case .locked:
            name = "lock.fill"
        case .disabled:
            name = "lock.trianglebadge.exclamationmark"
        }

        return NSImage(systemSymbolName: name, accessibilityDescription: state.displayName)
            ?? fallbackStatusIcon(for: state)
    }

    private func fallbackStatusIcon(for state: IdleLockRunState) -> NSImage? {
        let name: String
        switch state {
        case .active:
            name = "lock"
        case .paused:
            name = "pause.circle"
        case .countdown:
            name = "timer"
        case .locking:
            name = "lock"
        case .locked:
            name = "lock.fill"
        case .disabled:
            name = "exclamationmark.triangle"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: state.displayName)
    }

    private func rebuildMenu() {
        let menu = NSMenu()

        let stateItem = NSMenuItem(title: stateDescription, action: stateItemAction, keyEquivalent: "")
        stateItem.image = stateIcon
        stateItem.image?.isTemplate = true
        stateItem.isEnabled = true
        stateItem.toolTip = stateToolTip
        menu.addItem(stateItem)
        menu.addItem(.separator())

        let radarItem = NSMenuItem(title: "Signal Radar...", action: #selector(openRadar), keyEquivalent: "r")
        radarItem.image = menuSymbol(RadarSymbol.name)
        radarItem.toolTip = "See trusted and nearby devices by signal strength, add or remove them, and drag a ring to set a device's range"
        menu.addItem(radarItem)

        let lockItem = NSMenuItem(title: "Lock Now", action: #selector(lockNow), keyEquivalent: "")
        lockItem.image = menuSymbol("lock")
        menu.addItem(lockItem)
        menu.addItem(.separator())

        menu.addItem(lockDelayMenu())

        menu.addItem(awayModeMenu())

        if settings.isPaused {
            menu.addItem(NSMenuItem(title: "Resume", action: #selector(resume), keyEquivalent: ""))
        }

        menu.addItem(pauseMenu())

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Show Log...", action: #selector(openLog), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Preferences...", action: #selector(openPreferences), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(quit), keyEquivalent: "q"))

        menu.items.forEach { $0.target = self }
        statusItem.menu = menu
    }

    private var stateDescription: String {
        switch state {
        case .active:
            let away = awayMonitor.status
            if away.isAway, let reason = away.primaryReason {
                return "Active - locks after \(DurationFormatter.menuDelayLabel(settings.effectiveAwayDelaySeconds)) (away: \(reason))"
            }
            if away.isSuspended {
                return "Active - locks after \(DurationFormatter.menuDelayLabel(settings.lockDelaySeconds)) (away mode paused)"
            }
            return "Active - locks after \(DurationFormatter.menuDelayLabel(settings.lockDelaySeconds))"
        case .paused(let reason):
            return reason
        case .countdown(let seconds):
            return "Locking this Mac in \(seconds)s"
        case .locking:
            return "Locking this Mac..."
        case .locked:
            return "This Mac is locked"
        case .disabled(let reason):
            return reason.localizedCaseInsensitiveContains("accessibility")
                ? "Needs Accessibility Permission..."
                : "Disabled"
        }
    }

    private var stateToolTip: String {
        switch state {
        case .active:
            let away = awayMonitor.status
            if away.isAway {
                return "Lock Anyway is monitoring keyboard and mouse inactivity. Away: \(away.reasons.joined(separator: "; "))."
            }
            return "Lock Anyway is monitoring keyboard and mouse inactivity."
        case .paused(let reason):
            return reason
        case .countdown(let seconds):
            return "Lock Anyway will lock this Mac in \(seconds) seconds."
        case .locking:
            return "Lock Anyway asked macOS to lock this Mac and is waiting for confirmation."
        case .locked:
            return "This Mac's local login session is locked."
        case .disabled(let reason):
            return reason
        }
    }

    private var stateIcon: NSImage? {
        switch state {
        case .active:
            return NSImage(systemSymbolName: "checkmark.circle", accessibilityDescription: "Active")
        case .paused:
            return NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Paused")
        case .countdown:
            return NSImage(systemSymbolName: "timer", accessibilityDescription: "Countdown")
        case .locking:
            return NSImage(systemSymbolName: "lock.rotation", accessibilityDescription: "Locking")
        case .locked:
            return NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Locked")
        case .disabled:
            return NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: "Disabled")
        }
    }

    private var stateItemAction: Selector? {
        switch state {
        case .disabled(let reason) where reason.localizedCaseInsensitiveContains("accessibility"):
            return #selector(grantAccessibility)
        case .disabled:
            return #selector(showDisabledReason)
        case .active where awayMonitor.status.isAway || awayMonitor.status.isSuspended:
            return #selector(openAwayPreferences)
        default:
            return #selector(openPreferences)
        }
    }

    private func lockDelayMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Lock after", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        for seconds in IdleLockDefaults.delayPresetSeconds {
            let preset = NSMenuItem(title: DurationFormatter.menuDelayLabel(seconds), action: #selector(setDelay(_:)), keyEquivalent: "")
            preset.representedObject = seconds
            preset.state = Int(settings.lockDelaySeconds) == Int(seconds) ? .on : .off
            preset.target = self
            submenu.addItem(preset)
        }

        let custom = NSMenuItem(title: "Custom...", action: #selector(customDelay), keyEquivalent: "")
        custom.target = self
        submenu.addItem(custom)

        if !IdleLockDefaults.delayPresetSeconds.contains(settings.lockDelaySeconds) {
            let current = NSMenuItem(title: "Current: \(DurationFormatter.menuDelayLabel(settings.lockDelaySeconds))", action: #selector(setDelay(_:)), keyEquivalent: "")
            current.representedObject = settings.lockDelaySeconds
            current.state = .on
            current.target = self
            submenu.addItem(.separator())
            submenu.addItem(current)
        }

        item.submenu = submenu
        return item
    }

    private func pauseMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Pause for", action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        let thirty = NSMenuItem(title: "30 min", action: #selector(pauseFor(_:)), keyEquivalent: "")
        thirty.representedObject = TimeInterval(1_800)
        let hour = NSMenuItem(title: "1 hour", action: #selector(pauseFor(_:)), keyEquivalent: "")
        hour.representedObject = TimeInterval(3_600)
        let until = NSMenuItem(title: "Until resumed", action: #selector(pauseUntilResumed), keyEquivalent: "")

        [thirty, hour, until].forEach {
            $0.target = self
            submenu.addItem($0)
        }

        item.submenu = submenu
        return item
    }

    private func awayModeMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Away mode", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Away mode")
        submenu.delegate = self
        populateAwayMenu(submenu)
        item.submenu = submenu
        awayMenu = submenu
        return item
    }

    /// Device and network rows change often, so the submenu is filled again each time it opens.
    public func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === awayMenu {
            populateAwayMenu(menu)
        }
    }

    private func populateAwayMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let status = awayMonitor.status
        let enabled = settings.awayModeEnabled

        let toggle = NSMenuItem(title: "Lock sooner when away", action: #selector(toggleAwayMode), keyEquivalent: "")
        toggle.state = enabled ? .on : .off
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(.separator())

        guard enabled, status.hasSignals else {
            if enabled {
                menu.addItem(awayInfoItem("Nothing to watch yet", detail: nil, image: statusDot(.attention)))
            }
            let setUp = NSMenuItem(
                title: status.hasSignals ? "Away settings..." : "Set up away mode...",
                action: #selector(openAwayPreferences),
                keyEquivalent: ""
            )
            setUp.target = self
            menu.addItem(setUp)
            return
        }

        let line = AwayStatusLine(
            status: status,
            normalDelay: settings.lockDelaySeconds,
            awayDelay: settings.effectiveAwayDelaySeconds,
            explanation: awayMonitor.explanation
        )
        menu.addItem(awayInfoItem(line.title, detail: line.detail, image: statusDot(line.tone)))
        if status.isAway {
            let pause = NSMenuItem(title: "Pause Away Mode", action: #selector(pauseAwayMode), keyEquivalent: "")
            pause.target = self
            pause.toolTip = "Use the normal delay until a trusted device or network is back"
            menu.addItem(pause)
        }
        menu.addItem(.separator())

        for row in awayMonitor.deviceRows {
            menu.addItem(awayInfoItem(row.device.label.title, detail: row.statusText, image: menuSymbol(row.device.symbol)))
        }
        for row in awayMonitor.networkRows {
            menu.addItem(awayInfoItem(
                row.network.label,
                detail: row.isConnected ? "Connected now" : "Not connected",
                image: menuSymbol("wifi")
            ))
        }

        menu.addItem(.separator())
        menu.addItem(awayDelayMenu())
        let settingsItem = NSMenuItem(title: "Away settings...", action: #selector(openAwayPreferences), keyEquivalent: "")
        settingsItem.target = self
        menu.addItem(settingsItem)
    }

    private func awayDelayMenu() -> NSMenuItem {
        let item = NSMenuItem(title: "Away delay", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        let current = settings.awayLockDelaySeconds

        for seconds in AwayDefaults.delayPresetSeconds {
            let preset = NSMenuItem(title: DurationFormatter.menuDelayLabel(seconds), action: #selector(setAwayDelay(_:)), keyEquivalent: "")
            preset.representedObject = seconds
            preset.state = Int(current) == Int(seconds) ? .on : .off
            preset.target = self
            submenu.addItem(preset)
        }

        if !AwayDefaults.delayPresetSeconds.contains(current) {
            let custom = NSMenuItem(title: "Current: \(DurationFormatter.menuDelayLabel(current))", action: #selector(setAwayDelay(_:)), keyEquivalent: "")
            custom.representedObject = current
            custom.state = .on
            custom.target = self
            submenu.addItem(.separator())
            submenu.addItem(custom)
        }

        item.submenu = submenu
        return item
    }

    /// A status row that opens the Away tab when chosen.
    private func awayInfoItem(_ title: String, detail: String?, image: NSImage?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(openAwayPreferences), keyEquivalent: "")
        item.target = self
        item.image = image
        if let detail {
            let detail = detail.hasSuffix(".") ? String(detail.dropLast()) : detail
            if #available(macOS 14.4, *) {
                item.subtitle = detail
            } else {
                item.title = "\(title) \u{2014} \(detail)"
            }
        }
        return item
    }

    private func menuSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        image?.isTemplate = true
        return image
    }

    private func statusDot(_ tone: AwayStatusLine.Tone) -> NSImage? {
        let color: NSColor
        switch tone {
        case .off:
            color = .secondaryLabelColor
        case .ready:
            color = .systemGreen
        case .away:
            color = .systemOrange
        case .attention:
            color = .systemYellow
        }
        let configuration = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    @objc private func setDelay(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else {
            return
        }
        settings.setLockDelaySeconds(seconds)
        monitor.refreshSoon()
        update(state: state)
    }

    @objc private func customDelay() {
        let alert = NSAlert()
        alert.messageText = "Custom Lock Delay"
        alert.informativeText = "Enter seconds, minutes, or hours. Examples: 30s, 5m, 1h."
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel")

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = DurationFormatter.compact(settings.customDelaySeconds)
        alert.accessoryView = field

        guard alert.runModal() == .alertFirstButtonReturn,
              let parsed = DurationParser.parseSeconds(field.stringValue)
        else {
            return
        }

        settings.setCustomDelaySeconds(parsed)
        monitor.refreshSoon()
        update(state: state)
    }

    @objc private func pauseFor(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else {
            return
        }
        monitor.pause(for: seconds)
        update(state: monitor.state)
    }

    @objc private func pauseUntilResumed() {
        monitor.pauseUntilResumed()
        update(state: monitor.state)
    }

    @objc private func toggleAwayMode() {
        let enable = !settings.awayModeEnabled
        awayMonitor.setEnabled(enable)
        monitor.refreshSoon()
        if enable, !awayMonitor.status.hasSignals {
            showPreferences(.away)
        }
    }

    @objc private func setAwayDelay(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else {
            return
        }
        awayMonitor.setAwayDelay(seconds)
        monitor.refreshSoon()
    }

    @objc private func pauseAwayMode() {
        awayMonitor.pauseUntilSignalReturns()
        monitor.refreshSoon()
    }

    @objc private func resume() {
        monitor.resume()
        update(state: monitor.state)
    }

    @objc private func grantAccessibility() {
        lockService.openAccessibilityPermissionHelp()
        monitor.refreshSoon()
    }

    @objc private func showDisabledReason() {
        if case .disabled(let reason) = state {
            presentErrorAlert(reason)
        }
    }

    @objc private func openPreferences() {
        showPreferences(nil)
    }

    @objc private func openAwayPreferences() {
        showPreferences(.away)
    }

    @objc private func openRadar() {
        showRadar()
    }

    @objc private func openLog() {
        showLog()
    }

    @objc private func lockNow() {
        monitor.lockNow()
        update(state: monitor.state)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
