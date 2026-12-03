import Combine
import Foundation

public final class AppSettings: ObservableObject {
    private enum Key {
        static let lockDelaySeconds = "lockDelaySeconds"
        static let countdownSeconds = "countdownSeconds"
        static let pausedUntil = "pausedUntil"
        static let pausedIndefinitely = "pausedIndefinitely"
        static let startAtLogin = "startAtLogin"
        static let soundEnabled = "soundEnabled"
        static let customDelaySeconds = "customDelaySeconds"
        static let batteryAlertsEnabled = "batteryAlertsEnabled"
        static let awayModeEnabled = "awayModeEnabled"
        static let awayLockDelaySeconds = "awayLockDelaySeconds"
        static let awayCountdownSeconds = "awayCountdownSeconds"
        static let awayDeviceRule = "awayDeviceRule"
        static let trustedDevices = "trustedDevices"
        static let trustedNetworks = "trustedNetworks"
        static let quickUnlockDay = "quickUnlockDay"
        static let quickUnlockReasons = "quickUnlockReasons"
    }

    private let defaults: UserDefaults
    /// Set when stored trusted devices or networks could not all be read. The stored data then stays
    /// untouched until the user edits the list, so a newer app version's entries survive a downgrade.
    private var preservesStoredDevices = false
    private var preservesStoredNetworks = false

    @Published public private(set) var lockDelaySeconds: TimeInterval
    @Published public private(set) var countdownSeconds: TimeInterval
    @Published public private(set) var pausedUntil: Date?
    @Published public private(set) var pausedIndefinitely: Bool
    @Published public private(set) var startAtLogin: Bool
    @Published public private(set) var soundEnabled: Bool
    @Published public private(set) var customDelaySeconds: TimeInterval
    @Published public private(set) var batteryAlertsEnabled: Bool
    @Published public private(set) var awayModeEnabled: Bool
    @Published public private(set) var awayLockDelaySeconds: TimeInterval
    @Published public private(set) var awayCountdownSeconds: TimeInterval
    @Published public private(set) var awayDeviceRule: AwayDeviceRule
    @Published public private(set) var trustedDevices: [TrustedDevice]
    @Published public private(set) var trustedNetworks: [TrustedNetwork]
    /// Automatic locks you undid within seconds, by reason, on `quickUnlockDay`.
    private var quickUnlockReasons: [String: Int] = [:]
    private var quickUnlockDay: Date?

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let storedDelay = defaults.object(forKey: Key.lockDelaySeconds) as? TimeInterval
        let delay = SettingsValidator.sanitizeDelay(storedDelay ?? IdleLockDefaults.defaultDelaySeconds)
        self.lockDelaySeconds = delay

        let storedCountdown = defaults.object(forKey: Key.countdownSeconds) as? TimeInterval
        self.countdownSeconds = SettingsValidator.sanitizeCountdown(
            storedCountdown ?? IdleLockDefaults.defaultCountdownSeconds,
            delaySeconds: delay
        )

        if let timestamp = defaults.object(forKey: Key.pausedUntil) as? TimeInterval, timestamp > 0 {
            self.pausedUntil = Date(timeIntervalSince1970: timestamp)
        } else {
            self.pausedUntil = nil
        }

        self.pausedIndefinitely = defaults.bool(forKey: Key.pausedIndefinitely)

        if defaults.object(forKey: Key.startAtLogin) == nil {
            self.startAtLogin = true
        } else {
            self.startAtLogin = defaults.bool(forKey: Key.startAtLogin)
        }

        if defaults.object(forKey: Key.soundEnabled) == nil {
            self.soundEnabled = false
        } else {
            self.soundEnabled = defaults.bool(forKey: Key.soundEnabled)
        }

        let storedCustom = defaults.object(forKey: Key.customDelaySeconds) as? TimeInterval
        self.customDelaySeconds = SettingsValidator.sanitizeDelay(storedCustom ?? delay)

        if defaults.object(forKey: Key.batteryAlertsEnabled) == nil {
            self.batteryAlertsEnabled = true
        } else {
            self.batteryAlertsEnabled = defaults.bool(forKey: Key.batteryAlertsEnabled)
        }

