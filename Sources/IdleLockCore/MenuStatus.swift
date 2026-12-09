import Foundation

/// The top of the menu bar menu: what Lock Anyway is doing in a few words, and the delay that applies right now.
public struct MenuStatus: Equatable {
    public enum Tone: Equatable {
        /// Watching for inactivity with away mode off.
        case on
        /// A trusted device or network is here, so the normal delay applies.
        case here
        /// Away mode shortened the delay.
        case away
        /// Away mode paused itself or is still looking, or locking needs a fix.
        case attention
        /// Locking is paused, or this Mac is locked.
        case idle
        /// A countdown is running or this Mac is locking.
        case locking
    }

    public var tone: Tone
    public var symbol: String
    public var title: String
    public var detail: String

    /// `nearby` is true while a trusted device is nearby or this Mac is on a trusted network. `awayDelay` is the
    /// delay that applies while away, already limited by the normal delay.
    public init(
        state: IdleLockRunState,
        away: AwayStatus,
        nearby: Bool,
        normalDelay: TimeInterval,
        awayDelay: TimeInterval,
        pausedUntil: Date?,
        now: Date = Date()
    ) {
        let normal = "Locks after \(DurationFormatter.menuDelayLabel(normalDelay)) of inactivity"
        switch state {
        case .countdown(let seconds):
            tone = .locking
            symbol = "timer"
            title = "Locking in \(seconds) sec"
            detail = "Move the mouse or press a key to stay unlocked"
        case .locking:
            tone = .locking
            symbol = "lock.fill"
            title = "Locking\u{2026}"
            detail = "Waiting for macOS to confirm the lock"
        case .locked:
            tone = .idle
            symbol = "lock.fill"
            title = "Locked"
            detail = "This Mac is locked"
        case .computerUse:
            tone = .idle
            symbol = "cursorarrow.rays"
            title = "Codex is using this Mac"
            detail = "Codex unlocked it behind a cover. Locking resumes when Codex is done"
        case .disabled(let reason):
            tone = .attention
            symbol = "exclamationmark.triangle.fill"
            if reason.localizedCaseInsensitiveContains("accessibility") {
                title = "Needs Accessibility permission"
                detail = "Lock Anyway can\u{2019}t lock this Mac until you allow it"
            } else {
                title = "Can\u{2019}t lock this Mac"
                detail = reason
            }
        case .paused:
            tone = .idle
            symbol = "pause.fill"
            title = "Paused"
            if let pausedUntil, pausedUntil > now {
                detail = "Locking resumes in \(DurationFormatter.pauseDurationLabel(pausedUntil.timeIntervalSince(now)))"
            } else {
                detail = "Won\u{2019}t lock until you resume"
            }
        case .active:
            if !away.isEnabled || !away.hasSignals {
                tone = .on
                symbol = "lock.fill"
                title = "On"
                detail = normal
            } else if away.isAway {
                tone = .away
                symbol = "figure.walk.departure"
                title = "You\u{2019}re away"
                detail = "Locks after \(DurationFormatter.menuDelayLabel(awayDelay)) of inactivity"
            } else if away.isSuspended {
                tone = .attention
                symbol = "pause.fill"
                title = "Away mode paused"
                detail = normal
            } else if nearby {
                tone = .here
                symbol = "person.fill.checkmark"
                title = "You\u{2019}re here"
                detail = normal
            } else {
                tone = .attention
                symbol = "antenna.radiowaves.left.and.right"
                title = "Looking for your devices"
                detail = normal
            }
        }
    }
}

/// Away mode's rule and state in one short line for the menu, such as "Locks after 15 sec of inactivity once both
/// are gone".
public enum AwayMenuCaption {
    public static func text(
        status: AwayStatus,
        devices: [String],
        networks: [String],
        rule: AwayDeviceRule,
        normalDelay: TimeInterval,
        awayDelay: TimeInterval
    ) -> String {
        let away = DurationFormatter.menuDelayLabel(awayDelay)
        guard status.hasSignals, let condition = condition(devices: devices, networks: networks, rule: rule) else {
            return awayDelay < normalDelay
                ? "Lock after \(away) instead of \(DurationFormatter.menuDelayLabel(normalDelay)) when a device you carry is gone"
                : "Lock sooner when a device you carry is gone"
        }
        guard status.isEnabled else {
            return "Off. Turn it on to lock after \(away) of inactivity \(condition)"
        }
        switch status.suspension {
        case .paused?:
            return "Paused until this Mac next locks"
        case .unlocked?:
            return "Paused because you unlocked this Mac. It resumes when a trusted device or network is back or \(AwaySuspension.idleLapse)"
        case .canceledCountdowns?:
            return "Paused after 3 canceled countdowns. It resumes when a trusted device or network is back or \(AwaySuspension.idleLapse)"
        case nil:
            return "Locks after \(away) of inactivity \(condition)"
        }
    }

    /// "once SmartTag is gone", "once both are gone", or "once any one is gone or this Mac leaves Home".
    public static func condition(devices: [String], networks: [String], rule: AwayDeviceRule) -> String? {
        var parts: [String] = []
        switch devices.count {
        case 0:
            break
        case 1:
            parts.append("once \(devices[0]) is gone")
        default:
            if rule == .any {
                parts.append("once any one is gone")
            } else {
                parts.append(devices.count == 2 ? "once both are gone" : "once all \(devices.count) are gone")
            }
        }
        if !networks.isEmpty {
            let place = networks.count == 1 ? networks[0] : "your trusted networks"
            parts.append(devices.isEmpty ? "once this Mac leaves \(place)" : "or this Mac leaves \(place)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}
