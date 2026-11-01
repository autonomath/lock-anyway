import Foundation

/// How a radar signal travels. Wi-Fi routers transmit far more strongly than Bluetooth devices, so the same
/// signal strength means a different distance.
public enum RadarMedium: Equatable {
    case bluetooth
    case wifi
}

/// What a dot on the signal radar is. Each kind has its own color and its own section in the list.
public enum RadarKind: Int, CaseIterable, Identifiable {
    case findMy
    case smartTag
    case wifi
    case phone
    case computer
    case audio
    case home
    case other

    public var id: Int {
        rawValue
    }

    /// Section title in the list.
    public var title: String {
        switch self {
        case .findMy:
            return "AirTags and Find My items"
        case .smartTag:
            return "SmartTags"
        case .wifi:
            return "Wi-Fi networks"
        case .phone:
            return "Phones and watches"
        case .computer:
            return "Computers and tablets"
        case .audio:
            return "Audio and TV"
        case .home:
            return "Smart home"
        case .other:
            return "Other devices"
        }
    }

    /// Short legend label.
    public var legendTitle: String {
        switch self {
        case .findMy:
            return "AirTag"
        case .smartTag:
            return "SmartTag"
        case .wifi:
            return "Wi-Fi"
        case .phone:
            return "Phone or watch"
        case .computer:
            return "Computer"
        case .audio:
            return "Audio or TV"
        case .home:
            return "Smart home"
        case .other:
            return "Other"
        }
    }

    public var symbol: String {
        switch self {
        case .findMy:
            return TrackerType.findMy.symbol
        case .smartTag:
            return TrackerType.smartTag.symbol
        case .wifi:
            return "wifi"
        case .phone:
            return "iphone"
        case .computer:
            return "laptopcomputer"
        case .audio:
            return "hifispeaker"
        case .home:
            return "house"
        case .other:
            return "dot.radiowaves.left.and.right"
        }
    }

    public var isTag: Bool {
        self == .findMy || self == .smartTag
    }

    /// Label for this kind's slice of the radar.
    public var sectorTitle: String {
        switch self {
        case .findMy:
            return "AirTags"
        case .smartTag:
            return "SmartTags"
        case .wifi:
            return "Wi-Fi"
        case .phone:
            return "Phones"
        case .computer:
            return "Computers"
        case .audio:
            return "Audio & TV"
        case .home:
            return "Home"
        case .other:
            return "Other"
        }
    }

    /// The slice of the radar this kind's dots sit in, in degrees clockwise from 3 o'clock. Bluetooth can't
    /// tell direction, so the angle shows what something is and the distance from the Mac shows how far it is.
    /// The top and bottom stay empty for the range labels.
    public var sector: ClosedRange<Double> {
        switch self {
        case .findMy:
            return -76 ... -42
        case .smartTag:
            return -42 ... -8
        case .phone:
            return -8 ... 36
        case .computer:
            return 36 ... 76
        case .audio:
            return 104 ... 144
        case .home:
            return 144 ... 178
        case .other:
            return 178 ... 218
        case .wifi:
            return 218 ... 256
        }
    }

    /// Slices for the kinds on show. With every kind shown, each keeps its usual slice so dots stay put; with
    /// fewer, they share the whole circle: the first ones fill the right half and the rest the left half, in
    /// proportion to their usual widths, keeping the top and bottom clear for the range labels.
    public static func sectors(showing kinds: [RadarKind]) -> [RadarKind: ClosedRange<Double>] {
        let ordered = allCases.filter(kinds.contains)
        guard !ordered.isEmpty, ordered.count < allCases.count else {
            return Dictionary(uniqueKeysWithValues: allCases.map { ($0, $0.sector) })
        }
        let widths = ordered.map { $0.sector.upperBound - $0.sector.lowerBound }
        let total = widths.reduce(0, +)
        var split = ordered.count
        if ordered.count > 1 {
            split = (1..<ordered.count).min { lhs, rhs in
                abs(widths[..<lhs].reduce(0, +) - total / 2) < abs(widths[..<rhs].reduce(0, +) - total / 2)
            } ?? 1
        }
        var result: [RadarKind: ClosedRange<Double>] = [:]
        func fill(_ range: Range<Int>, from start: Double, to end: Double) {
            let share = widths[range].reduce(0, +)
            var cursor = start
            for index in range {
                let width = (end - start) * widths[index] / share
                result[ordered[index]] = cursor ... cursor + width
                cursor += width
            }
        }
        fill(0..<split, from: -76, to: 76)
        if split < ordered.count {
            fill(split..<ordered.count, from: 104, to: 256)
        }
        return result
    }

