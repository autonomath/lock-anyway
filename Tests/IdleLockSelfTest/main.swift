import Darwin
import CoreGraphics
import Foundation
import IdleLockCore

struct TestRunner {
    private(set) var failures = 0
    private(set) var checks = 0

    mutating func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        }
    }
}

func makeDefaults() -> UserDefaults {
    let suite = "IdleLockTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return defaults
}

var tests = TestRunner()

do {
    let settings = AppSettings(defaults: makeDefaults())
    tests.expect(settings.lockDelaySeconds == 300, "default lock delay is 5 minutes")
    tests.expect(settings.countdownSeconds == 30, "default countdown is 30 seconds")
    tests.expect(settings.startAtLogin, "start at login defaults on")
    tests.expect(!settings.soundEnabled, "sound defaults off")
    tests.expect(settings.batteryAlertsEnabled, "battery alerts default on")
}

do {
    let defaults = makeDefaults()
    AppSettings(defaults: defaults).setBatteryAlertsEnabled(false)
    tests.expect(!AppSettings(defaults: defaults).batteryAlertsEnabled, "battery alerts off persists")
}

do {
    let defaults = makeDefaults()
    tests.expect(AppSettings(defaults: defaults).awayDeviceRule == .all, "away mode waits for every device by default")
    AppSettings(defaults: defaults).setAwayDeviceRule(.any)
    tests.expect(AppSettings(defaults: defaults).awayDeviceRule == .any, "the any-one rule persists")
}

do {
    let defaults = makeDefaults()
    var settings = AppSettings(defaults: defaults)
    settings.setCountdownSeconds(60)
    settings.setCustomDelaySeconds(30)
    tests.expect(settings.lockDelaySeconds == 30, "custom delay is applied")
    tests.expect(settings.countdownSeconds == 29, "countdown clamps below short custom delay")

    settings = AppSettings(defaults: defaults)
    tests.expect(settings.lockDelaySeconds == 30, "custom delay persists")
    tests.expect(settings.countdownSeconds == 29, "clamped countdown persists")
}

do {
    let settings = AppSettings(defaults: makeDefaults())
    settings.pause(for: 1)
    tests.expect(settings.isPaused, "pause begins immediately")
    settings.clearExpiredPause(now: Date().addingTimeInterval(2))
    tests.expect(!settings.isPaused, "expired pause clears")
}

do {
    tests.expect(DurationParser.parseSeconds("30s") == 30, "parses seconds suffix")
    tests.expect(DurationParser.parseSeconds("5 min") == 300, "parses minutes suffix")
    tests.expect(DurationParser.parseSeconds("2h") == 7_200, "parses hours suffix")
    tests.expect(DurationParser.parseSeconds("45") == 45, "bare custom values are seconds")
    tests.expect(DurationParser.parseSeconds("") == nil, "rejects empty duration")
    tests.expect(DurationParser.parseSeconds("soon") == nil, "rejects invalid duration")
}

do {
    tests.expect(DurationFormatter.pauseDurationLabel(1) == "1 min", "pause display rounds seconds to minutes")
    tests.expect(DurationFormatter.pauseDurationLabel(119) == "2 min", "pause display rounds up minutes")
    tests.expect(DurationFormatter.pauseDurationLabel(3_599) == "1 hour", "pause display rounds near-hour to hours")
    tests.expect(DurationFormatter.pauseDurationLabel(7_200) == "2 hours", "pause display shows whole hours")
}

do {
    let active = IdleStateMachine.decision(
        idleSeconds: 10,
        delaySeconds: 300,
        countdownSeconds: 30,
        pausedIndefinitely: false,
        pausedUntil: nil
    )
    tests.expect(active == .active(nextPoll: 5), "active decision below threshold")

    let countdown = IdleStateMachine.decision(
        idleSeconds: 270,
        delaySeconds: 300,
        countdownSeconds: 30,
        pausedIndefinitely: false,
        pausedUntil: nil
    )
    tests.expect(countdown == .countdown(remaining: 30), "countdown starts at delay minus warning")

    let lock = IdleStateMachine.decision(
        idleSeconds: 300,
        delaySeconds: 300,
        countdownSeconds: 30,
        pausedIndefinitely: false,
        pausedUntil: nil
    )
    tests.expect(lock == .lockNow, "lock decision at delay")

    let paused = IdleStateMachine.decision(
        idleSeconds: 600,
        delaySeconds: 300,
        countdownSeconds: 30,
        pausedIndefinitely: true,
        pausedUntil: nil
    )
    tests.expect(paused == .paused("Paused until resumed"), "pause wins over idle threshold")

    tests.expect(
        IdleStateMachine.shouldCancelCountdown(currentIdle: 1, countdownStartIdle: 270),
        "countdown cancels when HID idle drops"
    )
    tests.expect(
        !IdleStateMachine.shouldCancelCountdown(currentIdle: 270.5, countdownStartIdle: 270),
        "countdown continues without activity"
    )
}

do {
    let cgResolver = LockStrategyResolver(
        cgSessionCandidates: ["/missing", "/cg"],
        isExecutableFile: { $0 == "/cg" },
        isAccessibilityTrusted: { true }
    )
    tests.expect(cgResolver.resolve() == .available(.cgSession(path: "/cg")), "CGSession is preferred when present")

    let shortcutResolver = LockStrategyResolver(
        cgSessionCandidates: ["/missing"],
        localSessionAPICandidates: [],
        isExecutableFile: { _ in false },
        isAccessibilityTrusted: { true }
    )
    tests.expect(shortcutResolver.resolve() == .available(.keyboardShortcut), "keyboard shortcut used when trusted")

    let unavailable = LockStrategyResolver(
        cgSessionCandidates: ["/missing"],
        localSessionAPICandidates: [],
        isExecutableFile: { _ in false },
        isAccessibilityTrusted: { false }
    ).resolve()
    tests.expect(unavailable.strategy == nil, "unavailable without CGSession or Accessibility")
    tests.expect(unavailable.requiresAccessibilityPermission, "unavailable state requests Accessibility")
    tests.expect(unavailable.reason != nil, "unavailable state explains why")
}

do {
    let localSessionResolver = LockStrategyResolver(
        cgSessionCandidates: ["/missing"],
        localSessionAPICandidates: ["/missing", "/local-session"],
        isExecutableFile: { _ in false },
        hasLocalSessionAPI: { $0 == "/local-session" },
        isAccessibilityTrusted: { false }
    )
    tests.expect(
        localSessionResolver.resolve() == .available(.localSessionAPI(path: "/local-session")),
        "local session API is preferred over a keyboard shortcut"
    )

    let deadline = Date().addingTimeInterval(3)
    tests.expect(
        LockAttemptGuard.decision(sessionState: .unlocked, now: Date(), deadline: deadline) == .waiting,
        "lock verification waits before its deadline"
    )
    tests.expect(
        LockAttemptGuard.decision(sessionState: .locked, now: Date(), deadline: deadline) == .confirmed,
        "lock verification confirms the host session"
    )
    tests.expect(
        LockAttemptGuard.decision(sessionState: .unavailable, now: deadline, deadline: deadline) == .failed,
        "unconfirmed lock fails once at its deadline"
    )
    tests.expect(
        !LockAttemptGuard.detectedUserActivity(currentIdle: 599.5, referenceIdle: 600),
        "small HID timing drift does not rearm a failed lock"
    )
    tests.expect(
        LockAttemptGuard.detectedUserActivity(currentIdle: 1, referenceIdle: 600),
        "real HID activity rearms a failed lock"
    )
}

do {
    tests.expect(CountdownClock.displaySeconds(remaining: 30.0) == 30, "countdown displays exact seconds")
    tests.expect(CountdownClock.displaySeconds(remaining: 29.99) == 30, "countdown holds a number until the next whole second")
    tests.expect(CountdownClock.displaySeconds(remaining: 29.0) == 29, "countdown changes on whole-second boundary")
    tests.expect(CountdownClock.displaySeconds(remaining: 0) == 0, "countdown reaches zero")
    tests.expect(CountdownClock.nextPollInterval(until: Date().addingTimeInterval(10)) <= 0.5, "countdown polls HID at least twice per second")
}

do {
    let frame = CGRect(x: 0, y: 0, width: 1_440, height: 900)
    tests.expect(
        ScreenEdgeDetector.isAtEdge(point: CGPoint(x: 8, y: 450), screenFrames: [frame]),
        "screen edge detector catches left edge"
    )
    tests.expect(
        ScreenEdgeDetector.isAtEdge(point: CGPoint(x: 720, y: 892), screenFrames: [frame]),
        "screen edge detector catches top edge"
    )
    tests.expect(
        !ScreenEdgeDetector.isAtEdge(point: CGPoint(x: 720, y: 450), screenFrames: [frame]),
        "screen edge detector ignores center"
    )
    tests.expect(
        !ScreenEdgeDetector.isAtEdge(point: CGPoint(x: 2_000, y: 450), screenFrames: [frame]),
        "screen edge detector ignores points outside all screens"
    )
}

do {
    do {
        let idle = try HIDIdleReader().idleSeconds()
        tests.expect(idle >= 0, "HID idle reader returns nonnegative seconds")
    } catch {
        tests.expect(false, "HID idle reader failed: \(error.localizedDescription)")
    }
}

do {
    func battery(_ percent: Int, onBattery: Bool = true) -> BatterySnapshot {
        BatterySnapshot(hasBattery: true, isOnBattery: onBattery, percent: percent, minutesToEmpty: nil)
    }

    var fired: Set<Int> = []
    func step(_ snapshot: BatterySnapshot, enabled: Bool = true) -> BatteryAlertDecision {
        let decision = BatteryAlertPolicy.evaluate(snapshot: snapshot, enabled: enabled, firedThresholds: fired)
        fired = decision.firedThresholds
        return decision
    }

    tests.expect(step(battery(11)).alertToShow == nil, "battery alert stays quiet at 11%")
    tests.expect(step(battery(10)).alertToShow == .low, "battery alert shows corner card at 10%")
    tests.expect(step(battery(9)).alertToShow == nil, "battery alert does not repeat at 9%")
    tests.expect(step(battery(5)).alertToShow == .veryLow, "battery alert shows full screen at 5%")
    tests.expect(step(battery(4)).alertToShow == nil, "battery alert does not repeat at 4%")
    tests.expect(step(battery(2)).alertToShow == .critical, "battery alert shows critical at 2%")
    tests.expect(step(battery(1)).alertToShow == nil, "battery alert does not repeat at 1%")
    tests.expect(BatteryAlertLevel.low.coversScreen == false && BatteryAlertLevel.veryLow.coversScreen, "only 5% and 2% cover the screen")
    tests.expect(!BatteryAlertLevel.low.playsSound && BatteryAlertLevel.critical.playsSound, "only 5% and 2% play a sound")

    fired = []
    tests.expect(step(battery(12)).alertToShow == nil, "battery alert stays quiet at 12%")
    tests.expect(step(battery(4)).alertToShow == .veryLow, "a drop from 12% to 4% shows only the 5% alert")
    tests.expect(fired == [10, 5], "a drop from 12% to 4% marks 10% and 5% as fired")
    tests.expect(step(battery(2)).alertToShow == .critical, "2% still fires after a skipped level")

    fired = []
    _ = step(battery(10))
    let charging = step(battery(9, onBattery: false))
    tests.expect(charging.shouldHide && charging.alertToShow == nil, "external power hides the battery alert")
    tests.expect(fired.contains(10), "10% stays fired while charging below 11%")
    _ = step(battery(10, onBattery: false))
    tests.expect(fired.contains(10), "10% stays fired while charging at 10%")
    tests.expect(step(battery(9)).alertToShow == nil, "unplugging at 9% skips the 10% alert")
    _ = step(battery(11, onBattery: false))
    tests.expect(!fired.contains(10), "charging above 10% re-arms the 10% alert")
    tests.expect(step(battery(11)).alertToShow == nil, "unplugging at 11% stays quiet")
    tests.expect(step(battery(10)).alertToShow == .low, "the re-armed 10% alert fires again")

    fired = [10]
    _ = step(battery(11))
    tests.expect(fired.contains(10), "a reading bouncing up on battery does not re-arm 10%")

    fired = []
    tests.expect(step(battery(7)).alertToShow == .low, "starting at 7% shows the 10% alert")
    tests.expect(step(battery(7)).alertToShow == nil, "starting at 7% shows the 10% alert once")

    fired = []
    let disabled = step(battery(5), enabled: false)
    tests.expect(disabled.alertToShow == nil && disabled.shouldHide, "disabled battery alerts never fire")
    let noBattery = step(.noBattery)
    tests.expect(noBattery.alertToShow == nil && noBattery.shouldHide, "a Mac without a battery never fires")

    tests.expect(BatteryMath.percent(current: 57, maximum: 100) == 57, "battery percent of 57/100 is 57")
    tests.expect(BatteryMath.percent(current: 2_815, maximum: 5_630) == 50, "battery percent of 2815/5630 is 50")
    tests.expect(BatteryMath.timeRemainingText(minutes: 24) == "About 24 minutes left", "battery time under an hour")
    tests.expect(BatteryMath.timeRemainingText(minutes: 65) == "About 1 hr 5 min left", "battery time over an hour")
    tests.expect(BatteryMath.timeRemainingText(minutes: nil) == nil, "unknown battery time shows no text")
    tests.expect(BatteryMath.minutesToEmpty(raw: -1, isOnBattery: true) == nil, "calculating battery time is unknown")
    tests.expect(BatteryMath.minutesToEmpty(raw: 30, isOnBattery: false) == nil, "battery time is hidden on external power")
    tests.expect(
        BatteryAlertLevel.low.detail(minutesToEmpty: 24) == "About 24 minutes left. Connect a charger soon.",
        "battery alert detail includes time left"
    )
    tests.expect(
        BatteryAlertLevel.critical.detail(minutesToEmpty: nil) == "Your Mac will go to sleep very soon.",
        "critical battery alert warns about sleep"
    )

    tests.expect(BatteryAlertMonitor.lockStateSuppressesAlerts(.locked), "battery alerts wait while locked")
    tests.expect(BatteryAlertMonitor.lockStateSuppressesAlerts(.countdown(10)), "battery alerts wait during the lock countdown")
    tests.expect(!BatteryAlertMonitor.lockStateSuppressesAlerts(.active), "battery alerts show while active")

    let realBattery = IOKitPowerSourceReader().currentSnapshot()
    tests.expect(!realBattery.hasBattery || (0...100).contains(realBattery.percent), "real battery percent is between 0 and 100")
}

