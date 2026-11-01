import Foundation

/// Where one trusted device stands, in the terms away mode uses.
public enum AwayDeviceState: Equatable {
    case here
    /// Out of range, and counts as gone once the remaining seconds run out.
    case leaving(remaining: TimeInterval)
    case gone
    /// Lock Anyway has no reading yet, or Bluetooth is off. Checking never counts as gone.
    case checking
}

public struct AwayDeviceFact: Equatable {
    public var name: String
    public var state: AwayDeviceState

    public init(name: String, state: AwayDeviceState) {
        self.name = name
        self.state = state
    }
}

public enum AwayNetworkState: Equatable {
    /// On a trusted network, named by its label.
    case on(String)
    case leaving(remaining: TimeInterval)
    case off
    case checking
}

/// Away mode's rule and its current decision in words, so people can tell what one tag leaving, both tags
/// leaving, or leaving the network will do.
public struct AwayExplanation: Equatable {
    /// "Away when it's gone" or "Away when all 2 are gone", for the trusted devices heading.
    public var deviceRule: String?
    /// Where the devices stand, such as "SmartTag is gone, but AirTag is nearby, so the devices don't count as away."
    public var deviceVerdict: String?
    public var devicesAway: Bool
    /// "Away when this Mac is on none of them", for the trusted networks heading.
    public var networkRule: String?
    public var networkVerdict: String?
    public var networkAway: Bool
    /// The whole rule in a sentence or two.
    public var rule: String
    /// Why away mode is on or off right now, in a few words: "AirTag is nearby".
    public var reason: String

    public var isAway: Bool {
        devicesAway || networkAway
    }

    public init(devices: [AwayDeviceFact], network: AwayNetworkState?, rule deviceRuleChoice: AwayDeviceRule = .all) {
        let count = devices.count
        // With one device the two rules are the same.
        let anyOne = deviceRuleChoice == .any && count > 1
        let goneCount = devices.filter { $0.state == .gone }.count
        devicesAway = anyOne ? goneCount > 0 : count > 0 && goneCount == count
        networkAway = network == .off

        if count == 0 {
            deviceRule = nil
            deviceVerdict = nil
        } else {
            if count == 1 {
                deviceRule = "Away when it\u{2019}s gone"
            } else {
                deviceRule = anyOne ? "Away when any one is gone" : "Away when all \(count) are gone"
            }
            deviceVerdict = anyOne ? Self.anyVerdict(devices) : Self.deviceVerdict(devices)
        }

        if let network {
            networkRule = "Away when this Mac is on none of them"
            networkVerdict = Self.networkVerdict(network)
        } else {
            networkRule = nil
            networkVerdict = nil
        }

        var rules: [String] = []
        if count == 1 {
            rules.append("Away mode starts when \(devices[0].name) is gone.")
        } else if anyOne {
            rules.append("Away mode starts as soon as any one of your \(count) trusted devices is gone.")
        } else if count > 1 {
            rules.append("Away mode starts only when all \(count) trusted devices are gone; one nearby keeps the normal delay.")
        }
        if network != nil {
            rules.append(count == 0
                ? "Away mode starts when this Mac is on none of your trusted networks."
                : "It also starts when this Mac leaves your trusted networks, even with a device nearby.")
        }
        rule = rules.isEmpty ? "Add a trusted device or network to start." : rules.joined(separator: " ")

        reason = anyOne
            ? Self.anyReason(devices: devices, devicesAway: devicesAway, network: network, networkAway: networkAway)
            : Self.reason(devices: devices, devicesAway: devicesAway, network: network, networkAway: networkAway)
    }

    // MARK: - Any one device

    private static func anyVerdict(_ devices: [AwayDeviceFact]) -> String {
        let here = names(devices) { $0 == .here }
        let gone = names(devices) { $0 == .gone }
        let checking = names(devices) { $0 == .checking }
        if !gone.isEmpty {
            return "\(list(gone)) \(verb(gone, "is", "are")) gone, so the devices count as away."
        }
        var parts: [String] = []
        if let leaving = soonestLeaving(devices) {
            parts.append("\(leaving.name) is out of range and counts as gone \(countdown(leaving.remaining)).")
        }
        if here.count == devices.count {
            parts.append(devices.count == 2 ? "Both are nearby." : "All \(devices.count) are nearby.")
        } else if !here.isEmpty {
            parts.append("\(list(here)) \(verb(here, "is", "are")) nearby.")
        }
        if !checking.isEmpty {
            parts.append("Still checking \(list(checking)).")
        }
        return parts.joined(separator: " ")
    }

    private static func anyReason(devices: [AwayDeviceFact], devicesAway: Bool, network: AwayNetworkState?, networkAway: Bool) -> String {
        if devicesAway {
            let gone = names(devices) { $0 == .gone }
            return "\(list(gone)) \(verb(gone, "is", "are")) gone"
        }
        if networkAway {
            return "this Mac is not on a trusted network"
        }
        var parts: [String] = []
        if let leaving = soonestLeaving(devices) {
            parts.append("\(leaving.name) counts as gone \(countdown(leaving.remaining))")
        } else {
            let here = names(devices) { $0 == .here }
            if here.count == devices.count {
                parts.append(devices.count == 2 ? "both trusted devices are nearby" : "all \(devices.count) trusted devices are nearby")
            } else if !here.isEmpty {
                parts.append("\(list(here)) \(verb(here, "is", "are")) nearby")
            }
            let checking = names(devices) { $0 == .checking }
            if !checking.isEmpty {
                parts.append("still checking \(list(checking))")
            }
        }
        if let networkPart = networkReasonPart(network) {
            parts.append(networkPart)
        }
        return parts.joined(separator: " and ")
    }