    public init(trackerType: TrackerType) {
        switch trackerType {
        case .findMy:
            self = .findMy
        case .smartTag:
            self = .smartTag
        }
    }
}

/// Sorts a Bluetooth device into a radar kind from its name, Apple model, maker, and Apple message type.
public enum DeviceKindClassifier {
    public static func kind(name: String?, model: String?, companyID: UInt16? = nil, appleType: UInt8? = nil) -> RadarKind {
        if let model = model?.lowercased() {
            if model.hasPrefix("iphone") || model.hasPrefix("watch") {
                return .phone
            }
            if model.hasPrefix("ipad") || model.hasPrefix("mac") {
                return .computer
            }
            if model.hasPrefix("airpods") || model.hasPrefix("audioaccessory") || model.hasPrefix("appletv") || model.hasPrefix("beats") {
                return .audio
            }
        }

        if let name = name?.lowercased(), !name.isEmpty {
            if contains(name, ["iphone", "phone", "galaxy s", "galaxy z", "pixel", "watch", "fitbit", "garmin", "amazfit", "active 2"]) {
                return .phone
            }
            if name == "mac" || contains(name, ["macbook", "imac", "mac mini", "mac studio", "mac pro", "desktop-", "laptop-", "ipad", "surface", "thinkpad", "chromebook"]) {
                return .computer
            }
            if contains(name, ["airpods", "beats", "buds", "headphone", "earbud", "jlab", "shokz", "bose", "jbl", "sonos", "speaker", "soundbar", "homepod", "[tv]", "[lg]", "webos", " tv", "roku", "chromecast", "apple tv"]) {
                return .audio
            }
            if contains(name, ["gvh", "govee", "ihoment", "wohand", "wohub", "switchbot", "melk", "hue", "kasa", "tado", "nest", "aqara", "sensor", "thermo", "bulb", "light", "lamp", "bluetti", "plug", "lock"]) {
                return .home
            }
        }

        switch companyID {
        case 0x05A7, 0x00C4, 0x009E, 0x012D, 0x0057:
            // Sonos, LG, Bose, Sony, Harman.
            return .audio
        case 0x0969, 0xEC88:
            // SwitchBot, Govee.
            return .home
        case 0x0006:
            // Microsoft: Windows PCs announcing themselves.
            return .computer
        case 0x0087, 0x0157:
            // Garmin, Zepp (Amazfit).
            return .phone
        default:
            break
        }

        switch appleType {
        case 0x07, 0x09:
            // AirPods or Beats nearby; AirPlay speakers and TVs.
            return .audio
        default:
            return .other
        }
    }

    /// A title for a device that broadcasts no name.
    public static func unnamedTitle(companyID: UInt16?, appleType: UInt8?) -> String {
        switch appleType {
        case 0x07:
            return "AirPods or Beats"
        case 0x09:
            return "AirPlay speaker or TV"
        default:
            break
        }
        if let maker = maker(companyID: companyID) {
            return "\(maker) device"
        }
        return "Unnamed device"
    }

    public static func maker(companyID: UInt16?) -> String? {
        switch companyID {
        case 0x004C:
            return "Apple"
        case 0x0075:
            return "Samsung"
        case 0x00E0:
            return "Google"
        case 0x0006:
            return "Microsoft"
        case 0x05A7:
            return "Sonos"
        case 0x00C4:
            return "LG"
        case 0x0969:
            return "SwitchBot"
        case 0xEC88:
            return "Govee"
        case 0x009E:
            return "Bose"
        case 0x012D:
            return "Sony"
        case 0x0087:
            return "Garmin"
        case 0x0157:
            return "Amazfit"
        default:
            return nil
        }
    }