do {
    let defaults = makeDefaults()
    let settings = AppSettings(defaults: defaults)
    tests.expect(!settings.awayModeEnabled, "away mode defaults off")
    tests.expect(settings.awayLockDelaySeconds == 30, "away delay defaults to 30 seconds")
    tests.expect(settings.awayCountdownSeconds == 10, "away countdown defaults to 10 seconds")
    tests.expect(settings.trustedDevices.isEmpty && settings.trustedNetworks.isEmpty, "no trusted devices or networks by default")

    let airPods = TrustedDevice(kind: .accessory, id: "20-F4-D4-4D-EE-F0", name: "AirPods Pro")
    let phone = TrustedDevice(
        kind: .ble,
        id: "e3b2e4f3-0000-4000-8000-000000000001",
        name: "Helix-611",
        rangeThreshold: BLERange.far.threshold,
        model: "iPhone16,2"
    )
    settings.setAwayModeEnabled(true)
    settings.setTrustedDevices([airPods, phone, airPods])
    settings.setTrustedNetworks([
        TrustedNetwork(gatewayMAC: "02:1A:2B:3C:4D:8", label: "Home"),
        TrustedNetwork(gatewayMAC: "not-a-mac", label: "Bad")
    ])

    let reloaded = AppSettings(defaults: defaults)
    tests.expect(reloaded.awayModeEnabled, "away mode on persists")
    tests.expect(reloaded.trustedDevices.count == 2, "trusted devices round trip without duplicates")
    tests.expect(reloaded.trustedDevices.first?.id == "20-f4-d4-4d-ee-f0", "accessory addresses are stored lowercase")
    tests.expect(
        reloaded.trustedDevices.last?.model == "iPhone16,2" && reloaded.trustedDevices.last?.rangeThreshold == -80,
        "BLE model and range round trip"
    )
    tests.expect(
        reloaded.trustedNetworks == [TrustedNetwork(gatewayMAC: "02:1a:2b:3c:4d:08", label: "Home")],
        "trusted networks round trip with normalized MACs and invalid entries dropped"
    )

    var tuned = reloaded.trustedDevices
    tuned[tuned.count - 1].rangeThreshold = -58
    settings.setTrustedDevices(tuned)
    tests.expect(AppSettings(defaults: defaults).trustedDevices.last?.rangeThreshold == -58, "an exact range edge between presets is kept as chosen")
    tests.expect(
        BLERange.preset(threshold: -60) == .near && BLERange.preset(threshold: -58) == nil
            && BLERange.title(threshold: -55) == "Desk" && BLERange.title(threshold: -58) == "\u{2212}58 dBm",
        "a preset edge shows its name and any other edge shows its exact strength"
    )
    tests.expect(
        BLERange.clamped(-120) == -100 && BLERange.clamped(-10) == -30 && BLERange.clamped(-58) == -58,
        "range edges stay between -100 and -30 dBm"
    )
    tests.expect(
        BLERange.suggestedThreshold(forSignal: nil) == -70 && BLERange.suggestedThreshold(forSignal: -50) == -70
            && BLERange.suggestedThreshold(forSignal: -68) == -73 && BLERange.suggestedThreshold(forSignal: -98) == -100,
        "a new device starts at Normal, or 5 dB below its signal when it is added from farther away"
    )

    settings.setLockDelaySeconds(20)
    tests.expect(settings.effectiveAwayDelaySeconds == 20, "away delay never exceeds the normal delay")
    tests.expect(settings.effectiveAwayCountdownSeconds == 10, "away countdown fits a 20 second delay")
    settings.setAwayLockDelaySeconds(5)
    tests.expect(settings.awayLockDelaySeconds == 10, "away delay clamps to 10 seconds")
    tests.expect(settings.effectiveAwayCountdownSeconds == 9, "away countdown shortens to fit a 10 second away delay")
    settings.setLockDelaySeconds(300)
    settings.setAwayLockDelaySeconds(60)
    tests.expect(
        settings.effectiveAwayDelaySeconds == 60 && settings.effectiveAwayCountdownSeconds == 10,
        "away schedule returns to the chosen values"
    )
}

do {
    let defaults = makeDefaults()
    let stored = """
    [{"kind":"accessory","id":"20-f4-d4-4d-ee-f0","name":"AirPods Pro","rangeThreshold":-70},
     {"kind":"watchband","id":"x","name":"Future device","rangeThreshold":-70},
     {"kind":"ble","id":"not-a-uuid","name":"Broken","rangeThreshold":-70},
     {"kind":"ble","id":"e3b2e4f3-45f9-324d-0391-48907903f304","name":"iPhone","rangeThreshold":-200}]
    """
    defaults.set(Data(stored.utf8), forKey: "trustedDevices")
    let settings = AppSettings(defaults: defaults)
    tests.expect(settings.trustedDevices.map(\.name) == ["AirPods Pro", "iPhone"], "unreadable and malformed trusted devices are skipped, the rest load")
    tests.expect(settings.trustedDevices.last?.id == "E3B2E4F3-45F9-324D-0391-48907903F304", "BLE identifiers are stored in canonical form")
    tests.expect(settings.trustedDevices.last?.rangeThreshold == -100, "out-of-range thresholds are clamped")
    tests.expect(defaults.data(forKey: "trustedDevices") == Data(stored.utf8), "a partly unreadable device list is not rewritten on launch")
    settings.setTrustedDevices(settings.trustedDevices)
    tests.expect(AppSettings(defaults: defaults).trustedDevices.count == 2, "editing the list saves the readable entries")

    let corrupt = makeDefaults()
    corrupt.set(Data("not json".utf8), forKey: "trustedNetworks")
    _ = AppSettings(defaults: corrupt)
    tests.expect(corrupt.data(forKey: "trustedNetworks") == Data("not json".utf8), "an unreadable network list is left as stored")
}

do {
    tests.expect(!SleepDetector.didSleep(wallClockElapsed: 40, uptimeElapsed: 40), "a timer delayed by App Nap is not mistaken for sleep")
    tests.expect(SleepDetector.didSleep(wallClockElapsed: 300, uptimeElapsed: 2), "a gap in uptime means the Mac slept")
}

do {
    tests.expect(MACAddress.normalize("02:1A:2B:3C:4D:8") == "02:1a:2b:3c:4d:08", "MAC addresses are zero-padded and lowercased")
    tests.expect(MACAddress.normalize("06-0c-e2-19-b8-fe") == "06:0c:e2:19:b8:fe", "dash-separated MAC addresses normalize")
    tests.expect(MACAddress.normalize("00:00:00:00:00:00") == nil, "an all-zero MAC address is rejected")
    tests.expect(MACAddress.normalize("02:1a:2b:3c:4d") == nil, "a short MAC address is rejected")
    tests.expect(MACAddress.normalize("02:1a:2b:3c:4d:zz") == nil, "a MAC address with bad digits is rejected")
    tests.expect(
        GatewayFingerprintReader.hardwareAddress(
            fromSignature: "IPv4.Router=192.168.50.1;IPv4.RouterHardwareAddress=02:1a:2b:3c:4d:08",
            router: "192.168.50.1"
        ) == "02:1a:2b:3c:4d:08",
        "network signature yields the router hardware address"
    )
    tests.expect(
        GatewayFingerprintReader.hardwareAddress(
            fromSignature: "IPv4.Router=10.0.0.1;IPv4.RouterHardwareAddress=02:1a:2b:3c:4d:08",
            router: "192.168.50.1"
        ) == nil,
        "a network signature for another router is ignored"
    )

    let wifi = GatewayFingerprintReader.gateway(fromServiceIPv4: [
        "InterfaceName": "en0",
        "Router": "192.168.50.1",
        "ARPResolvedIPAddress": "192.168.50.1",
        "ARPResolvedHardwareAddress": "02:1a:2b:3c:4d:8"
    ])
    tests.expect(
        wifi == GatewayObservation(interfaceName: "en0", routerAddress: "192.168.50.1", hardwareAddress: "02:1a:2b:3c:4d:08"),
        "service state yields the router hardware address"
    )
    tests.expect(
        GatewayFingerprintReader.gateway(fromServiceIPv4: ["InterfaceName": "utun4", "Router": "100.64.0.1"]) == nil,
        "VPN tunnels are ignored"
    )
    let unresolved = GatewayFingerprintReader.gateway(fromServiceIPv4: ["InterfaceName": "en7", "Router": "192.168.50.1"])
    tests.expect(unresolved != nil && unresolved?.hardwareAddress == nil, "a router without a resolved address is kept as unresolved")

    let liveGateways = GatewayFingerprintReader.currentGateways()
    for gateway in liveGateways {
        tests.expect(
            gateway.hardwareAddress.map { MACAddress.normalize($0) == $0 } ?? true,
            "live gateway on \(gateway.interfaceName) has no address or a normalized one"
        )
    }
    print("Live gateways: \(liveGateways.map { "\($0.interfaceName) \($0.routerAddress) \($0.hardwareAddress ?? "unresolved")" }.joined(separator: ", "))")
}

do {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var tracker = PresenceTracker()
    tests.expect(tracker.state == .unknown, "a new signal is unknown")
    tests.expect(tracker.update(.present, now: start) == .present, "a connected accessory is present")
    tests.expect(
        tracker.update(.missing, now: start.addingTimeInterval(1)) == .missing(since: start.addingTimeInterval(1)),
        "a disconnected accessory is missing during the grace period"
    )
    tests.expect(!tracker.update(.missing, now: start.addingTimeInterval(20.5)).isAway, "an accessory is not away before 20 seconds")
    tests.expect(tracker.update(.missing, now: start.addingTimeInterval(21)).isAway, "an accessory is away after 20 seconds")
    tests.expect(tracker.update(.present, now: start.addingTimeInterval(22)) == .present, "a reconnected accessory is present at once")
    _ = tracker.update(.missing, now: start.addingTimeInterval(30))
    tests.expect(tracker.update(.unknown, now: start.addingTimeInterval(45)) == .unknown, "unknown replaces missing")
    tests.expect(!tracker.update(.missing, now: start.addingTimeInterval(55)).isAway, "unknown restarts the grace period")
    tests.expect(tracker.update(.unknown, now: start.addingTimeInterval(500)) == .unknown, "unknown never becomes away")

    var settling = PresenceTracker()
    let settleEnd = start.addingTimeInterval(30)
    _ = settling.update(.missing, now: start, settleUntil: settleEnd)
    tests.expect(
        !settling.update(.missing, now: start.addingTimeInterval(25), settleUntil: settleEnd).isAway,
        "nothing is away during the settle window"
    )
    tests.expect(
        settling.update(.missing, now: settleEnd, settleUntil: settleEnd).isAway,
        "a long-missing signal is away when the settle window ends"
    )
}

do {
    tests.expect(!BLEProximity.isInRange(.notSeen, threshold: -70, wasInRange: true), "an unseen BLE device is out of range")
    tests.expect(BLEProximity.isInRange(.connected(rssi: -70), threshold: -70, wasInRange: true), "a BLE device stays in range at the threshold")
    tests.expect(!BLEProximity.isInRange(.connected(rssi: -71), threshold: -70, wasInRange: true), "a BLE device leaves range below the threshold")
    tests.expect(!BLEProximity.isInRange(.connected(rssi: -68), threshold: -70, wasInRange: false), "a BLE device needs 5 dB more to come back into range")
    tests.expect(BLEProximity.isInRange(.connected(rssi: -65), threshold: -70, wasInRange: false), "a BLE device comes back at threshold plus 5 dB")
    tests.expect(BLEProximity.isInRange(.advertising(rssi: -60), threshold: -70, wasInRange: false), "a strong advertisement counts as in range")
    tests.expect(BLEProximity.isInRange(.connected(rssi: nil), threshold: -70, wasInRange: true), "a connection without a reading keeps the last state")
    tests.expect(!BLEProximity.isInRange(.connected(rssi: nil), threshold: -70, wasInRange: false), "a new connection waits for a reading")
    tests.expect(BLEProximity.smoothed([-60, -90, -61, -59, -62]) == -61, "signal smoothing ignores a single drop")
    tests.expect(BLEProximity.smoothed([]) == nil, "no readings means no signal")
    tests.expect(BLERange.matching(threshold: -78) == .far, "the range picker matches the nearest preset")
}

do {
    let home = "02:1a:2b:3c:4d:08"
    let trusted = GatewayObservation(interfaceName: "en0", routerAddress: "192.168.50.1", hardwareAddress: home)
    let hotspot = GatewayObservation(interfaceName: "en0", routerAddress: "172.20.10.1", hardwareAddress: "2a:3b:4c:5d:6e:7f")
    let unresolved = GatewayObservation(interfaceName: "en7", routerAddress: "10.0.0.1", hardwareAddress: nil)
    tests.expect(NetworkPresence.observation(gateways: [trusted], trustedMACs: [home]) == .present, "a trusted router is present")
    tests.expect(NetworkPresence.observation(gateways: [hotspot, trusted], trustedMACs: [home]) == .present, "any trusted router counts")
    tests.expect(NetworkPresence.observation(gateways: [hotspot], trustedMACs: [home]) == .missing, "a phone hotspot counts as away")
    tests.expect(NetworkPresence.observation(gateways: [], trustedMACs: [home]) == .missing, "no network counts as away")
    tests.expect(NetworkPresence.observation(gateways: [unresolved], trustedMACs: [home]) == .unknown, "an unresolved router is unknown")
    tests.expect(
        NetworkPresence.observation(gateways: [hotspot, unresolved], trustedMACs: [home]) == .unknown,
        "an unresolved router keeps the network unknown"
    )
}

do {
    let since = Date(timeIntervalSince1970: 1_000_000)
    let airPods = TrustedDevice(kind: .accessory, id: "20-f4-d4-4d-ee-f0", name: "AirPods Pro")
    let phone = TrustedDevice(kind: .ble, id: "E3B2E4F3-0000-4000-8000-000000000001", name: "iPhone")
    let away = AwaySignalState.away(since: since)

    let disconnected = DeviceSignal(device: airPods, state: away)
    tests.expect(
        AwayPolicy.evaluate(devices: [disconnected], network: nil)
            == AwayEvaluation(isAway: true, reasons: ["AirPods Pro disconnected"], symbol: airPods.symbol, triggeringDevice: disconnected),
        "one away accessory explains itself"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [DeviceSignal(device: phone, state: away)], network: nil).reasons == ["iPhone out of range"],
        "an away BLE device reads as out of range"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [DeviceSignal(device: phone, state: away, reason: "iPhone not heard for 28 sec")], network: nil).reasons
            == ["iPhone not heard for 28 sec"],
        "a gone device's reading names why it is gone"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: away), DeviceSignal(device: phone, state: away)], network: nil).reasons
            == ["No trusted device nearby"],
        "several away devices share one reason"
    )
    tests.expect(
        !AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: away), DeviceSignal(device: phone, state: .present)], network: nil).isAway,
        "one present device keeps away mode off"
    )
    tests.expect(
        !AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: away), DeviceSignal(device: phone, state: .unknown)], network: nil).isAway,
        "an unknown device keeps away mode off"
    )
    tests.expect(
        !AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: .missing(since: since))], network: nil).isAway,
        "a device inside its grace period keeps away mode off"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [DeviceSignal(device: phone, state: .present)], network: away)
            == AwayEvaluation(isAway: true, reasons: ["Not on a trusted Wi-Fi network"], symbol: "wifi.slash"),
        "leaving a trusted network turns on away mode even with a device present"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [disconnected, DeviceSignal(device: phone, state: .present)], network: away).triggeringDevice == nil,
        "a network-only alert has no device advice when the all-devices rule is unmet"
    )
    tests.expect(
        AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: away)], network: away).reasons
            == ["AirPods Pro disconnected", "Not on a trusted Wi-Fi network"],
        "both groups report their reasons"
    )
    tests.expect(!AwayPolicy.evaluate(devices: [], network: nil).isAway, "no signals means never away")
    let anyOne = AwayPolicy.evaluate(
        devices: [DeviceSignal(device: airPods, state: away), DeviceSignal(device: phone, state: .present)],
        network: nil,
        rule: .any
    )
    tests.expect(anyOne.isAway && anyOne.reasons == ["AirPods Pro disconnected"], "the any rule starts away mode when one device is gone")
    tests.expect(
        !AwayPolicy.evaluate(devices: [DeviceSignal(device: airPods, state: .unknown), DeviceSignal(device: phone, state: .present)], network: nil, rule: .any).isAway,
        "the any rule never counts a device still being checked as gone"
    )
    tests.expect(!AwayPolicy.evaluate(devices: [], network: .unknown).isAway, "an unknown network is never away")
}

