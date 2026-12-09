import Foundation

/// What a reader can say about one away signal right now.
public enum PresenceObservation: Equatable {
    case present
    case missing
    /// Lock Anyway cannot tell, for example because Bluetooth is off or access was denied.
    case unknown
}

public enum AwaySignalState: Equatable {
    case present
    /// Missing, but still inside the grace period or a settle window.
    case missing(since: Date)
    case away(since: Date)
    case unknown

    public var isAway: Bool {
        if case .away = self {
            return true
        }
        return false
    }

    public var isPresent: Bool {
        self == .present
    }
}

/// Turns raw observations for one signal into a debounced state. A signal becomes away only after it
/// has been missing for the whole grace period and no settle window is active. Unknown never becomes away.
public struct PresenceTracker: Equatable {
    public private(set) var state: AwaySignalState = .unknown
    private var missingSince: Date?

    public init() {}

    @discardableResult
    public mutating func update(
        _ observation: PresenceObservation,
        now: Date,
        settleUntil: Date? = nil,
        grace: TimeInterval = AwayDefaults.graceSeconds
    ) -> AwaySignalState {
        switch observation {
        case .present:
            missingSince = nil
            state = .present
        case .unknown:
            missingSince = nil
            state = .unknown
        case .missing:
            let since = missingSince ?? now
            missingSince = since
            let settling = settleUntil.map { now < $0 } ?? false
            if !settling, now.timeIntervalSince(since) >= grace {
                state = .away(since: since)
            } else {
                state = .missing(since: since)
            }
        }
        return state
    }
}

/// How a BLE device was last seen.
public enum BLESighting: Equatable {
    case connected(rssi: Int?)
    case advertising(rssi: Int)
    case notSeen

    public var rssi: Int? {
        switch self {
        case .connected(let rssi):
            return rssi
        case .advertising(let rssi):
            return rssi
        case .notSeen:
            return nil
        }
    }
}

public enum BLEProximity {
    /// A device stays in range down to the threshold, but must reach threshold + hysteresis to come back
    /// into range, so a signal hovering at the threshold does not flap.
    public static func isInRange(
        _ sighting: BLESighting,
        threshold: Int,
        wasInRange: Bool,
        hysteresis: Int = AwayDefaults.rangeHysteresis
    ) -> Bool {
        switch sighting {
        case .notSeen:
            return false
        case .connected(nil):
            return wasInRange
        case .connected(let rssi?), .advertising(let rssi):
            return rssi >= (wasInRange ? threshold : threshold + hysteresis)
        }
    }

    /// Median of recent readings, which ignores single spikes better than an average.
    public static func smoothed(_ samples: [Int]) -> Int? {
        guard !samples.isEmpty else {
            return nil
        }
        let sorted = samples.sorted()
        return sorted[sorted.count / 2]
    }
}

/// One IPv4 router seen on an Ethernet or Wi-Fi interface.
public struct GatewayObservation: Equatable {
    public var interfaceName: String
    public var routerAddress: String
    /// The router's hardware address, or nil while macOS has not resolved it.
    public var hardwareAddress: String?

    public init(interfaceName: String, routerAddress: String, hardwareAddress: String?) {
        self.interfaceName = interfaceName
        self.routerAddress = routerAddress
        self.hardwareAddress = hardwareAddress
    }
}

public enum NetworkPresence {
    public static func observation(gateways: [GatewayObservation], trustedMACs: Set<String>) -> PresenceObservation {
        if gateways.contains(where: { $0.hardwareAddress.map(trustedMACs.contains) ?? false }) {
            return .present
        }
        if gateways.contains(where: { $0.hardwareAddress == nil }) {
            return .unknown
        }
        return .missing
    }
}

public struct DeviceSignal: Equatable {
    public enum Absence: Equatable {
        case unheard
        case weakSignal(Int)
    }

    public var device: TrustedDevice
    public var state: AwaySignalState
    /// Why the device reads as missing, such as "T24 out of range". Nil uses the device's usual reason.
    public var reason: String?
    public var absence: Absence?

    public init(device: TrustedDevice, state: AwaySignalState, reason: String? = nil, absence: Absence? = nil) {
        self.device = device
        self.state = state
        self.reason = reason
        self.absence = absence
    }
}

public struct AwayEvaluation: Equatable {
    public var isAway: Bool
    public var reasons: [String]
    /// SF Symbol for the first reason: the missing device, several devices, or a network.
    public var symbol: String?
    /// The device named in the alert, when the device rule is met by a single missing device.
    public var triggeringDevice: DeviceSignal?

    public init(isAway: Bool, reasons: [String], symbol: String? = nil, triggeringDevice: DeviceSignal? = nil) {
        self.isAway = isAway
        self.reasons = reasons
        self.symbol = symbol
        self.triggeringDevice = triggeringDevice
    }
}

