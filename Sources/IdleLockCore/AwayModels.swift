import AppKit
import Foundation

public enum AwayDefaults {
    public static let delayPresetSeconds: [TimeInterval] = [15, 30, 60, 120]
    public static let countdownPresetSeconds: [TimeInterval] = [5, 10, 30]
    public static let defaultDelaySeconds: TimeInterval = 30
    public static let defaultCountdownSeconds: TimeInterval = 10
    public static let minimumDelaySeconds: TimeInterval = 10
    /// How long a signal must stay missing before it counts as away.
    public static let graceSeconds: TimeInterval = 20
    /// "Counts as gone after" range for devices that aren't tags, set in 1-second steps.
    public static let deviceGoneAfterRange: ClosedRange<TimeInterval> = 5 ... 60
    /// How much longer the away card's wait button gives a device that isn't a tag.
    public static let waitLongerStepSeconds: TimeInterval = 2
    /// How far back the range editor's chart of silences between sightings goes.
    public static let heardHistorySeconds: TimeInterval = 1_800
    /// Quiet period after launch, wake from sleep, or Bluetooth power-on.
    public static let settleSeconds: TimeInterval = 20
    /// Extra signal strength needed to count as back in range after being out of range.
    public static let rangeHysteresis = 5
    public static let nagCancelLimit = 3
    public static let nagWindowSeconds: TimeInterval = 600
    /// A pause Lock Anyway starts on its own lapses once the Mac sits idle this long, so walking away still locks it.
    public static let pauseLapsesAfterIdleSeconds: TimeInterval = 60
    /// A Bluetooth device must be lost this long before Lock Anyway looks for it under a new identity.
    public static let rediscoveryAfterSeconds: TimeInterval = 60
    /// Weakest advertisement worth connecting to when reading a device name.
    public static let resolveMinimumRSSI = -75
    /// How long an advertisement from a trusted device counts as a sighting.
    public static let advertisementFreshnessSeconds: TimeInterval = 35

    // MARK: Item trackers

    /// How long after a Find My item's last report it still counts as heard. macOS reported nearby
    /// AirTags with gaps of up to 74 seconds.
    public static let findMyReportWindowSeconds: TimeInterval = 90
    /// SmartTags report far less often; the longest gap measured at 6 inches was 258 seconds.
    public static let smartTagReportWindowSeconds: TimeInterval = 260
    /// A tag this strong is almost certainly the one held against the Mac. Weaker tags can still be added,
    /// with a note that other people's tags look the same.
    public static let trackerHeldCloseRSSI = -55
    /// Weakest signal at which a tag is listed in the device picker.
    public static let trackerListMinimumRSSI = -90
    public static let trackerListLimit = 12
    /// A new identity must be this close in signal strength to the tag it might replace.
    public static let trackerCandidateToleranceDB = 12
    /// Two candidates closer than this are a tie; Lock Anyway waits for more reports before choosing.
    public static let trackerTieMarginDB = 3
    /// How long a followed Find My item must be quiet before Lock Anyway looks for its new identity.
    public static let findMyHandoffQuietSeconds: TimeInterval = 15
    /// SmartTags are often quiet for a minute or more; their identity changes show up mainly through the
    /// shared counter, so a quiet SmartTag is replaced only after a longer silence.
    public static let smartTagHandoffQuietSeconds: TimeInterval = 60
    /// A new identity must be known this long before it can be adopted, so tags that change identity
    /// together are matched by signal strength rather than by which one reported first.
    public static let trackerHandoffSettleSeconds: TimeInterval = 8
    /// A close call must be settled this long before the old identity's last report leaves its window,
    /// so waiting never makes a tag read as missing.
    public static let trackerDecisionMarginSeconds: TimeInterval = 5
    /// A new identity may have been first heard this long before the old identity's last report.
    public static let trackerHandoffFirstSeenSlackSeconds: TimeInterval = 5
    /// Find My handoffs end this long after the old identity's last report.
    public static let findMyHandoffWindowSeconds: TimeInterval = 150
    /// SmartTag handoffs end this long after the old identity's last report or the shared counter's advance.
    public static let smartTagHandoffWindowSeconds: TimeInterval = 300
    /// An earlier identity that reports again within this time is followed again.
    public static let trackerRevertSeconds: TimeInterval = 900
    /// Keyboard or mouse use after this much idle time counts as coming back to the Mac.
    public static let returnIdleSeconds: TimeInterval = 120
    /// A tag that arrives with you may have been heard this long before you used the Mac again.
    public static let trackerReturnLeadSeconds: TimeInterval = 120
    public static let findMyReturnWindowAfterSeconds: TimeInterval = 90
    public static let smartTagReturnWindowAfterSeconds: TimeInterval = 300
    /// After launch or a return, Lock Anyway listens this long before picking the strongest arriving tag.
    public static let findMyReturnCollectSeconds: TimeInterval = 20
    public static let smartTagReturnCollectSeconds: TimeInterval = 60
    /// Tracker identities not heard for this long are forgotten.
    public static let trackerSightingRetentionSeconds: TimeInterval = 1_200
    /// Choices for how long a trusted tag may go without a report; 1:30 and 4:20 are the AirTag and SmartTag defaults.
    public static let trackerGoneAfterChoices: [TimeInterval] = [90, 180, 260, 360, 480, 600]
}