do {
    let away = AwaySchedule.schedule(
        normalDelay: 300,
        normalCountdown: 30,
        awayDelay: 30,
        awayCountdown: 10,
        awayReason: "AirPods Pro disconnected",
        awayStartIdle: 120
    )
    tests.expect(
        away == LockSchedule(delaySeconds: 130, countdownSeconds: 10, awayReason: "AirPods Pro disconnected"),
        "away mode at 120 s idle locks at 130 s"
    )
    tests.expect(
        IdleStateMachine.decision(
            idleSeconds: 120,
            delaySeconds: away.delaySeconds,
            countdownSeconds: away.countdownSeconds,
            pausedIndefinitely: false,
            pausedUntil: nil
        ) == .countdown(remaining: 10),
        "away mode at 120 s idle shows a full 10 second countdown"
    )

    let fresh = AwaySchedule.schedule(normalDelay: 300, normalCountdown: 30, awayDelay: 30, awayCountdown: 10, awayReason: "x", awayStartIdle: 2)
    tests.expect(fresh.delaySeconds == 30 && fresh.countdownSeconds == 10, "away mode early in a cycle uses the away delay")
    tests.expect(
        IdleStateMachine.decision(idleSeconds: 20, delaySeconds: 30, countdownSeconds: 10, pausedIndefinitely: false, pausedUntil: nil)
            == .countdown(remaining: 10),
        "the away countdown starts at 20 s idle"
    )

    let capped = AwaySchedule.schedule(normalDelay: 300, normalCountdown: 30, awayDelay: 600, awayCountdown: 10, awayReason: "x", awayStartIdle: 0)
    tests.expect(capped.delaySeconds == 300, "an away delay longer than the normal delay is capped")
    let late = AwaySchedule.schedule(normalDelay: 300, normalCountdown: 30, awayDelay: 30, awayCountdown: 10, awayReason: "x", awayStartIdle: 295)
    tests.expect(late.delaySeconds == 300, "away mode never locks later than the normal schedule")
    let normal = AwaySchedule.schedule(normalDelay: 300, normalCountdown: 30, awayDelay: 30, awayCountdown: 10, awayReason: nil, awayStartIdle: 120)
    tests.expect(normal == LockSchedule(delaySeconds: 300, countdownSeconds: 30), "without away mode the normal schedule applies")

    tests.expect(AwaySchedule.shortenedRemaining(current: 20, awayRemaining: 10) == 10, "away mode shortens a running countdown")
    tests.expect(AwaySchedule.shortenedRemaining(current: 5, awayRemaining: 10) == 5, "away mode never lengthens a running countdown")

    tests.expect(AwaySchedule.updatedStartIdle(previous: nil, idle: 120, isAway: true) == 120, "an away cycle starts at the current idle time")
    tests.expect(AwaySchedule.updatedStartIdle(previous: 120, idle: 125, isAway: true) == 120, "an away cycle keeps its start while idle grows")
    tests.expect(AwaySchedule.updatedStartIdle(previous: 120, idle: 1, isAway: true) == 1, "keyboard or mouse activity starts a new away cycle")
    tests.expect(AwaySchedule.updatedStartIdle(previous: 120, idle: 125, isAway: false) == nil, "leaving away mode clears the cycle")

    func adjustment(isAway: Bool, wasAway: Bool, cameBack: Bool = false, remaining: TimeInterval, idle: TimeInterval) -> CountdownAdjustment {
        let schedule = AwaySchedule.schedule(
            normalDelay: 300,
            normalCountdown: 30,
            awayDelay: 30,
            awayCountdown: 10,
            awayReason: isAway ? "AirPods Pro disconnected" : nil,
            awayStartIdle: isAway ? idle : nil
        )
        return AwaySchedule.countdownAdjustment(
            isAway: isAway,
            countdownWasAway: wasAway,
            cameBack: cameBack,
            remaining: remaining,
            idle: idle,
            schedule: schedule,
            normalDelay: 300,
            normalCountdown: 30
        )
    }
    tests.expect(adjustment(isAway: true, wasAway: false, remaining: 20, idle: 280) == .shorten(remaining: 10), "leaving during a normal countdown cuts it to 10 seconds")
    tests.expect(adjustment(isAway: true, wasAway: false, remaining: 5, idle: 295) == .unchanged, "leaving never lengthens a nearly finished countdown")
    tests.expect(adjustment(isAway: false, wasAway: true, cameBack: true, remaining: 6, idle: 24) == .cancel, "a returning device cancels an away countdown")
    tests.expect(
        adjustment(isAway: false, wasAway: true, cameBack: true, remaining: 6, idle: 285) == .cancel,
        "a returning device cancels an away countdown even when the normal countdown would be running"
    )
    tests.expect(
        adjustment(isAway: false, wasAway: true, cameBack: true, remaining: 1, idle: 300) == .cancel,
        "a returning device cancels an away countdown even past the normal delay"
    )
    tests.expect(
        adjustment(isAway: true, wasAway: true, cameBack: true, remaining: 6, idle: 24) == .cancel,
        "a returning device cancels an away countdown while away mode stays on for another reason"
    )
    tests.expect(
        adjustment(isAway: false, wasAway: true, remaining: 6, idle: 285) == .continueNormally(remaining: 15),
        "away mode ending for another reason hands over to a normal countdown in progress"
    )
    tests.expect(adjustment(isAway: false, wasAway: false, cameBack: true, remaining: 12, idle: 288) == .unchanged, "a normal countdown ignores a returning device")
}

do {
    let start = Date(timeIntervalSince1970: 1_000_000)
    var nagGuard = AwayNagGuard()
    tests.expect(!nagGuard.recordCanceledCountdown(at: start), "one canceled away countdown does not pause away mode")
    tests.expect(!nagGuard.recordCanceledCountdown(at: start.addingTimeInterval(120)), "two canceled away countdowns do not pause away mode")
    tests.expect(nagGuard.recordCanceledCountdown(at: start.addingTimeInterval(240)), "three canceled away countdowns in 10 minutes pause away mode")
    tests.expect(nagGuard.isSuspended, "away mode stays paused")
    tests.expect(!nagGuard.recordCanceledCountdown(at: start.addingTimeInterval(250)), "a paused guard reports the pause only once")
    nagGuard.signalBecamePresent()
    tests.expect(!nagGuard.isSuspended && nagGuard.cancelTimes.isEmpty, "a returning signal resumes away mode")

    var spread = AwayNagGuard()
    _ = spread.recordCanceledCountdown(at: start)
    _ = spread.recordCanceledCountdown(at: start.addingTimeInterval(400))
    tests.expect(!spread.recordCanceledCountdown(at: start.addingTimeInterval(700)), "cancels spread over more than 10 minutes do not pause away mode")
}

do {
    tests.expect(
        DeviceSymbol.isPersonalAppleDevice(model: "iPhone16,2") && !DeviceSymbol.isPersonalAppleDevice(model: "AirPods2,1"),
        "phones are tracked by signal strength"
    )
    tests.expect(SignalFormatter.dBm(-58) == "\u{2212}58 dBm", "signal strength uses a minus sign")
}

do {
    var nagGuard = AwayNagGuard()
    tests.expect(nagGuard.suspend(.unlocked(reason: "AirTag not nearby")), "unlocking while away pauses away mode")
    tests.expect(!nagGuard.suspend(.canceledCountdowns), "a paused guard keeps its first cause")
    tests.expect(nagGuard.suspension == .unlocked(reason: "AirTag not nearby"), "the pause remembers why")
    tests.expect(nagGuard.holds(idleSeconds: 59), "a pause after unlocking holds while the Mac is in use")
    tests.expect(!nagGuard.holds(idleSeconds: 60), "a pause after unlocking lapses after a minute without keyboard or mouse use")
    nagGuard.signalBecamePresent()
    tests.expect(!nagGuard.isSuspended, "a returning device ends the pause after an unlock")

    var userPause = AwayNagGuard()
    var phone = TrustedDevice(kind: .accessory, id: "00-00-00-00-00-01", name: "T24")
    tests.expect(phone.goneAfter == AwayDefaults.graceSeconds, "a device counts as gone after the default wait until one is picked")
    phone.goneAfterSeconds = 5
    tests.expect(phone.goneAfter == 5, "a device uses its own counts-as-gone time")
    let smartTag = TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "SmartTag", trackerType: .smartTag)
    tests.expect(smartTag.goneAfter == smartTag.reportWindow, "a tag counts as gone after its report window")
    let heardAt = Date(timeIntervalSince1970: 0)
    let heard = HeardHistory(times: [heardAt, heardAt.addingTimeInterval(3), heardAt.addingTimeInterval(13)], staleAfter: 5)
    tests.expect(
        heard.gaps(now: heardAt.addingTimeInterval(20)).map(\.seconds) == [3, 10, 7],
        "the silences between sightings end with the one going on now"
    )
    userPause.suspend(.paused(reason: "SmartTag not nearby"))
    tests.expect(userPause.holds(idleSeconds: 3_600), "Pause Away Mode holds however long the Mac sits idle")
    userPause.signalBecamePresent()
    tests.expect(userPause.isSuspended, "a flickering signal does not end Pause Away Mode")
    tests.expect(userPause.macLocked() && !userPause.isSuspended, "locking this Mac ends Pause Away Mode")
    var unlockPause = AwayNagGuard()
    unlockPause.suspend(.unlocked(reason: "SmartTag not nearby"))
    tests.expect(!unlockPause.macLocked() && unlockPause.isSuspended, "locking does not touch other pauses")
    tests.expect(
        unlockPause.suspend(.paused(reason: "SmartTag not nearby")) && unlockPause.holds(idleSeconds: 3_600),
        "Pause Away Mode replaces a pause after unlocking"
    )

    let tag = TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "AirTag", trackerType: .findMy)
    let missing = AwaySignalState.away(since: Date(timeIntervalSince1970: 0))
    let evaluation = AwayPolicy.evaluate(devices: [DeviceSignal(device: tag, state: missing)], network: nil)
    tests.expect(evaluation.reasons == ["AirTag not nearby"] && evaluation.symbol == tag.symbol, "away mode names the missing device and its symbol")
    let offline = AwayPolicy.evaluate(devices: [], network: missing)
    tests.expect(offline.symbol == "wifi.slash", "a missing network uses the Wi-Fi symbol")
}

do {
    let notAway = AwayState.notAway
    let tagAway = AwayState(isAway: true, reason: "AirTag not nearby", symbol: "airtag")
    func event(
        _ previous: AwayState,
        _ current: AwayState,
        previousSuspension: AwaySuspension? = nil,
        suspension: AwaySuspension? = nil,
        returned: AwayReturn? = nil
    ) -> AwayNoticeEvent? {
        AwayNotice.event(
            previousAway: previous,
            currentAway: current,
            previousSuspension: previousSuspension,
            currentSuspension: suspension,
            missingSymbol: "airtag",
            returned: returned,
            awayDelay: 15,
            normalDelay: 420
        )
    }

    tests.expect(
        event(notAway, tagAway) == .show(AwayNotice(kind: .away, title: "AirTag not nearby", detail: "This Mac locks after 15 sec of inactivity.", symbol: "airtag")),
        "a device going out of range shows a card that names it"
    )
    tests.expect(event(tagAway, tagAway) == nil, "an unchanged away state leaves the card alone")
    let network = AwayState(isAway: true, reason: AwayPolicy.networkReason, symbol: "wifi.slash")
    if case .update(let notice) = event(tagAway, network) {
        tests.expect(notice.title == AwayPolicy.networkReason, "a new reason updates the card")
    } else {
        tests.expect(false, "a new reason updates the card")
    }

    let back = AwayReturn(title: "AirTag is back", symbol: "airtag")
    tests.expect(
        event(tagAway, notAway, returned: back) == .resolve(AwayNotice(kind: .back, title: "AirTag is back", detail: "This Mac locks after 7 min of inactivity again.", symbol: "airtag")),
        "a returning device says so"
    )
    tests.expect(event(tagAway, notAway) == .hide, "away mode ending another way closes the card")
    tests.expect(event(notAway, notAway) == nil, "nothing to say while nothing is away")

    let unlocked = AwaySuspension.unlocked(reason: "AirTag not nearby")
    if case .show(let notice) = event(tagAway, notAway, suspension: unlocked) {
        tests.expect(
            notice.kind == .paused && notice.title == "AirTag not nearby"
                && notice.detail == "You unlocked this Mac, so away mode is paused until it\u{2019}s back or the Mac sits idle for 1 min.",
            "unlocking while away explains the pause"
        )
    } else {
        tests.expect(false, "unlocking while away explains the pause")
    }
    tests.expect(
        event(tagAway, notAway, suspension: .paused(reason: "AirTag not nearby")) == .hide,
        "pausing from the card closes it without another message"
    )
    if case .show(let notice) = event(tagAway, notAway, suspension: .canceledCountdowns) {
        tests.expect(notice.title == "Away mode paused", "three canceled countdowns announce the pause")
    } else {
        tests.expect(false, "three canceled countdowns announce the pause")
    }
    tests.expect(
        event(notAway, notAway, previousSuspension: unlocked, returned: back) == .resolve(AwayNotice.back(back, normalDelay: 420)),
        "a device returning after a pause says it is back"
    )
    tests.expect(event(notAway, notAway, previousSuspension: unlocked, suspension: unlocked) == nil, "a pause that continues stays quiet")
    tests.expect(
        AwayNotice.paused(.unlocked(reason: AwayPolicy.networkReason), symbol: nil)?.detail
            == "You unlocked this Mac, so away mode is paused until this Mac is back on a trusted network or the Mac sits idle for 1 min.",
        "a network pause says what brings it back"
    )
}

