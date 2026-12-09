import AppKit
import Foundation

public enum IdleLockApplication {
    @MainActor
    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        // NSApplication holds its delegate weakly.
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings: AppSettings
    private let logger: IdleLockLogger
    private let overlay: CountdownOverlayController
    private let lockService: LockService
    private let launchAgent: LaunchAgentService
    private let monitor: IdleMonitor
    private let batteryMonitor: BatteryAlertMonitor
    private let awayMonitor: AwayMonitor
    private var menuController: MenuController?
    private var preferencesWindow: PreferencesWindowController?
    private var logWindow: LogWindowController?
    private var radarWindow: RadarWindowController?
    private var deviceRangeWindow: DeviceRangeWindowController?
    private let awayNotice = AwayNoticeController()

    override init() {
        self.settings = AppSettings()
        self.logger = IdleLockLogger()
        self.overlay = CountdownOverlayController()
        self.lockService = LockService(logger: logger)
        self.launchAgent = LaunchAgentService(logger: logger)
        self.monitor = IdleMonitor(
            settings: settings,
            idleReader: HIDIdleReader(),
            lockService: lockService,
            overlay: overlay,
            logger: logger
        )
        self.batteryMonitor = BatteryAlertMonitor(
            settings: settings,
            reader: IOKitPowerSourceReader(),
            overlay: BatteryAlertOverlayController(),
            logger: logger
        )
        self.awayMonitor = AwayMonitor(settings: settings, logger: logger)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        logger.log("Lock Anyway launched bundle=\(Bundle.main.bundleURL.path)")
        guard ensureSingleInstance() else {
            return
        }
        guard ensureNotRunningFromDiskImage() else {
            return
        }

        logWindow = LogWindowController(logger: logger)
        radarWindow = RadarWindowController(awayMonitor: awayMonitor)
        deviceRangeWindow = DeviceRangeWindowController(away: awayMonitor)
        preferencesWindow = PreferencesWindowController(
            settings: settings,
            monitor: monitor,
            batteryMonitor: batteryMonitor,
            awayMonitor: awayMonitor,
            launchAgent: launchAgent,
            logger: logger,
            showLog: { [weak self] in self?.logWindow?.show() },
            showRadar: { [weak self] in self?.radarWindow?.show() },
            previewAway: { [weak self] in self?.previewAwayAlert() }
        )

        menuController = MenuController(
            settings: settings,
            monitor: monitor,
            lockService: lockService,
            awayMonitor: awayMonitor,
            showPreferences: { [weak self] section in self?.preferencesWindow?.show(section: section) },
            showRadar: { [weak self] in self?.radarWindow?.show() },
            showDeviceDetails: { [weak self] id in self?.deviceRangeWindow?.show(deviceID: id) },
            showLog: { [weak self] in self?.logWindow?.show() }
        )

        installAutomationObservers()

        monitor.onStateChanged = { [weak self] state in
            self?.menuController?.update(state: state)
            self?.batteryMonitor.updateLockState(state)
        }

        monitor.awaySource = awayMonitor
        awayMonitor.onAwayChange = { [weak self] change in
            self?.monitor.awayStatusDidChange(change)
            self?.menuController?.refresh()
        }
        awayMonitor.onStatusChange = { [weak self] in
            self?.menuController?.refresh()
        }
        awayMonitor.onNotice = { [weak self] event in
            self?.awayNotice.handle(event)
        }
        awayNotice.onPause = { [weak self] in
            self?.awayMonitor.pauseUntilLocked()
            self?.monitor.refreshSoon()
        }
        awayNotice.onWaitLonger = { [weak self] offer in
            guard let self, awayMonitor.waitLonger(offer) else {
                return false
            }
            monitor.refreshSoon()
            return true
        }
        awayNotice.onLowerSensitivity = { [weak self] id, threshold in
            self?.awayMonitor.lowerSensitivity(forDeviceID: id, to: threshold) ?? false
        }
        awayNotice.onShowDeviceDetails = { [weak self] id, showSignal in
            self?.deviceRangeWindow?.show(deviceID: id, showSignal: showSignal)
        }

        if settings.startAtLogin {
            launchAgent.installForCurrentAppIfPossible()
        }

        monitor.start()
        batteryMonitor.start()
        awayMonitor.start()
        showFirstRunAccessibilityPromptIfNeeded()
    }

    func applicationWillTerminate(_ notification: Notification) {
        logger.log("Lock Anyway terminating")
        monitor.stop()
        batteryMonitor.stop()
        awayMonitor.stop()
    }

    /// Defaults key that turns on the development automation notifications. Read at launch.
    static let automationHooksKey = "automationHooksEnabled"