public enum AwayPolicy {
    public static let multipleDevicesReason = "No trusted device nearby"
    public static let networkReason = "Not on a trusted Wi-Fi network"
    static let multipleDevicesSymbol = "antenna.radiowaves.left.and.right.slash"
    static let networkSymbol = "wifi.slash"

    /// The device group is away when every trusted device is away, or, with the any rule, when one is. The
    /// network group is away when this Mac is not on any trusted network. Either group being away turns on
    /// away mode.
    public static func evaluate(devices: [DeviceSignal], network: AwaySignalState?, rule: AwayDeviceRule = .all) -> AwayEvaluation {
        var reasons: [String] = []
        var symbol: String?
        let gone = devices.filter { $0.state.isAway }
        let groupAway: Bool
        switch rule {
        case .all:
            groupAway = !devices.isEmpty && gone.count == devices.count
        case .any:
            groupAway = !gone.isEmpty
        }
        let triggeringDevice = groupAway && gone.count == 1 ? gone.first : nil
        if let triggeringDevice {
            reasons.append(triggeringDevice.reason ?? triggeringDevice.device.awayReason)
            symbol = triggeringDevice.device.symbol
        } else if groupAway {
            reasons.append(multipleDevicesReason)
            symbol = multipleDevicesSymbol
        }
        if network?.isAway == true {
            reasons.append(networkReason)
            symbol = symbol ?? networkSymbol
        }
        return AwayEvaluation(isAway: !reasons.isEmpty, reasons: reasons, symbol: symbol, triggeringDevice: triggeringDevice)
    }
}

/// How many trusted devices must be gone before away mode starts.
public enum AwayDeviceRule: String, CaseIterable, Identifiable {
    /// Away mode starts only when every trusted device is gone; one nearby keeps the normal delay.
    case all
    /// Away mode starts as soon as any one trusted device is gone.
    case any

    public var id: String {
        rawValue
    }

    public var title: String {
        switch self {
        case .all:
            return "All are gone"
        case .any:
            return "Any one is gone"
        }
    }
}

/// Why away mode stopped shortening the delay while a trusted device or network still reads as gone.
public enum AwaySuspension: Equatable {
    /// Three away countdowns were canceled with the keyboard or mouse within 10 minutes.
    case canceledCountdowns
    /// Someone unlocked this Mac while away mode was on, so the missing device is not a sign of absence.
    case unlocked(reason: String)
    /// The user chose Pause Away Mode. It holds until this Mac next locks, since a flickering signal would end it in minutes.
    case paused(reason: String)

    /// "the Mac sits idle for 1 min", which lapses a pause Lock Anyway started on its own.
    public static let idleLapse = "the Mac sits idle for \(DurationFormatter.menuDelayLabel(AwayDefaults.pauseLapsesAfterIdleSeconds))"
}

/// Stops away mode from nagging someone who is at the Mac while a trusted device reads as gone.
public struct AwayNagGuard: Equatable {
    public private(set) var cancelTimes: [Date] = []
    public private(set) var suspension: AwaySuspension?

    public init() {}

    public var isSuspended: Bool {
        suspension != nil
    }

    /// Records an away countdown canceled by keyboard or mouse activity. Returns true when this cancel suspends away mode.
    @discardableResult
    public mutating func recordCanceledCountdown(
        at now: Date,
        limit: Int = AwayDefaults.nagCancelLimit,
        window: TimeInterval = AwayDefaults.nagWindowSeconds
    ) -> Bool {
        cancelTimes = cancelTimes.filter { now.timeIntervalSince($0) < window } + [now]
        guard !isSuspended, cancelTimes.count >= limit else {
            return false
        }
        suspension = .canceledCountdowns
        return true
    }

    /// Suspends away mode for another reason. Returns true when the suspension changed: away mode was not
    /// suspended, or Pause Away Mode replaced a pause Lock Anyway started on its own.
    @discardableResult
    public mutating func suspend(_ cause: AwaySuspension) -> Bool {
        switch (suspension, cause) {
        case (nil, _), (.unlocked?, .paused), (.canceledCountdowns?, .paused):
            suspension = cause
            return true
        default:
            return false
        }
    }

    /// Whether the suspension applies at this keyboard and mouse idle time. Pause Away Mode always does. A pause
    /// Lock Anyway started on its own assumes you are at the Mac, so it lapses once the Mac sits idle and applies
    /// again when you use it.
    public func holds(idleSeconds: TimeInterval?) -> Bool {
        switch suspension {
        case nil:
            return false
        case .paused:
            return true
        case .unlocked, .canceledCountdowns:
            return (idleSeconds ?? 0) < AwayDefaults.pauseLapsesAfterIdleSeconds
        }
    }

    /// A signal came back, so the readings are trustworthy again. A user pause keeps going until the next lock.
    public mutating func signalBecamePresent() {
        cancelTimes.removeAll()
        if case .paused = suspension {
            return
        }
        suspension = nil
    }

