import Foundation

/// One broadcast from an AirTag, another Find My item, or a Samsung SmartTag.
public struct TrackerAdvertisement: Equatable {
    public var type: TrackerType
    /// The upper nibble of the Find My status byte or of the SmartTag's first byte. The lower bits change on
    /// their own (Find My 10→14, SmartTag 15→12 on one identity), so only the upper nibble helps tell tags apart.
    public var hint: UInt8
    /// SmartTag only: a counter shared by all SmartTags that advances when they change identity.
    public var counter: UInt32?

    public init(type: TrackerType, hint: UInt8, counter: UInt32? = nil) {
        self.type = type
        self.hint = hint
        self.counter = counter
    }

    /// Samsung's service UUID for SmartTag broadcasts.
    public static let smartTagServiceUUID = "FD5A"

    /// `serviceData` is keyed by the service UUID string, such as "FD5A".
    public static func parse(manufacturerData: Data?, serviceData: [String: Data]) -> TrackerAdvertisement? {
        if let manufacturerData {
            let bytes = [UInt8](manufacturerData)
            // Apple (0x004C), Find My type 0x12, length 0x02 near the owner or 0x19 when separated.
            if bytes.count >= 5, bytes[0] == 0x4C, bytes[1] == 0x00, bytes[2] == 0x12, bytes[3] == 0x02 || bytes[3] == 0x19 {
                return TrackerAdvertisement(type: .findMy, hint: bytes[4] & 0xF0)
            }
        }
        if let data = serviceData.first(where: { $0.key.uppercased() == smartTagServiceUUID })?.value {
            let bytes = [UInt8](data)
            if bytes.count >= 4 {
                let counter = UInt32(bytes[1]) | UInt32(bytes[2]) << 8 | UInt32(bytes[3]) << 16
                return TrackerAdvertisement(type: .smartTag, hint: bytes[0] & 0xF0, counter: counter)
            }
        }
        return nil
    }
}

/// A tag heard near this Mac, listed in the device picker.
public struct NearbyTracker: Equatable, Identifiable {
    /// CoreBluetooth identifier of the tag's current Bluetooth identity.
    public var identifier: String
    public var type: TrackerType
    public var rssi: Int
    /// True when a trusted tag already follows this identity.
    public var isFollowed: Bool
    /// When this identity last reported.
    public var lastSeen: Date?
    /// The trusted tag that follows this identity, if any.
    public var followedBy: String?

    public init(identifier: String, type: TrackerType, rssi: Int, isFollowed: Bool, lastSeen: Date? = nil, followedBy: String? = nil) {
        self.identifier = identifier
        self.type = type
        self.rssi = rssi
        self.isFollowed = isFollowed
        self.lastSeen = lastSeen
        self.followedBy = followedBy
    }

    public var id: String {
        identifier
    }
}

public struct TrackerStatus: Equatable {
    /// `.advertising(rssi:)` while the tag's last report is inside its report window, otherwise `.notSeen`.
    public var sighting: BLESighting
    /// True after launch or a return while Lock Anyway is still waiting for the tag to arrive.
    public var isSearching: Bool
    /// When the tag last reported under the identity Lock Anyway follows or last followed.
    public var lastReport: Date?

    public init(sighting: BLESighting, isSearching: Bool, lastReport: Date? = nil) {
        self.sighting = sighting
        self.isSearching = isSearching
        self.lastReport = lastReport
    }
}

public enum TrackerEvent: Equatable {
    /// The tag changed identity and Lock Anyway followed it. `closeCall` means two candidates were close.
    case handedOff(deviceID: String, closeCall: Bool)
    /// An identity Lock Anyway had moved away from reported again, so it is followed again.
    case revertedToEarlierIdentity(deviceID: String)
    /// The tag went quiet and no new identity matched it.
    case stoppedFollowing(deviceID: String)
    /// After launch or a return, a tag arriving with you was accepted as this one.
    case found(deviceID: String)
    /// The followed identity was not clearly inside the range edge while another tag of the same kind was,
    /// so Lock Anyway follows that one instead.
    case switchedToCloserTag(deviceID: String)
    /// The return window closed without a matching tag.
    case notFound(deviceID: String)
}