public enum BLERange: Int, CaseIterable, Identifiable {
    /// Under 1 meter: the device or tag must stay on your desk.
    case desk = -55
    case near = -60
    case normal = -70
    case far = -80

    public var id: Int {
        rawValue
    }

    public var threshold: Int {
        rawValue
    }

    public var title: String {
        switch self {
        case .desk:
            return "Desk"
        case .near:
            return "Near"
        case .normal:
            return "Normal"
        case .far:
            return "Far"
        }
    }

    /// "Desk: about 90 cm. Near: about 1.4 m. …", for tooltips.
    public static var summary: String {
        allCases.map { "\($0.title): about \(RadarScale.distanceText(forRSSI: $0.threshold).dropFirst())" }.joined(separator: ". ") + "."
    }

    public static func matching(threshold: Int) -> BLERange {
        allCases.min { abs($0.rawValue - threshold) < abs($1.rawValue - threshold) } ?? .normal
    }

    /// Edges a user can choose, in dBm. Stronger than -30 dBm happens only touching the Mac; weaker than
    /// -100 dBm is noise.
    public static let thresholdLimits = -100 ... -30

    /// The preset with exactly this edge, or nil for a custom edge.
    public static func preset(threshold: Int) -> BLERange? {
        allCases.first { $0.threshold == threshold }
    }

    /// "Desk" for a preset edge, otherwise the exact edge, such as "−58 dBm".
    public static func title(threshold: Int) -> String {
        preset(threshold: threshold)?.title ?? SignalFormatter.dBm(threshold)
    }

    public static func clamped(_ threshold: Int) -> Int {
        min(max(threshold, thresholdLimits.lowerBound), thresholdLimits.upperBound)
    }

    /// The edge a new device starts with: Normal, or 5 dB below its current signal when it already reads
    /// weaker, so a device added from across the room starts out nearby.
    public static func suggestedThreshold(forSignal signal: Int?) -> Int {
        guard let signal else {
            return normal.threshold
        }
        return clamped(min(normal.threshold, signal - AwayDefaults.rangeHysteresis))
    }
}

public struct TrustedDevice: Codable, Equatable, Identifiable {
    public enum Kind: String, Codable {
        /// A paired Bluetooth accessory: nearby while connected, or while a broadcast carrying its name is in range.
        case accessory
        /// A nearby Bluetooth Low Energy device tracked by signal strength.
        case ble
        /// An AirTag, other Find My item, or Samsung SmartTag, followed through its broadcasts.
        case tracker
    }

    public var kind: Kind
    /// Bluetooth address for accessories, CoreBluetooth identifier for BLE devices, and
    /// "tracker-<UUID>" for item trackers, whose Bluetooth identity changes every 15 minutes.
    public var id: String
    public var name: String
    /// Weakest signal, in dBm, that still counts as nearby. BLE devices and item trackers only.
    public var rangeThreshold: Int
    /// Hardware model such as "iPhone16,2", used to find a BLE device again after its identity changes.
    public var model: String?
    /// Which kind of tag an item tracker is.
    public var trackerType: TrackerType?
    /// How long the device may be missing before it counts as gone, when the user picked one.
    public var goneAfterSeconds: TimeInterval?

    public init(
        kind: Kind,
        id: String,
        name: String,
        rangeThreshold: Int = BLERange.normal.threshold,
        model: String? = nil,
        trackerType: TrackerType? = nil
    ) {
        self.kind = kind
        self.id = id
        self.name = name
        self.rangeThreshold = rangeThreshold
        self.model = model
        self.trackerType = trackerType
    }

    public static let trackerIDPrefix = "tracker-"

    /// Item trackers only: how long without a report before the tag counts as gone.
    public var reportWindow: TimeInterval? {
        trackerType.map { goneAfterSeconds ?? $0.reportWindow }
    }

    /// How long the device may be missing before it counts as gone: a tag's report window, or for any other
    /// device the wait after it drops out of range.
    public var goneAfter: TimeInterval {
        reportWindow ?? goneAfterSeconds ?? AwayDefaults.graceSeconds
    }