// Match the alert's adjustment to the missing device's reading.
do {
    var headset = TrustedDevice(kind: .accessory, id: "bc-93-07-41-7a-54", name: "T24", rangeThreshold: -78)
    headset.goneAfterSeconds = 17
    let offer = headset.waitLongerOffer
    tests.expect(offer?.current == 17 && offer?.longer == 19 && offer?.buttonTitle == "+2 sec", "a device waiting 17 sec is offered 19")
    headset.goneAfterSeconds = 59
    tests.expect(headset.waitLongerOffer?.longer == 60, "the offer stops at the slider's 60 sec")
    headset.goneAfterSeconds = 60
    tests.expect(headset.waitLongerOffer == nil, "a device already waiting 60 sec gets no offer")
    let tag = TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "SmartTag", trackerType: .smartTag)
    tests.expect(tag.waitLongerOffer == nil, "a tag, which waits in report windows, gets no offer")

    let away = AwayState(isAway: true, reason: "T24 not heard", symbol: "headphones")
    let gone = AwaySignalState.away(since: Date())
    func advice(for device: TrustedDevice, absence: DeviceSignal.Absence?) -> AwayNotice.DeviceAdvice {
        AwayNotice.DeviceAdvice(signal: DeviceSignal(device: device, state: gone, absence: absence))
    }
    func event(_ previous: AwayState, deviceAdvice: AwayNotice.DeviceAdvice, previousAdvice: AwayNotice.DeviceAdvice? = nil) -> AwayNoticeEvent? {
        AwayNotice.event(
            previousAway: previous,
            currentAway: away,
            previousSuspension: nil,
            currentSuspension: nil,
            missingSymbol: "headphones",
            returned: nil,
            awayDelay: 15,
            normalDelay: 600,
            deviceAdvice: deviceAdvice,
            previousDeviceAdvice: previousAdvice
        )
    }
    headset.goneAfterSeconds = 17
    let unheard = advice(for: headset, absence: .unheard)
    if case .show(let notice) = event(.notAway, deviceAdvice: unheard) {
        tests.expect(
            notice.deviceAdvice == unheard && unheard.waitLonger == offer
                && notice.detail == "This Mac locks after 15 sec of inactivity. T24 has a 17 sec wait before it counts as gone.",
            "an unheard device's alert offers a longer wait and links to the device"
        )
    } else {
        tests.expect(false, "an unheard device gets an alert")
    }
    headset.goneAfterSeconds = 19
    let longer = advice(for: headset, absence: .unheard)
    if case .update(let notice) = event(away, deviceAdvice: longer, previousAdvice: unheard) {
        tests.expect(notice.deviceAdvice == longer, "a device still gone after a longer wait updates the card's offer")
    } else {
        tests.expect(false, "a device still gone after a longer wait updates the card's offer")
    }
    tests.expect(event(away, deviceAdvice: unheard, previousAdvice: unheard) == nil, "an unchanged offer leaves the card alone")

    let weak = advice(for: headset, absence: .weakSignal(-80))
    tests.expect(
        weak.waitLonger == nil && weak.weakSignal?.returnThreshold == -73 && weak.weakSignal?.suggestedThreshold == -85,
        "a heard but weak device gets a range adjustment that clears the return margin"
    )
    if case .update(let notice) = event(away, deviceAdvice: weak, previousAdvice: unheard) {
        tests.expect(
            notice.deviceAdvice == weak && notice.detail.contains("Heard at −80 dBm. Nearby again at −73 dBm."),
            "the open card switches from wait advice to the precise signal reading"
        )
    } else {
        tests.expect(false, "the open card follows a change of advice")
    }
    let tooWeak = advice(for: headset, absence: .weakSignal(-96))
    tests.expect(
        tooWeak.weakSignal?.suggestedThreshold == nil && tooWeak.waitLonger == nil && tooWeak.deviceID == headset.id,
        "a signal below the supported return range still links to the device charts"
    )
    tests.expect(
        advice(for: headset, absence: nil).waitLonger == nil,
        "an unpaired device or unavailable reading does not suggest a longer wait"
    )
}

do {
    func fact(_ name: String, _ state: AwayDeviceState) -> AwayDeviceFact {
        AwayDeviceFact(name: name, state: state)
    }

    let one = AwayExplanation(devices: [fact("AirTag", .here)], network: nil)
    tests.expect(
        one.deviceRule == "Away when it\u{2019}s gone" && one.deviceVerdict == "AirTag is nearby." && one.reason == "AirTag is nearby" && !one.isAway,
        "one tag nearby keeps away mode off and says so"
    )
    tests.expect(one.rule == "Away mode starts when AirTag is gone.", "one tag's rule names it")

    let split = AwayExplanation(devices: [fact("AirTag", .here), fact("SmartTag", .gone)], network: nil)
    tests.expect(split.deviceRule == "Away when all 2 are gone", "two tags need both gone")
    tests.expect(
        split.deviceVerdict == "SmartTag is gone, but AirTag is nearby, so the devices don\u{2019}t count as away." && !split.isAway,
        "one tag leaving while the other stays explains why away mode stays off"
    )
    tests.expect(
        split.rule == "Away mode starts only when all 2 trusted devices are gone; one nearby keeps the normal delay.",
        "the rule for two tags says one nearby is enough"
    )

    let bothGone = AwayExplanation(devices: [fact("AirTag", .gone), fact("SmartTag", .gone)], network: nil)
    tests.expect(
        bothGone.isAway && bothGone.deviceVerdict == "All 2 are gone." && bothGone.reason == "all 2 trusted devices are gone",
        "both tags gone turns on away mode"
    )

    let leaving = AwayExplanation(devices: [fact("AirTag", .leaving(remaining: 11.2)), fact("SmartTag", .gone)], network: nil)
    tests.expect(
        leaving.deviceVerdict == "SmartTag is gone. AirTag is out of range and counts as gone in 12 sec." && leaving.reason == "AirTag counts as gone in 12 sec",
        "the last tag leaving shows how long until away mode starts"
    )

    let checking = AwayExplanation(devices: [fact("AirTag", .gone), fact("SmartTag", .checking)], network: nil)
    tests.expect(!checking.isAway && checking.reason == "still checking SmartTag", "a tag still being checked keeps away mode off")
    tests.expect(
        AwayExplanation(devices: [fact("AirTag", .checking), fact("SmartTag", .checking)], network: nil).deviceVerdict
            == "Still checking AirTag and SmartTag, which keeps away mode off until they\u{2019}re heard or counted as gone.",
        "two tags still being checked read as plural"
    )

    let network = AwayExplanation(devices: [fact("AirTag", .here)], network: .off)
    tests.expect(
        network.isAway && network.reason == "this Mac is not on a trusted network" && network.networkVerdict == "Not on a trusted network.",
        "leaving the trusted network turns on away mode even with a tag nearby"
    )
    tests.expect(
        network.rule == "Away mode starts when AirTag is gone. It also starts when this Mac leaves your trusted networks, even with a device nearby.",
        "the rule says the network counts on its own"
    )
    let home = AwayExplanation(devices: [fact("AirTag", .gone), fact("SmartTag", .here)], network: .on("Home"))
    tests.expect(home.reason == "SmartTag is nearby and this Mac is on Home", "the reason names everything keeping away mode off")
    tests.expect(AwayExplanation.countdown(260) == "in about 4 min", "long waits read in minutes")

    var status = AwayStatus()
    status.isEnabled = true
    status.hasSignals = true
    tests.expect(
        AwayStatusLine(status: status, normalDelay: 420, awayDelay: 15, explanation: split).detail
            == "AirTag is nearby, so this Mac locks after 7 min of inactivity.",
        "the status line says why it is not away"
    )

    let anySplit = AwayExplanation(devices: [fact("AirTag", .here), fact("SmartTag", .gone)], network: nil, rule: .any)
    tests.expect(
        anySplit.isAway && anySplit.deviceRule == "Away when any one is gone"
            && anySplit.deviceVerdict == "SmartTag is gone, so the devices count as away." && anySplit.reason == "SmartTag is gone",
        "with the any rule, one tag leaving turns on away mode"
    )
    tests.expect(
        anySplit.rule == "Away mode starts as soon as any one of your 2 trusted devices is gone.",
        "the any rule says one is enough"
    )
    let anyHere = AwayExplanation(devices: [fact("AirTag", .here), fact("SmartTag", .here)], network: nil, rule: .any)
    tests.expect(!anyHere.isAway && anyHere.deviceVerdict == "Both are nearby." && anyHere.reason == "both trusted devices are nearby", "with the any rule, both nearby keeps it off")
    let anyLeaving = AwayExplanation(devices: [fact("AirTag", .here), fact("SmartTag", .leaving(remaining: 30))], network: nil, rule: .any)
    tests.expect(anyLeaving.reason == "SmartTag counts as gone in 30 sec", "with the any rule, the first tag to leave counts down")
    tests.expect(
        AwayExplanation(devices: [fact("AirTag", .gone)], network: nil, rule: .any).deviceRule == "Away when it\u{2019}s gone",
        "with one device the two rules read the same"
    )
}

do {
    var status = AwayStatus()
    tests.expect(
        AwayStatusLine(status: status, normalDelay: 420, awayDelay: 30).detail
            == "Lock after 30 sec instead of 7 min when your trusted devices or network are gone.",
        "away mode that is off offers its shorter delay"
    )
    tests.expect(
        AwayStatusLine(status: status, normalDelay: 60, awayDelay: 60).detail
            == "Lock sooner when your trusted devices or network are gone.",
        "the offer skips a delay that is not shorter"
    )

    status.isEnabled = true
    tests.expect(
        AwayStatusLine(status: status, normalDelay: 420, awayDelay: 30).tone == .attention,
        "away mode with nothing to watch asks for a device or network"
    )

    status.hasSignals = true
    let ready = AwayStatusLine(status: status, normalDelay: 420, awayDelay: 30)
    tests.expect(ready.tone == .ready && ready.detail == "Locks after 7 min of inactivity.", "not away reports the normal delay")

    status.isAway = true
    status.reasons = ["AirPods Pro disconnected"]
    let away = AwayStatusLine(status: status, normalDelay: 420, awayDelay: 30)
    tests.expect(
        away.tone == .away && away.title == "Away now: AirPods Pro disconnected" && away.detail == "Locks after 30 sec of inactivity.",
        "away reports the reason and the away delay"
    )

    status.isAway = false
    status.reasons = []
    status.suspension = .unlocked(reason: "AirTag not nearby")
    let paused = AwayStatusLine(status: status, normalDelay: 420, awayDelay: 30)
    tests.expect(
        paused.title == "Paused because you unlocked this Mac"
            && paused.detail == "AirTag not nearby. It resumes when a trusted device or network is back or the Mac sits idle for 1 min.",
        "the status explains a pause after an unlock"
    )
}

do {
    var away = AwayStatus()
    func header(_ state: IdleLockRunState = .active, nearby: Bool = true, pausedUntil: Date? = nil) -> MenuStatus {
        MenuStatus(state: state, away: away, nearby: nearby, normalDelay: 600, awayDelay: 15, pausedUntil: pausedUntil, now: Date(timeIntervalSince1970: 0))
    }
    tests.expect(header().title == "On" && header().detail == "Locks after 10 min of inactivity", "with away mode off the menu says it is on and gives the delay")

    away.isEnabled = true
    away.hasSignals = true
    tests.expect(header().title == "You\u{2019}re here" && header().tone == .here, "a nearby trusted device reads as here")
    tests.expect(header(nearby: false).title == "Looking for your devices", "nothing heard yet is not called here")
    away.isAway = true
    tests.expect(
        header().title == "You\u{2019}re away" && header().detail == "Locks after 15 sec of inactivity",
        "away gives the shorter delay that applies now"
    )
    away.isAway = false
    away.suspension = .paused(reason: "SmartTag not nearby")
    tests.expect(header().title == "Away mode paused" && header().detail == "Locks after 10 min of inactivity", "a paused away mode gives the normal delay")

    tests.expect(
        header(.paused("Paused for 25 min"), pausedUntil: Date(timeIntervalSince1970: 1_500)).detail == "Locking resumes in 25 min",
        "a timed pause says when locking resumes"
    )
    tests.expect(header(.paused("Paused until resumed")).detail == "Won\u{2019}t lock until you resume", "an open pause says it waits for Resume")
    tests.expect(header(.countdown(12)).title == "Locking in 12 sec", "the countdown shows in the menu")

    let devices = ["SmartTag", "T24"]
    away.suspension = nil
    tests.expect(
        AwayMenuCaption.text(status: away, devices: devices, networks: [], rule: .all, normalDelay: 600, awayDelay: 15)
            == "Locks after 15 sec of inactivity once both are gone",
        "the away caption gives the away delay and the rule"
    )
    tests.expect(
        AwayMenuCaption.condition(devices: devices, networks: ["Home"], rule: .any) == "once any one is gone or this Mac leaves Home"
            && AwayMenuCaption.condition(devices: [], networks: ["Home", "Office"], rule: .all) == "once this Mac leaves your trusted networks",
        "the away caption covers the any rule and networks"
    )
    away.isEnabled = false
    tests.expect(
        AwayMenuCaption.text(status: away, devices: ["SmartTag"], networks: [], rule: .all, normalDelay: 600, awayDelay: 15)
            == "Off. Turn it on to lock after 15 sec of inactivity once SmartTag is gone",
        "with away mode off the caption says what turning it on does"
    )
}

func hexData(_ hex: String) -> Data {
    var data = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let next = hex.index(index, offsetBy: 2)
        data.append(UInt8(hex[index..<next], radix: 16)!)
        index = next
    }
    return data
}

let tagBase = Date(timeIntervalSince1970: 1_793_000_000)

func tagClock(_ text: String) -> Date {
    let parts = text.split(separator: ":").map { Double($0)! }
    return tagBase.addingTimeInterval(parts[0] * 3_600 + parts[1] * 60 + parts[2])
}

struct TagReport {
    let time: Date
    let id: String
    let ad: TrackerAdvertisement
    let rssi: Int
}

/// Feeds reports in time order and ticks the follower once a second, like the app does.
@discardableResult
func playTags(
    _ follower: inout TrackerFollower,
    _ reports: [TagReport],
    from start: Date,
    to end: Date,
    each: (Date, TrackerFollower) -> Void = { _, _ in }
) -> [TrackerEvent] {
    var events: [TrackerEvent] = []
    var pending = reports.sorted { $0.time < $1.time }
    var now = start
    while now <= end {
        while let next = pending.first, next.time <= now {
            events += follower.report(identifier: next.id, advertisement: next.ad, rssi: next.rssi, at: next.time)
            pending.removeFirst()
        }
        events += follower.tick(now: now)
        each(now, follower)
        now = now.addingTimeInterval(1)
    }
    return events
}

func makeTag(_ type: TrackerType, name: String, threshold: Int = BLERange.normal.threshold) -> TrustedDevice {
    TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: name, rangeThreshold: threshold, trackerType: type)
}

do {
    tests.expect(
        TrackerAdvertisement.parse(manufacturerData: hexData("4c0012021400"), serviceData: [:]) == TrackerAdvertisement(type: .findMy, hint: 0x10),
        "a Find My broadcast near its owner is a tag, with the status byte's changing bits masked"
    )
    tests.expect(
        TrackerAdvertisement.parse(manufacturerData: hexData("4c00121910" + String(repeating: "ab", count: 24)), serviceData: [:])?.type == .findMy,
        "a separated Find My broadcast is a tag"
    )
    tests.expect(
        TrackerAdvertisement.parse(manufacturerData: nil, serviceData: ["FD5A": hexData("157c6203d4e0d0d22a321e7fa70000001795f576")])
            == TrackerAdvertisement(type: .smartTag, hint: 0x10, counter: 0x03627c),
        "a SmartTag broadcast gives its shared counter, with the first byte's changing bits masked"
    )
    tests.expect(
        TrackerAdvertisement.parse(manufacturerData: hexData("4c0010060c19c6ced318"), serviceData: [:]) == nil,
        "other Apple broadcasts are not tags"
    )
    tests.expect(
        TrackerAdvertisement.parse(manufacturerData: nil, serviceData: ["FE9F": hexData("00112233")]) == nil,
        "other service data is not a tag"
    )
}

