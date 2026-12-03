import Foundation

public struct AwayState: Equatable {
    public var isAway: Bool
    public var reason: String?
    /// SF Symbol for what is missing, such as "airtag" or "wifi.slash".
    public var symbol: String?

    public init(isAway: Bool, reason: String?, symbol: String? = nil) {
        self.isAway = isAway
        self.reason = reason
        self.symbol = symbol
    }

    public static let notAway = AwayState(isAway: false, reason: nil)
}

public enum AwayClearCause: Equatable {
    case device
    case network
    case disabled
    case paused
    case other
}

public struct AwayChange: Equatable {
    public var previous: AwayState
    public var current: AwayState
    public var clearedBy: AwayClearCause?
    /// A trusted device (.device) or network (.network) that counted as gone is back, even if away mode
    /// stays on for another reason.
    public var cameBack: AwayClearCause?

    public init(previous: AwayState, current: AwayState, clearedBy: AwayClearCause?, cameBack: AwayClearCause? = nil) {
        self.previous = previous
        self.current = current
        self.clearedBy = clearedBy
        self.cameBack = cameBack
    }
}

/// What the idle monitor needs from away mode.
public protocol AwayScheduleSource: AnyObject {
    var awayState: AwayState { get }
    func recordAwayCountdownCanceledByActivity()
    /// This Mac was unlocked. If away mode is on, the person is here without their trusted device.
    func recordUnlock()
    /// This Mac locked, which ends a Pause Away Mode.
    func recordLock()
    /// Uses the normal delay until this Mac next locks.
    func pauseUntilLocked()
}

public struct AwayStatus: Equatable {
    public var isEnabled = false
    public var hasSignals = false
    public var isAway = false
    public var suspension: AwaySuspension?
    public var reasons: [String] = []

    public init() {}

    public var isSuspended: Bool {
        suspension != nil
    }

    public var primaryReason: String? {
        reasons.first
    }
}

/// Away mode's state in words, shared by Preferences and the menu.
public struct AwayStatusLine: Equatable {
    public enum Tone: Equatable {
        case off
        case ready
        case away
        case attention
    }

    public var tone: Tone
    public var title: String
    public var detail: String?

    /// `awayDelay` is the delay that applies while away, already limited by the normal delay. With an
    /// explanation, the "not away" detail says what is keeping away mode off.
    public init(status: AwayStatus, normalDelay: TimeInterval, awayDelay: TimeInterval, explanation: AwayExplanation? = nil) {
        let normal = DurationFormatter.menuDelayLabel(normalDelay)
        let away = DurationFormatter.menuDelayLabel(awayDelay)
        if !status.isEnabled {
            tone = .off
            title = "Off"
            detail = awayDelay < normalDelay
                ? "Lock after \(away) instead of \(normal) when your trusted devices or network are gone."
                : "Lock sooner when your trusted devices or network are gone."
        } else if !status.hasSignals {
            tone = .attention
            title = "Add a trusted device or network"
            detail = "Away mode has nothing to watch yet."
        } else if let suspension = status.suspension {
            tone = .attention
            let resumes = "It resumes when a trusted device or network is back."
            switch suspension {
            case .canceledCountdowns:
                title = "Paused after 3 canceled countdowns"
                detail = resumes
            case .unlocked(let reason):
                title = "Paused because you unlocked this Mac"
                detail = "\(reason). \(resumes)"
            case .paused(let reason):
                title = "Paused"
                detail = "\(reason). It resumes the next time this Mac locks."
            }
        } else if status.isAway {
            tone = .away
            title = "Away now: " + status.reasons.joined(separator: "; ")
            detail = "Locks after \(away) of inactivity."
        } else {
            tone = .ready
            title = "Not away"
            if let reason = explanation?.reason, !reason.isEmpty {
                detail = "\(reason.prefix(1).uppercased())\(reason.dropFirst()), so this Mac locks after \(normal) of inactivity."
            } else {
                detail = "Locks after \(normal) of inactivity."
            }
        }
    }
}

/// The corner card Lock Anyway shows when a trusted device or network goes missing, or when away mode pauses.
public struct AwayNotice: Equatable {
    public enum Kind: Equatable {
        case away
        case paused
        case back
    }

    public var kind: Kind
    public var title: String
    public var detail: String
    public var symbol: String
    public var isPreview = false

    public init(kind: Kind, title: String, detail: String, symbol: String, isPreview: Bool = false) {
        self.kind = kind
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.isPreview = isPreview
    }

    static let defaultSymbol = "figure.walk.departure"