    /// This Mac locked. Ends a user pause; returns true when one was ended.
    @discardableResult
    public mutating func macLocked() -> Bool {
        guard case .paused = suspension else {
            return false
        }
        suspension = nil
        return true
    }
}

public struct LockSchedule: Equatable {
    public var delaySeconds: TimeInterval
    public var countdownSeconds: TimeInterval
    public var awayReason: String?

    public init(delaySeconds: TimeInterval, countdownSeconds: TimeInterval, awayReason: String? = nil) {
        self.delaySeconds = delaySeconds
        self.countdownSeconds = countdownSeconds
        self.awayReason = awayReason
    }
}

/// What a running countdown should do when away mode changes.
public enum CountdownAdjustment: Equatable {
    case unchanged
    case shorten(remaining: TimeInterval)
    case continueNormally(remaining: TimeInterval)
    case cancel
}

public enum AwaySchedule {
    public static func effectiveDelay(awayDelay: TimeInterval, normalDelay: TimeInterval) -> TimeInterval {
        min(awayDelay, normalDelay)
    }

    public static func effectiveCountdown(awayCountdown: TimeInterval, awayDelay: TimeInterval, normalDelay: TimeInterval) -> TimeInterval {
        SettingsValidator.sanitizeCountdown(awayCountdown, delaySeconds: effectiveDelay(awayDelay: awayDelay, normalDelay: normalDelay))
    }

    /// The delay and countdown for the current idle cycle. When away mode starts at idle time i0, the cycle
    /// locks no sooner than i0 + countdown, so a full away countdown always shows first. Away mode never
    /// makes the Mac lock later than the normal schedule would.
    public static func schedule(
        normalDelay: TimeInterval,
        normalCountdown: TimeInterval,
        awayDelay: TimeInterval,
        awayCountdown: TimeInterval,
        awayReason: String?,
        awayStartIdle: TimeInterval?
    ) -> LockSchedule {
        guard let awayReason else {
            return LockSchedule(delaySeconds: normalDelay, countdownSeconds: normalCountdown)
        }

        let delay = effectiveDelay(awayDelay: awayDelay, normalDelay: normalDelay)
        let countdown = SettingsValidator.sanitizeCountdown(awayCountdown, delaySeconds: delay)
        let floor = (awayStartIdle ?? 0) + countdown
        return LockSchedule(
            delaySeconds: min(normalDelay, max(delay, floor)),
            countdownSeconds: countdown,
            awayReason: awayReason
        )
    }

    /// Idle time when away mode began in the current idle cycle. Keyboard or mouse activity starts a new cycle.
    public static func updatedStartIdle(previous: TimeInterval?, idle: TimeInterval, isAway: Bool) -> TimeInterval? {
        guard isAway else {
            return nil
        }
        guard let previous, idle + 0.75 >= previous else {
            return idle
        }
        return previous
    }

    /// When away mode starts during a countdown, the countdown may only get shorter.
    public static func shortenedRemaining(current: TimeInterval, awayRemaining: TimeInterval) -> TimeInterval {
        max(0, min(current, awayRemaining))
    }

    /// A trusted device or network coming back cancels an away countdown, even if away mode stays on for
    /// another reason. Leaving shortens a running countdown to the away schedule but never lengthens it.
    /// Away mode ending for another reason cancels an away countdown, unless the normal schedule would also
    /// be counting down at this idle time.
    public static func countdownAdjustment(
        isAway: Bool,
        countdownWasAway: Bool,
        cameBack: Bool,
        remaining: TimeInterval,
        idle: TimeInterval,
        schedule: LockSchedule,
        normalDelay: TimeInterval,
        normalCountdown: TimeInterval
    ) -> CountdownAdjustment {
        if countdownWasAway, cameBack {
            return .cancel
        }
        if isAway {
            let shortened = shortenedRemaining(current: remaining, awayRemaining: max(0, schedule.delaySeconds - idle))
            if CountdownClock.displaySeconds(remaining: shortened) < CountdownClock.displaySeconds(remaining: remaining) {
                return .shorten(remaining: shortened)
            }
            return .unchanged
        }

        guard countdownWasAway else {
            return .unchanged
        }
        switch IdleStateMachine.decision(
            idleSeconds: idle,
            delaySeconds: normalDelay,
            countdownSeconds: normalCountdown,
            pausedIndefinitely: false,
            pausedUntil: nil
        ) {
        case .countdown(let normalRemaining):
            return .continueNormally(remaining: normalRemaining)
        case .lockNow:
            return .unchanged
        case .active, .paused:
            return .cancel
        }
    }
}

public enum SleepDetector {
    /// System uptime stops while the Mac sleeps but keeps running when App Nap delays timers, so a large
    /// gap between wall-clock time and uptime means the Mac slept.
    public static func didSleep(wallClockElapsed: TimeInterval, uptimeElapsed: TimeInterval) -> Bool {
        wallClockElapsed - uptimeElapsed > 10
    }
}