    public static func symbol(for kind: RadarKind, name: String?, model: String?) -> String {
        let lower = name?.lowercased() ?? ""
        switch kind {
        case .audio:
            if contains(lower, ["[tv]", "[lg]", "webos", " tv", "roku", "chromecast", "apple tv"]) {
                return "tv"
            }
            if contains(lower, ["airpods"]) {
                return "airpodspro"
            }
            if contains(lower, ["headphone", "jlab", "shokz", "buds", "beats", "earbud"]) {
                return "headphones"
            }
            return "hifispeaker"
        case .home:
            if contains(lower, ["gvh", "thermo", "sensor"]) {
                return DeviceSymbol.available("thermometer.medium", fallback: "house")
            }
            if contains(lower, ["light", "bulb", "lamp", "melk", "ihoment", "hue"]) {
                return "lightbulb"
            }
            return "house"
        case .phone, .computer:
            let symbol = DeviceSymbol.symbol(forName: name ?? "", model: model)
            return symbol == "dot.radiowaves.left.and.right" ? kind.symbol : symbol
        default:
            return kind.symbol
        }
    }

    private static func contains(_ text: String, _ words: [String]) -> Bool {
        words.contains { text.contains($0) }
    }
}

/// One device, tag, or Wi-Fi network on the signal radar.
public struct RadarBlip: Equatable, Identifiable {
    public enum Action: Equatable {
        case addTag(NearbyTracker)
        case addDevice(NearbyBLEDevice)
        case removeDevice(id: String)
        case removeNetwork(gatewayMAC: String)

        public var isRemoval: Bool {
            switch self {
            case .removeDevice, .removeNetwork:
                return true
            case .addTag, .addDevice:
                return false
            }
        }
    }

    public var id: String
    public var title: String
    /// A model, maker, or channel, such as "iPhone16,2" or "Channel 149".
    public var detail: String?
    /// Trusted items only: the same status the Away tab shows, such as "Not connected".
    public var status: String?
    public var symbol: String
    /// Smoothed signal strength in dBm, or nil when there is no reading to plot.
    public var rssi: Int?
    public var medium: RadarMedium
    public var kind: RadarKind
    public var isTrusted: Bool
    /// Unnamed devices and networks are drawn as small dots.
    public var isNamed: Bool
    /// Trusted items only: true when away mode counts the item as nearby, false when it counts it as gone, and
    /// nil while it is still being searched for or is within its grace period.
    public var isPresent: Bool?
    /// Tags only: when the tag last reported, and how long it may stay quiet before it counts as gone.
    public var lastHeard: Date?
    public var reportWindow: TimeInterval?
    /// Trusted Bluetooth devices and tags: the signal strength, in dBm, below which they stop counting as nearby.
    public var rangeThreshold: Int?
    public var action: Action?

    public init(
        id: String,
        title: String,
        detail: String? = nil,
        status: String? = nil,
        symbol: String,
        rssi: Int?,
        medium: RadarMedium = .bluetooth,
        kind: RadarKind,
        isTrusted: Bool = false,
        isNamed: Bool = true,
        isPresent: Bool? = nil,
        lastHeard: Date? = nil,
        reportWindow: TimeInterval? = nil,
        rangeThreshold: Int? = nil,
        action: Action? = nil
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.status = status
        self.symbol = symbol
        self.rssi = rssi
        self.medium = medium
        self.kind = kind
        self.isTrusted = isTrusted
        self.isNamed = isNamed
        self.isPresent = isPresent
        self.lastHeard = lastHeard
        self.reportWindow = reportWindow
        self.rangeThreshold = rangeThreshold
        self.action = action
    }

    public var meters: Double? {
        rssi.map { RadarScale.estimatedMeters(forRSSI: $0, medium: medium) }
    }

    /// Trusted items are placed first, then tags, Wi-Fi, named devices, and unnamed ones.
    var layoutPriority: Int {
        if isTrusted {
            return 0
        }
        if !isNamed {
            return 4
        }
        if kind.isTag {
            return 1
        }
        return kind == .wifi ? 2 : 3
    }
}

/// A trusted device and what Lock Anyway reads from it right now.
public struct TrustedRadarReading: Equatable {
    public var device: TrustedDevice
    public var rssi: Int?
    public var status: String
    public var isPresent: Bool
    public var isAway: Bool
    public var lastHeard: Date?