    /// Distributed notifications that let scripts drive the app. Any app on this Mac can post them, so only
    /// showMenu, for people whose menu bar manager hides the icon, is always on. The others start countdowns,
    /// open windows, or start a full Bluetooth scan, so they need
    /// `defaults write com.user.IdleLock automationHooksEnabled -bool YES` and a restart.
    private func installAutomationObservers() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(
            self,
            selector: #selector(showMenuForAutomation(_:)),
            name: Notification.Name("com.user.IdleLock.showMenu"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )

        guard UserDefaults.standard.bool(forKey: Self.automationHooksKey) else {
            return
        }
        logger.log("Development automation notifications are on (\(Self.automationHooksKey))")
        center.addObserver(
            self,
            selector: #selector(showPreferencesForAutomation(_:)),
            name: Notification.Name("com.user.IdleLock.showPreferences"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self,
            selector: #selector(testCountdownForAutomation),
            name: Notification.Name("com.user.IdleLock.testCountdown"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self,
            selector: #selector(previewBatteryAlertForAutomation(_:)),
            name: Notification.Name("com.user.IdleLock.previewBatteryAlert"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self,
            selector: #selector(showRadarForAutomation),
            name: Notification.Name("com.user.IdleLock.showRadar"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
        center.addObserver(
            self,
            selector: #selector(previewAwayAlertForAutomation),
            name: Notification.Name("com.user.IdleLock.previewAwayAlert"),
            object: nil,
            suspensionBehavior: .deliverImmediately
        )
    }

    @objc private func showPreferencesForAutomation(_ notification: Notification) {
        let section = (notification.object as? String).flatMap(PreferencesSection.init(rawValue:))
        preferencesWindow?.show(section: section)
    }

    @objc private func testCountdownForAutomation() {
        monitor.testCountdown()
    }

    @objc private func showRadarForAutomation() {
        radarWindow?.show()
    }

    @objc private func previewBatteryAlertForAutomation(_ notification: Notification) {
        let threshold = (notification.object as? String).flatMap { Int($0) } ?? BatteryAlertLevel.veryLow.threshold
        batteryMonitor.preview(BatteryAlertLevel(rawValue: threshold) ?? .veryLow)
    }

    @objc private func previewAwayAlertForAutomation() {
        previewAwayAlert()
    }

    /// Opens the menu bar menu. The object, if any, is how many seconds to keep it open.
    @objc private func showMenuForAutomation(_ notification: Notification) {
        let seconds = (notification.object as? String).flatMap(TimeInterval.init)
        // Opening the menu waits until it closes, so it runs after this notification is handled.
        DispatchQueue.main.async { [weak self] in
            self?.menuController?.open(closingAfter: seconds)
        }
    }

    /// Shows the away card for the first trusted device, then the away countdown, without locking.
    private func previewAwayAlert() {
        let device = settings.trustedDevices.first
        let reason: String
        let symbol: String?
        if let device {
            reason = device.awayReason
            symbol = device.symbol
        } else if !settings.trustedNetworks.isEmpty {
            reason = AwayPolicy.networkReason
            symbol = "wifi.slash"
        } else {
            reason = AwayPolicy.multipleDevicesReason
            symbol = nil
        }
        var notice = AwayNotice.away(reason: reason, symbol: symbol, awayDelay: settings.effectiveAwayDelaySeconds)
        notice.isPreview = true
        awayNotice.show(notice)
        logger.log("Previewing the away alert (\(reason))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            self?.monitor.testAwayCountdown(reason: reason, symbol: symbol)
        }
    }

    private func showFirstRunAccessibilityPromptIfNeeded() {
        let key = "didShowAccessibilitySetupPrompt"
        guard !UserDefaults.standard.bool(forKey: key) else {
            return
        }

        let availability = lockService.availability(promptForAccessibility: false)
        guard availability.strategy == nil, availability.requiresAccessibilityPermission else {
            return
        }

        UserDefaults.standard.set(true, forKey: key)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else {
                return
            }
            let alert = NSAlert()
            alert.messageText = "Finish Setting Up Lock Anyway"
            alert.informativeText = "Lock Anyway may need Accessibility permission to press the macOS Lock Screen shortcut. It never reads or records what you type."
            alert.addButton(withTitle: "Open Permission Prompt")
            alert.addButton(withTitle: "Later")
            alert.alertStyle = .informational
            if alert.runModal() == .alertFirstButtonReturn {
                self.lockService.openAccessibilityPermissionHelp()
                self.monitor.refreshSoon()
            }
        }
    }

    private func ensureNotRunningFromDiskImage() -> Bool {
        let bundlePath = Bundle.main.bundleURL.path
        guard bundlePath.hasPrefix("/Volumes/") else {
            return true
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move Lock Anyway to Applications"
        alert.informativeText = "Drag Lock Anyway.app to Applications, then open it from there. Running it from the disk image can break Start at Login and Accessibility permission."
        alert.addButton(withTitle: "Open Applications")
        alert.addButton(withTitle: "Quit")
        alert.alertStyle = .informational
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
        }
        NSApp.terminate(nil)
        return false
    }

    private func ensureSingleInstance() -> Bool {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.user.IdleLock"
        let currentPID = ProcessInfo.processInfo.processIdentifier
        let existing = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.processIdentifier != currentPID && !$0.isTerminated }

        guard let existing else {
            return true
        }

        logger.log("Another Lock Anyway instance is already running pid=\(existing.processIdentifier); exiting duplicate")
        NSApp.terminate(nil)
        return false
    }
}
