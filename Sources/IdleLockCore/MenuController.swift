import AppKit
import Foundation

@MainActor
final class MenuController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let settings: AppSettings
    private let monitor: IdleMonitor
    private let lockService: LockService
    private let awayMonitor: AwayMonitor
    private let showPreferences: (PreferencesSection?) -> Void
    private let showRadar: () -> Void
    private let showDeviceDetails: (String) -> Void
    private let showLog: () -> Void
    private let model = MenuModel()
    private let menu = NSMenu()
    private var isOpen = false
    /// The status and away sections in the menu now, measured again when what they show changes.
    private var sections: [MenuItemFitting] = []
    /// The items the menu was last filled with, so a change while it is open adds or removes the right ones.
    private var filledShape: Shape?

    /// What decides which plain items the menu holds. The status and away sections update themselves.
    private struct Shape: Equatable {
        var isPaused: Bool
        var disabledReason: String?
        var hasSignals: Bool
    }

    init(
        settings: AppSettings,
        monitor: IdleMonitor,
        lockService: LockService,
        awayMonitor: AwayMonitor,
        showPreferences: @escaping (PreferencesSection?) -> Void,
        showRadar: @escaping () -> Void,
        showDeviceDetails: @escaping (String) -> Void,
        showLog: @escaping () -> Void
    ) {
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.settings = settings
        self.monitor = monitor
        self.lockService = lockService
        self.awayMonitor = awayMonitor
        self.showPreferences = showPreferences
        self.showRadar = showRadar
        self.showDeviceDetails = showDeviceDetails
        self.showLog = showLog
        super.init()
        statusItem.length = NSStatusItem.squareLength
        menu.delegate = self
        statusItem.menu = menu
        updateStatusButton()
    }

    func update(state: IdleLockRunState) {
        if model.state != state {
            model.state = state
        }
        updateStatusButton()
        refillIfOpen()
    }

    /// Updates the menu after away mode changes without a change in run state.
    func refresh() {
        updateStatusButton()
        refillIfOpen()
    }

    /// Opens the menu at the top right of the screen, for automation and screenshots, even when a menu bar manager
    /// hides the icon. With a delay, closes it again after that many seconds.
    func open(closingAfter seconds: TimeInterval?) {
        if let seconds {
            let timer = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.menu.cancelTracking()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        guard let frame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else {
            return
        }
        menu.popUp(positioning: nil, at: NSPoint(x: frame.maxX - MenuLayout.width - 60, y: frame.maxY - 4), in: nil)
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === self.menu {
            fill(menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === self.menu {
            isOpen = true
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === self.menu {
            isOpen = false
        }
    }

    private var shape: Shape {
        var disabledReason: String?
        if case .disabled(let reason) = model.state {
            disabledReason = reason
        }
        return Shape(isPaused: settings.isPaused, disabledReason: disabledReason, hasSignals: awayMonitor.status.hasSignals)
    }

    private func refillIfOpen() {
        guard isOpen else {
            return
        }
        guard shape != filledShape else {
            sections.forEach { $0.fitContent() }
            return
        }
        // Waits for the current event to finish, in case it came from a control inside the menu. The main dispatch
        // queue waits until the menu closes, so this uses the run loop modes the menu runs in.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isOpen else {
                    return
                }
                self.fill(self.menu)
            }
        }
    }

    private func fill(_ menu: NSMenu) {
        let shape = shape
        filledShape = shape
        menu.removeAllItems()

        // Fresh views measure what they show now; views kept off screen don't follow their data.
        let header = MenuItemHostingView(rootView: MenuStatusHeader(model: model, settings: settings, away: awayMonitor))
        let away = MenuItemHostingView(rootView: AwayMenuSection(
            settings: settings,
            away: awayMonitor,
            setEnabled: { [weak self] enabled in self?.setAwayMode(enabled) },
            pauseAway: { [weak self] in self?.pauseAwayMode() },
            showDeviceDetails: { [weak self] id in self?.openDeviceDetails(id) }
        ))
        sections = [header, away]

        menu.addItem(.hosting(header))
        if let reason = shape.disabledReason {
            let needsAccessibility = reason.localizedCaseInsensitiveContains("accessibility")
            menu.addItem(item(
                needsAccessibility ? "Allow Accessibility Access\u{2026}" : "Why Lock Anyway Can\u{2019}t Lock\u{2026}",
                symbol: "exclamationmark.triangle",
                action: needsAccessibility ? #selector(grantAccessibility) : #selector(showDisabledReason)
            ))
        }
        if shape.isPaused {
            menu.addItem(item("Resume Locking", symbol: "play.circle", action: #selector(resume)))
        } else {
            menu.addItem(pauseMenu())
        }
        menu.addItem(lockDelayMenu())
        menu.addItem(item("Lock Now", symbol: "lock", action: #selector(lockNow)))
        menu.addItem(.separator())

        menu.addItem(.hosting(away))
        if shape.hasSignals {
            menu.addItem(awayDelayMenu())
        }
        let radar = item("Signal Radar\u{2026}", symbol: RadarSymbol.name, action: #selector(openRadar), key: "r")
        radar.toolTip = "See trusted and nearby devices by signal strength, add or remove them, and drag a ring to set a device's range"
        menu.addItem(radar)
        menu.addItem(item(
            shape.hasSignals ? "Away Settings\u{2026}" : "Set Up Away Mode\u{2026}",
            symbol: "slider.horizontal.3",
            action: #selector(openAwayPreferences)
        ))
        menu.addItem(.separator())

        menu.addItem(quickUnlockItem())
        menu.addItem(item("Show Log\u{2026}", symbol: "doc.text", action: #selector(openLog)))
        menu.addItem(item("Preferences\u{2026}", symbol: "gearshape", action: #selector(openPreferences), key: ","))
        menu.addItem(item("Quit Lock Anyway", symbol: "power", action: #selector(quit), key: "q"))
    }

    private func item(_ title: String, symbol: String?, action: Selector?, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        item.image = symbol.flatMap(menuSymbol)
        return item
    }

    // MARK: - Status button

    private func updateStatusButton() {
        guard let button = statusItem.button else {
            return
        }
        let state = model.state
        let status = MenuStatus.current(state: state, settings: settings, away: awayMonitor)
        button.imagePosition = .imageOnly
        // Drawn in the status color, like the badge at the top of the menu, so the icon shows the status at a glance.
        let image = statusIcon(for: state)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [status.tone.menuBarColor]))
        image?.isTemplate = false
        button.image = image
        button.title = ""
        button.toolTip = "Lock Anyway: \(status.title). \(status.detail)."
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
        case .computerUse:
            name = "cursorarrow.rays"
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
        case .computerUse:
            name = "pause.circle"
        }
        return NSImage(systemSymbolName: name, accessibilityDescription: state.displayName)
    }

    // MARK: - Items

    /// How often today an automatic lock was undone within seconds, to show whether the delays fit how you work.
    private func quickUnlockItem() -> NSMenuItem {
        let reasons = settings.quickUnlocksToday()
        let total = reasons.values.reduce(0, +)
        var title = "Locked while you were here today: \(total)"
        if total > 0 {
            let ordered = reasons.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            title += " (" + ordered.map { "\($0.key) \($0.value)" }.joined(separator: ", ") + ")"
        }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = menuSymbol("lock.open")
        item.isEnabled = false
        item.toolTip = "Automatic locks you unlocked within \(Int(IdleMonitor.quickUnlockSeconds)) seconds, by reason"
        return item
    }

    private func lockDelayMenu() -> NSMenuItem {
        let item = self.item("Lock after: \(DurationFormatter.menuDelayLabel(settings.lockDelaySeconds))", symbol: "timer", action: nil)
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
        let item = self.item("Pause for", symbol: "pause.circle", action: nil)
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

    private func awayDelayMenu() -> NSMenuItem {
        let current = settings.awayLockDelaySeconds
        let item = self.item("Away delay: \(DurationFormatter.menuDelayLabel(settings.effectiveAwayDelaySeconds))", symbol: "figure.walk.departure", action: nil)
        let submenu = NSMenu()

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

    private func menuSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        image?.isTemplate = true
        return image
    }

    // MARK: - Actions

    @objc private func setDelay(_ sender: NSMenuItem) {
        guard let seconds = sender.representedObject as? TimeInterval else {
            return
        }
        settings.setLockDelaySeconds(seconds)
        monitor.refreshSoon()
        refresh()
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
        refresh()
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

    private func setAwayMode(_ enabled: Bool) {
        awayMonitor.setEnabled(enabled)
        monitor.refreshSoon()
        if enabled, !awayMonitor.status.hasSignals {
            menu.cancelTracking()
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

    private func pauseAwayMode() {
        awayMonitor.pauseUntilLocked()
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
        if case .disabled(let reason) = model.state {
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

    private func openDeviceDetails(_ id: String) {
        menu.cancelTracking()
        DispatchQueue.main.async { [weak self] in
            self?.showDeviceDetails(id)
        }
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