    public init(device: TrustedDevice, rssi: Int?, status: String, isPresent: Bool, isAway: Bool = false, lastHeard: Date? = nil) {
        self.device = device
        self.rssi = rssi
        self.status = status
        self.isPresent = isPresent
        self.isAway = isAway
        self.lastHeard = lastHeard
    }
}

/// A trusted network and how this Mac is connected to it.
public struct TrustedNetworkReading: Equatable {
    public var network: TrustedNetwork
    public var isConnected: Bool
    /// True when the connection to this network's router is over Wi-Fi rather than a cable.
    public var isOnWiFi: Bool

    public init(network: TrustedNetwork, isConnected: Bool, isOnWiFi: Bool) {
        self.network = network
        self.isConnected = isConnected
        self.isOnWiFi = isOnWiFi
    }
}

/// A Wi-Fi network this Mac can hear. macOS reveals names only to apps allowed to use Location.
public struct WiFiSighting: Equatable {
    public var id: String
    public var ssid: String?
    public var bssid: String?
    public var rssi: Int
    public var channel: Int
    /// The network this Mac is joined to.
    public var isCurrent: Bool

    public init(id: String, ssid: String?, bssid: String? = nil, rssi: Int, channel: Int, isCurrent: Bool) {
        self.id = id
        self.ssid = ssid
        self.bssid = bssid
        self.rssi = rssi
        self.channel = channel
        self.isCurrent = isCurrent
    }
}

/// Turns signal strength into a distance from the Mac. Bluetooth reports how strong a signal is, not where it
/// comes from, so the radar shows distance only; a dot's position around the circle has no meaning.
public enum RadarScale {
    /// Keeps the strongest dots clear of the Mac in the middle.
    public static let innerFraction = 0.14
    /// Distances drawn at the Mac and at the radar's edge.
    public static let nearestMeters = 0.1
    public static let farthestMeters = 30.0
    /// Bluetooth signal strength at 1 meter and how fast it fades indoors, fitted to tags measured on a desk
    /// (about -53 dBm at 3 feet). Real devices vary, and walls or bodies make them look farther away.
    public static let bluetoothRSSIAtOneMeter = -56.0
    public static let bluetoothPathLossExponent = 2.5
    /// Wi-Fi routers transmit about 100 times more strongly than Bluetooth tags.
    public static let wifiRSSIAtOneMeter = -40.0
    public static let wifiPathLossExponent = 3.0

    public static func estimatedMeters(forRSSI rssi: Int, medium: RadarMedium = .bluetooth) -> Double {
        switch medium {
        case .bluetooth:
            return pow(10, (bluetoothRSSIAtOneMeter - Double(rssi)) / (10 * bluetoothPathLossExponent))
        case .wifi:
            return pow(10, (wifiRSSIAtOneMeter - Double(rssi)) / (10 * wifiPathLossExponent))
        }
    }

    /// Distance from the center as a fraction of the radar's radius, on a log scale so near things get room.
    public static func fraction(forMeters meters: Double) -> Double {
        let span = log10(max(meters, nearestMeters) / nearestMeters) / log10(farthestMeters / nearestMeters)
        return innerFraction + (1 - innerFraction) * min(max(span, 0), 1)
    }

    public static func fraction(forRSSI rssi: Int, medium: RadarMedium = .bluetooth) -> Double {
        fraction(forMeters: estimatedMeters(forRSSI: rssi, medium: medium))
    }

    /// The Bluetooth signal drawn at a fraction of the radar's radius: the inverse of fraction(forRSSI:). The
    /// scale keeps going past both ends, so dragging into the Mac or outside the circle reaches the strongest or
    /// weakest edge.
    public static func rssi(forFraction fraction: Double) -> Int {
        let span = (fraction - innerFraction) / (1 - innerFraction)
        let meters = nearestMeters * pow(farthestMeters / nearestMeters, span)
        let rssi = bluetoothRSSIAtOneMeter - 10 * bluetoothPathLossExponent * log10(meters)
        return BLERange.clamped(Int(rssi.rounded()))
    }