do {
    // The Find My identity change recorded at 11:00 on this Mac, with three of your items nearby.
    let fm0 = TrackerAdvertisement(type: .findMy, hint: 0x00)
    let fm1 = TrackerAdvertisement(type: .findMy, hint: 0x10)
    let near = makeTag(.findMy, name: "AirTag")
    let other = makeTag(.findMy, name: "AirTag 2")
    let farther = makeTag(.findMy, name: "AirTag 3")
    var follower = TrackerFollower()
    follower.setTrackers([near, other, farther], now: tagClock("10:58:00"))
    _ = follower.report(identifier: "FD2D049E", advertisement: fm0, rssi: -49, at: tagClock("10:58:00"))
    _ = follower.report(identifier: "05178E17", advertisement: fm1, rssi: -52, at: tagClock("10:58:00"))
    _ = follower.report(identifier: "E50B61DF", advertisement: fm0, rssi: -58, at: tagClock("10:58:00"))
    follower.follow(deviceID: near.id, identifier: "FD2D049E")
    follower.follow(deviceID: other.id, identifier: "05178E17")
    follower.follow(deviceID: farther.id, identifier: "E50B61DF")

    let reports = [
        TagReport(time: tagClock("10:58:28.4"), id: "FD2D049E", ad: fm0, rssi: -49),
        TagReport(time: tagClock("10:59:00.5"), id: "FD2D049E", ad: fm0, rssi: -49),
        TagReport(time: tagClock("10:59:40.7"), id: "FD2D049E", ad: fm0, rssi: -41),
        TagReport(time: tagClock("10:58:26.0"), id: "05178E17", ad: fm1, rssi: -52),
        TagReport(time: tagClock("10:58:32.0"), id: "05178E17", ad: fm1, rssi: -53),
        TagReport(time: tagClock("10:59:10.1"), id: "05178E17", ad: fm1, rssi: -47),
        TagReport(time: tagClock("10:59:28.2"), id: "05178E17", ad: fm1, rssi: -47),
        TagReport(time: tagClock("10:59:42.2"), id: "05178E17", ad: fm1, rssi: -46),
        TagReport(time: tagClock("10:58:21.8"), id: "E50B61DF", ad: fm0, rssi: -58),
        TagReport(time: tagClock("10:58:27.8"), id: "E50B61DF", ad: fm0, rssi: -58),
        TagReport(time: tagClock("10:59:11.9"), id: "E50B61DF", ad: fm0, rssi: -56),
        TagReport(time: tagClock("11:00:00.2"), id: "3584573F", ad: fm0, rssi: -47),
        TagReport(time: tagClock("11:00:00.3"), id: "3584573F", ad: fm0, rssi: -50),
        TagReport(time: tagClock("11:00:04.2"), id: "3584573F", ad: fm0, rssi: -48),
        TagReport(time: tagClock("11:00:17.4"), id: "3584573F", ad: fm0, rssi: -48),
        TagReport(time: tagClock("11:00:02.9"), id: "36472C24", ad: fm0, rssi: -65),
        TagReport(time: tagClock("11:00:06.9"), id: "36472C24", ad: fm0, rssi: -62),
        TagReport(time: tagClock("11:00:08.9"), id: "36472C24", ad: fm0, rssi: -50),
        TagReport(time: tagClock("11:00:12.9"), id: "36472C24", ad: fm0, rssi: -58),
        TagReport(time: tagClock("11:00:04.2"), id: "A1BB87BB", ad: fm1, rssi: -41),
        TagReport(time: tagClock("11:00:06.2"), id: "A1BB87BB", ad: fm1, rssi: -41),
        TagReport(time: tagClock("11:00:07.1"), id: "A1BB87BB", ad: fm1, rssi: -48),
        TagReport(time: tagClock("11:00:13.1"), id: "A1BB87BB", ad: fm1, rssi: -47)
    ]
    let events = playTags(&follower, reports, from: tagClock("10:58:01"), to: tagClock("11:00:30"))
    tests.expect(follower.followedIdentifier(forDeviceID: near.id) == "3584573F", "the 6-inch AirTag is followed to its new identity at 11:00")
    tests.expect(follower.followedIdentifier(forDeviceID: other.id) == "A1BB87BB", "the item with a different status byte keeps its own new identity")
    tests.expect(follower.followedIdentifier(forDeviceID: farther.id) == "36472C24", "the weaker item takes the weaker new identity")
    tests.expect(
        events.filter { if case .handedOff(_, false) = $0 { return true }; return false }.count == 3,
        "three clean handoffs and no close calls"
    )
    tests.expect(
        follower.status(forDeviceID: near.id, now: tagClock("11:00:30"))?.sighting.rssi != nil,
        "a followed tag stays heard through the identity change"
    )
}

do {
    // The SmartTag identity change recorded at 10:58:45, when the shared counter went from 7b to 7c.
    // First bytes 15 and 11 both mask to 0x10, so only signal strength and timing tell these tags apart.
    func smart(_ firstByte: UInt8, _ counter: UInt32) -> TrackerAdvertisement {
        TrackerAdvertisement(type: .smartTag, hint: firstByte & 0xF0, counter: counter)
    }
    let tag15 = makeTag(.smartTag, name: "SmartTag")
    let tag11 = makeTag(.smartTag, name: "SmartTag 2")
    var follower = TrackerFollower()
    follower.setTrackers([tag15, tag11], now: tagClock("10:58:27"))
    _ = follower.report(identifier: "513670B7", advertisement: smart(0x15, 0x03627b), rssi: -63, at: tagClock("10:58:27.2"))
    _ = follower.report(identifier: "C76C9E63", advertisement: smart(0x11, 0x03627b), rssi: -63, at: tagClock("10:58:29.3"))
    follower.follow(deviceID: tag15.id, identifier: "513670B7")
    follower.follow(deviceID: tag11.id, identifier: "C76C9E63")

    let before = [
        TagReport(time: tagClock("10:58:31.0"), id: "C76C9E63", ad: smart(0x11, 0x03627b), rssi: -61),
        TagReport(time: tagClock("10:58:33.0"), id: "C76C9E63", ad: smart(0x11, 0x03627b), rssi: -61),
        TagReport(time: tagClock("10:58:33.2"), id: "513670B7", ad: smart(0x15, 0x03627b), rssi: -61),
        TagReport(time: tagClock("10:58:42.2"), id: "513670B7", ad: smart(0x15, 0x03627b), rssi: -56),
        TagReport(time: tagClock("10:58:45.2"), id: "513670B7", ad: smart(0x15, 0x03627b), rssi: -59),
        TagReport(time: tagClock("10:58:48.8"), id: "8107662E", ad: smart(0x11, 0x03627c), rssi: -64),
        TagReport(time: tagClock("10:58:52.7"), id: "5DA30D03", ad: smart(0x11, 0x03627c), rssi: -64)
    ]
    playTags(&follower, before, from: tagClock("10:58:31"), to: tagClock("10:59:01"))
    tests.expect(
        follower.followedIdentifier(forDeviceID: tag11.id) == "C76C9E63",
        "two equally close new identities make Lock Anyway wait for more reports"
    )

    let after = [
        TagReport(time: tagClock("10:59:02.7"), id: "8107662E", ad: smart(0x11, 0x03627c), rssi: -54),
        TagReport(time: tagClock("10:59:12.8"), id: "5BBB1623", ad: smart(0x15, 0x03627c), rssi: -58),
        TagReport(time: tagClock("10:59:15.8"), id: "5BBB1623", ad: smart(0x15, 0x03627c), rssi: -52),
        TagReport(time: tagClock("10:59:24.8"), id: "5BBB1623", ad: smart(0x15, 0x03627c), rssi: -54)
    ]
    playTags(&follower, after, from: tagClock("10:59:02"), to: tagClock("10:59:30"))
    tests.expect(follower.followedIdentifier(forDeviceID: tag11.id) == "5DA30D03", "the tie resolves to the nearest signal once more reports arrive")

    // The closer SmartTag's identity then changed again outside a counter change and kept reporting.
    let later = stride(from: 0.0, through: 270.0, by: 20.0).map {
        TagReport(time: tagClock("10:59:33.8").addingTimeInterval($0), id: "0EF1E5DE", ad: smart(0x15, 0x03627c), rssi: -51)
    }
    var alwaysHeard = true
    playTags(&follower, later, from: tagClock("10:59:31"), to: tagClock("11:04:30")) { now, current in
        if current.status(forDeviceID: tag15.id, now: now)?.sighting.rssi == nil {
            alwaysHeard = false
        }
    }
    tests.expect(alwaysHeard, "the closer SmartTag never reads as missing while it changes identity")
    tests.expect(
        follower.followedIdentifier(forDeviceID: tag15.id) == "0EF1E5DE",
        "the closer SmartTag ends on the identity that keeps reporting"
    )
}

do {
    let fm = TrackerAdvertisement(type: .findMy, hint: 0x00)
    let tag = makeTag(.findMy, name: "AirTag")
    let start = tagClock("12:00:00")
    var follower = TrackerFollower()
    follower.setTrackers([tag], now: start)
    _ = follower.report(identifier: "OLD", advertisement: fm, rssi: -50, at: start)
    follower.follow(deviceID: tag.id, identifier: "OLD")
    let reports = [
        TagReport(time: start.addingTimeInterval(5), id: "OLD", ad: fm, rssi: -50),
        TagReport(time: start.addingTimeInterval(25), id: "NEW", ad: fm, rssi: -52),
        TagReport(time: start.addingTimeInterval(30), id: "NEW", ad: fm, rssi: -51)
    ]
    playTags(&follower, reports, from: start.addingTimeInterval(1), to: start.addingTimeInterval(40))
    tests.expect(follower.followedIdentifier(forDeviceID: tag.id) == "NEW", "a quiet tag is followed to a new identity of the same kind")
    let back = playTags(
        &follower,
        [TagReport(time: start.addingTimeInterval(45), id: "OLD", ad: fm, rssi: -49)],
        from: start.addingTimeInterval(41),
        to: start.addingTimeInterval(50)
    )
    tests.expect(
        follower.followedIdentifier(forDeviceID: tag.id) == "OLD" && back.contains(.revertedToEarlierIdentity(deviceID: tag.id)),
        "an earlier identity that reports again is followed again"
    )
}

do {
    let fm = TrackerAdvertisement(type: .findMy, hint: 0x00)
    let tag = makeTag(.findMy, name: "AirTag")
    let start = tagClock("13:00:00")
    var follower = TrackerFollower()
    follower.setTrackers([tag], now: start)
    _ = follower.report(identifier: "LEFT", advertisement: fm, rssi: -50, at: start)
    follower.follow(deviceID: tag.id, identifier: "LEFT")
    let leaving = playTags(&follower, [], from: start.addingTimeInterval(1), to: start.addingTimeInterval(200))
    tests.expect(leaving.contains(.stoppedFollowing(deviceID: tag.id)), "a tag that leaves with you is no longer followed")
    tests.expect(
        TrackerPresence.reading(status: follower.status(forDeviceID: tag.id, now: start.addingTimeInterval(200)), threshold: -70, wasInRange: true)
            == TrackerReading(observation: .missing, text: "Not nearby", grace: 0, inRange: false),
        "a tag that is not heard is missing with no extra grace"
    )

    let returned = start.addingTimeInterval(1_500)
    let arriving = [
        TagReport(time: returned.addingTimeInterval(10), id: "WEAK", ad: fm, rssi: -72),
        TagReport(time: returned.addingTimeInterval(12), id: "OTHER-KIND", ad: TrackerAdvertisement(type: .findMy, hint: 0x30), rssi: -50),
        TagReport(time: returned.addingTimeInterval(15), id: "YOURS", ad: fm, rssi: -60),
        TagReport(time: returned.addingTimeInterval(30), id: "YOURS", ad: fm, rssi: -60)
    ]
    _ = follower.userReturned(at: returned)
    tests.expect(
        follower.status(forDeviceID: tag.id, now: returned.addingTimeInterval(5))?.isSearching == true,
        "right after you come back the tag reads as searching"
    )
    let found = playTags(&follower, arriving, from: returned, to: returned.addingTimeInterval(40))
    tests.expect(
        follower.followedIdentifier(forDeviceID: tag.id) == "YOURS" && found.contains(.found(deviceID: tag.id)),
        "the tag that arrives with you is accepted, ahead of a weaker and a different-status tag"
    )
}