        self.awayModeEnabled = defaults.bool(forKey: Key.awayModeEnabled)
        let storedAwayDelay = defaults.object(forKey: Key.awayLockDelaySeconds) as? TimeInterval
        self.awayLockDelaySeconds = SettingsValidator.sanitizeAwayDelay(storedAwayDelay ?? AwayDefaults.defaultDelaySeconds)
        let storedAwayCountdown = defaults.object(forKey: Key.awayCountdownSeconds) as? TimeInterval
        self.awayCountdownSeconds = SettingsValidator.sanitizeAwayCountdown(storedAwayCountdown ?? AwayDefaults.defaultCountdownSeconds)
        self.awayDeviceRule = (defaults.string(forKey: Key.awayDeviceRule)).flatMap(AwayDeviceRule.init(rawValue:)) ?? .all
        let storedDevices = Self.decodeList(TrustedDevice.self, from: defaults.data(forKey: Key.trustedDevices))
        self.trustedDevices = Self.sanitizedDevices(storedDevices.values)
        let storedNetworks = Self.decodeList(TrustedNetwork.self, from: defaults.data(forKey: Key.trustedNetworks))
        self.trustedNetworks = Self.sanitizedNetworks(storedNetworks.values)
        self.preservesStoredDevices = !storedDevices.isComplete
        self.preservesStoredNetworks = !storedNetworks.isComplete
        self.quickUnlockDay = (defaults.object(forKey: Key.quickUnlockDay) as? TimeInterval).map(Date.init(timeIntervalSince1970:))
        self.quickUnlockReasons = defaults.dictionary(forKey: Key.quickUnlockReasons) as? [String: Int] ?? [:]
        persistAll()
    }

    public var isPaused: Bool {
        if pausedIndefinitely {
            return true
        }
        guard let pausedUntil else {
            return false
        }
        return pausedUntil > Date()
    }

    public var pauseDescription: String? {
        if pausedIndefinitely {
            return "Paused until resumed"
        }
        if let pausedUntil, pausedUntil > Date() {
            return DurationFormatter.pauseLabel(until: pausedUntil)
        }
        return nil
    }

    /// The away delay never exceeds the normal delay.
    public var effectiveAwayDelaySeconds: TimeInterval {
        AwaySchedule.effectiveDelay(awayDelay: awayLockDelaySeconds, normalDelay: lockDelaySeconds)
    }

    /// The away countdown always ends before the away delay.
    public var effectiveAwayCountdownSeconds: TimeInterval {
        AwaySchedule.effectiveCountdown(awayCountdown: awayCountdownSeconds, awayDelay: awayLockDelaySeconds, normalDelay: lockDelaySeconds)
    }

    public func setLockDelaySeconds(_ seconds: TimeInterval) {
        let sanitized = SettingsValidator.sanitizeDelay(seconds)
        lockDelaySeconds = sanitized
        countdownSeconds = SettingsValidator.sanitizeCountdown(countdownSeconds, delaySeconds: sanitized)
        if !IdleLockDefaults.delayPresetSeconds.contains(sanitized) {
            customDelaySeconds = sanitized
        }
        persistAll()
    }

    public func setCountdownSeconds(_ seconds: TimeInterval) {
        countdownSeconds = SettingsValidator.sanitizeCountdown(seconds, delaySeconds: lockDelaySeconds)
        persistAll()
    }

    public func setCustomDelaySeconds(_ seconds: TimeInterval) {
        customDelaySeconds = SettingsValidator.sanitizeDelay(seconds)
        setLockDelaySeconds(customDelaySeconds)
    }

    public func setStartAtLogin(_ enabled: Bool) {
        startAtLogin = enabled
        persistAll()
    }

    public func setSoundEnabled(_ enabled: Bool) {
        soundEnabled = enabled
        persistAll()
    }

    public func setBatteryAlertsEnabled(_ enabled: Bool) {
        batteryAlertsEnabled = enabled
        persistAll()
    }

    public func setAwayModeEnabled(_ enabled: Bool) {
        awayModeEnabled = enabled
        persistAll()
    }

    public func setAwayLockDelaySeconds(_ seconds: TimeInterval) {
        awayLockDelaySeconds = SettingsValidator.sanitizeAwayDelay(seconds)
        persistAll()
    }

    public func setAwayCountdownSeconds(_ seconds: TimeInterval) {
        awayCountdownSeconds = SettingsValidator.sanitizeAwayCountdown(seconds)
        persistAll()
    }

    public func setAwayDeviceRule(_ rule: AwayDeviceRule) {
        awayDeviceRule = rule
        persistAll()
    }

    public func setTrustedDevices(_ devices: [TrustedDevice]) {
        trustedDevices = Self.sanitizedDevices(devices)
        preservesStoredDevices = false
        persistAll()
    }

    public func setTrustedNetworks(_ networks: [TrustedNetwork]) {
        trustedNetworks = Self.sanitizedNetworks(networks)
        preservesStoredNetworks = false
        persistAll()
    }

    public func pause(for seconds: TimeInterval) {
        pausedIndefinitely = false
        pausedUntil = Date().addingTimeInterval(max(1, seconds))
        persistAll()
    }

    public func pauseUntilResumed() {
        pausedIndefinitely = true
        pausedUntil = nil
        persistAll()
    }

    public func resume() {
        pausedIndefinitely = false
        pausedUntil = nil
        persistAll()
    }

    public func clearExpiredPause(now: Date = Date()) {
        if let pausedUntil, pausedUntil <= now {
            self.pausedUntil = nil
            persistAll()
        }
    }

    /// Automatic locks undone within seconds today, by reason: a sign you were still at the Mac.
    public func quickUnlocksToday(now: Date = Date()) -> [String: Int] {
        guard let quickUnlockDay, Calendar.current.isDate(quickUnlockDay, inSameDayAs: now) else {
            return [:]
        }
        return quickUnlockReasons
    }

    public func recordQuickUnlock(reason: String, now: Date = Date()) {
        var reasons = quickUnlocksToday(now: now)
        reasons[reason, default: 0] += 1
        quickUnlockReasons = reasons
        quickUnlockDay = now
        persistAll()
    }

    private func persistAll() {
        defaults.set(lockDelaySeconds, forKey: Key.lockDelaySeconds)
        defaults.set(countdownSeconds, forKey: Key.countdownSeconds)
        defaults.set(pausedIndefinitely, forKey: Key.pausedIndefinitely)
        defaults.set(startAtLogin, forKey: Key.startAtLogin)
        defaults.set(soundEnabled, forKey: Key.soundEnabled)
        defaults.set(customDelaySeconds, forKey: Key.customDelaySeconds)
        defaults.set(batteryAlertsEnabled, forKey: Key.batteryAlertsEnabled)
        defaults.set(awayModeEnabled, forKey: Key.awayModeEnabled)
        defaults.set(awayLockDelaySeconds, forKey: Key.awayLockDelaySeconds)
        defaults.set(awayCountdownSeconds, forKey: Key.awayCountdownSeconds)
        defaults.set(awayDeviceRule.rawValue, forKey: Key.awayDeviceRule)
        defaults.set(quickUnlockDay?.timeIntervalSince1970, forKey: Key.quickUnlockDay)
        defaults.set(quickUnlockReasons, forKey: Key.quickUnlockReasons)
        if !preservesStoredDevices, let data = try? JSONEncoder().encode(trustedDevices) {
            defaults.set(data, forKey: Key.trustedDevices)
        }
        if !preservesStoredNetworks, let data = try? JSONEncoder().encode(trustedNetworks) {
            defaults.set(data, forKey: Key.trustedNetworks)
        }
        if let pausedUntil {
            defaults.set(pausedUntil.timeIntervalSince1970, forKey: Key.pausedUntil)
        } else {
            defaults.removeObject(forKey: Key.pausedUntil)
        }
    }

    private struct LossyElement<Value: Decodable>: Decodable {
        let value: Value?

        init(from decoder: Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    /// Reads each entry on its own, so one unreadable entry does not lose the rest.
    private static func decodeList<Value: Decodable>(_ type: Value.Type, from data: Data?) -> (values: [Value], isComplete: Bool) {
        guard let data else {
            return ([], true)
        }
        guard let elements = try? JSONDecoder().decode([LossyElement<Value>].self, from: data) else {
            return ([], false)
        }
        let values = elements.compactMap(\.value)
        return (values, values.count == elements.count)
    }

    private static func sanitizedDevices(_ devices: [TrustedDevice]) -> [TrustedDevice] {
        var seen = Set<String>()
        return devices.compactMap { device in
            var device = device
            switch device.kind {
            case .accessory:
                device.id = device.id.lowercased()
                device.trackerType = nil
            case .ble:
                guard let identifier = UUID(uuidString: device.id) else {
                    return nil
                }
                device.id = identifier.uuidString
                device.trackerType = nil
            case .tracker:
                guard device.trackerType != nil,
                      device.id.hasPrefix(TrustedDevice.trackerIDPrefix),
                      let identifier = UUID(uuidString: String(device.id.dropFirst(TrustedDevice.trackerIDPrefix.count)))
                else {
                    return nil
                }
                device.id = TrustedDevice.trackerIDPrefix + identifier.uuidString
                device.model = nil
            }
            device.name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            device.rangeThreshold = BLERange.clamped(device.rangeThreshold)
            guard !device.id.isEmpty, !device.name.isEmpty, seen.insert(device.id).inserted else {
                return nil
            }
            return device
        }
    }

    private static func sanitizedNetworks(_ networks: [TrustedNetwork]) -> [TrustedNetwork] {
        var seen = Set<String>()
        return networks.compactMap { network in
            guard let mac = MACAddress.normalize(network.gatewayMAC), seen.insert(mac).inserted else {
                return nil
            }
            let label = network.label.trimmingCharacters(in: .whitespacesAndNewlines)
            return TrustedNetwork(gatewayMAC: mac, label: label.isEmpty ? "Trusted network" : label)
        }
    }
}