    /// The edge for a ring dragged to a fraction of the radius. Within 2 dB of Desk, Near, Normal, or Far it
    /// lands on that ring, so the presets are easy to hit.
    public static func edge(forFraction fraction: Double) -> Int {
        let threshold = rssi(forFraction: fraction)
        let nearest = BLERange.allCases.min { abs($0.threshold - threshold) < abs($1.threshold - threshold) }
        if let nearest, abs(nearest.threshold - threshold) <= 2 {
            return nearest.threshold
        }
        return threshold
    }

    /// The Far ring's distance. Untrusted items beyond it are drawn faded.
    public static var farMeters: Double {
        estimatedMeters(forRSSI: BLERange.far.threshold)
    }

    /// "≈40 cm", "≈3.6 m", or "≈23 m".
    public static func distanceText(forRSSI rssi: Int, medium: RadarMedium = .bluetooth) -> String {
        distanceText(meters: estimatedMeters(forRSSI: rssi, medium: medium))
    }

    public static func distanceText(meters: Double) -> String {
        if meters < 1 {
            return "\u{2248}\(max(10, Int((meters * 10).rounded()) * 10)) cm"
        }
        if meters < 10 {
            return "\u{2248}" + String(format: "%.1f m", meters)
        }
        return "\u{2248}\(Int(meters.rounded())) m"
    }

    /// A stable angle for an item, in radians, so its dot stays put while its signal changes.
    public static func angle(for id: String) -> Double {
        unitHash(id) * 2 * .pi
    }

    /// A stable number from 0 up to 1 for an item.
    static func unitHash(_ id: String) -> Double {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in id.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Double(hash % 3_600) / 3_600
    }
}

public struct RadarPoint: Equatable {
    /// Position inside a circle of radius 1 centered on the Mac.
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public var radius: Double {
        (x * x + y * y).squareRoot()
    }

    public func distance(to other: RadarPoint) -> Double {
        ((x - other.x) * (x - other.x) + (y - other.y) * (y - other.y)).squareRoot()
    }
}

public enum RadarLayout {
    /// Places each blip that has a reading at its distance from the Mac, inside its kind's slice, sliding it
    /// along its circle when it would cover another dot. Trusted items are placed first and keep their spot
    /// as others come and go. Unnamed dots are small and need less room than named ones.
    public static func points(
        for blips: [RadarBlip],
        spacing: Double = 0.07,
        sectors: [RadarKind: ClosedRange<Double>]? = nil
    ) -> [String: RadarPoint] {
        let ordered = blips
            .filter { $0.meters != nil }
            .sorted { lhs, rhs in
                lhs.layoutPriority != rhs.layoutPriority ? lhs.layoutPriority < rhs.layoutPriority : lhs.id < rhs.id
            }

        var placed: [(point: RadarPoint, size: Double)] = []
        var result: [String: RadarPoint] = [:]
        for blip in ordered {
            guard let meters = blip.meters else {
                continue
            }
            let radius = RadarScale.fraction(forMeters: meters)
            let size = markerSize(blip, spacing: spacing)
            let sector = sectors?[blip.kind] ?? blip.kind.sector
            let margin = min(3, (sector.upperBound - sector.lowerBound) / 4)
            let low = (sector.lowerBound + margin) * .pi / 180
            let high = (sector.upperBound - margin) * .pi / 180
            // Dots snap to evenly spaced slots along their ring so a crowded slice packs without gaps.
            let step = 2 * asin(min(1, size / (2 * radius))) * 1.001
            let slots = max(1, Int((high - low) / step) + 1)
            let start = low + max(0, (high - low) - Double(slots - 1) * step) / 2
            let home = min(slots - 1, Int(RadarScale.unitHash(blip.id) * Double(slots)))
            var best: (point: RadarPoint, clearance: Double)?
            for attempt in 0..<(2 * slots) {
                let slot = home + (attempt + 1) / 2 * (attempt.isMultiple(of: 2) ? 1 : -1)
                guard (0..<slots).contains(slot) else {
                    continue
                }
                let candidate = point(radius: radius, angle: start + Double(slot) * step)
                let clearance = footprint(for: blip, at: candidate, spacing: spacing).flatMap { part in
                    placed.map { $0.point.distance(to: part.point) - ($0.size + part.size) / 2 }
                }.min() ?? .infinity
                if best == nil || clearance > best!.clearance {
                    best = (candidate, clearance)
                }
                if clearance >= 0 {
                    break
                }
            }
            let chosen = best?.point ?? point(radius: radius, angle: (low + high) / 2)
            placed += footprint(for: blip, at: chosen, spacing: spacing)
            result[blip.id] = chosen
        }
        return result
    }

