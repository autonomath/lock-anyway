import CoreBluetooth
import Foundation

public enum BluetoothRadioState: Equatable {
    case starting
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported
}

enum BluetoothAccess {
    static var isDenied: Bool {
        switch CBManager.authorization {
        case .denied, .restricted:
            return true
        default:
            return false
        }
    }

    static var isNotDetermined: Bool {
        CBManager.authorization == .notDetermined
    }
}

public struct NearbyBLEDevice: Equatable, Identifiable {
    public var identifier: UUID
    public var name: String?
    public var model: String?
    public var rssi: Int
    public var isApple: Bool
    public var isResolving: Bool
    /// Bluetooth company identifier from the broadcast, such as 0x004C for Apple.
    public var companyID: UInt16?
    /// For Apple broadcasts, the message type, such as 0x07 for AirPods or Beats.
    public var appleType: UInt8?
    /// When this device's broadcast was last heard. Set for the radar only.
    public var lastSeen: Date?

    public init(
        identifier: UUID,
        name: String?,
        model: String?,
        rssi: Int,
        isApple: Bool,
        isResolving: Bool,
        companyID: UInt16? = nil,
        appleType: UInt8? = nil,
        lastSeen: Date? = nil
    ) {
        self.identifier = identifier
        self.name = name
        self.model = model
        self.rssi = rssi
        self.isApple = isApple
        self.isResolving = isResolving
        self.companyID = companyID
        self.appleType = appleType
        self.lastSeen = lastSeen
    }

    public var id: UUID {
        identifier
    }

    public var displayName: String {
        name ?? (isApple ? "Apple device" : "Unnamed device")
    }

    /// The product when it can be told, such as "iPhone 15 Pro Max", with the broadcast name underneath.
    public var label: DeviceLabel {
        DeviceNaming.label(name: name, model: model, companyID: companyID, appleType: appleType)
    }

    public var symbol: String {
        let kind = DeviceKindClassifier.kind(name: name, model: model, companyID: companyID, appleType: appleType)
        return DeviceKindClassifier.symbol(for: kind, name: name, model: model)
    }

    public var detail: String {
        var parts: [String] = []
        if let subtitle = label.subtitle {
            parts.append(subtitle)
        } else if name == nil, isResolving {
            parts.append("Reading name\u{2026}")
        }
        parts.append(SignalFormatter.dBm(rssi))
        return parts.joined(separator: " \u{00B7} ")
    }
}

public struct BLETrackingStatus: Equatable {
    public var sighting: BLESighting
    public var hasBeenSeen: Bool
    /// When the device's broadcast was last heard; nil while connected.
    public var lastHeard: Date? = nil
}