/// Follows trusted item trackers through their Bluetooth identity changes. Tags broadcast nothing that
/// names their owner and change identity every 15 minutes, so Lock Anyway follows the tag you picked from one
/// identity to the next, and switches to any tag of its kind clearly inside the range edge when that one is not.
public struct TrackerFollower: Equatable {
    public struct Sighting: Equatable {
        public var type: TrackerType
        public var hint: UInt8
        public var counter: UInt32?
        public var firstSeen: Date
        public var lastSeen: Date
        public var samples: [Int]

        public var rssi: Int {
            BLEProximity.smoothed(samples) ?? -127
        }
    }

    enum Phase: Equatable {
        /// After launch or adding: waiting for the tag to be heard.
        case searching
        case following
        /// The followed identity seems to have changed; looking for its new identity.
        case handoff
        /// Not heard and not followed; waiting for you to come back.
        case lost
    }

    struct Track: Equatable {
        var deviceID: String
        var type: TrackerType
        var threshold: Int
        /// How long without a report before the tag counts as gone.
        var window: TimeInterval
        var phase: Phase
        var followed: String?
        var previous: String?
        var previousUntil: Date?
        var lastReport: Date?
        var samples: [Int] = []
        var hint: UInt8?
        var counter: UInt32?
        var handoffMinFirstSeen: Date?
        var handoffDeadline: Date?
        var handoffCounter: UInt32?
        var returnWindow: DateInterval?

        var rssi: Int? {
            BLEProximity.smoothed(samples)
        }

        /// A handoff ends this long after the old identity's last report, stretched by however much the user
        /// lengthened the report window, so a longer window is never cut short by a handoff giving up.
        var handoffWindow: TimeInterval {
            (type == .findMy ? AwayDefaults.findMyHandoffWindowSeconds : AwayDefaults.smartTagHandoffWindowSeconds)
                + max(0, window - type.reportWindow)
        }

        mutating func clearHandoff() {
            handoffMinFirstSeen = nil
            handoffDeadline = nil
            handoffCounter = nil
        }
    }

    public private(set) var sightings: [String: Sighting] = [:]
    private var tracks: [String: Track] = [:]
    private var order: [String] = []

    public init() {}

    /// The Bluetooth identity a trusted tag is followed under right now, if any.
    public func followedIdentifier(forDeviceID deviceID: String) -> String? {
        tracks[deviceID]?.followed
    }

    public func isFollowed(_ identifier: String) -> Bool {
        tracks.values.contains { $0.followed == identifier }
    }

    /// Updates the trusted tags. A new tag starts searching, with a return window opening now.
    public mutating func setTrackers(_ devices: [TrustedDevice], now: Date) {
        var updated: [String: Track] = [:]
        var newOrder: [String] = []
        for device in devices where device.kind == .tracker {
            guard let type = device.trackerType else {
                continue
            }
            newOrder.append(device.id)
            if var track = tracks[device.id], track.type == type {
                track.threshold = device.rangeThreshold
                track.window = device.reportWindow ?? type.reportWindow
                updated[device.id] = track
            } else {
                updated[device.id] = Track(
                    deviceID: device.id,
                    type: type,
                    threshold: device.rangeThreshold,
                    window: device.reportWindow ?? type.reportWindow,
                    phase: .searching,
                    returnWindow: Self.returnWindow(for: type, at: now)
                )
            }
        }
        tracks = updated
        order = newOrder
    }

    /// Starts following the identity picked in the device picker.
    public mutating func follow(deviceID: String, identifier: String) {
        guard var track = tracks[deviceID], let sighting = sightings[identifier], sighting.type == track.type, !isFollowed(identifier) else {
            return
        }
        track.phase = .following
        track.followed = identifier
        track.previous = nil
        track.previousUntil = nil
        track.lastReport = sighting.lastSeen
        track.samples = sighting.samples
        track.hint = sighting.hint
        track.counter = sighting.counter
        track.returnWindow = nil
        track.clearHandoff()
        tracks[deviceID] = track
    }