    /// Where an item's label sits relative to its marker: straight out from the Mac, where each slice is wider.
    /// The spacing is the room a named dot needs, about 27 points on screen.
    public static func labelOffset(for blip: RadarBlip, at point: RadarPoint, spacing: Double) -> RadarPoint {
        let pixel = spacing / 27
        let distance = max(point.radius, 0.0001)
        let outX = point.x / distance
        let outY = point.y / distance
        let reach = markerSize(blip, spacing: spacing) / 2 + 4 * pixel + labelHalfWidth(blip) * pixel * abs(outX) + 9 * pixel * abs(outY)
        return RadarPoint(x: outX * reach, y: outY * reach)
    }

    /// Trusted markers are larger and carry a label, named ones carry an icon, unnamed ones are small dots.
    static func markerSize(_ blip: RadarBlip, spacing: Double) -> Double {
        blip.isTrusted ? spacing * 1.6 : blip.isNamed ? spacing : spacing * 0.45
    }

    /// About half the label's width in points: the name, plus "12 s ago" on trusted tags.
    static func labelHalfWidth(_ blip: RadarBlip) -> Double {
        (Double(blip.title.count) * 5.8 + (blip.reportWindow != nil ? 46 : 0) + 12) / 2
    }

    /// The circles an item covers: its marker and, for trusted items, a row of circles along its label.
    static func footprint(for blip: RadarBlip, at point: RadarPoint, spacing: Double) -> [(point: RadarPoint, size: Double)] {
        var parts = [(point: point, size: markerSize(blip, spacing: spacing))]
        guard blip.isTrusted else {
            return parts
        }
        let pixel = spacing / 27
        let offset = labelOffset(for: blip, at: point, spacing: spacing)
        let height = 18 * pixel
        let halfWidth = max(labelHalfWidth(blip) * pixel, height / 2)
        let count = max(1, Int((2 * halfWidth / height).rounded(.up)))
        for index in 0..<count {
            let along = count == 1 ? 0 : -halfWidth + height / 2 + Double(index) * (2 * halfWidth - height) / Double(count - 1)
            parts.append((RadarPoint(x: point.x + offset.x + along, y: point.y + offset.y), height))
        }
        return parts
    }

    /// The angle of a point, in degrees clockwise from 3 o'clock, from -90 up to 270.
    public static func degrees(of point: RadarPoint) -> Double {
        let value = atan2(point.y, point.x) * 180 / .pi
        return value < -90 ? value + 360 : value
    }

    private static func point(radius: Double, angle: Double) -> RadarPoint {
        RadarPoint(x: radius * cos(angle), y: radius * sin(angle))
    }
}

/// How long ago a tag last reported, and whether it has been quiet longer than its report window, after which
/// away mode counts it as gone.
public enum ReportClock {
    /// True once the tag has been quiet for longer than its report window.
    public static func isOverdue(lastHeard: Date, window: TimeInterval, now: Date) -> Bool {
        now.timeIntervalSince(lastHeard) > window
    }

    /// 1 right after a report, 0 when the tag is due.
    public static func remainingFraction(lastHeard: Date, window: TimeInterval, now: Date) -> Double {
        guard window > 0 else {
            return 0
        }
        return min(max((window - now.timeIntervalSince(lastHeard)) / window, 0), 1)
    }

    /// "heard 12 s ago", or "not heard yet" before the first report.
    public static func heardText(lastHeard: Date?, now: Date) -> String {
        guard let lastHeard else {
            return "not heard yet"
        }
        return "heard " + agoText(lastHeard: lastHeard, now: now)
    }

    /// "12 s ago" or "4:35 ago".
    public static func agoText(lastHeard: Date, now: Date) -> String {
        let elapsed = max(0, now.timeIntervalSince(lastHeard))
        return elapsed < 60 ? "\(Int(elapsed)) s ago" : "\(clock(elapsed)) ago"
    }