do {
    // Two SmartTags sat on the desk all night, yet an identity change was matched to a neighbor's tag at
    // -70 dBm, while yours read -52 dBm a foot from the Mac.
    let ad = TrackerAdvertisement(type: .smartTag, hint: 0x10, counter: 7)
    let start = tagClock("00:00:00")

    func replay(followed: Int, yours: Int, followedStopsAt: TimeInterval = 900) -> (after: String?, events: [TrackerEvent], tag: TrustedDevice, everMissing: Bool) {
        let tag = makeTag(.smartTag, name: "SmartTag", threshold: -64)
        var follower = TrackerFollower()
        follower.setTrackers([tag], now: start)
        _ = follower.report(identifier: "NEIGHBOR", advertisement: ad, rssi: followed, at: start)
        follower.follow(deviceID: tag.id, identifier: "NEIGHBOR")
        var reports = stride(from: 30.0, through: followedStopsAt, by: 30.0).map {
            TagReport(time: start.addingTimeInterval($0), id: "NEIGHBOR", ad: ad, rssi: followed)
        }
        reports += stride(from: 5.0, through: 900.0, by: 140.0).map {
            TagReport(time: start.addingTimeInterval($0), id: "YOURS", ad: ad, rssi: yours)
        }
        var everMissing = false
        let events = playTags(&follower, reports, from: start.addingTimeInterval(1), to: start.addingTimeInterval(900)) { now, follower in
            let reading = TrackerPresence.reading(status: follower.status(forDeviceID: tag.id, now: now), threshold: -64, wasInRange: true)
            everMissing = everMissing || (now > start.addingTimeInterval(20) && reading.observation == .missing)
        }
        return (follower.followedIdentifier(forDeviceID: tag.id), events, tag, everMissing)
    }

    let stuck = replay(followed: -70, yours: -52)
    tests.expect(
        stuck.after == "YOURS" && stuck.events.contains(.switchedToCloserTag(deviceID: stuck.tag.id)),
        "a tag followed out of range gives way to one clearly inside the range edge, without waiting for you to come back"
    )
    tests.expect(!stuck.everMissing, "once a tag clearly inside the range edge is heard, the SmartTag never reads as missing")
    let quiet = replay(followed: -52, yours: -50, followedStopsAt: 300)
    tests.expect(
        quiet.after == "YOURS" && !quiet.everMissing,
        "when the followed identity goes quiet, another tag clearly inside the range takes over before it reads as missing"
    )
    tests.expect(replay(followed: -58, yours: -52).after == "NEIGHBOR", "a followed tag clearly in range is kept")
    tests.expect(replay(followed: -70, yours: -61).after == "NEIGHBOR", "a tag only just inside the range edge is not enough to switch")

    // Two old identities heard once, strongly, then never again: once they are about to go stale, the
    // follower must not bounce between them every second, as the log showed on November 9.
    let flipTag = makeTag(.smartTag, name: "SmartTag", threshold: -64)
    var flipper = TrackerFollower()
    flipper.setTrackers([flipTag], now: start)
    _ = flipper.report(identifier: "FOLLOWED", advertisement: ad, rssi: -70, at: start)
    _ = flipper.report(identifier: "OLD-1", advertisement: ad, rssi: -50, at: start)
    _ = flipper.report(identifier: "OLD-2", advertisement: ad, rssi: -52, at: start)
    flipper.follow(deviceID: flipTag.id, identifier: "FOLLOWED")
    let flips = playTags(&flipper, [], from: start.addingTimeInterval(1), to: start.addingTimeInterval(262))
    tests.expect(
        flips.filter { $0 == .switchedToCloserTag(deviceID: flipTag.id) }.count == 1,
        "a tag about to go stale is never switched to, so the follower doesn't bounce between old identities"
    )

    // Your tag reported strongly, then went quiet while a newer, weaker identity kept reporting. Once your tag
    // had been quiet a minute, the follower handed it to the newer identity and the close-tag rule switched
    // straight back, every second, as the log showed on November 16.
    let loopTag = makeTag(.smartTag, name: "SmartTag", threshold: -64)
    var looper = TrackerFollower()
    looper.setTrackers([loopTag], now: start)
    _ = looper.report(identifier: "YOURS", advertisement: ad, rssi: -50, at: start)
    looper.follow(deviceID: loopTag.id, identifier: "YOURS")
    let newer = stride(from: 30.0, through: 400.0, by: 10.0).map {
        TagReport(time: start.addingTimeInterval($0), id: "NEWER", ad: ad, rssi: -60)
    }
    var loopMissing = false
    let loopEvents = playTags(&looper, newer, from: start.addingTimeInterval(1), to: start.addingTimeInterval(400)) { now, follower in
        let reading = TrackerPresence.reading(status: follower.status(forDeviceID: loopTag.id, now: now), threshold: -64, wasInRange: true)
        loopMissing = loopMissing || reading.observation == .missing
    }
    let handoffs = loopEvents.filter {
        if case .handedOff = $0 { return true }
        return false
    }
    tests.expect(
        handoffs.count == 1 && !loopEvents.contains(.switchedToCloserTag(deviceID: loopTag.id)),
        "a quiet tag still clearly in range is not handed to a weaker identity and back every second (\(handoffs.count) handoffs)"
    )
    tests.expect(
        looper.followedIdentifier(forDeviceID: loopTag.id) == "NEWER" && !loopMissing,
        "once your tag's last report is about to go stale, the newer identity takes over without reading as missing"
    )

    var patient = makeTag(.smartTag, name: "SmartTag", threshold: -64)
    patient.goneAfterSeconds = 600
    var slow = TrackerFollower()
    slow.setTrackers([patient], now: start)
    _ = slow.report(identifier: "QUIET", advertisement: ad, rssi: -50, at: start)
    slow.follow(deviceID: patient.id, identifier: "QUIET")
    let quietEvents = playTags(&slow, [], from: start.addingTimeInterval(1), to: start.addingTimeInterval(590))
    tests.expect(
        !quietEvents.contains(.stoppedFollowing(deviceID: patient.id))
            && slow.status(forDeviceID: patient.id, now: start.addingTimeInterval(590))?.sighting == .advertising(rssi: -50)
            && slow.status(forDeviceID: patient.id, now: start.addingTimeInterval(601))?.sighting == .notSeen,
        "a tag set to count as gone after 10 minutes stays nearby through 9 quiet minutes"
    )
    let saved = try! JSONEncoder().encode([patient])
    var fields = (try! JSONSerialization.jsonObject(with: saved) as! [[String: Any]])[0]
    fields["goneAfterSeconds"] = nil
    let older = try! JSONDecoder().decode([TrustedDevice].self, from: try! JSONSerialization.data(withJSONObject: [fields]))
    tests.expect(
        older.first?.goneAfterSeconds == nil && older.first?.reportWindow == 260
            && (try! JSONDecoder().decode([TrustedDevice].self, from: saved)).first?.reportWindow == 600,
        "a chosen gone-after time is saved, and tags saved before it existed keep the 4:20 default"
    )
}

do {
    let tag = makeTag(.findMy, name: "AirTag")
    let start = tagClock("14:00:00")
    var follower = TrackerFollower()
    follower.setTrackers([tag], now: start)
    tests.expect(
        TrackerPresence.reading(status: follower.status(forDeviceID: tag.id, now: start.addingTimeInterval(3)), threshold: -70, wasInRange: false).observation == .unknown,
        "after launch a tag reads as unknown while Lock Anyway looks for it"
    )
    let reports = [
        TagReport(time: start.addingTimeInterval(5), id: "WEAKER", ad: TrackerAdvertisement(type: .findMy, hint: 0x10), rssi: -62),
        TagReport(time: start.addingTimeInterval(6), id: "STRONGER", ad: TrackerAdvertisement(type: .findMy, hint: 0x00), rssi: -50)
    ]
    playTags(&follower, reports, from: start, to: start.addingTimeInterval(25))
    tests.expect(follower.followedIdentifier(forDeviceID: tag.id) == "STRONGER", "after launch the strongest nearby tag of the right kind is accepted")

    let smartTag = makeTag(.smartTag, name: "SmartTag")
    var lonely = TrackerFollower()
    lonely.setTrackers([smartTag], now: start)
    tests.expect(lonely.status(forDeviceID: smartTag.id, now: start.addingTimeInterval(200))?.isSearching == true, "a SmartTag gets 5 minutes to show up")
    let missed = playTags(&lonely, [], from: start, to: start.addingTimeInterval(301))
    tests.expect(
        missed.contains(.notFound(deviceID: smartTag.id)) && lonely.status(forDeviceID: smartTag.id, now: start.addingTimeInterval(301))?.isSearching == false,
        "a tag that never arrives is reported missing when the window closes"
    )
}

do {
    let start = tagClock("15:00:00")
    let airTag = makeTag(.findMy, name: "AirTag")
    let smartTag = makeTag(.smartTag, name: "SmartTag")
    var follower = TrackerFollower()
    follower.setTrackers([airTag, smartTag], now: start)
    _ = follower.report(identifier: "A", advertisement: TrackerAdvertisement(type: .findMy, hint: 0), rssi: -48, at: start)
    _ = follower.report(identifier: "S", advertisement: TrackerAdvertisement(type: .smartTag, hint: 0x15, counter: 1), rssi: -52, at: start)
    _ = follower.report(identifier: "FAR", advertisement: TrackerAdvertisement(type: .findMy, hint: 0), rssi: -95, at: start)
    let listed = follower.nearbyTrackers(now: start.addingTimeInterval(1))
    tests.expect(listed.map(\.identifier) == ["A", "S"], "the picker lists nearby tags strongest first and hides weak ones")

    follower.follow(deviceID: airTag.id, identifier: "A")
    follower.follow(deviceID: smartTag.id, identifier: "S")
    tests.expect(
        follower.nearbyTrackers(now: start.addingTimeInterval(1)).map(\.followedBy) == [airTag.id, smartTag.id],
        "the picker knows which trusted tag follows each identity, so it can offer Remove"
    )
    tests.expect(follower.status(forDeviceID: airTag.id, now: start.addingTimeInterval(89))?.sighting == .advertising(rssi: -48), "a Find My item is heard 89 seconds after its last report")
    tests.expect(follower.status(forDeviceID: airTag.id, now: start.addingTimeInterval(91))?.sighting == .notSeen, "a Find My item is missing 91 seconds after its last report")
    tests.expect(follower.status(forDeviceID: smartTag.id, now: start.addingTimeInterval(258))?.sighting == .advertising(rssi: -52), "a SmartTag is heard 258 seconds after its last report")
    tests.expect(follower.status(forDeviceID: smartTag.id, now: start.addingTimeInterval(261))?.sighting == .notSeen, "a SmartTag is missing 261 seconds after its last report")

    var presence = PresenceTracker()
    tests.expect(presence.update(.missing, now: start, grace: 0).isAway, "away starts as soon as a tag's window passes")
    tests.expect(
        TrackerPresence.reading(status: TrackerStatus(sighting: .advertising(rssi: -48), isSearching: false), threshold: -70, wasInRange: false)
            == TrackerReading(observation: .present, text: "Nearby \u{2212}48 dBm", grace: AwayDefaults.graceSeconds, inRange: true),
        "a heard tag in range is nearby"
    )
    tests.expect(
        TrackerPresence.reading(status: TrackerStatus(sighting: .advertising(rssi: -78), isSearching: false), threshold: -70, wasInRange: true).text
            == "Out of range (\u{2212}78 dBm)",
        "a heard tag below its range is out of range"
    )
}

do {
    let defaults = makeDefaults()
    let identifier = UUID()
    let tag = TrustedDevice(kind: .tracker, id: "tracker-" + identifier.uuidString.lowercased(), name: " AirTag ", trackerType: .findMy)
    let noType = TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "Mystery")
    let badID = TrustedDevice(kind: .tracker, id: "tracker-nope", name: "Broken", trackerType: .smartTag)
    AppSettings(defaults: defaults).setTrustedDevices([tag, noType, badID])
    let stored = AppSettings(defaults: defaults).trustedDevices
    tests.expect(
        stored == [TrustedDevice(kind: .tracker, id: "tracker-" + identifier.uuidString, name: "AirTag", trackerType: .findMy)],
        "trusted tags round trip, and tags without a type or with a malformed id are dropped"
    )
    tests.expect(TrackerType.findMy.nextName(existing: ["AirTag", "AirTag 2", "iPhone"]) == "AirTag 3", "a third AirTag is named AirTag 3")
    tests.expect(TrackerType.smartTag.nextName(existing: ["AirTag"]) == "SmartTag", "the first SmartTag is named SmartTag")
    tests.expect(stored.first?.awayReason == "AirTag not nearby", "a missing tag reads as not nearby")
    tests.expect(stored.first?.symbol == "airtag", "AirTags use the AirTag symbol")
    tests.expect(
        TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "SmartTag", trackerType: .smartTag).symbol == "sensor.tag.radiowaves.forward",
        "SmartTags use the tag symbol"
    )
}

do {
    tests.expect(RadarScale.fraction(forMeters: 0.05) == RadarScale.innerFraction, "anything closer than 10 cm sits just outside the Mac")
    tests.expect(RadarScale.fraction(forMeters: 50) == 1 && RadarScale.fraction(forRSSI: -120) == 1, "weak signals sit on the radar's edge")
    tests.expect(RadarScale.fraction(forRSSI: -50) < RadarScale.fraction(forRSSI: -60), "a stronger signal sits closer to the Mac")
    tests.expect(
        BLERange.allCases.allSatisfy { RadarScale.rssi(forFraction: RadarScale.fraction(forRSSI: $0.threshold)) == $0.threshold },
        "each range ring maps back to its own edge"
    )
    tests.expect(
        (-92 ... -31).allSatisfy { abs(RadarScale.rssi(forFraction: RadarScale.fraction(forRSSI: $0)) - $0) <= 1 },
        "a dragged ring lands on the edge drawn there"
    )
    tests.expect(RadarScale.rssi(forFraction: 0) == -30, "dragging into the Mac gives the strongest edge")
    tests.expect(RadarScale.rssi(forFraction: 3) == -100, "dragging far outside the radar gives the weakest edge")
    tests.expect(
        RadarScale.edge(forFraction: RadarScale.fraction(forRSSI: -72)) == BLERange.normal.threshold,
        "a drag within 2 dB of Normal snaps to Normal"
    )
    tests.expect(RadarScale.edge(forFraction: RadarScale.fraction(forRSSI: -66)) == -66, "a drag between rings keeps its exact edge")
    let rings = BLERange.allCases.map { RadarScale.fraction(forRSSI: $0.threshold) }
    tests.expect(BLERange.allCases.first == .desk && rings == rings.sorted() && Set(rings).count == rings.count, "the Desk, Near, Normal, and Far rings are drawn from the inside out")
    tests.expect(abs(RadarScale.estimatedMeters(forRSSI: -56) - 1) < 0.01, "-56 dBm reads as about 1 meter")
    tests.expect(RadarScale.distanceText(forRSSI: -45) == "\u{2248}40 cm", "a tag on the desk reads in centimeters")
    tests.expect(RadarScale.distanceText(forRSSI: BLERange.desk.threshold) == "\u{2248}90 cm", "the Desk ring is under 1 meter")
    tests.expect(RadarScale.distanceText(forRSSI: -70) == "\u{2248}3.6 m", "the Normal ring is about 3.6 meters")
    tests.expect(RadarScale.distanceText(forRSSI: -90) == "\u{2248}23 m", "far devices read in whole meters")
    tests.expect(BLERange.summary.hasPrefix("Desk: about 90 cm. Near:"), "the range tooltip lists each range's distance")
    tests.expect(
        RadarScale.estimatedMeters(forRSSI: -60, medium: .wifi) > RadarScale.estimatedMeters(forRSSI: -60, medium: .bluetooth),
        "the same signal means a router is farther away than a Bluetooth device"
    )
    let angle = RadarScale.angle(for: "E3B2E4F3-45F9-324D-0391-48907903F304")
    tests.expect(
        angle == RadarScale.angle(for: "E3B2E4F3-45F9-324D-0391-48907903F304") && (0..<(2 * Double.pi)).contains(angle)
            && angle != RadarScale.angle(for: "tracker-C27A9BB1-F433-483F-AE4B-58B0478705BE"),
        "each device keeps its own place around the circle"
    )
}

do {
    let heard = Date(timeIntervalSince1970: 1_000)
    let window = TrackerType.smartTag.reportWindow
    tests.expect(ReportClock.heardText(lastHeard: heard, now: heard.addingTimeInterval(12)) == "heard 12 s ago", "a tag says how long ago it last reported")
    tests.expect(ReportClock.heardText(lastHeard: heard, now: heard.addingTimeInterval(275)) == "heard 4:35 ago", "gaps over a minute read as minutes and seconds")
    tests.expect(
        !ReportClock.isOverdue(lastHeard: heard, window: window, now: heard.addingTimeInterval(260))
            && ReportClock.isOverdue(lastHeard: heard, window: window, now: heard.addingTimeInterval(261)),
        "a SmartTag turns overdue once 4:20 passes without a report"
    )
    tests.expect(
        ReportClock.remainingFraction(lastHeard: heard, window: window, now: heard.addingTimeInterval(130)) == 0.5
            && ReportClock.remainingFraction(lastHeard: heard, window: window, now: heard.addingTimeInterval(300)) == 0,
        "the tag ring empties between reports"
    )
    tests.expect(ReportClock.heardText(lastHeard: nil, now: heard) == "not heard yet", "a tag that has not reported says so")
    tests.expect(
        ReportClock.isOverdue(lastHeard: heard, window: TrackerType.findMy.reportWindow, now: heard.addingTimeInterval(91)),
        "an AirTag turns overdue after 1:30 without a report"
    )
    tests.expect(ReportClock.clock(3_725) == "1:02:05" && ReportClock.agoText(lastHeard: heard, now: heard.addingTimeInterval(12)) == "12 s ago", "long gaps read in hours")
}