    public mutating func report(identifier: String, advertisement: TrackerAdvertisement, rssi: Int, at now: Date) -> [TrackerEvent] {
        var sighting = sightings[identifier] ?? Sighting(
            type: advertisement.type,
            hint: advertisement.hint,
            counter: advertisement.counter,
            firstSeen: now,
            lastSeen: now,
            samples: []
        )
        sighting.type = advertisement.type
        sighting.hint = advertisement.hint
        sighting.counter = advertisement.counter
        sighting.lastSeen = now
        sighting.samples.append(rssi)
        if sighting.samples.count > 5 {
            sighting.samples.removeFirst(sighting.samples.count - 5)
        }
        sightings[identifier] = sighting

        var events: [TrackerEvent] = []
        for deviceID in order {
            guard var track = tracks[deviceID], track.type == advertisement.type else {
                continue
            }

            if track.followed == identifier {
                track.lastReport = now
                track.samples = sighting.samples
                track.hint = advertisement.hint
                if let counter = advertisement.counter {
                    track.counter = counter
                }
                if track.phase == .handoff {
                    track.phase = .following
                    track.clearHandoff()
                }
                tracks[deviceID] = track
                continue
            }

            if track.previous == identifier, let until = track.previousUntil, now <= until, !isFollowed(identifier) {
                track.phase = .following
                track.followed = identifier
                track.previous = nil
                track.previousUntil = nil
                track.lastReport = now
                track.samples = sighting.samples
                track.hint = advertisement.hint
                track.counter = advertisement.counter ?? track.counter
                track.returnWindow = nil
                track.clearHandoff()
                tracks[deviceID] = track
                events.append(.revertedToEarlierIdentity(deviceID: deviceID))
                continue
            }

            // All SmartTags change identity when their shared counter advances.
            if track.type == .smartTag, track.phase == .following || track.phase == .handoff,
               let counter = advertisement.counter, let current = track.counter, counter > current {
                if track.phase == .handoff, let wanted = track.handoffCounter, wanted >= counter {
                    continue
                }
                let heardRecently = track.lastReport.map { now.timeIntervalSince($0) <= track.window } ?? false
                if heardRecently {
                    if track.phase == .following {
                        track.handoffMinFirstSeen = (track.lastReport ?? now).addingTimeInterval(-AwayDefaults.trackerHandoffFirstSeenSlackSeconds)
                    }
                    track.phase = .handoff
                    track.handoffCounter = counter
                    let deadline = now.addingTimeInterval(track.handoffWindow)
                    track.handoffDeadline = max(track.handoffDeadline ?? deadline, deadline)
                } else {
                    events.append(stopFollowing(&track))
                }
                tracks[deviceID] = track
            }
        }

        events += resolve(now: now)
        return events
    }

    /// Call when you come back to the Mac: keyboard or mouse use after a long idle, screen unlock, or wake.
    public mutating func userReturned(at now: Date) -> [TrackerEvent] {
        for deviceID in order {
            guard var track = tracks[deviceID], track.phase == .searching || track.phase == .lost else {
                continue
            }
            track.returnWindow = Self.returnWindow(for: track.type, at: now)
            tracks[deviceID] = track
        }
        return resolve(now: now)
    }

    public mutating func tick(now: Date) -> [TrackerEvent] {
        sightings = sightings.filter { identifier, sighting in
            now.timeIntervalSince(sighting.lastSeen) < AwayDefaults.trackerSightingRetentionSeconds
                || tracks.values.contains { $0.followed == identifier || $0.previous == identifier }
        }

        for deviceID in order {
            guard var track = tracks[deviceID], track.phase == .following, let last = track.lastReport,
                  now.timeIntervalSince(last) >= track.type.handoffQuiet
            else {
                continue
            }
            track.phase = .handoff
            track.handoffMinFirstSeen = last.addingTimeInterval(-AwayDefaults.trackerHandoffFirstSeenSlackSeconds)
            track.handoffDeadline = last.addingTimeInterval(track.handoffWindow)
            track.handoffCounter = nil
            tracks[deviceID] = track
        }

        var events = resolve(now: now)

        for deviceID in order {
            guard var track = tracks[deviceID] else {
                continue
            }
            if track.phase == .handoff, let deadline = track.handoffDeadline, now >= deadline {
                events.append(stopFollowing(&track))
            }
            if let window = track.returnWindow, now > window.end, track.phase == .searching || track.phase == .lost {
                track.returnWindow = nil
                track.phase = .lost
                events.append(.notFound(deviceID: deviceID))
            }
            tracks[deviceID] = track
        }
        // A tag that just went quiet or was not found can take a nearby tag now, before it reads as missing.
        return events + resolve(now: now)
    }

    public func status(forDeviceID deviceID: String, now: Date) -> TrackerStatus? {
        guard let track = tracks[deviceID] else {
            return nil
        }
        let heard = track.followed != nil
            && track.lastReport.map { now.timeIntervalSince($0) <= track.window } == true
        let searching = (track.phase == .searching || track.phase == .lost)
            && track.returnWindow.map { now <= $0.end } == true
        return TrackerStatus(
            sighting: heard ? .advertising(rssi: track.rssi ?? -127) : .notSeen,
            isSearching: searching,
            lastReport: track.lastReport
        )
    }