    /// "4:08", or "1:02:05" past an hour.
    public static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.down))
        let hours = total / 3_600
        let minutes = total % 3_600 / 60
        let secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }
}

public enum SignalRadar {
    /// Combines trusted devices and networks, tags, nearby Bluetooth devices, and Wi-Fi networks into one list,
    /// strongest first. Anything that is also a trusted device or network is shown once, as the trusted item.
    public static func blips(
        trusted: [TrustedRadarReading],
        devices: [NearbyBLEDevice],
        tags: [NearbyTracker],
        networks: [TrustedNetworkReading] = [],
        wifi: [WiFiSighting] = [],
        otherLimit: Int = 40,
        wifiLimit: Int = 30
    ) -> [RadarBlip] {
        var remaining = devices
        var result: [RadarBlip] = []

        for reading in trusted {
            var rssi = reading.rssi
            let device = reading.device
            let kind: RadarKind
            switch device.kind {
            case .ble:
                remaining.removeAll { $0.identifier.uuidString.caseInsensitiveCompare(device.id) == .orderedSame }
                kind = DeviceKindClassifier.kind(name: device.name, model: device.model)
            case .accessory:
                // Headphones often also broadcast under the owner's name, which gives them a signal strength.
                if let index = remaining.firstIndex(where: { nameMatches($0.name, accessory: device.name) }) {
                    if rssi == nil {
                        rssi = remaining[index].rssi
                    }
                    remaining.remove(at: index)
                }
                kind = DeviceKindClassifier.kind(name: device.name, model: device.model)
            case .tracker:
                kind = device.trackerType.map(RadarKind.init(trackerType:)) ?? .findMy
            }
            result.append(RadarBlip(
                id: device.id,
                title: device.label.title,
                detail: device.label.subtitle,
                status: reading.status,
                symbol: device.kind == .tracker ? device.symbol : DeviceKindClassifier.symbol(for: kind, name: device.name, model: device.model),
                rssi: rssi,
                kind: kind,
                isTrusted: true,
                isPresent: reading.isPresent ? true : reading.isAway ? false : nil,
                lastHeard: device.kind == .tracker ? reading.lastHeard : nil,
                reportWindow: device.kind == .tracker ? device.trackerType?.reportWindow : nil,
                rangeThreshold: device.kind == .accessory ? nil : device.rangeThreshold,
                action: .removeDevice(id: device.id)
            ))
        }

        result += wifiBlips(networks: networks, wifi: wifi, limit: wifiLimit)

        for tag in tags where !tag.isFollowed {
            result.append(RadarBlip(
                id: "tag-" + tag.identifier,
                title: tag.type.pickerTitle,
                symbol: tag.type.symbol,
                rssi: tag.rssi,
                kind: RadarKind(trackerType: tag.type),
                lastHeard: tag.lastSeen,
                action: .addTag(tag)
            ))
        }

        var others: [RadarBlip] = []
        for device in remaining {
            let kind = DeviceKindClassifier.kind(name: device.name, model: device.model, companyID: device.companyID, appleType: device.appleType)
            if let name = device.name, !name.isEmpty {
                let label = device.label
                result.append(RadarBlip(
                    id: device.identifier.uuidString,
                    title: label.title,
                    detail: label.subtitle ?? DeviceKindClassifier.maker(companyID: device.companyID).flatMap { label.title.hasPrefix($0) ? nil : $0 },
                    symbol: DeviceKindClassifier.symbol(for: kind, name: name, model: device.model),
                    rssi: device.rssi,
                    kind: kind,
                    action: .addDevice(device)
                ))
            } else {
                others.append(RadarBlip(
                    id: device.identifier.uuidString,
                    title: DeviceKindClassifier.unnamedTitle(companyID: device.companyID, appleType: device.appleType),
                    symbol: kind.symbol,
                    rssi: device.rssi,
                    kind: kind,
                    isNamed: false
                ))
            }
        }
        others.sort { ($0.rssi ?? -127) > ($1.rssi ?? -127) }
        result += others.prefix(otherLimit)

        return result.sorted(by: strongestFirst)
    }