/// Tracks trusted BLE devices such as an iPhone or Apple Watch by keeping a connection open and reading
/// its signal strength, and lists nearby devices for the device picker. Creating it starts Bluetooth use,
/// so macOS may ask for Bluetooth access the first time.
/// Main thread only. The central manager delivers on the main queue, and the conformances check that at run time.
@MainActor
public final class BLEProximityTracker: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private static let deviceInformationService = CBUUID(string: "180A")
    private static let modelNumberCharacteristic = CBUUID(string: "2A24")
    private static let maximumProbes = 3
    private static let probeTimeout: TimeInterval = 6
    private static let scanWindowSeconds: TimeInterval = 10
    private static let scanPauseSeconds: TimeInterval = 20
    private static let smartTagService = CBUUID(string: TrackerAdvertisement.smartTagServiceUUID)

    private enum ScanMode: Equatable {
        case off
        /// Only SmartTag broadcasts, which the Bluetooth controller filters cheaply.
        case smartTags
        case all
    }

    private final class Tracked {
        var device: TrustedDevice
        var peripheral: CBPeripheral?
        var isConnected = false
        var rssiSamples: [Int] = []
        var lostSince: Date
        var lastAdvertisement: (rssi: Int, at: Date)?
        var hasBeenSeen = false
        var retryAt: Date?

        init(device: TrustedDevice, now: Date) {
            self.device = device
            self.lostSince = now
        }
    }

    private struct Discovery {
        var peripheral: CBPeripheral
        var name: String?
        var isApple: Bool
        var samples: [Int]
        var lastSeen: Date
        var companyID: UInt16?
        var appleType: UInt8?
        var isConnectable = false

        var rssi: Int {
            BLEProximity.smoothed(samples) ?? -127
        }
    }

    private struct Identity {
        var name: String?
        var model: String?
        var resolvedAt: Date
    }

    private struct Probe {
        var peripheral: CBPeripheral
        var startedAt: Date
        var model: String?
    }

    public var onChange: (() -> Void)?
    public var onRadioStateChange: ((BluetoothRadioState) -> Void)?
    public var onIdentityChange: ((_ oldID: String, _ newID: String) -> Void)?
    public var log: ((String) -> Void)?
    /// Finding a device again under a new identity happens only while someone is using this Mac, when the
    /// owner's device is most likely the one nearby.
    public var isUserActive: (() -> Bool)?

    public private(set) var radioState: BluetoothRadioState = .starting
    public private(set) var nearby: [NearbyBLEDevice] = []
    /// Item trackers for the device picker, strongest first.
    public private(set) var nearbyTrackers: [NearbyTracker] = []

    private var central: CBCentralManager?
    private var tracked: [UUID: Tracked] = [:]
    private var discoveries: [UUID: Discovery] = [:]
    private var identities: [UUID: Identity] = [:]
    private var probes: [UUID: Probe] = [:]
    private var follower = TrackerFollower()
    private var trackerNames: [String: String] = [:]
    private var trackerTypes: Set<TrackerType> = []
    /// Names of trusted paired devices, which also count as nearby from a broadcast carrying their name.
    private var accessoryNames: [String] = []
    private var pickerActive = false
    private var scanMode: ScanMode = .off
    private var scanWindowEnd: Date?
    private var windowStartedAt: Date?
    private var nextScanWindow = Date.distantPast
    private var maintenanceTimer: Timer?
    private var rssiTimer: Timer?
    private var lastNearbyPublish = Date.distantPast
    private var lastTrackerPublish = Date.distantPast
    private var ambiguityLogged: Set<String> = []

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }

    public func start() {
        guard central == nil else {
            return
        }

        central = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )

        let maintenance = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.maintain()
            }
        }
        RunLoop.main.add(maintenance, forMode: .common)
        maintenanceTimer = maintenance

        let rssi = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.readConnectedRSSI()
            }
        }
        RunLoop.main.add(rssi, forMode: .common)
        rssiTimer = rssi
    }

    public func stop() {
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
        rssiTimer?.invalidate()
        rssiTimer = nil

        if let central {
            if scanMode != .off {
                central.stopScan()
            }
            for entry in tracked.values {
                if let peripheral = entry.peripheral {
                    central.cancelPeripheralConnection(peripheral)
                }
            }
            for probe in probes.values {
                central.cancelPeripheralConnection(probe.peripheral)
            }
            central.delegate = nil
        }

        central = nil
        tracked.removeAll()
        discoveries.removeAll()
        identities.removeAll()
        probes.removeAll()
        follower = TrackerFollower()
        trackerNames = [:]
        trackerTypes = []
        nearby = []
        nearbyTrackers = []
        scanMode = .off
        pickerActive = false
        scanWindowEnd = nil
        windowStartedAt = nil
        radioState = .starting
    }

    public func setTrackedDevices(_ devices: [TrustedDevice]) {
        let now = Date()
        var updated: [UUID: Tracked] = [:]
        for device in devices where device.kind == .ble {
            guard let identifier = UUID(uuidString: device.id) else {
                continue
            }
            if let existing = tracked[identifier] {
                existing.device = device
                updated[identifier] = existing
            } else {
                updated[identifier] = Tracked(device: device, now: now)
            }
        }

        for (identifier, entry) in tracked where updated[identifier] == nil {
            if let peripheral = entry.peripheral, probes[identifier] == nil {
                central?.cancelPeripheralConnection(peripheral)
            }
        }

        tracked = updated
        accessoryNames = devices.filter { $0.kind == .accessory }.map(\.name)

        let trackers = devices.filter { $0.kind == .tracker && $0.trackerType != nil }
        trackerNames = Dictionary(trackers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        trackerTypes = Set(trackers.compactMap(\.trackerType))
        follower.setTrackers(trackers, now: now)

        attachTrackedPeripherals()
        updateScanning(now: now)
    }

    public func status(forDeviceID id: String) -> BLETrackingStatus? {
        guard let identifier = UUID(uuidString: id), let entry = tracked[identifier] else {
            return nil
        }

        let sighting: BLESighting
        if entry.isConnected {
            sighting = .connected(rssi: BLEProximity.smoothed(entry.rssiSamples))
        } else if let advertisement = entry.lastAdvertisement,
                  Date().timeIntervalSince(advertisement.at) <= AwayDefaults.advertisementFreshnessSeconds {
            sighting = .advertising(rssi: advertisement.rssi)
        } else {
            sighting = .notSeen
        }
        return BLETrackingStatus(
            sighting: sighting,
            hasBeenSeen: entry.hasBeenSeen,
            lastHeard: entry.isConnected ? nil : entry.lastAdvertisement?.at
        )
    }

    /// The latest broadcast whose name matches a trusted paired device. Phones change their Bluetooth address,
    /// so several broadcasts can carry the name; the most recent one wins.
    public func lastBroadcast(named name: String) -> (rssi: Int, at: Date)? {
        discoveries
            .filter { identifier, discovery in SignalRadar.nameMatches(discovery.name ?? identities[identifier]?.name, accessory: name) }
            .max { $0.value.lastSeen < $1.value.lastSeen }
            .map { ($0.value.rssi, $0.value.lastSeen) }
    }

    public func trackerStatus(forDeviceID id: String) -> TrackerStatus? {
        follower.status(forDeviceID: id, now: Date())
    }

    /// Every Bluetooth device heard in the last 10 seconds, named or not, for the signal radar.
    public func radarDevices() -> [NearbyBLEDevice] {
        let now = Date()
        return discoveries.compactMap { identifier, discovery -> NearbyBLEDevice? in
            guard now.timeIntervalSince(discovery.lastSeen) <= 10 else {
                return nil
            }
            let identity = identities[identifier]
            return NearbyBLEDevice(
                identifier: identifier,
                name: discovery.name ?? identity?.name,
                model: identity?.model,
                rssi: discovery.rssi,
                isApple: discovery.isApple,
                isResolving: probes[identifier] != nil,
                companyID: discovery.companyID,
                appleType: discovery.appleType,
                lastSeen: discovery.lastSeen
            )
        }
    }

    /// Every tag heard recently, for the signal radar.
    public func radarTrackers() -> [NearbyTracker] {
        follower.nearbyTrackers(now: Date(), minimumRSSI: -100, limit: 40)
    }

    /// Starts following the tag identity picked in the device picker.
    public func followTracker(deviceID: String, identifier: String) {
        follower.follow(deviceID: deviceID, identifier: identifier)
        publishNearbyTrackers(force: true)
        onChange?()
    }

    /// Call when you come back to the Mac, so a tag arriving with you is accepted as yours.
    public func noteUserReturned(at date: Date = Date()) {
        guard !trackerNames.isEmpty else {
            return
        }
        logTrackerEvents(follower.userReturned(at: date))
        onChange?()
    }

    public func beginPicker() {
        pickerActive = true
        updateScanning(now: Date())
        publishNearby(force: true)
        publishNearbyTrackers(force: true)
    }

    public func endPicker() {
        pickerActive = false
        nearby = []
        nearbyTrackers = []
        updateScanning(now: Date())
    }

    // MARK: - CBCentralManagerDelegate

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let newState: BluetoothRadioState
        switch central.state {
        case .poweredOn:
            newState = .poweredOn
        case .poweredOff:
            newState = .poweredOff
        case .unauthorized:
            newState = .unauthorized
        case .unsupported:
            newState = .unsupported
        default:
            newState = .starting
        }

        let oldState = radioState
        radioState = newState
        let now = Date()

        if newState == .poweredOn {
            attachTrackedPeripherals()
            updateScanning(now: now)
        } else {
            scanMode = .off
            scanWindowEnd = nil
            windowStartedAt = nil
            probes.removeAll()
            for entry in tracked.values {
                if entry.isConnected {
                    entry.lostSince = now
                }
                entry.isConnected = false
                entry.rssiSamples = []
                entry.peripheral = nil
            }
        }

        if oldState != newState {
            onRadioStateChange?(newState)
        }
        onChange?()
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssi = RSSI.intValue
        guard rssi < 0 else {
            return
        }

        let now = Date()
        let identifier = peripheral.identifier
        let manufacturer = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data

        // Item trackers are followed from their broadcasts only. They never reach the Nearby list or the name
        // lookups, so Lock Anyway never connects to a tag.
        if tracked[identifier] == nil {
            let serviceData = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data]) ?? [:]
            let keyedServiceData = Dictionary(serviceData.map { ($0.key.uuidString, $0.value) }, uniquingKeysWith: { first, _ in first })
            if let tag = TrackerAdvertisement.parse(manufacturerData: manufacturer, serviceData: keyedServiceData) {
                handleTrackerReport(identifier: identifier.uuidString, advertisement: tag, rssi: rssi, at: now)
                return
            }
        }

        let isApple = manufacturer.map { data in
            data.count >= 2 && data[data.startIndex] == 0x4C && data[data.startIndex + 1] == 0x00
        } ?? false
        let advertisedName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name

        var discovery = discoveries[identifier]
            ?? Discovery(peripheral: peripheral, name: nil, isApple: false, samples: [], lastSeen: now)
        discovery.peripheral = peripheral
        if let advertisedName, !advertisedName.isEmpty {
            discovery.name = advertisedName
        }
        discovery.isApple = discovery.isApple || isApple
        discovery.isConnectable = discovery.isConnectable || (advertisementData[CBAdvertisementDataIsConnectable] as? Bool ?? false)
        if let manufacturer, manufacturer.count >= 2 {
            let bytes = [UInt8](manufacturer.prefix(3))
            discovery.companyID = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
            if isApple, bytes.count >= 3 {
                discovery.appleType = bytes[2]
            }
        }
        discovery.samples.append(rssi)
        if discovery.samples.count > 5 {
            discovery.samples.removeFirst(discovery.samples.count - 5)
        }
        discovery.lastSeen = now
        discoveries[identifier] = discovery

        if let entry = tracked[identifier] {
            entry.lastAdvertisement = (discovery.rssi, now)
            entry.hasBeenSeen = true
            if entry.peripheral == nil {
                entry.peripheral = peripheral
            }
            if !entry.isConnected, peripheral.state == .disconnected, radioState == .poweredOn {
                peripheral.delegate = self
                central.connect(peripheral, options: nil)
            }
        } else if shouldResolve(discovery, identifier: identifier, now: now) {
            startProbe(peripheral)
        }

        if pickerActive {
            publishNearby()
        }
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let identifier = peripheral.identifier
        if let entry = tracked[identifier] {
            entry.peripheral = peripheral
            entry.isConnected = true
            entry.hasBeenSeen = true
            entry.retryAt = nil
            entry.rssiSamples = []
            probes[identifier] = nil
            peripheral.delegate = self
            peripheral.readRSSI()
            log?("\(entry.device.name) connected over Bluetooth")
            updateScanning(now: Date())
            onChange?()
            return
        }

        if probes[identifier] != nil {
            peripheral.delegate = self
            peripheral.discoverServices([Self.deviceInformationService])
            return
        }

        central.cancelPeripheralConnection(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if let entry = tracked[peripheral.identifier] {
            entry.retryAt = Date().addingTimeInterval(5)
            return
        }
        finishProbe(peripheral.identifier)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let identifier = peripheral.identifier
        if let entry = tracked[identifier] {
            let wasConnected = entry.isConnected
            entry.isConnected = false
            entry.rssiSamples = []
            if wasConnected {
                entry.lostSince = Date()
                log?("\(entry.device.name) disconnected over Bluetooth")
            }
            if radioState == .poweredOn {
                central.connect(peripheral, options: nil)
            }
            updateScanning(now: Date())
            onChange?()
            return
        }
        finishProbe(identifier)
    }

    // MARK: - CBPeripheralDelegate

    public func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard error == nil, let entry = tracked[peripheral.identifier], entry.isConnected else {
            return
        }
        let value = RSSI.intValue
        guard value < 0 else {
            return
        }
        entry.rssiSamples.append(value)
        if entry.rssiSamples.count > 5 {
            entry.rssiSamples.removeFirst(entry.rssiSamples.count - 5)
        }
        onChange?()
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard probes[peripheral.identifier] != nil else {
            return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.deviceInformationService }) else {
            finishProbe(peripheral.identifier)
            return
        }
        peripheral.discoverCharacteristics([Self.modelNumberCharacteristic], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard probes[peripheral.identifier] != nil else {
            return
        }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.modelNumberCharacteristic }) else {
            finishProbe(peripheral.identifier)
            return
        }
        peripheral.readValue(for: characteristic)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard var probe = probes[peripheral.identifier] else {
            return
        }
        if characteristic.uuid == Self.modelNumberCharacteristic,
           let data = characteristic.value,
           let model = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: CharacterSet.controlCharacters.union(.whitespaces)),
           !model.isEmpty {
            probe.model = model
            probes[peripheral.identifier] = probe
        }
        finishProbe(peripheral.identifier)
    }

    // MARK: - Tracking

    private func attachTrackedPeripherals() {
        guard let central, radioState == .poweredOn else {
            return
        }

        for (identifier, entry) in tracked where !entry.isConnected {
            if entry.peripheral == nil {
                entry.peripheral = central.retrievePeripherals(withIdentifiers: [identifier]).first
                    ?? discoveries[identifier]?.peripheral
            }
            guard let peripheral = entry.peripheral, peripheral.state != .connecting else {
                continue
            }
            peripheral.delegate = self
            central.connect(peripheral, options: nil)
        }
    }

    private func readConnectedRSSI() {
        for entry in tracked.values where entry.isConnected {
            entry.peripheral?.readRSSI()
        }
    }

    private func maintain() {
        let now = Date()

        if !trackerNames.isEmpty || pickerActive {
            let events = follower.tick(now: now)
            logTrackerEvents(events)
            if pickerActive {
                publishNearbyTrackers()
            }
            if !events.isEmpty {
                onChange?()
            }
        }

        for (identifier, probe) in probes where now.timeIntervalSince(probe.startedAt) > Self.probeTimeout {
            finishProbe(identifier)
        }

        if let central, radioState == .poweredOn {
            for entry in tracked.values where !entry.isConnected {
                guard let retryAt = entry.retryAt, retryAt <= now else {
                    continue
                }
                entry.retryAt = nil
                if let peripheral = entry.peripheral, peripheral.state == .disconnected {
                    central.connect(peripheral, options: nil)
                }
            }
            if tracked.values.contains(where: { $0.peripheral == nil }) {
                attachTrackedPeripherals()
            }
        }

        discoveries = discoveries.filter { identifier, discovery in
            tracked[identifier] != nil || now.timeIntervalSince(discovery.lastSeen) < 120
        }
        identities = identities.filter { now.timeIntervalSince($0.value.resolvedAt) < 900 }

        updateScanning(now: now)
        if pickerActive {
            publishNearby()
        }
    }

    /// Scans continuously while the picker is open or an item tracker is trusted, and in 10-second windows every
    /// 30 seconds while a trusted device is not connected, so a device that only advertises can still be seen.
    /// With only SmartTags trusted, the scan is limited to SmartTag broadcasts, which costs far less.
    private func updateScanning(now: Date) {
        guard let central, radioState == .poweredOn else {
            scanMode = .off
            return
        }

        let anyLost = tracked.values.contains { !$0.isConnected }
        // shortcut: listens continuously for trusted paired devices' names even while they are connected; pass connection state in if the scan's battery cost matters.
        var wantsScan = pickerActive || !accessoryNames.isEmpty
        if anyLost {
            if let end = scanWindowEnd {
                if now < end {
                    wantsScan = true
                } else {
                    concludeRediscoveryWindow(now: now)
                    scanWindowEnd = nil
                    nextScanWindow = now.addingTimeInterval(Self.scanPauseSeconds)
                }
            } else if now >= nextScanWindow {
                scanWindowEnd = now.addingTimeInterval(Self.scanWindowSeconds)
                windowStartedAt = now
                wantsScan = true
            }
        } else {
            scanWindowEnd = nil
            windowStartedAt = nil
        }

        let desired: ScanMode
        if wantsScan || trackerTypes.contains(.findMy) {
            desired = .all
        } else if trackerTypes.contains(.smartTag) {
            desired = .smartTags
        } else {
            desired = .off
        }
        guard desired != scanMode else {
            return
        }

        if scanMode != .off {
            central.stopScan()
        }
        let options = [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        switch desired {
        case .off:
            break
        case .smartTags:
            central.scanForPeripherals(withServices: [Self.smartTagService], options: options)
        case .all:
            central.scanForPeripherals(withServices: nil, options: options)
        }
        scanMode = desired
    }

    // MARK: - Item trackers

    private func handleTrackerReport(identifier: String, advertisement: TrackerAdvertisement, rssi: Int, at now: Date) {
        let wasFollowed = follower.isFollowed(identifier)
        let events = follower.report(identifier: identifier, advertisement: advertisement, rssi: rssi, at: now)
        logTrackerEvents(events)
        if pickerActive {
            publishNearbyTrackers()
        }
        if wasFollowed || !events.isEmpty {
            onChange?()
        }
    }

    private func publishNearbyTrackers(force: Bool = false) {
        let now = Date()
        guard pickerActive else {
            return
        }
        guard force || now.timeIntervalSince(lastTrackerPublish) >= 0.5 else {
            return
        }
        lastTrackerPublish = now
        let list = follower.nearbyTrackers(now: now)
        if list != nearbyTrackers {
            nearbyTrackers = list
            onChange?()
        }
    }

    private func logTrackerEvents(_ events: [TrackerEvent]) {
        for event in events {
            switch event {
            case .handedOff(let deviceID, let closeCall):
                if closeCall {
                    log?("Two tags could be your \(trackerName(deviceID)); using the closer one")
                }
                log?("Following \(trackerName(deviceID)) under a new Bluetooth identity")
            case .revertedToEarlierIdentity(let deviceID):
                log?("Heard \(trackerName(deviceID)) again under its earlier Bluetooth identity")
            case .stoppedFollowing(let deviceID):
                log?("\(trackerName(deviceID)) went quiet")
            case .found(let deviceID):
                log?("Found \(trackerName(deviceID)) nearby")
            case .switchedToCloserTag(let deviceID):
                log?("Following the \(trackerName(deviceID)) next to you; the one it followed was not clearly in range")
            case .notFound(let deviceID):
                log?("\(trackerName(deviceID)) did not arrive with you")
            }
        }
    }

    private func trackerName(_ deviceID: String) -> String {
        trackerNames[deviceID] ?? "tag"
    }

    private func isLostForRediscovery(_ entry: Tracked, now: Date) -> Bool {
        guard !entry.isConnected, now.timeIntervalSince(entry.lostSince) >= AwayDefaults.rediscoveryAfterSeconds else {
            return false
        }
        if let advertisement = entry.lastAdvertisement,
           now.timeIntervalSince(advertisement.at) < AwayDefaults.rediscoveryAfterSeconds {
            return false
        }
        return true
    }

    /// Phones and watches change their Bluetooth address over time. When a trusted device has been lost for
    /// a minute, adopt a nearby device with the same name and model, but only if exactly one matches.
    private func concludeRediscoveryWindow(now: Date) {
        guard let windowStart = windowStartedAt else {
            return
        }
        windowStartedAt = nil

        guard isUserActive?() == true else {
            return
        }

        let lost = tracked.filter { isLostForRediscovery($0.value, now: now) }
        guard !lost.isEmpty else {
            return
        }

        for (oldIdentifier, entry) in lost {
            let wantedName = entry.device.name.lowercased()
            let candidates = discoveries.filter { identifier, discovery in
                guard tracked[identifier] == nil,
                      discovery.lastSeen >= windowStart,
                      discovery.rssi >= entry.device.rangeThreshold + AwayDefaults.rangeHysteresis
                else {
                    return false
                }
                let identity = identities[identifier]
                guard let name = (discovery.name ?? identity?.name)?.lowercased(), name == wantedName else {
                    return false
                }
                if let model = entry.device.model {
                    return identity?.model == model
                }
                return true
            }

            if candidates.count > 1 {
                if !ambiguityLogged.contains(entry.device.id) {
                    ambiguityLogged.insert(entry.device.id)
                    log?("Several nearby devices match \(entry.device.name); waiting for one clear match")
                }
                continue
            }
            guard let (newIdentifier, discovery) = candidates.first else {
                continue
            }
            adopt(entry, from: oldIdentifier, to: newIdentifier, peripheral: discovery.peripheral)
        }
    }

    private func adopt(_ entry: Tracked, from oldIdentifier: UUID, to newIdentifier: UUID, peripheral: CBPeripheral) {
        if let old = entry.peripheral {
            central?.cancelPeripheralConnection(old)
        }
        tracked[oldIdentifier] = nil
        ambiguityLogged.remove(entry.device.id)
        entry.device.id = newIdentifier.uuidString
        entry.peripheral = peripheral
        entry.hasBeenSeen = true
        tracked[newIdentifier] = entry
        log?("Found \(entry.device.name) again under a new Bluetooth identity")

        if radioState == .poweredOn, peripheral.state == .disconnected {
            peripheral.delegate = self
            central?.connect(peripheral, options: nil)
        }
        onIdentityChange?(oldIdentifier.uuidString, newIdentifier.uuidString)
        onChange?()
    }

    // MARK: - Name resolution

    private func needsRediscovery(now: Date) -> Bool {
        tracked.values.contains { isLostForRediscovery($0, now: now) }
    }

    private func shouldResolve(_ discovery: Discovery, identifier: UUID, now: Date) -> Bool {
        guard pickerActive || (needsRediscovery(now: now) && isUserActive?() == true) else {
            return false
        }
        // Galaxy phones broadcast no name, but report it once connected, like Apple devices.
        guard discovery.isApple || (discovery.companyID == 0x0075 && discovery.isConnectable),
              probes[identifier] == nil,
              identities[identifier] == nil,
              discovery.rssi >= AwayDefaults.resolveMinimumRSSI
        else {
            return false
        }
        return probes.count < Self.maximumProbes
    }

    private func startProbe(_ peripheral: CBPeripheral) {
        guard let central, radioState == .poweredOn else {
            return
        }
        probes[peripheral.identifier] = Probe(peripheral: peripheral, startedAt: Date(), model: nil)
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
        if pickerActive {
            publishNearby(force: true)
        }
    }

    private func finishProbe(_ identifier: UUID) {
        guard let probe = probes.removeValue(forKey: identifier) else {
            return
        }

        let name = probe.peripheral.name
        identities[identifier] = Identity(name: name, model: probe.model, resolvedAt: Date())
        if var discovery = discoveries[identifier], discovery.name == nil, let name, !name.isEmpty {
            discovery.name = name
            discoveries[identifier] = discovery
        }
        if tracked[identifier] == nil, probe.peripheral.state != .disconnected {
            central?.cancelPeripheralConnection(probe.peripheral)
        }
        if pickerActive {
            publishNearby(force: true)
        }
    }

    private func publishNearby(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastNearbyPublish) >= 0.5 else {
            return
        }
        lastNearbyPublish = now

        let list = discoveries.compactMap { identifier, discovery -> NearbyBLEDevice? in
            guard now.timeIntervalSince(discovery.lastSeen) <= 10 else {
                return nil
            }
            let identity = identities[identifier]
            let name = discovery.name ?? identity?.name
            let resolving = probes[identifier] != nil
            guard name != nil || resolving else {
                return nil
            }
            return NearbyBLEDevice(
                identifier: identifier,
                name: name,
                model: identity?.model,
                rssi: discovery.rssi,
                isApple: discovery.isApple,
                isResolving: resolving,
                companyID: discovery.companyID,
                appleType: discovery.appleType
            )
        }
        .sorted { lhs, rhs in
            let left = Int((Double(lhs.rssi) / 5).rounded(.down))
            let right = Int((Double(rhs.rssi) / 5).rounded(.down))
            if left != right {
                return left > right
            }
            return lhs.identifier.uuidString < rhs.identifier.uuidString
        }

        let trimmed = Array(list.prefix(15))
        if trimmed != nearby {
            nearby = trimmed
            onChange?()
        }
    }
}