    /// Tags for the device picker: heard recently and not too weak, strongest first.
    public func nearbyTrackers(
        now: Date,
        minimumRSSI: Int = AwayDefaults.trackerListMinimumRSSI,
        limit: Int = AwayDefaults.trackerListLimit
    ) -> [NearbyTracker] {
        let list = sightings.compactMap { identifier, sighting -> NearbyTracker? in
            guard now.timeIntervalSince(sighting.lastSeen) <= sighting.type.pickerWindow,
                  sighting.rssi >= minimumRSSI
            else {
                return nil
            }
            return NearbyTracker(
                identifier: identifier,
                type: sighting.type,
                rssi: sighting.rssi,
                isFollowed: isFollowed(identifier),
                lastSeen: sighting.lastSeen,
                followedBy: tracks.first { $0.value.followed == identifier }?.key
            )
        }
        .sorted { lhs, rhs in
            lhs.rssi != rhs.rssi ? lhs.rssi > rhs.rssi : lhs.identifier < rhs.identifier
        }
        return Array(list.prefix(limit))
    }

    // MARK: - Matching

    private static func returnWindow(for type: TrackerType, at date: Date) -> DateInterval {
        DateInterval(
            start: date.addingTimeInterval(-AwayDefaults.trackerReturnLeadSeconds),
            end: date.addingTimeInterval(type.returnWindowAfter)
        )
    }

    private func stopFollowing(_ track: inout Track) -> TrackerEvent {
        if let followed = track.followed {
            track.previous = followed
            track.previousUntil = (track.lastReport ?? Date()).addingTimeInterval(AwayDefaults.trackerRevertSeconds)
        }
        track.followed = nil
        track.phase = .lost
        track.clearHandoff()
        return .stoppedFollowing(deviceID: track.deviceID)
    }

    private func isSettled(_ identifier: String, now: Date) -> Bool {
        guard let sighting = sightings[identifier] else {
            return false
        }
        return now.timeIntervalSince(sighting.firstSeen) >= AwayDefaults.trackerHandoffSettleSeconds
    }

    private func handoffCandidates(for track: Track, now: Date, taken: Set<String>) -> [(identifier: String, distance: Int)] {
        guard var minFirstSeen = track.handoffMinFirstSeen else {
            return []
        }
        // A new identity is always newer than the one it replaces, so rivals from the same identity change
        // cannot take over later.
        if let followed = track.followed, let current = sightings[followed] {
            minFirstSeen = max(minFirstSeen, current.firstSeen.addingTimeInterval(0.001))
        }
        let reference = track.rssi
        return sightings.compactMap { identifier, sighting -> (identifier: String, distance: Int)? in
            guard sighting.type == track.type,
                  !taken.contains(identifier),
                  identifier != track.followed,
                  sighting.firstSeen >= minFirstSeen,
                  now.timeIntervalSince(sighting.lastSeen) <= track.window
            else {
                return nil
            }
            if let hint = track.hint, sighting.hint != hint {
                return nil
            }
            if let wanted = track.handoffCounter, let counter = sighting.counter, counter < wanted {
                return nil
            }
            guard let reference else {
                return (identifier, 0)
            }
            let distance = abs(sighting.rssi - reference)
            guard distance <= AwayDefaults.trackerCandidateToleranceDB else {
                return nil
            }
            return (identifier, distance)
        }
        .sorted { lhs, rhs in
            lhs.distance != rhs.distance ? lhs.distance < rhs.distance : lhs.identifier < rhs.identifier
        }
    }

    private func returnCandidates(for track: Track, window: DateInterval, now: Date, taken: Set<String>) -> [String] {
        sightings.filter { identifier, sighting in
            sighting.type == track.type
                && !taken.contains(identifier)
                && window.contains(sighting.firstSeen)
                && sighting.rssi >= track.threshold + AwayDefaults.rangeHysteresis
                && now.timeIntervalSince(sighting.lastSeen) <= track.window
        }
        .sorted { lhs, rhs in
            let leftMatches = track.hint == nil || lhs.value.hint == track.hint
            let rightMatches = track.hint == nil || rhs.value.hint == track.hint
            if leftMatches != rightMatches {
                return leftMatches
            }
            if lhs.value.rssi != rhs.value.rssi {
                return lhs.value.rssi > rhs.value.rssi
            }
            return lhs.key < rhs.key
        }
        .map(\.key)
    }