    /// The away card's offer to wait longer before this device counts as gone. Nil for a tag, which waits in
    /// report windows, and once the wait is at the slider's maximum.
    public var waitLongerOffer: AwayNotice.WaitLonger? {
        guard kind != .tracker else {
            return nil
        }
        let longer = min(goneAfter + AwayDefaults.waitLongerStepSeconds, AwayDefaults.deviceGoneAfterRange.upperBound)
        guard longer > goneAfter else {
            return nil
        }
        return AwayNotice.WaitLonger(deviceID: id, name: label.title, current: goneAfter, longer: longer)
    }

    public static func newTrackerID() -> String {
        trackerIDPrefix + UUID().uuidString
    }

    public var awayReason: String {
        switch kind {
        case .accessory:
            return "\(label.title) disconnected"
        case .ble:
            return "\(label.title) out of range"
        case .tracker:
            return "\(label.title) not nearby"
        }
    }

    /// What to show for this device: its product, such as "iPhone 15 Pro Max", with the stored name underneath.
    /// The stored name stays as broadcast, because Lock Anyway uses it to find the device again.
    public var label: DeviceLabel {
        kind == .tracker ? DeviceLabel(title: name) : DeviceNaming.label(name: name, model: model)
    }

    public var symbol: String {
        if kind == .tracker, let trackerType {
            return trackerType.symbol
        }
        return DeviceSymbol.symbol(forName: name, model: model)
    }
}

/// The kinds of item tracker Lock Anyway can follow.
public enum TrackerType: String, Codable, CaseIterable, Identifiable {
    /// AirTags, AirPods, and other items on Apple's Find My network.
    case findMy
    /// Samsung Galaxy SmartTags.
    case smartTag

    public var id: String {
        rawValue
    }

    public var pickerTitle: String {
        switch self {
        case .findMy:
            return "AirTag or Find My item"
        case .smartTag:
            return "Samsung SmartTag"
        }
    }

    public var defaultName: String {
        switch self {
        case .findMy:
            return "AirTag"
        case .smartTag:
            return "SmartTag"
        }
    }

    /// How long after its last report the tag still counts as heard.
    public var reportWindow: TimeInterval {
        switch self {
        case .findMy:
            return AwayDefaults.findMyReportWindowSeconds
        case .smartTag:
            return AwayDefaults.smartTagReportWindowSeconds
        }
    }

    /// How long after you come back a tag arriving with you can first be heard.
    public var returnWindowAfter: TimeInterval {
        switch self {
        case .findMy:
            return AwayDefaults.findMyReturnWindowAfterSeconds
        case .smartTag:
            return AwayDefaults.smartTagReturnWindowAfterSeconds
        }
    }

    /// How long after you come back Lock Anyway listens before picking the strongest arriving tag.
    public var returnCollect: TimeInterval {
        switch self {
        case .findMy:
            return AwayDefaults.findMyReturnCollectSeconds
        case .smartTag:
            return AwayDefaults.smartTagReturnCollectSeconds
        }
    }

    /// How long a followed tag must be quiet before Lock Anyway looks for a new identity.
    public var handoffQuiet: TimeInterval {
        switch self {
        case .findMy:
            return AwayDefaults.findMyHandoffQuietSeconds
        case .smartTag:
            return AwayDefaults.smartTagHandoffQuietSeconds
        }
    }

    /// How long a tag stays in the device picker after its last report.
    public var pickerWindow: TimeInterval {
        switch self {
        case .findMy:
            return 60
        case .smartTag:
            return 300
        }
    }

    public var symbol: String {
        switch self {
        case .findMy:
            return DeviceSymbol.available("airtag", fallback: "tag")
        case .smartTag:
            return DeviceSymbol.available("sensor.tag.radiowaves.forward", fallback: "tag")
        }
    }

    /// "AirTag", then "AirTag 2", "AirTag 3", and so on, skipping names already in use.
    public func nextName(existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        if !taken.contains(defaultName.lowercased()) {
            return defaultName
        }
        var number = 2
        while taken.contains("\(defaultName) \(number)".lowercased()) {
            number += 1
        }
        return "\(defaultName) \(number)"
    }
}

public struct TrustedNetwork: Codable, Equatable, Identifiable {
    /// Hardware address of the network's router, normalized by MACAddress.
    public var gatewayMAC: String
    public var label: String

    public init(gatewayMAC: String, label: String) {
        self.gatewayMAC = gatewayMAC
        self.label = label
    }

    public var id: String {
        gatewayMAC
    }
}