do {
    tests.expect(DeviceKindClassifier.kind(name: "S57", model: nil, companyID: 0x05A7) == .audio, "a Sonos speaker is audio from its maker")
    tests.expect(DeviceKindClassifier.kind(name: "GVH5075_6E2B", model: nil) == .home, "a Govee thermometer is smart home")
    tests.expect(DeviceKindClassifier.kind(name: "Helix-611", model: "iPhone16,2") == .phone, "an iPhone is a phone from its model")
    tests.expect(DeviceKindClassifier.kind(name: "Active 2 Square-C39E", model: nil) == .phone, "a smartwatch is grouped with phones")
    tests.expect(DeviceKindClassifier.kind(name: "Mac", model: "Mac15,9") == .computer, "a Mac is a computer")
    tests.expect(DeviceKindClassifier.kind(name: "[LG] webOS TV", model: nil) == .audio, "a TV is grouped with audio")
    tests.expect(DeviceKindClassifier.kind(name: nil, model: nil, companyID: 0x0006) == .computer, "an unnamed Windows PC is a computer")
    tests.expect(
        DeviceKindClassifier.kind(name: nil, model: nil, companyID: 0x004C, appleType: 0x07) == .audio
            && DeviceKindClassifier.unnamedTitle(companyID: 0x004C, appleType: 0x07) == "AirPods or Beats",
        "unnamed AirPods are recognized from their Apple message type"
    )
    tests.expect(DeviceKindClassifier.kind(name: nil, model: nil) == .other, "anything unrecognized is other")
    tests.expect(DeviceNaming.appleProductName(forModel: "iPhone16,2") == "iPhone 15 Pro Max", "Apple model codes read as products, from the list macOS keeps")
    tests.expect(
        DeviceNaming.label(name: "Helix-611", model: "iPhone16,2") == DeviceLabel(title: "iPhone 15 Pro Max", subtitle: "Helix-611"),
        "a phone shows its model first and the name it broadcasts underneath"
    )
    tests.expect(
        DeviceNaming.label(name: "Helix-611", model: "iPhone99,1") == DeviceLabel(title: "iPhone", subtitle: "Helix-611 \u{00B7} iPhone99,1"),
        "a model too new for this macOS shows its family and keeps the code"
    )
    tests.expect(DeviceNaming.label(name: "iPhone", model: "iPhone16,2").subtitle == "iPhone", "a generic broadcast name still shows under the model")
    tests.expect(
        DeviceNaming.label(name: "GVH50831D36", model: nil) == DeviceLabel(title: "Govee H5083", subtitle: "GVH50831D36")
            && DeviceNaming.label(name: "GVH5075_6E2B", model: nil).title == "Govee H5075"
            && DeviceNaming.label(name: "Govee_H60B0_737B", model: nil) == DeviceLabel(title: "Govee H60B0", subtitle: "Govee_H60B0_737B"),
        "Govee codes read as their model"
    )
    tests.expect(
        DeviceNaming.label(name: "S39 B4BE LE", model: nil, companyID: 0x05A7) == DeviceLabel(title: "Sonos speaker", subtitle: "S39 B4BE LE"),
        "a Sonos code reads as a Sonos speaker"
    )
    tests.expect(
        DeviceNaming.label(name: "[TV] Samsung 7 Series (55)", model: nil) == DeviceLabel(title: "Samsung 7 Series (55)", subtitle: "TV")
            && DeviceNaming.label(name: "GoPro 1926", model: nil) == DeviceLabel(title: "GoPro camera", subtitle: "GoPro 1926"),
        "TV tags and camera serials give way to the product"
    )
    tests.expect(
        DeviceNaming.label(name: "QX7 0042", model: nil, companyID: 0x0969) == DeviceLabel(title: "SwitchBot QX7 0042")
            && DeviceNaming.label(name: "T24", model: nil, companyID: 0x0075) == DeviceLabel(title: "Samsung T24"),
        "a code-only name from a known maker gets the maker in front"
    )
    tests.expect(
        DeviceNaming.label(name: "Mathieu\u{2019}s AirPods Pro", model: nil) == DeviceLabel(title: "Mathieu\u{2019}s AirPods Pro")
            && DeviceNaming.label(name: "LIFT", model: nil, companyID: 0x0006).title == "LIFT",
        "readable names stay as they are"
    )
    tests.expect(
        TrustedDevice(kind: .ble, id: UUID().uuidString, name: "Helix-611", model: "iPhone16,2").awayReason == "iPhone 15 Pro Max out of range"
            && TrustedDevice(kind: .ble, id: UUID().uuidString, name: "Helix-611", model: "iPhone16,2").name == "Helix-611",
        "the away reason names the model, while the stored name stays as broadcast for finding the device again"
    )
    tests.expect(RadarKind(trackerType: .findMy) != RadarKind(trackerType: .smartTag), "AirTags and SmartTags are different kinds with different colors")
    let sectors = RadarKind.allCases.map(\.sector).sorted { $0.lowerBound < $1.lowerBound }
    tests.expect(
        zip(sectors, sectors.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound }
            && !sectors.contains { $0.contains(-90) || $0.contains(90) || $0.contains(270) },
        "each kind has its own slice, and the top and bottom stay clear for the range labels"
    )
    tests.expect(
        RadarKind.sectors(showing: RadarKind.allCases) == Dictionary(uniqueKeysWithValues: RadarKind.allCases.map { ($0, $0.sector) }),
        "with every kind shown, each keeps its usual slice so dots stay put"
    )
    let tagSlices = RadarKind.sectors(showing: [.findMy, .smartTag])
    tests.expect(
        tagSlices.count == 2 && tagSlices[.findMy] == -76 ... 76 && tagSlices[.smartTag] == 104 ... 256,
        "showing only tags gives AirTags and SmartTags half the circle each"
    )
    let deviceSlices = RadarKind.sectors(showing: [.phone, .computer, .audio, .home, .other]).values.sorted { $0.lowerBound < $1.lowerBound }
    tests.expect(
        deviceSlices.count == 5 && zip(deviceSlices, deviceSlices.dropFirst()).allSatisfy { $0.upperBound <= $1.lowerBound + 0.000_1 }
            && !deviceSlices.contains { $0.lowerBound < 90 && $0.upperBound > 90 }
            && deviceSlices.first?.lowerBound == -76 && abs((deviceSlices.last?.upperBound ?? 0) - 256) < 0.000_1,
        "showing only devices spreads their slices over the circle without covering the range labels"
    )
    let wideTag = RadarBlip(id: "wide", title: "AirTag", symbol: "airtag", rssi: -60, kind: .findMy)
    tests.expect(
        RadarLayout.points(for: [wideTag], sectors: tagSlices)["wide"].map { (-76 ... 76).contains(RadarLayout.degrees(of: $0)) } == true,
        "dots follow the slices they are given"
    )
}

do {
    let crowd = (0..<4).map { index in
        RadarBlip(id: "device-\(index)", title: "Speaker \(index)", symbol: "hifispeaker", rssi: -60, kind: .audio)
    }
    let points = RadarLayout.points(for: crowd, spacing: 0.07)
    let placed = Array(points.values)
    var apart = true
    for i in placed.indices {
        for j in placed.indices where j > i && placed[i].distance(to: placed[j]) < 0.069 {
            apart = false
        }
    }
    tests.expect(points.count == 4 && apart, "devices with the same signal are spread along their ring instead of piling up")
    tests.expect(
        placed.allSatisfy { abs($0.radius - RadarScale.fraction(forRSSI: -60)) < 0.0001 },
        "spreading dots out never changes their distance from the Mac"
    )
    tests.expect(placed.allSatisfy { RadarKind.audio.sector.contains(RadarLayout.degrees(of: $0)) }, "dots stay inside their kind's slice")

    let dots = (0..<8).map { index in
        RadarBlip(id: "dot-\(index)", title: "Unnamed device", symbol: "dot.radiowaves.left.and.right", rssi: -60, kind: .other, isNamed: false)
    }
    let dotPoints = Array(RadarLayout.points(for: dots, spacing: 0.07).values)
    var dotsApart = true
    for i in dotPoints.indices {
        for j in dotPoints.indices where j > i && dotPoints[i].distance(to: dotPoints[j]) < 0.031 {
            dotsApart = false
        }
    }
    tests.expect(dotPoints.count == 8 && dotsApart, "small unnamed dots pack closer than named ones without touching")

    let mixed = [
        RadarBlip(id: "tag", title: "AirTag", symbol: "airtag", rssi: -50, kind: .findMy),
        RadarBlip(id: "smart", title: "SmartTag", symbol: "tag", rssi: -50, kind: .smartTag),
        RadarBlip(id: "router", title: "Wi-Fi network", symbol: "wifi", rssi: -50, medium: .wifi, kind: .wifi)
    ]
    let mixedPoints = RadarLayout.points(for: mixed)
    tests.expect(
        mixed.allSatisfy { blip in mixedPoints[blip.id].map { blip.kind.sector.contains(RadarLayout.degrees(of: $0)) } ?? false },
        "an AirTag, a SmartTag, and a Wi-Fi network each land in their own slice"
    )

    let phone = RadarBlip(id: "phone", title: "iPhone", symbol: "iphone", rssi: -55, kind: .phone, isTrusted: true, isPresent: true)
    let phones = (0..<3).map { RadarBlip(id: "phone-\($0)", title: "Phone \($0)", symbol: "iphone", rssi: -55, kind: .phone) }
    let before = RadarLayout.points(for: [phone] + phones)["phone"]
    let after = RadarLayout.points(for: [phone] + phones + [RadarBlip(id: "late", title: "Late", symbol: "iphone", rssi: -55, kind: .phone)])["phone"]
    tests.expect(before != nil && before == after, "a trusted device keeps its spot when other devices come and go")
    tests.expect(
        RadarLayout.points(for: [RadarBlip(id: "quiet", title: "AirPods", symbol: "airpodspro", rssi: nil, kind: .audio, isTrusted: true)]).isEmpty,
        "a device without a signal reading is listed but not plotted"
    )
}

do {
    let phoneID = UUID()
    let heard = Date(timeIntervalSince1970: 5_000)
    let phone = TrustedDevice(kind: .ble, id: phoneID.uuidString, name: "iPhone", model: "iPhone16,2")
    let airPods = TrustedDevice(kind: .accessory, id: "20-f4-d4-4d-ee-f0", name: "AirPods Pro")
    let tag = TrustedDevice(kind: .tracker, id: TrustedDevice.newTrackerID(), name: "AirTag", trackerType: .findMy)
    let nearby = [
        NearbyBLEDevice(identifier: phoneID, name: "Helix-611", model: "iPhone16,2", rssi: -47, isApple: true, isResolving: false),
        NearbyBLEDevice(identifier: UUID(), name: "Mathieu\u{2019}s AirPods Pro", model: nil, rssi: -50, isApple: true, isResolving: false),
        NearbyBLEDevice(identifier: UUID(), name: "[LG] webOS TV", model: nil, rssi: -69, isApple: false, isResolving: false)
    ] + (0..<5).map { _ in NearbyBLEDevice(identifier: UUID(), name: nil, model: nil, rssi: -80, isApple: false, isResolving: false) }
    let tags = [
        NearbyTracker(identifier: "followed", type: .findMy, rssi: -44, isFollowed: true),
        NearbyTracker(identifier: "close", type: .smartTag, rssi: -48, isFollowed: false),
        NearbyTracker(identifier: "far", type: .findMy, rssi: -66, isFollowed: false)
    ]
    let blips = SignalRadar.blips(
        trusted: [
            TrustedRadarReading(device: phone, rssi: -46, status: "Nearby \u{2212}46 dBm", isPresent: true),
            TrustedRadarReading(device: airPods, rssi: nil, status: "Connected", isPresent: true),
            TrustedRadarReading(device: tag, rssi: -44, status: "Nearby \u{2212}44 dBm", isPresent: true, lastHeard: heard),
            TrustedRadarReading(device: TrustedDevice(kind: .accessory, id: "aa-bb", name: "Keyboard"), rssi: nil, status: "Not connected", isPresent: false)
        ],
        devices: nearby,
        tags: tags,
        otherLimit: 3
    )
    tests.expect(
        blips.filter { $0.title.hasPrefix("iPhone") || $0.title == "Helix-611" }.map(\.id) == [phone.id]
            && blips.first { $0.id == phone.id }?.title == "iPhone 15 Pro Max" && blips.first { $0.id == phone.id }?.detail == "iPhone",
        "a trusted iPhone appears once, as the trusted device, named by its model with its own name underneath"
    )
    tests.expect(
        blips.first { $0.id == airPods.id }?.rssi == -50 && !blips.contains { $0.title.hasSuffix("AirPods Pro") && !$0.isTrusted },
        "trusted AirPods borrow the signal of the broadcast under their owner's name"
    )
    tests.expect(!blips.contains { $0.id == "tag-followed" }, "a tag that is already trusted is not shown twice")
    let trustedTag = blips.first { $0.id == tag.id }
    tests.expect(
        trustedTag?.kind == .findMy && trustedTag?.lastHeard == heard && trustedTag?.reportWindow == TrackerType.findMy.reportWindow,
        "a trusted tag carries its last report and report window for its countdown"
    )
    tests.expect(
        blips.first { $0.id == "tag-close" }?.kind == .smartTag && blips.first { $0.id == "tag-far" }?.kind == .findMy,
        "nearby AirTags and SmartTags are told apart"
    )
    tests.expect(
        blips.first { $0.id == "tag-close" }?.action == .addTag(tags[1]) && blips.first { $0.id == "tag-far" }?.action == .addTag(tags[2]),
        "any nearby tag can be added from the radar, near or far"
    )
    tests.expect(
        blips.first { $0.id == phone.id }?.action == .removeDevice(id: phone.id)
            && blips.first { $0.id == tag.id }?.action == .removeDevice(id: tag.id)
            && blips.filter(\.isTrusted).allSatisfy { $0.action?.isRemoval == true },
        "every trusted device in the radar offers Remove"
    )
    tests.expect(blips.first { $0.title == "LG webOS TV" }?.kind == .audio, "nearby devices are sorted into kinds")
    tests.expect(blips.filter { !$0.isNamed }.count == 3, "unnamed devices are capped so they do not crowd the radar")
    tests.expect(blips.first?.rssi == -44 && blips.last?.title == "Keyboard", "the list runs strongest first, with unread devices last")
    tests.expect(
        blips.first { $0.id == phone.id }?.rangeThreshold == phone.rangeThreshold
            && blips.first { $0.id == tag.id }?.rangeThreshold == tag.rangeThreshold
            && blips.first { $0.id == airPods.id }?.rangeThreshold == airPods.rangeThreshold,
        "every trusted device carries its range edge, including paired accessories judged by their name broadcast"
    )
    tests.expect(
        blips.first { $0.title == "Keyboard" }?.isPresent == nil
            && SignalRadar.blips(
                trusted: [TrustedRadarReading(device: airPods, rssi: nil, status: "Not connected", isPresent: false, isAway: true)],
                devices: [], tags: []
            ).first?.isPresent == false,
        "a trusted device gets the away color only once away mode counts it as gone"
    )

    let listed = SignalRadar.listed(blips)
    tests.expect(
        listed.prefix(while: \.isTrusted).count == blips.filter(\.isTrusted).count
            && zip(listed.dropFirst(blips.filter(\.isTrusted).count), listed.dropFirst(blips.filter(\.isTrusted).count + 1)).allSatisfy { ($0.meters ?? .infinity) <= ($1.meters ?? .infinity) },
        "the list shows trusted items first, then everything else nearest first, whatever its kind"
    )
    tests.expect(
        listed.count == blips.filter(\.isNamed).count && !listed.contains { !$0.isNamed },
        "each named item is listed once, and unnamed ones only on the radar"
    )
    let dot = blips.first { !$0.isNamed }
    tests.expect(
        dot.map { dot in SignalRadar.listed(blips, selected: dot.id).contains { $0.id == dot.id } } == true,
        "a dot clicked on the radar gets a row, so it can be highlighted"
    )
    tests.expect(
        SignalRadar.listed(blips, includeUnnamed: true).count == blips.count,
        "unnamed devices can still be listed on request"
    )
    let farTag = RadarBlip(id: "street", title: "AirTag or Find My item", symbol: "airtag", rssi: -92, kind: .findMy)
    let nearPhone = RadarBlip(id: "desk-phone", title: "iPhone", symbol: "iphone", rssi: -58, kind: .phone)
    tests.expect(
        SignalRadar.listed([farTag, nearPhone]).map(\.id) == ["desk-phone", "street"],
        "a tag across the street sits below a phone on the desk"
    )
    let arriving = RadarBlip(id: "arriving", title: "iPad", symbol: "ipad", rssi: -50, kind: .computer)
    tests.expect(
        SignalRadar.listed([farTag, nearPhone, arriving], heldMeters: ["street": 1, "desk-phone": 5]).map(\.id) == ["arriving", "street", "desk-phone"],
        "between re-sorts rows keep their last order, and a new one slots in by its live distance"
    )
    tests.expect(RadarScale.farMeters > 9 && RadarScale.farMeters < 9.2, "items beyond the Far ring, about 9 m, are drawn faded")
}