    /// Tags of the track's kind heard clearly inside its range edge, strongest first, whenever they first
    /// reported. They must be as fresh as `isClearlyInRange` asks, or the follower would switch to a tag
    /// about to go stale and then away from it a second later, over and over.
    private func closeCandidates(for track: Track, now: Date, taken: Set<String>) -> [String] {
        sightings.filter { identifier, sighting in
            sighting.type == track.type
                && !taken.contains(identifier)
                && identifier != track.followed
                && sighting.rssi >= track.threshold + AwayDefaults.rangeHysteresis
                && now.timeIntervalSince(sighting.lastSeen) <= track.window - AwayDefaults.trackerDecisionMarginSeconds
                && isSettled(identifier, now: now)
        }
        .sorted { lhs, rhs in
            lhs.value.rssi != rhs.value.rssi ? lhs.value.rssi > rhs.value.rssi : lhs.key < rhs.key
        }
        .map(\.key)
    }

    /// Heard recently enough, and strong enough, that the reading cannot drop out of range before the next check.
    private func isClearlyInRange(_ track: Track, now: Date) -> Bool {
        guard let rssi = track.rssi, let last = track.lastReport, track.followed != nil else {
            return false
        }
        return now.timeIntervalSince(last) <= track.window - AwayDefaults.trackerDecisionMarginSeconds
            && rssi >= track.threshold + AwayDefaults.rangeHysteresis
    }

    /// After launch or a return, the return window picks the strongest arriving tag instead of the first heard.
    private func isPickingArrival(_ track: Track, now: Date) -> Bool {
        (track.phase == .searching || track.phase == .lost) && track.returnWindow.map { now <= $0.end } == true
    }

    private mutating func adopt(_ identifier: String, for deviceID: String, keepPrevious: Bool, now: Date) {
        guard var track = tracks[deviceID], let sighting = sightings[identifier] else {
            return
        }
        if keepPrevious, let followed = track.followed {
            track.previous = followed
            track.previousUntil = (track.lastReport ?? now).addingTimeInterval(AwayDefaults.trackerRevertSeconds)
        }
        track.phase = .following
        track.followed = identifier
        track.lastReport = sighting.lastSeen
        track.samples = sighting.samples
        track.hint = sighting.hint
        track.counter = sighting.counter ?? track.counter
        track.returnWindow = nil
        track.clearHandoff()
        tracks[deviceID] = track
    }