    /// The out-of-range device that will count as gone first.
    private static func soonestLeaving(_ devices: [AwayDeviceFact]) -> (name: String, remaining: TimeInterval)? {
        devices.compactMap { fact -> (name: String, remaining: TimeInterval)? in
            if case .leaving(let remaining) = fact.state {
                return (fact.name, remaining)
            }
            return nil
        }
        .min { $0.remaining < $1.remaining }
    }

    // MARK: - Devices

    private static func deviceVerdict(_ devices: [AwayDeviceFact]) -> String {
        let here = names(devices) { $0 == .here }
        let gone = names(devices) { $0 == .gone }
        let checking = names(devices) { $0 == .checking }
        let leaving = devices.compactMap { fact -> (String, TimeInterval)? in
            if case .leaving(let remaining) = fact.state {
                return (fact.name, remaining)
            }
            return nil
        }

        if devices.count == 1 {
            let device = devices[0]
            switch device.state {
            case .here:
                return "\(device.name) is nearby."
            case .gone:
                return "\(device.name) is gone."
            case .checking:
                return "Still checking \(device.name)."
            case .leaving(let remaining):
                return "\(device.name) is out of range and counts as gone \(countdown(remaining))."
            }
        }

        if gone.count == devices.count {
            return "All \(devices.count) are gone."
        }
        if !here.isEmpty {
            let lead = gone.isEmpty ? "" : "\(list(gone)) \(verb(gone, "is", "are")) gone, but "
            return "\(lead)\(list(here)) \(verb(here, "is", "are")) nearby, so the devices don\u{2019}t count as away."
        }
        var parts: [String] = []
        if !gone.isEmpty {
            parts.append("\(list(gone)) \(verb(gone, "is", "are")) gone.")
        }
        for (name, remaining) in leaving {
            parts.append("\(name) is out of range and counts as gone \(countdown(remaining)).")
        }
        if !checking.isEmpty {
            let pronoun = checking.count == 1 ? "it\u{2019}s" : "they\u{2019}re"
            parts.append("Still checking \(list(checking)), which keeps away mode off until \(pronoun) heard or counted as gone.")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - Network

    private static func networkVerdict(_ network: AwayNetworkState) -> String {
        switch network {
        case .on(let label):
            return "On \(label)."
        case .leaving(let remaining):
            return "Not on a trusted network; counts as away \(countdown(remaining))."
        case .off:
            return "Not on a trusted network."
        case .checking:
            return "Checking the network."
        }
    }

    // MARK: - Reason

    private static func reason(devices: [AwayDeviceFact], devicesAway: Bool, network: AwayNetworkState?, networkAway: Bool) -> String {
        if devicesAway {
            return devices.count == 1 ? "\(devices[0].name) is gone" : "all \(devices.count) trusted devices are gone"
        }
        if networkAway {
            return "this Mac is not on a trusted network"
        }

        var parts: [String] = []
        let here = names(devices) { $0 == .here }
        if !here.isEmpty {
            parts.append("\(list(here)) \(verb(here, "is", "are")) nearby")
        } else if let leaving = devices.compactMap({ fact -> (String, TimeInterval)? in
            if case .leaving(let remaining) = fact.state {
                return (fact.name, remaining)
            }
            return nil
        }).max(by: { $0.1 < $1.1 }) {
            parts.append("\(leaving.0) counts as gone \(countdown(leaving.1))")
        } else {
            let checking = names(devices) { $0 == .checking }
            if !checking.isEmpty {
                parts.append("still checking \(list(checking))")
            }
        }

        if let networkPart = networkReasonPart(network) {
            parts.append(networkPart)
        }
        return parts.joined(separator: " and ")
    }

    private static func networkReasonPart(_ network: AwayNetworkState?) -> String? {
        switch network {
        case .on(let label)?:
            return "this Mac is on \(label)"
        case .leaving(let remaining)?:
            return "the network counts as away \(countdown(remaining))"
        case .checking?:
            return "checking the network"
        case .off?, nil:
            return nil
        }
    }

    // MARK: - Words

    private static func names(_ devices: [AwayDeviceFact], where matches: (AwayDeviceState) -> Bool) -> [String] {
        devices.filter { matches($0.state) }.map(\.name)
    }

    private static func verb(_ names: [String], _ singular: String, _ plural: String) -> String {
        names.count == 1 ? singular : plural
    }

    /// "AirTag", "AirTag and SmartTag", or "AirTag, SmartTag, and iPhone".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0:
            return ""
        case 1:
            return names[0]
        case 2:
            return "\(names[0]) and \(names[1])"
        default:
            return names.dropLast().joined(separator: ", ") + ", and " + (names.last ?? "")
        }
    }

    /// "in 12 sec" or "in about 2 min".
    public static func countdown(_ remaining: TimeInterval) -> String {
        let seconds = max(1, Int(remaining.rounded(.up)))
        if seconds < 90 {
            return "in \(seconds) sec"
        }
        return "in about \(Int((Double(seconds) / 60).rounded())) min"
    }
}