    /// "AirTag not nearby. This Mac locks after 15 sec of inactivity."
    public static func away(reason: String, symbol: String?, awayDelay: TimeInterval) -> AwayNotice {
        AwayNotice(
            kind: .away,
            title: reason,
            detail: "This Mac locks after \(DurationFormatter.menuDelayLabel(awayDelay)) of inactivity.",
            symbol: symbol ?? defaultSymbol
        )
    }

    /// Explains why away mode stopped shortening the delay. Returns nil when the user paused it, since they already know.
    public static func paused(_ suspension: AwaySuspension, symbol: String?) -> AwayNotice? {
        switch suspension {
        case .canceledCountdowns:
            return AwayNotice(
                kind: .paused,
                title: "Away mode paused",
                detail: "You canceled 3 away countdowns. It resumes when a trusted device or network is back.",
                symbol: symbol ?? defaultSymbol
            )
        case .unlocked(let reason):
            return AwayNotice(
                kind: .paused,
                title: reason,
                detail: "You unlocked this Mac, so away mode is paused \(returnPhrase(for: reason)).",
                symbol: symbol ?? defaultSymbol
            )
        case .paused:
            return nil
        }
    }

    static func returnPhrase(for reason: String) -> String {
        switch reason {
        case AwayPolicy.networkReason:
            return "until this Mac is back on a trusted network"
        case AwayPolicy.multipleDevicesReason:
            return "until a trusted device is back"
        default:
            return "until it\u{2019}s back"
        }
    }

    /// "AirTag is back. This Mac locks after 7 min of inactivity again."
    public static func back(_ returned: AwayReturn, normalDelay: TimeInterval) -> AwayNotice {
        AwayNotice(
            kind: .back,
            title: returned.title,
            detail: "This Mac locks after \(DurationFormatter.menuDelayLabel(normalDelay)) of inactivity again.",
            symbol: returned.symbol
        )
    }

    /// What the corner card should do after away mode is evaluated, or nil to leave it alone.
    public static func event(
        previousAway: AwayState,
        currentAway: AwayState,
        previousSuspension: AwaySuspension?,
        currentSuspension: AwaySuspension?,
        missingSymbol: String?,
        returned: AwayReturn?,
        awayDelay: TimeInterval,
        normalDelay: TimeInterval
    ) -> AwayNoticeEvent? {
        if let currentSuspension, currentSuspension != previousSuspension {
            return paused(currentSuspension, symbol: missingSymbol).map(AwayNoticeEvent.show) ?? .hide
        }
        if currentAway.isAway, let reason = currentAway.reason {
            let notice = away(reason: reason, symbol: currentAway.symbol, awayDelay: awayDelay)
            if !previousAway.isAway {
                return .show(notice)
            }
            return previousAway == currentAway ? nil : .update(notice)
        }
        guard previousAway.isAway || (previousSuspension != nil && currentSuspension == nil) else {
            return nil
        }
        if let returned {
            return .resolve(back(returned, normalDelay: normalDelay))
        }
        return .hide
    }
}

/// A trusted device or network that came back, in words: "AirTag is back" or "Back on Home".
public struct AwayReturn: Equatable {
    public var title: String
    public var symbol: String

    public init(title: String, symbol: String) {
        self.title = title
        self.symbol = symbol
    }
}

public enum AwayNoticeEvent: Equatable {
    /// Shows the card, even if the user closed an earlier one.
    case show(AwayNotice)
    /// Changes a card that is still on screen.
    case update(AwayNotice)
    /// Changes a card that is still on screen to say the device is back, then closes it shortly after.
    case resolve(AwayNotice)
    case hide
}

struct TrustedDeviceRow: Equatable, Identifiable {
    var device: TrustedDevice
    var statusText: String
    var isPresent: Bool
    var needsBluetoothAccess: Bool
    /// True once away mode counts the device as gone; false while it is nearby, being searched for, or in its grace period.
    var isAway = false
    /// Where away mode puts the device: nearby, leaving, gone, or still checking. Nil while away mode is off.
    var presence: AwayDeviceState?

    var id: String {
        device.id
    }
}

struct TrustedNetworkRow: Equatable, Identifiable {
    var network: TrustedNetwork
    var isConnected: Bool

    var id: String {
        network.gatewayMAC
    }
}

struct CurrentNetwork: Equatable {
    var gatewayMAC: String
    var interfaceName: String
    var isTrusted: Bool
}

struct NetworkTrustCandidate: Equatable, Identifiable {
    var gatewayMAC: String
    var suggestedLabel: String

    var id: String {
        gatewayMAC
    }
}