public enum MACAddress {
    /// Returns a lowercase, zero-padded address such as "02:1a:2b:3c:4d:08", or nil when the input is not a MAC address.
    public static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let separator: Character = trimmed.contains("-") ? "-" : ":"
        let parts = trimmed.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 6 else {
            return nil
        }

        var bytes: [UInt8] = []
        for part in parts {
            guard (1...2).contains(part.count), let value = UInt8(part, radix: 16) else {
                return nil
            }
            bytes.append(value)
        }

        guard bytes.contains(where: { $0 != 0 }) else {
            return nil
        }
        return bytes.map { String(format: "%02x", $0) }.joined(separator: ":")
    }
}

public enum DeviceSymbol {
    /// Returns `name` when this version of macOS has the symbol, otherwise `fallback`.
    public static func available(_ name: String, fallback: String) -> String {
        NSImage(systemSymbolName: name, accessibilityDescription: nil) == nil ? fallback : name
    }

    public static func symbol(forName name: String, model: String? = nil, majorClass: UInt32 = 0, minorClass: UInt32 = 0) -> String {
        let text = "\(model ?? "") \(name)".lowercased()
        if text.contains("airpods") {
            return "airpodspro"
        }
        if text.contains("iphone") {
            return "iphone"
        }
        if text.contains("watch") {
            return "applewatch"
        }
        if text.contains("ipad") {
            return "ipad"
        }
        if text.contains("keyboard") || text.contains("mx keys") {
            return "keyboard"
        }
        if text.contains("mouse") || text.contains("trackpad") || text.contains("mx master") || text.contains("mx vertical") || text.contains("mx anywhere") {
            return "computermouse"
        }
        if text.contains("macbook") || text.contains("imac") || (model ?? "").lowercased().hasPrefix("mac") {
            return "laptopcomputer"
        }

        switch majorClass {
        case 1:
            return "laptopcomputer"
        case 2:
            return "iphone"
        case 4:
            return "headphones"
        case 5:
            if minorClass & 0x20 != 0 {
                return "computermouse"
            }
            if minorClass & 0x10 != 0 {
                return "keyboard"
            }
            return "dot.radiowaves.left.and.right"
        case 7:
            return "applewatch"
        default:
            return "dot.radiowaves.left.and.right"
        }
    }

    /// Phones, watches, tablets, and computers rarely hold a classic Bluetooth connection to a Mac,
    /// so they are tracked by signal strength instead of by connection state.
    public static func isPersonalAppleDevice(model: String?) -> Bool {
        guard let model = model?.lowercased() else {
            return false
        }
        return ["iphone", "watch", "ipad", "mac"].contains { model.hasPrefix($0) }
    }
}

public enum SignalFormatter {
    public static func dBm(_ value: Int) -> String {
        value < 0 ? "\u{2212}\(-value) dBm" : "\(value) dBm"
    }
}

/// When a trusted device was heard over the last half hour, for the chart in its range editor.
public struct HeardHistory: Equatable {
    /// When the device was heard, oldest first.
    public var times: [Date]
    /// The signal of each sighting that had one, oldest first.
    public var signals: [HeardSignal]
    /// When the device counted as gone, and what it read then.
    public var gone: [HeardGone]
    /// How long a sighting still counts before the "counts as gone after" wait starts: 35 seconds for a nearby
    /// device's advertisement, and none for a paired device's name broadcast or a tag's report.
    public var staleAfter: TimeInterval

    public init(times: [Date], signals: [HeardSignal] = [], gone: [HeardGone] = [], staleAfter: TimeInterval) {
        self.times = times
        self.signals = signals
        self.gone = gone
        self.staleAfter = staleAfter
    }

    /// Each silence between sightings, ending when the device was heard again, then the silence going on now.
    public func gaps(now: Date) -> [HeardGap] {
        let ends = times.dropFirst() + [now]
        return zip(times, ends).map { start, end in
            HeardGap(end: end, seconds: end.timeIntervalSince(start))
        }
    }

    public mutating func forget(before cutoff: Date) {
        times.removeAll { $0 < cutoff }
        signals.removeAll { $0.at < cutoff }
        gone.removeAll { $0.at < cutoff }
    }
}

public struct HeardGap: Equatable, Identifiable {
    public var end: Date
    public var seconds: TimeInterval

    public var id: Date {
        end
    }
}

public struct HeardSignal: Equatable, Identifiable {
    public var at: Date
    public var rssi: Int

    public var id: Date {
        at
    }
}

public struct HeardGone: Equatable, Identifiable {
    public var at: Date
    /// The device's status when it counted as gone, such as "Out of range (−81 dBm), not connected".
    public var reading: String

    public var id: Date {
        at
    }
}