    private mutating func resolve(now: Date) -> [TrackerEvent] {
        var events: [TrackerEvent] = []
        var taken = Set(tracks.values.compactMap(\.followed))

        // Handoffs: the closest match across all tags in handoff wins first, so tags that change identity
        // together each keep their own new identity. A match must be known for a few seconds first, so a
        // closer identity that reports a moment later still gets its chance.
        var pending = order.filter { tracks[$0]?.phase == .handoff }
        while true {
            var best: (deviceID: String, distance: Int)?
            for deviceID in pending {
                guard let track = tracks[deviceID], let first = handoffCandidates(for: track, now: now, taken: taken).first else {
                    continue
                }
                if best == nil || first.distance < best!.distance {
                    best = (deviceID, first.distance)
                }
            }
            guard let best, let track = tracks[best.deviceID] else {
                break
            }
            pending.removeAll { $0 == best.deviceID }
            let candidates = handoffCandidates(for: track, now: now, taken: taken)
            guard let chosen = candidates.first else {
                continue
            }
            // Decide before the old identity's last report leaves its window, so waiting never reads as missing.
            let lastHeardLimit = (track.lastReport ?? now)
                .addingTimeInterval(track.window - AwayDefaults.trackerDecisionMarginSeconds)
            let decisionDeadline = min(track.handoffDeadline ?? now, lastHeardLimit)
            let atDeadline = now >= decisionDeadline
            if !atDeadline, !isSettled(chosen.identifier, now: now) {
                continue
            }
            // The close-tag rule below switches straight back from a candidate it doesn't count as close, so a tag
            // still clearly in range keeps its identity until it no longer is, instead of looping every second.
            if isClearlyInRange(track, now: now),
               !closeCandidates(for: track, now: now, taken: taken).contains(chosen.identifier) {
                continue
            }
            let closeCall = candidates.count > 1
                && candidates[1].distance - chosen.distance <= AwayDefaults.trackerTieMarginDB
            if closeCall, !atDeadline {
                continue
            }
            var pick = chosen.identifier
            if closeCall {
                // Out of time: of the close candidates, the one heard most recently is the likeliest to be alive.
                let tied = candidates.filter { $0.distance - chosen.distance <= AwayDefaults.trackerTieMarginDB }
                pick = tied.max { (sightings[$0.identifier]?.lastSeen ?? .distantPast) < (sightings[$1.identifier]?.lastSeen ?? .distantPast) }?.identifier ?? pick
            }
            if let followed = track.followed {
                taken.remove(followed)
            }
            adopt(pick, for: best.deviceID, keepPrevious: true, now: now)
            taken.insert(pick)
            events.append(.handedOff(deviceID: best.deviceID, closeCall: closeCall))
        }

        // Returns: tags arriving with you, strongest-known tag first. Lock Anyway listens for a short while
        // before choosing, so the strongest arriving tag wins rather than the first one heard.
        let returning = order
            .compactMap { tracks[$0] }
            .filter { ($0.phase == .searching || $0.phase == .lost) && ($0.returnWindow.map { now <= $0.end } ?? false) }
            .sorted { ($0.rssi ?? -127) > ($1.rssi ?? -127) }
        for track in returning {
            guard let window = track.returnWindow,
                  now >= min(window.end, window.start.addingTimeInterval(AwayDefaults.trackerReturnLeadSeconds + track.type.returnCollect)),
                  let chosen = returnCandidates(for: track, window: window, now: now, taken: taken).first,
                  isSettled(chosen, now: now)
            else {
                continue
            }
            adopt(chosen, for: track.deviceID, keepPrevious: false, now: now)
            taken.insert(chosen)
            events.append(.found(deviceID: track.deviceID))
        }

        // Tags name no owner, and with several SmartTags around, identity matching drifts to the wrong one. So
        // whenever the followed identity is not clearly inside the range edge, any tag of its kind that is
        // counts as this one. A wrong pick can only keep the normal delay; a missed one locks you out.
        for deviceID in order {
            guard let track = tracks[deviceID],
                  !isPickingArrival(track, now: now),
                  !isClearlyInRange(track, now: now),
                  let chosen = closeCandidates(for: track, now: now, taken: taken).first
            else {
                continue
            }
            let wasFollowing = track.followed != nil
            if let followed = track.followed {
                taken.remove(followed)
            }
            // The identity left behind must not win the tag back when it reports again.
            adopt(chosen, for: deviceID, keepPrevious: false, now: now)
            tracks[deviceID]?.previous = nil
            tracks[deviceID]?.previousUntil = nil
            taken.insert(chosen)
            events.append(wasFollowing ? .switchedToCloserTag(deviceID: deviceID) : .found(deviceID: deviceID))
        }
        return events
    }
}

/// What the away monitor shows and decides for a trusted tag.
public struct TrackerReading: Equatable {
    public var observation: PresenceObservation
    public var text: String
    /// A tag that is not heard is missing as soon as its report window passes; the window is the grace.
    public var grace: TimeInterval
    public var inRange: Bool

    public init(observation: PresenceObservation, text: String, grace: TimeInterval, inRange: Bool) {
        self.observation = observation
        self.text = text
        self.grace = grace
        self.inRange = inRange
    }
}

public enum TrackerPresence {
    public static func reading(status: TrackerStatus?, threshold: Int, wasInRange: Bool) -> TrackerReading {
        guard let status else {
            return TrackerReading(observation: .unknown, text: "Searching\u{2026}", grace: AwayDefaults.graceSeconds, inRange: false)
        }
        if status.isSearching, status.sighting == .notSeen {
            return TrackerReading(observation: .unknown, text: "Searching\u{2026}", grace: AwayDefaults.graceSeconds, inRange: false)
        }
        guard let rssi = status.sighting.rssi else {
            return TrackerReading(observation: .missing, text: "Not nearby", grace: 0, inRange: false)
        }
        let strength = SignalFormatter.dBm(rssi)
        if BLEProximity.isInRange(status.sighting, threshold: threshold, wasInRange: wasInRange) {
            return TrackerReading(observation: .present, text: "Nearby \(strength)", grace: AwayDefaults.graceSeconds, inRange: true)
        }
        return TrackerReading(observation: .missing, text: "Out of range (\(strength))", grace: AwayDefaults.graceSeconds, inRange: false)
    }
}