    /// The list beside the radar: trusted items first, then everything else nearest first, whatever its kind.
    /// Unnamed items are dots on the radar and are listed only on request or once selected, so a clicked dot
    /// always has a row. `heldMeters` are the distances from the last re-sort, so rows don't swap every time a
    /// reading wobbles; items without one slot in by their live distance.
    public static func listed(_ blips: [RadarBlip], includeUnnamed: Bool = false, selected: String? = nil, heldMeters: [String: Double] = [:]) -> [RadarBlip] {
        blips.filter(\.isTrusted) + blips
            .filter { !$0.isTrusted && ($0.isNamed || includeUnnamed || $0.id == selected) }
            .sorted { lhs, rhs in
                let left = heldMeters[lhs.id] ?? lhs.meters ?? .infinity
                let right = heldMeters[rhs.id] ?? rhs.meters ?? .infinity
                return left != right ? left < right : lhs.id < rhs.id
            }
    }

    private static func wifiBlips(networks: [TrustedNetworkReading], wifi: [WiFiSighting], limit: Int) -> [RadarBlip] {
        var result: [RadarBlip] = []
        let current = wifi.first(where: \.isCurrent)
        var currentShown = false

        for reading in networks {
            let onWiFi = reading.isConnected && reading.isOnWiFi && current != nil
            let status: String
            if onWiFi {
                status = "Connected over Wi-Fi"
                currentShown = true
            } else if reading.isConnected {
                status = "Connected by cable"
            } else {
                status = "Not connected"
            }
            result.append(RadarBlip(
                id: "network-" + reading.network.gatewayMAC,
                title: reading.network.label,
                detail: onWiFi ? current.map { "Channel \($0.channel)" } : nil,
                status: status,
                symbol: onWiFi || !reading.isConnected ? "wifi" : DeviceSymbol.available("cable.connector", fallback: "network"),
                rssi: onWiFi ? current?.rssi : nil,
                medium: .wifi,
                kind: .wifi,
                isTrusted: true,
                isPresent: reading.isConnected,
                action: .removeNetwork(gatewayMAC: reading.network.gatewayMAC)
            ))
        }

        if let current, !currentShown {
            result.append(RadarBlip(
                id: "wifi-current",
                title: current.ssid ?? "Current Wi-Fi network",
                detail: "Connected \u{00B7} channel \(current.channel)",
                symbol: "wifi",
                rssi: current.rssi,
                medium: .wifi,
                kind: .wifi
            ))
        }

        // The joined network also appears in the scan; leave out that copy.
        var nearby = wifi.filter { !$0.isCurrent }
        if let current {
            if let bssid = current.bssid, let index = nearby.firstIndex(where: { $0.bssid == bssid }) {
                nearby.remove(at: index)
            } else if let index = nearby.indices
                .filter({ nearby[$0].channel == current.channel && abs(nearby[$0].rssi - current.rssi) <= 6 })
                .min(by: { abs(nearby[$0].rssi - current.rssi) < abs(nearby[$1].rssi - current.rssi) }) {
                nearby.remove(at: index)
            }
        }
        nearby.sort { $0.rssi > $1.rssi }
        for network in nearby.prefix(limit) {
            result.append(RadarBlip(
                id: network.id,
                title: network.ssid ?? "Wi-Fi network",
                detail: "Channel \(network.channel)",
                symbol: "wifi",
                rssi: network.rssi,
                medium: .wifi,
                kind: .wifi,
                isNamed: network.ssid != nil
            ))
        }
        return result
    }

    private static func strongestFirst(_ lhs: RadarBlip, _ rhs: RadarBlip) -> Bool {
        switch (lhs.meters, rhs.meters) {
        case let (left?, right?) where left != right:
            return left < right
        case (nil, _?):
            return false
        case (_?, nil):
            return true
        default:
            return lhs.layoutPriority != rhs.layoutPriority ? lhs.layoutPriority < rhs.layoutPriority : lhs.title < rhs.title
        }
    }

    /// "AirPods Pro" matches "AirPods Pro" and "Mathieu’s AirPods Pro".
    static func nameMatches(_ advertised: String?, accessory: String) -> Bool {
        guard let advertised = advertised?.lowercased() else {
            return false
        }
        let name = accessory.lowercased()
        return advertised == name || advertised.hasSuffix(" " + name) || advertised.hasSuffix("\u{2019}s " + name) || advertised.hasSuffix("'s " + name)
    }
}