do {
    let home = TrustedNetwork(gatewayMAC: "02:1a:2b:3c:4d:08", label: "Home")
    let wifi = [
        WiFiSighting(id: "wifi-current", ssid: nil, rssi: -52, channel: 149, isCurrent: true),
        WiFiSighting(id: "wifi-ch149-0", ssid: nil, rssi: -51, channel: 149, isCurrent: false),
        WiFiSighting(id: "wifi-ch6-0", ssid: nil, rssi: -70, channel: 6, isCurrent: false),
        WiFiSighting(id: "wifi-ch11-0", ssid: nil, rssi: -80, channel: 11, isCurrent: false)
    ]
    let overWiFi = SignalRadar.blips(
        trusted: [], devices: [], tags: [],
        networks: [TrustedNetworkReading(network: home, isConnected: true, isOnWiFi: true)],
        wifi: wifi
    )
    let homeBlip = overWiFi.first { $0.id == "network-" + home.gatewayMAC }
    tests.expect(
        homeBlip?.isTrusted == true && homeBlip?.rssi == -52 && homeBlip?.medium == .wifi && homeBlip?.status == "Connected over Wi-Fi",
        "a trusted network joined over Wi-Fi is plotted with the Wi-Fi signal"
    )
    tests.expect(
        !overWiFi.contains { $0.id == "wifi-current" || $0.id == "wifi-ch149-0" },
        "the joined network is shown once, as the trusted network"
    )
    tests.expect(
        overWiFi.filter { $0.kind == .wifi && !$0.isTrusted }.map(\.id) == ["wifi-ch6-0", "wifi-ch11-0"]
            && overWiFi.allSatisfy { $0.isTrusted || !$0.isNamed },
        "other networks without a name are drawn as small dots"
    )

    let byCable = SignalRadar.blips(
        trusted: [], devices: [], tags: [],
        networks: [TrustedNetworkReading(network: home, isConnected: true, isOnWiFi: false)],
        wifi: wifi
    )
    let cabled = byCable.first { $0.id == "network-" + home.gatewayMAC }
    tests.expect(
        cabled?.rssi == nil && cabled?.status == "Connected by cable" && cabled?.isPresent == true,
        "a trusted network reached by cable is listed but not plotted"
    )
    tests.expect(byCable.first { $0.id == "wifi-current" }?.title == "Current Wi-Fi network", "the joined Wi-Fi network still appears when the trusted one is on a cable")

    let away = SignalRadar.blips(
        trusted: [], devices: [], tags: [],
        networks: [TrustedNetworkReading(network: home, isConnected: false, isOnWiFi: false)],
        wifi: [],
        wifiLimit: 1
    )
    tests.expect(
        away.count == 1 && away.first?.status == "Not connected" && away.first?.isPresent == false,
        "a trusted network that isn't connected reads as away"
    )
    tests.expect(away.first?.action == .removeNetwork(gatewayMAC: home.gatewayMAC), "a trusted network in the radar offers Remove")
    tests.expect(
        SignalRadar.blips(trusted: [], devices: [], tags: [], wifi: wifi, wifiLimit: 1).filter { !$0.isNamed }.count == 1,
        "nearby Wi-Fi networks are capped"
    )
}

do {
    let settings = AppSettings(defaults: makeDefaults())
    let morning = tagClock("09:00:00")
    settings.recordQuickUnlock(reason: "no activity", now: morning)
    settings.recordQuickUnlock(reason: "no activity", now: morning.addingTimeInterval(60))
    settings.recordQuickUnlock(reason: "T24 disconnected", now: morning.addingTimeInterval(120))
    tests.expect(
        settings.quickUnlocksToday(now: morning.addingTimeInterval(3_600)) == ["no activity": 2, "T24 disconnected": 1],
        "locks undone within seconds are counted by reason through the day"
    )
    let tomorrow = morning.addingTimeInterval(86_400)
    tests.expect(settings.quickUnlocksToday(now: tomorrow).isEmpty, "the count starts over the next day")
    settings.recordQuickUnlock(reason: "no activity", now: tomorrow)
    tests.expect(settings.quickUnlocksToday(now: tomorrow) == ["no activity": 1], "a new day counts from one")
}

do {
    // A card 720 by 400 points in the middle of a 1440 by 900 screen. SwiftUI measures from the top left,
    // the mouse from the bottom left, and a second screen sits to the right.
    let card = CGRect(x: 360, y: 250, width: 720, height: 400)
    let main = NSRect(x: 0, y: 0, width: 1440, height: 900)
    tests.expect(CountdownOverlayController.card(card, in: main, contains: NSPoint(x: 720, y: 450)), "the pointer in the middle of the card is on it")
    tests.expect(!CountdownOverlayController.card(card, in: main, contains: NSPoint(x: 720, y: 880)), "the pointer near the top of the screen is not on the card")
    let topCard = CGRect(x: 360, y: 0, width: 720, height: 100)
    tests.expect(
        CountdownOverlayController.card(topCard, in: main, contains: NSPoint(x: 720, y: 850))
            && !CountdownOverlayController.card(topCard, in: main, contains: NSPoint(x: 720, y: 50)),
        "a card at the top of the screen is found at the top, not the bottom"
    )
    let side = NSRect(x: 1440, y: 0, width: 1920, height: 1080)
    tests.expect(
        CountdownOverlayController.card(CGRect(x: 600, y: 340, width: 720, height: 400), in: side, contains: NSPoint(x: 2400, y: 540)),
        "the card on a second screen is found where that screen is"
    )
}

final class FakeIdle: IdleTimeReading {
    var idle: TimeInterval = 0
    func idleSeconds() throws -> TimeInterval { idle }
}

final class FakeSession: SessionLockStateReading {
    var state = SessionLockState.unlocked
    func currentState() -> SessionLockState { state }
}

final class FakeCover: ComputerUseCoverReading {
    var covering = false
    func isCovering() -> Bool { covering }
}

/// Locks by flipping the fake session, the way macOS reports a lock.
final class FakeLock: LockControlling {
    let session: FakeSession
    var requests = 0
    init(session: FakeSession) { self.session = session }
    func availability(promptForAccessibility: Bool) -> LockAvailability { .available(.keyboardShortcut) }
    func lockNow() throws {
        requests += 1
        session.state = .locked
    }
}

/// Runs the main run loop, where the idle monitor's timers fire, until the condition holds or time runs out.
func runMainLoop(until condition: () -> Bool, timeout: TimeInterval = 4) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    return condition()
}

do {
    let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("LockAnywayTest-\(UUID().uuidString).log")
    let settings = AppSettings(defaults: makeDefaults())
    let idle = FakeIdle()
    let session = FakeSession()
    let lock = FakeLock(session: session)
    let monitor = IdleMonitor(
        settings: settings,
        idleReader: idle,
        lockService: lock,
        overlay: CountdownOverlayController(),
        logger: IdleLockLogger(logURL: logURL),
        sessionLockReader: session,
        computerUseCover: FakeCover()
    )
    idle.idle = 10_000
    monitor.pause(for: 3_600)
    monitor.start()
    _ = runMainLoop(until: { false }, timeout: 0.6)
    var isPaused = false
    if case .paused = monitor.state {
        isPaused = true
    }
    tests.expect(isPaused && lock.requests == 0, "an hour's pause holds even when the Mac has been idle far past the delay")

    monitor.resume()
    tests.expect(runMainLoop(until: { monitor.state == .locked }), "after resuming, a Mac idle past the delay locks and the lock is confirmed")
    idle.idle = 0
    session.state = .unlocked
    tests.expect(runMainLoop(until: { monitor.state == .active }), "unlocking rearms monitoring")
    tests.expect(
        lock.requests == 1 && settings.quickUnlocksToday() == ["no activity": 1],
        "an automatic lock undone within seconds counts as locked while you were here"
    )

    monitor.lockNow()
    tests.expect(runMainLoop(until: { monitor.state == .locked }), "Lock Now locks and is confirmed")
    session.state = .unlocked
    tests.expect(
        runMainLoop(until: { monitor.state == .active }) && settings.quickUnlocksToday() == ["no activity": 1],
        "undoing Lock Now is not counted, since you chose that lock"
    )
    monitor.stop()
    try? FileManager.default.removeItem(at: logURL)
}

// Codex Computer Use works on a locked Mac by unlocking it behind a full-screen cover, and unlocks it again
// within two seconds of any lock. On December 3, 2026 that turned into a lock every minute or two, each undone
// at once and each counted as you coming back.
do {
    let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("LockAnywayTest-\(UUID().uuidString).log")
    let settings = AppSettings(defaults: makeDefaults())
    let idle = FakeIdle()
    let session = FakeSession()
    let lock = FakeLock(session: session)
    let cover = FakeCover()
    let monitor = IdleMonitor(
        settings: settings,
        idleReader: idle,
        lockService: lock,
        overlay: CountdownOverlayController(),
        logger: IdleLockLogger(logURL: logURL),
        sessionLockReader: session,
        computerUseCover: cover
    )
    idle.idle = 10_000
    cover.covering = true
    monitor.start()
    tests.expect(
        runMainLoop(until: { monitor.state == .computerUse }) && lock.requests == 0,
        "while Codex's cover is up, a Mac idle far past the delay waits instead of locking"
    )
    cover.covering = false
    tests.expect(runMainLoop(until: { monitor.state == .locked }) && lock.requests == 1, "once the cover is gone, the idle Mac locks")
    cover.covering = true
    idle.idle = 0
    session.state = .unlocked
    tests.expect(
        runMainLoop(until: { monitor.state == .active }) && settings.quickUnlocksToday().isEmpty,
        "Codex unlocking behind its cover right after an automatic lock is not counted as you coming back"
    )
    monitor.stop()
    try? FileManager.default.removeItem(at: logURL)
}

do {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent("LockAnyway.log")
    FileManager.default.createFile(atPath: url.path, contents: Data(count: Int(IdleLockLogger.maxBytes)))
    let logger = IdleLockLogger(logURL: url)
    logger.log("after the cap")
    let deadline = Date().addingTimeInterval(2)
    while Date() < deadline, !logger.readTail().contains("after the cap") {
        usleep(20_000)
    }
    let backupSize = (try? FileManager.default.attributesOfItem(atPath: url.path + ".1")[.size] as? UInt64) ?? 0
    tests.expect(
        backupSize == IdleLockLogger.maxBytes && logger.readTail().hasSuffix("after the cap\n"),
        "a full log moves to LockAnyway.log.1 and the next line starts a fresh log"
    )
    try? FileManager.default.removeItem(at: dir)
}

// Version 1.6.0 froze for good when IOBluetooth reported a connection on its own queue: the reader refreshed
// right there, changed SwiftUI state off the main thread, and the two threads waited on each other. A connect
// notification from any queue must now refresh on the main thread.
MainActor.assumeIsolated {
    let reader = PairedAccessoryReader(pairedDevices: { [] })
    var refreshedOnMainThread: Bool?
    reader.onChange = {
        refreshedOnMainThread = Thread.isMainThread
    }
    DispatchQueue.global().async {
        reader.connectionsChanged()
    }
    let deadline = Date().addingTimeInterval(2)
    while refreshedOnMainThread == nil, Date() < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    tests.expect(refreshedOnMainThread == true, "a Bluetooth connect notification from another queue refreshes paired devices on the main thread within 2 seconds")
}

if ProcessInfo.processInfo.environment["IDLELOCK_SELFTEST_BLUETOOTH"] == "1" {
    MainActor.assumeIsolated {
    let reader = PairedAccessoryReader()
    reader.refresh()
    tests.expect(reader.hasRead, "paired accessory reader reads IOBluetooth")
    print("Paired accessories: \(reader.accessories.map { "\($0.name)=\($0.isConnected ? "connected" : "not connected")" }.joined(separator: ", "))")

    let tracker = BLEProximityTracker()
    tracker.start()
    let stateDeadline = Date().addingTimeInterval(5)
    while tracker.radioState == .starting, Date() < stateDeadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }
    tests.expect(tracker.radioState != .starting, "the Bluetooth radio reports its state")
    print("Bluetooth radio: \(tracker.radioState)")

    tracker.beginPicker()
    let scanEnd = Date().addingTimeInterval(10)
    while Date() < scanEnd {
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    }
    print("Nearby: \(tracker.nearby.prefix(8).map { "\($0.displayName) [\($0.detail)]" }.joined(separator: ", "))")
    tracker.stop()
    }
}

if tests.failures > 0 {
    print("\(tests.failures) of \(tests.checks) checks failed")
    exit(1)
}

print("All \(tests.checks) IdleLock self-test checks passed")
