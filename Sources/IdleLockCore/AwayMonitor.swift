import AppKit
import Combine
import Foundation

/// Decides whether the user has stepped away, based on trusted Bluetooth devices and trusted networks.
/// Readers start only while away mode needs them, so Bluetooth and Location are never touched until the
/// user turns the feature on and picks a device or network.
///
/// Main thread only: SwiftUI observes it, and changing it from another thread can freeze the app.
/// The idle monitor reaches it through AwayScheduleSource, which checks the thread at run time.
@MainActor
final class AwayMonitor: ObservableObject, @preconcurrency AwayScheduleSource {
    private struct Reading {
        var observation: PresenceObservation
        var text: String
        var needsBluetoothAccess = false
        /// How long the signal may be missing before it counts as gone. Nil uses the device's own "counts as gone after" time.
        var grace: TimeInterval?
        /// Why the device reads as missing. Nil uses the device's usual reason.
        var awayReason: String?
        var absence: DeviceSignal.Absence?
    }

    @Published private(set) var status = AwayStatus()
    /// The rule and today's decision in words. Nil while away mode is off or has nothing to watch.
    @Published private(set) var explanation: AwayExplanation?
    @Published private(set) var deviceRows: [TrustedDeviceRow] = []
    @Published private(set) var networkRows: [TrustedNetworkRow] = []
    @Published private(set) var currentNetwork: CurrentNetwork?
    @Published private(set) var pickerAccessories: [PairedAccessory] = []
    @Published private(set) var pickerNearby: [NearbyBLEDevice] = []
    @Published private(set) var pickerTrackers: [NearbyTracker] = []
    /// Devices and tags for the signal radar, strongest first. Empty while the radar is closed.
    @Published private(set) var radarBlips: [RadarBlip] = []
    @Published private(set) var bluetoothNotice: String?
    /// Wi-Fi network name that became readable after Location access was granted.
    @Published private(set) var pendingNetworkName: String?

    var onAwayChange: ((AwayChange) -> Void)?
    var onStatusChange: (() -> Void)?
    /// Tells the user when a trusted device or network goes missing, and when away mode pauses.
    var onNotice: ((AwayNoticeEvent) -> Void)?

    private let settings: AppSettings
    private let logger: IdleLockLogger
    private var accessoryReader: PairedAccessoryReader?
    private var bleTracker: BLEProximityTracker?
    private var networkReader: TrustedNetworkReader?
    private var locationRequester: LocationPermissionRequester?
    private var deviceTrackers: [String: PresenceTracker] = [:]
    private var bleInRange: [String: Bool] = [:]
    /// When each trusted paired device's name broadcast was last heard, kept after the scanner forgets it.
    private var accessoryHeard: [String: Date] = [:]
    /// When each trusted device was heard over the last half hour, at most once per check, with its signal and
    /// when it counted as gone.
    private var heardHistories: [String: HeardHistory] = [:]
    private var noticeDeviceAdvice: AwayNotice.DeviceAdvice?
    private var networkTracker = PresenceTracker()
    private var nagGuard = AwayNagGuard()
    /// True while a pause Lock Anyway started on its own has lapsed because the Mac sits idle.
    private var pauseLapsed = false
    /// Set while the user's own Pause Away Mode choice is being applied, so a running countdown closes quietly.
    private var pendingClearCause: AwayClearCause?
    private var settleUntil: Date?
    private var lastTick: Date?
    private var lastTickUptime: TimeInterval?
    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var unlockObserver: NSObjectProtocol?
    private let idleReader = HIDIdleReader()
    private var lastIdleSeconds: TimeInterval?
    private var pickerOpen = false
    private var radarOpen = false
    private var radarTimer: Timer?
    private var wifiSightings: [WiFiSighting] = []
    private var wifiInterfaceNames: Set<String> = []
    private var wifiReadAt: Date?
    private var scanSessionActive = false
    private var preferencesOpen = false
    private var currentAway = AwayState.notAway

    init(settings: AppSettings, logger: IdleLockLogger) {
        self.settings = settings
        self.logger = logger
    }

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }

    var awayState: AwayState {
        currentAway
    }

    func start() {
        settle()
        if wakeObserver == nil {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.settle()
                    self?.userReturned()
                    self?.evaluate()
                }
            }
        }
        if unlockObserver == nil {
            unlockObserver = DistributedNotificationCenter.default().addObserver(
                forName: Notification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.userReturned()
                }
            }
        }
        if settings.awayModeEnabled {
            logger.log("Away mode on with \(settings.trustedDevices.count) trusted device(s) and \(settings.trustedNetworks.count) trusted network(s)")
        }
        reconfigure()
        evaluate()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        if let unlockObserver {
            DistributedNotificationCenter.default().removeObserver(unlockObserver)
            self.unlockObserver = nil
        }
        accessoryReader?.stop()
        accessoryReader = nil
        bleTracker?.stop()
        bleTracker = nil
        networkReader?.stop()
        networkReader = nil
    }

    // MARK: - Settings

    func setEnabled(_ enabled: Bool) {
        guard enabled != settings.awayModeEnabled else {
            return
        }
        settings.setAwayModeEnabled(enabled)
        logger.log(enabled ? "Away mode turned on" : "Away mode turned off")
        if enabled {
            settle()
        } else {
            nagGuard = AwayNagGuard()
        }
        reconfigure()
        evaluate()
        onStatusChange?()
    }

    func setAwayDelay(_ seconds: TimeInterval) {
        settings.setAwayLockDelaySeconds(seconds)
        logger.log("Away delay set to \(Int(settings.awayLockDelaySeconds))s")
        onStatusChange?()
    }

    func setAwayCountdown(_ seconds: TimeInterval) {
        settings.setAwayCountdownSeconds(seconds)
        logger.log("Away countdown set to \(Int(settings.awayCountdownSeconds))s")
    }

    func setDeviceRule(_ rule: AwayDeviceRule) {
        guard rule != settings.awayDeviceRule else {
            return
        }
        settings.setAwayDeviceRule(rule)
        logger.log(rule == .all
            ? "Away mode now starts when all trusted devices are gone"
            : "Away mode now starts when any one trusted device is gone")
        evaluate()
        onStatusChange?()
    }

    func isTrusted(_ accessory: PairedAccessory) -> Bool {
        settings.trustedDevices.contains { $0.id == accessory.address }
    }

    func isTrusted(_ device: NearbyBLEDevice) -> Bool {
        settings.trustedDevices.contains { $0.id == device.identifier.uuidString }
    }

    /// Adds the tag picked in the device picker and starts following its current Bluetooth identity. Without an
    /// edge, it starts at the suggested one for its current signal.
    func addTracker(_ nearby: NearbyTracker, threshold: Int? = nil) {
        guard !nearby.isFollowed else {
            return
        }
        let edge = BLERange.clamped(threshold ?? BLERange.suggestedThreshold(forSignal: nearby.rssi))
        let device = TrustedDevice(
            kind: .tracker,
            id: TrustedDevice.newTrackerID(),
            name: nearby.type.nextName(existing: settings.trustedDevices.map(\.name)),
            rangeThreshold: edge,
            trackerType: nearby.type
        )
        settings.setTrustedDevices(settings.trustedDevices + [device])
        logger.log("Trusted device added: \(device.name) (\(nearby.type.pickerTitle), \(nearby.rssi) dBm, edge \(edge) dBm)")
        reconfigure()
        bleTracker?.followTracker(deviceID: device.id, identifier: nearby.identifier)
        evaluate()
        refreshPicker()
    }

    func addAccessory(_ accessory: PairedAccessory) {
        guard !isTrusted(accessory) else {
            return
        }
        let device = TrustedDevice(kind: .accessory, id: accessory.address, name: accessory.name)
        settings.setTrustedDevices(settings.trustedDevices + [device])
        logger.log("Trusted device added: \(device.name) (paired accessory)")
        devicesChanged()
    }

    func addNearbyDevice(_ nearby: NearbyBLEDevice, threshold: Int? = nil) {
        guard !isTrusted(nearby) else {
            return
        }
        let edge = BLERange.clamped(threshold ?? BLERange.suggestedThreshold(forSignal: nearby.rssi))
        let device = TrustedDevice(
            kind: .ble,
            id: nearby.identifier.uuidString,
            name: nearby.name ?? "Apple device",
            rangeThreshold: edge,
            model: nearby.model
        )
        settings.setTrustedDevices(settings.trustedDevices + [device])
        logger.log("Trusted device added: \(device.name) (nearby device\(device.model.map { ", \($0)" } ?? ""), edge \(edge) dBm)")
        devicesChanged()
    }

    func removeDevice(id: String) {
        guard let device = settings.trustedDevices.first(where: { $0.id == id }) else {
            return
        }
        settings.setTrustedDevices(settings.trustedDevices.filter { $0.id != id })
        logger.log("Trusted device removed: \(device.name)")
        devicesChanged()
    }

    /// When a trusted device's broadcast was last heard. Nil while it is connected, while away mode is off, or before it is heard.
    func lastHeard(for device: TrustedDevice) -> Date? {
        switch device.kind {
        case .tracker:
            return bleTracker?.trackerStatus(forDeviceID: device.id)?.lastReport
        case .ble:
            return bleTracker?.status(forDeviceID: device.id)?.lastHeard
        case .accessory:
            return accessoryReader?.accessory(address: device.id)?.isConnected == true ? nil : accessoryHeard[device.id]
        }
    }

    /// When a trusted device was heard over the last half hour, for the chart in its range editor.
    func heardHistory(forDeviceID id: String) -> HeardHistory? {
        guard let device = settings.trustedDevices.first(where: { $0.id == id }) else {
            return nil
        }
        let staleAfter: TimeInterval
        switch device.kind {
        case .ble:
            staleAfter = AwayDefaults.advertisementFreshnessSeconds
        case .accessory, .tracker:
            staleAfter = 0
        }
        var history = heardHistories[id] ?? HeardHistory(times: [], staleAfter: 0)
        history.staleAfter = staleAfter
        return history
    }

    /// Sets the signal strength, in dBm, below which a Bluetooth device or tag stops counting as nearby.
    func setRangeThreshold(_ threshold: Int, forDeviceID id: String) {
        let threshold = BLERange.clamped(threshold)
        var devices = settings.trustedDevices
        guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].rangeThreshold != threshold else {
            return
        }
        devices[index].rangeThreshold = threshold
        settings.setTrustedDevices(devices)
        let preset = BLERange.preset(threshold: threshold).map { "\($0.title), " } ?? ""
        logger.log("Range for \(devices[index].name) set to \(preset)\(threshold) dBm")
        devicesChanged()
    }

    /// A trusted device's smoothed signal strength right now, for setting its range from where it sits.
    /// Nil until the device has been heard with away mode on.
    func currentSignal(forDeviceID id: String) -> Int? {
        settings.trustedDevices.first { $0.id == id }.flatMap(radarSignal(for:))
    }

    /// Sets how long a trusted device may be missing before it counts as gone.
    func setGoneAfter(_ seconds: TimeInterval, forDeviceID id: String) {
        var devices = settings.trustedDevices
        guard let index = devices.firstIndex(where: { $0.id == id }), devices[index].goneAfter != seconds else {
            return
        }
        devices[index].goneAfterSeconds = seconds
        settings.setTrustedDevices(devices)
        logger.log("\(devices[index].name) counts as gone after \(ReportClock.clock(seconds))")
        devicesChanged()
    }

    /// Apply the wait shown on the card if it still matches the current reading.
    func waitLonger(_ offer: AwayNotice.WaitLonger) -> Bool {
        guard noticeDeviceAdvice?.waitLonger == offer else {
            return false
        }
        setGoneAfter(offer.longer, forDeviceID: offer.deviceID)
        return true
    }

    func lowerSensitivity(forDeviceID id: String, to threshold: Int) -> Bool {
        guard noticeDeviceAdvice?.deviceID == id,
              noticeDeviceAdvice?.weakSignal != nil,
              let device = settings.trustedDevices.first(where: { $0.id == id }),
              BLERange.thresholdLimits.contains(threshold), threshold < device.rangeThreshold else {
            return false
        }
        setRangeThreshold(threshold, forDeviceID: id)
        return true
    }

    /// Picks the router to trust and suggests a name. On Wi-Fi this asks for Location once, because macOS
    /// shows the network name only to apps with Location access.
    func prepareNetworkTrust(completion: @escaping (NetworkTrustCandidate?) -> Void) {
        let gateways = networkReader?.gateways ?? GatewayFingerprintReader.currentGateways()
        guard let mac = gateways.lazy.compactMap(\.hardwareAddress).first else {
            completion(nil)
            return
        }

        pendingNetworkName = nil
        let wifiNames = WiFiInfo.interfaceNames()
        guard let wifiInterface = gateways.first(where: { wifiNames.contains($0.interfaceName) && $0.hardwareAddress == mac })?.interfaceName else {
            completion(NetworkTrustCandidate(gatewayMAC: mac, suggestedLabel: "Home"))
            return
        }
        if let ssid = WiFiInfo.ssid(onInterface: wifiInterface) {
            completion(NetworkTrustCandidate(gatewayMAC: mac, suggestedLabel: ssid))
            return
        }

        let requester = locationRequester ?? LocationPermissionRequester()
        locationRequester = requester
        requester.onAuthorizationChange = { [weak self] granted in
            guard granted, let name = WiFiInfo.ssid(onInterface: wifiInterface) else {
                return
            }
            self?.pendingNetworkName = name
        }
        requester.requestIfNeeded(timeout: 3) { granted in
            let ssid = granted ? WiFiInfo.ssid(onInterface: wifiInterface) : nil
            completion(NetworkTrustCandidate(gatewayMAC: mac, suggestedLabel: ssid ?? "Home"))
        }
    }

    func trustNetwork(gatewayMAC: String, label: String) {
        guard let mac = MACAddress.normalize(gatewayMAC) else {
            return
        }
        var networks = settings.trustedNetworks.filter { $0.gatewayMAC != mac }
        networks.append(TrustedNetwork(gatewayMAC: mac, label: label))
        settings.setTrustedNetworks(networks)
        logger.log("Trusted network added: \(settings.trustedNetworks.last?.label ?? label)")
        pendingNetworkName = nil
        reconfigure()
        evaluate()
    }

    func removeNetwork(gatewayMAC: String) {
        guard let network = settings.trustedNetworks.first(where: { $0.gatewayMAC == gatewayMAC }) else {
            return
        }
        settings.setTrustedNetworks(settings.trustedNetworks.filter { $0.gatewayMAC != gatewayMAC })
        logger.log("Trusted network removed: \(network.label)")
        reconfigure()
        evaluate()
    }

    func openBluetoothSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Preferences sessions

    func beginDevicePicker() {
        guard !pickerOpen else {
            return
        }
        pickerOpen = true
        updateScanSession()
        refreshPicker()
    }

    func endDevicePicker() {
        guard pickerOpen else {
            return
        }
        pickerOpen = false
        updateScanSession()
        pickerAccessories = []
        pickerNearby = []
        pickerTrackers = []
        evaluate()
    }

    // MARK: - Signal radar

    /// Starts a full Bluetooth scan for the signal radar and refreshes it once a second.
    func beginRadar() {
        guard !radarOpen else {
            return
        }
        radarOpen = true
        updateScanSession()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshRadar()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        radarTimer = timer
        refreshRadar()
    }

    func endRadar() {
        guard radarOpen else {
            return
        }
        radarOpen = false
        radarTimer?.invalidate()
        radarTimer = nil
        radarBlips = []
        wifiSightings = []
        wifiReadAt = nil
        updateScanSession()
        evaluate()
    }

    func refreshRadar() {
        guard radarOpen else {
            return
        }
        let trusted = trustedRadarReadings()

        // macOS refreshes its Wi-Fi scan every few seconds at most, so reading it more often adds nothing.
        let now = Date()
        if wifiReadAt.map({ now.timeIntervalSince($0) >= 5 }) ?? true {
            wifiSightings = WiFiInfo.sightings()
            wifiInterfaceNames = WiFiInfo.interfaceNames()
            wifiReadAt = now
        }
        let gateways = networkReader?.gateways ?? []
        let networks = settings.trustedNetworks.map { network in
            // A Mac can reach the same router by cable and Wi-Fi at once; the Wi-Fi link is the one with a signal.
            let links = gateways.filter { $0.hardwareAddress == network.gatewayMAC }
            return TrustedNetworkReading(
                network: network,
                isConnected: !links.isEmpty,
                isOnWiFi: links.contains { wifiInterfaceNames.contains($0.interfaceName) }
            )
        }

        let blips = SignalRadar.blips(
            trusted: trusted,
            devices: bleTracker?.radarDevices() ?? [],
            tags: bleTracker?.radarTrackers() ?? [],
            networks: networks,
            wifi: wifiSightings
        )
        if blips != radarBlips {
            radarBlips = blips
        }
    }

    /// Trusted devices placed by the signal away mode already reads, without the radar's full scan. Used for the
    /// small radar in Preferences.
    func trustedRadarBlips() -> [RadarBlip] {
        SignalRadar.blips(trusted: trustedRadarReadings(), devices: [], tags: [])
    }

    private func trustedRadarReadings() -> [TrustedRadarReading] {
        let rows = Dictionary(deviceRows.map { ($0.device.id, $0) }, uniquingKeysWith: { first, _ in first })
        return settings.trustedDevices.map { device in
            TrustedRadarReading(
                device: device,
                rssi: radarSignal(for: device),
                status: rows[device.id]?.statusText ?? "Searching\u{2026}",
                isPresent: rows[device.id]?.isPresent ?? false,
                isAway: rows[device.id]?.isAway ?? false,
                lastHeard: lastHeard(for: device)
            )
        }
    }

    /// Carries out a radar Add or Remove. Adds use the chosen edge, or the suggested one when none is given.
    func performRadarAction(_ action: RadarBlip.Action, threshold: Int? = nil) {
        switch action {
        case .addTag(let tag):
            addTracker(tag, threshold: threshold)
        case .addDevice(let device):
            addNearbyDevice(device, threshold: threshold)
        case .removeDevice(let id):
            removeDevice(id: id)
        case .removeNetwork(let gatewayMAC):
            removeNetwork(gatewayMAC: gatewayMAC)
        }
        refreshRadar()
    }

    private func radarSignal(for device: TrustedDevice) -> Int? {
        switch device.kind {
        case .accessory:
            return accessoryReader?.accessory(address: device.id)?.rssi ?? freshBroadcast(of: device)?.rssi
        case .ble:
            return bleTracker?.status(forDeviceID: device.id)?.sighting.rssi
        case .tracker:
            return bleTracker?.trackerStatus(forDeviceID: device.id)?.sighting.rssi
        }
    }

    /// The device picker and the radar share one full Bluetooth scan.
    private func updateScanSession() {
        reconfigure()
        let wanted = pickerOpen || radarOpen
        guard wanted != scanSessionActive else {
            return
        }
        scanSessionActive = wanted
        if wanted {
            bleTracker?.beginPicker()
        } else {
            bleTracker?.endPicker()
        }
    }

    func beginPreferencesSession() {
        preferencesOpen = true
        reconfigure()
        evaluate()
    }

    func endPreferencesSession() {
        preferencesOpen = false
        endDevicePicker()
        reconfigure()
    }

    // MARK: - AwayScheduleSource

    func recordAwayCountdownCanceledByActivity() {
        if nagGuard.recordCanceledCountdown(at: Date()) {
            logger.log("Away mode paused after 3 canceled countdowns in 10 minutes; the normal delay applies until a trusted device or network is back or \(AwaySuspension.idleLapse)")
        }
        evaluate()
    }

    func recordUnlock() {
        guard currentAway.isAway, let reason = currentAway.reason else {
            return
        }
        if nagGuard.suspend(.unlocked(reason: reason)) {
            logger.log("Unlocked while away (\(reason)); away mode paused until a trusted device or network is back or \(AwaySuspension.idleLapse)")
        }
        evaluate()
    }

    func recordLock() {
        if nagGuard.macLocked() {
            logger.log("Away mode resumed: this Mac locked after you paused it")
            evaluate()
        }
    }

    func pauseUntilLocked() {
        guard currentAway.isAway, let reason = currentAway.reason else {
            return
        }
        if nagGuard.suspend(.paused(reason: reason)) {
            logger.log("Away mode paused by the user (\(reason)); the normal delay applies until this Mac locks")
        }
        pendingClearCause = .paused
        evaluate()
        pendingClearCause = nil
    }

    // MARK: - Readers

    private func devicesChanged() {
        reconfigure()
        evaluate()
        refreshPicker()
    }

    private func reconfigure() {
        let enabled = settings.awayModeEnabled
        let devices = settings.trustedDevices
        let networks = settings.trustedNetworks
        let activeDevices = enabled ? devices : []
        let needsAccessories = pickerOpen || radarOpen || activeDevices.contains { $0.kind == .accessory }
        let needsBluetooth = needsAccessories || activeDevices.contains { $0.kind == .ble || $0.kind == .tracker }
        let needsNetwork = (enabled && (!networks.isEmpty || preferencesOpen)) || radarOpen

        if needsBluetooth {
            ensureBLETracker().setTrackedDevices(activeDevices)
        } else if let tracker = bleTracker {
            tracker.stop()
            bleTracker = nil
            logger.log("Bluetooth monitoring stopped")
        }

        if needsAccessories, bleTracker?.radioState == .poweredOn {
            if accessoryReader == nil {
                let reader = PairedAccessoryReader()
                reader.onChange = { [weak self] in
                    self?.readersChanged()
                }
                reader.readsSignal = radarOpen
                accessoryReader = reader
                reader.start()
            }
            accessoryReader?.readsSignal = radarOpen
        } else if let reader = accessoryReader {
            reader.stop()
            accessoryReader = nil
        }

        if needsNetwork {
            if networkReader == nil {
                let reader = TrustedNetworkReader()
                reader.onChange = { [weak self] in
                    self?.readersChanged()
                }
                networkReader = reader
                reader.start()
            }
        } else if let reader = networkReader {
            reader.stop()
            networkReader = nil
        }

        let needsTimer = enabled && (!devices.isEmpty || !networks.isEmpty)
        if needsTimer, timer == nil {
            lastTick = Date()
            lastTickUptime = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.tick()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else if !needsTimer, let timer {
            timer.invalidate()
            self.timer = nil
        }

        updateBluetoothNotice()
    }

    @discardableResult
    private func ensureBLETracker() -> BLEProximityTracker {
        if let bleTracker {
            return bleTracker
        }
        let tracker = BLEProximityTracker()
        tracker.onChange = { [weak self] in
            self?.readersChanged()
        }
        tracker.onRadioStateChange = { [weak self] new in
            self?.radioStateChanged(to: new)
        }
        tracker.onIdentityChange = { [weak self] oldID, newID in
            self?.deviceIdentityChanged(from: oldID, to: newID)
        }
        tracker.log = { [weak self] message in
            self?.logger.log(message)
        }
        let idleReader = HIDIdleReader()
        tracker.isUserActive = {
            guard let idle = try? idleReader.idleSeconds() else {
                return false
            }
            return idle < 60
        }
        bleTracker = tracker
        logger.log("Bluetooth monitoring started")
        tracker.start()
        return tracker
    }

    private func radioStateChanged(to new: BluetoothRadioState) {
        switch new {
        case .poweredOn:
            settle()
            logger.log("Bluetooth is on")
            // Tags may have changed identity while Bluetooth was off, so look for them as if you had come back.
            bleTracker?.noteUserReturned()
        case .poweredOff:
            logger.log("Bluetooth is off; trusted devices are ignored until it is back on")
        case .unauthorized:
            logger.log("Bluetooth access denied; trusted devices are ignored")
        case .unsupported:
            logger.log("Bluetooth is unavailable on this Mac")
        case .starting:
            break
        }
        reconfigure()
        evaluate()
    }

    private func deviceIdentityChanged(from oldID: String, to newID: String) {
        var devices = settings.trustedDevices
        guard let index = devices.firstIndex(where: { $0.id.caseInsensitiveCompare(oldID) == .orderedSame }) else {
            return
        }
        let storedID = devices[index].id
        devices[index].id = newID
        if let tracker = deviceTrackers.removeValue(forKey: storedID) {
            deviceTrackers[newID] = tracker
        }
        if let inRange = bleInRange.removeValue(forKey: storedID) {
            bleInRange[newID] = inRange
        }
        settings.setTrustedDevices(devices)
        reconfigure()
        evaluate()
    }

    private func readersChanged() {
        refreshPicker()
        evaluate()
    }

    private func tick() {
        let now = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        if let lastTick, let lastTickUptime,
           SleepDetector.didSleep(wallClockElapsed: now.timeIntervalSince(lastTick), uptimeElapsed: uptime - lastTickUptime) {
            settle()
        }
        lastTick = now
        lastTickUptime = uptime
        checkForReturn()
        evaluate()
    }

    /// Keyboard or mouse use after a long idle means you came back to the Mac.
    private func checkForReturn() {
        guard settings.awayModeEnabled,
              settings.trustedDevices.contains(where: { $0.kind == .tracker }),
              let idle = try? idleReader.idleSeconds()
        else {
            lastIdleSeconds = nil
            return
        }
        if let lastIdleSeconds, lastIdleSeconds >= AwayDefaults.returnIdleSeconds, idle < 5 {
            userReturned()
        }
        lastIdleSeconds = idle
    }

    private func userReturned() {
        guard settings.awayModeEnabled, settings.trustedDevices.contains(where: { $0.kind == .tracker }) else {
            return
        }
        bleTracker?.noteUserReturned()
    }

    private func settle() {
        let until = Date().addingTimeInterval(AwayDefaults.settleSeconds)
        if let settleUntil, settleUntil > until {
            return
        }
        settleUntil = until
    }

    private func refreshPicker() {
        guard pickerOpen else {
            return
        }
        let accessories = accessoryReader?.accessories ?? []
        let nearby = bleTracker?.nearby ?? []

        // Phones, watches, and Macs show up under Nearby devices, where signal strength works for them.
        // A device already tracked by signal strength can also look "connected" here because Lock Anyway holds
        // its Bluetooth link, so it is hidden from the paired list too.
        let trackedNames = settings.trustedDevices.filter { $0.kind == .ble }.map { $0.name.lowercased() }
        let personalNames = Set(nearby.filter { DeviceSymbol.isPersonalAppleDevice(model: $0.model) }.compactMap { $0.name?.lowercased() })
            .union(trackedNames)
        let filteredAccessories = accessories.filter { !personalNames.contains($0.name.lowercased()) }

        // Headphones and other accessories show up under Paired accessories, where connection state works for them.
        let accessoryNames = accessories.map { $0.name.lowercased() }
        let filteredNearby = nearby.filter { device in
            guard !DeviceSymbol.isPersonalAppleDevice(model: device.model), let name = device.name?.lowercased() else {
                return true
            }
            return !accessoryNames.contains { name == $0 || name.hasSuffix(" " + $0) || name.hasSuffix("\u{2019}s " + $0) }
        }

        if filteredAccessories != pickerAccessories {
            pickerAccessories = filteredAccessories
        }
        if filteredNearby != pickerNearby {
            pickerNearby = filteredNearby
        }
        let trackers = bleTracker?.nearbyTrackers ?? []
        if trackers != pickerTrackers {
            pickerTrackers = trackers
        }
        updateBluetoothNotice()
    }

    private func updateBluetoothNotice() {
        let notice: String?
        if BluetoothAccess.isDenied {
            notice = "Bluetooth access is off for Lock Anyway. Turn it on in System Settings to use trusted devices."
        } else if let tracker = bleTracker {
            switch tracker.radioState {
            case .poweredOn:
                notice = nil
            case .poweredOff:
                notice = "Bluetooth is off. Turn it on to use trusted devices."
            case .unauthorized:
                notice = "Bluetooth access is off for Lock Anyway. Turn it on in System Settings to use trusted devices."
            case .unsupported:
                notice = "This Mac does not support Bluetooth."
            case .starting:
                notice = BluetoothAccess.isNotDetermined ? "Allow Bluetooth access when macOS asks." : nil
            }
        } else {
            notice = nil
        }
        if notice != bluetoothNotice {
            bluetoothNotice = notice
        }
    }

    // MARK: - Evaluation

    /// A broadcast carrying a paired device's name, heard within the device's "counts as gone after" time, so that
    /// time counts from the last broadcast. Records when it was heard.
    private func freshBroadcast(of device: TrustedDevice) -> (rssi: Int, at: Date)? {
        guard let broadcast = bleTracker?.lastBroadcast(named: device.name) else {
            return nil
        }
        accessoryHeard[device.id] = max(accessoryHeard[device.id] ?? .distantPast, broadcast.at)
        return Date().timeIntervalSince(broadcast.at) <= device.goneAfter ? broadcast : nil
    }

    private func observe(_ device: TrustedDevice) -> Reading {
        if BluetoothAccess.isDenied {
            return Reading(observation: .unknown, text: "Bluetooth access denied", needsBluetoothAccess: true)
        }
        guard let tracker = bleTracker else {
            return Reading(observation: .unknown, text: "Searching\u{2026}")
        }

        switch tracker.radioState {
        case .starting:
            let text = BluetoothAccess.isNotDetermined ? "Waiting for Bluetooth access" : "Searching\u{2026}"
            return Reading(observation: .unknown, text: text)
        case .poweredOff:
            return Reading(observation: .unknown, text: "Bluetooth off")
        case .unauthorized:
            return Reading(observation: .unknown, text: "Bluetooth access denied", needsBluetoothAccess: true)
        case .unsupported:
            return Reading(observation: .unknown, text: "Bluetooth unavailable")
        case .poweredOn:
            break
        }

        switch device.kind {
        case .accessory:
            guard let reader = accessoryReader, reader.hasRead else {
                return Reading(observation: .unknown, text: "Searching\u{2026}")
            }
            guard let accessory = reader.accessory(address: device.id) else {
                return Reading(observation: .missing, text: "Not paired", awayReason: "\(device.label.title) not paired")
            }
            if accessory.isConnected {
                // The wait after it disconnects counts from here, like the wait after a broadcast.
                accessoryHeard[device.id] = Date()
                // Connected means nearby, so after it disconnects its broadcasts only have to reach the edge.
                bleInRange[device.id] = true
                return Reading(observation: .present, text: "Connected")
            }
            // Not connected, so judge it by a broadcast carrying its name, like a device trusted by signal.
            let broadcast = freshBroadcast(of: device)
            let inRange = BLEProximity.isInRange(
                broadcast.map { .advertising(rssi: $0.rssi) } ?? .notSeen,
                threshold: device.rangeThreshold,
                // Until it has been out of range, a broadcast only has to reach the edge.
                wasInRange: bleInRange[device.id] ?? true
            )
            bleInRange[device.id] = inRange
            guard let broadcast else {
                // Connected moments ago, so its "counts as gone after" time runs from the disconnect. Otherwise
                // it has been unheard for that whole time already, so no further wait.
                let justConnected = accessoryHeard[device.id].map { Date().timeIntervalSince($0) <= device.goneAfter } ?? false
                return justConnected
                    ? Reading(observation: .missing, text: "Not connected", absence: .unheard)
                    : Reading(
                        observation: .missing,
                        text: "Not connected",
                        grace: 0,
                        awayReason: "\(device.label.title) not heard for \(DurationFormatter.menuDelayLabel(device.goneAfter))",
                        absence: .unheard
                    )
            }
            let strength = SignalFormatter.dBm(broadcast.rssi)
            return inRange
                ? Reading(observation: .present, text: "Nearby \(strength), not connected")
                : Reading(
                    observation: .missing,
                    text: "Out of range (\(strength)), not connected",
                    awayReason: "\(device.label.title) out of range",
                    absence: .weakSignal(broadcast.rssi)
                )
        case .ble:
            guard let status = tracker.status(forDeviceID: device.id) else {
                return Reading(observation: .unknown, text: "Searching\u{2026}")
            }
            let inRange = BLEProximity.isInRange(
                status.sighting,
                threshold: device.rangeThreshold,
                wasInRange: bleInRange[device.id] ?? false
            )
            bleInRange[device.id] = inRange
            let rssi = status.sighting.rssi
            let strength = rssi.map(SignalFormatter.dBm)
            if inRange {
                return Reading(observation: .present, text: strength.map { "Nearby \($0)" } ?? "Nearby")
            }
            if status.sighting == .notSeen {
                return Reading(
                    observation: .missing,
                    text: status.hasBeenSeen ? "Not heard" : "Searching\u{2026}",
                    awayReason: "\(device.label.title) not heard",
                    absence: status.hasBeenSeen ? .unheard : nil
                )
            }
            return Reading(
                observation: .missing,
                text: strength.map { "Out of range (\($0))" } ?? "Signal unavailable",
                absence: rssi.map(DeviceSignal.Absence.weakSignal)
            )
        case .tracker:
            let status = tracker.trackerStatus(forDeviceID: device.id)
            let reading = TrackerPresence.reading(
                status: status,
                threshold: device.rangeThreshold,
                wasInRange: bleInRange[device.id] ?? false
            )
            bleInRange[device.id] = reading.inRange
            let weakSignal = reading.observation == .missing ? status?.sighting.rssi : nil
            return Reading(
                observation: reading.observation,
                text: reading.text,
                grace: reading.grace,
                awayReason: weakSignal.map { _ in "\(device.label.title) out of range" },
                absence: weakSignal.map(DeviceSignal.Absence.weakSignal)
            )
        }
    }

    private func evaluate() {
        let now = Date()
        let enabled = settings.awayModeEnabled
        let devices = settings.trustedDevices
        let networks = settings.trustedNetworks
        let trustedMACs = Set(networks.map(\.gatewayMAC))

        var signals: [DeviceSignal] = []
        var rows: [TrustedDeviceRow] = []
        var cameBack: AwayClearCause?
        var returned: AwayReturn?
        var deviceFacts: [AwayDeviceFact] = []
        /// What each gone device read, for the log.
        var goneDetails: [String] = []

        for device in devices {
            let reading = observe(device)
            let grace = reading.grace ?? device.goneAfter
            var history = heardHistories[device.id] ?? HeardHistory(times: [], staleAfter: 0)
            // A connected paired device counts as heard too, so a connection doesn't chart as a silence.
            let heard = device.kind == .accessory ? accessoryHeard[device.id] : lastHeard(for: device)
            if let heard, heard > (history.times.last ?? .distantPast) {
                history.times.append(heard)
                if let rssi = radarSignal(for: device) {
                    history.signals.append(HeardSignal(at: heard, rssi: rssi))
                }
            }
            var presence: AwayDeviceState?
            if enabled {
                var tracker = deviceTrackers[device.id] ?? PresenceTracker()
                let previous = tracker.state
                let state = tracker.update(reading.observation, now: now, settleUntil: settleUntil, grace: grace)
                deviceTrackers[device.id] = tracker
                if state.isPresent, previous.isAway {
                    cameBack = cameBack ?? .device
                    returned = returned ?? AwayReturn(title: "\(device.label.title) is back", symbol: device.symbol)
                }
                if state.isAway, !previous.isAway {
                    history.gone.append(HeardGone(at: now, reading: reading.text))
                }
                if case .away(let since) = state {
                    goneDetails.append("\(device.label.title) read \(reading.text), missing for \(Int(now.timeIntervalSince(since))) s")
                }
                signals.append(DeviceSignal(device: device, state: state, reason: reading.awayReason, absence: reading.absence))
                let fact = explained(state, grace: grace, now: now)
                presence = fact
                deviceFacts.append(AwayDeviceFact(name: device.label.title, state: fact))
            }
            history.forget(before: now.addingTimeInterval(-AwayDefaults.heardHistorySeconds))
            heardHistories[device.id] = history
            rows.append(TrustedDeviceRow(
                device: device,
                statusText: reading.text,
                isPresent: reading.observation == .present,
                needsBluetoothAccess: reading.needsBluetoothAccess,
                isAway: enabled && (deviceTrackers[device.id]?.state.isAway ?? false),
                presence: presence
            ))
        }

        let deviceIDs = Set(devices.map(\.id))
        deviceTrackers = enabled ? deviceTrackers.filter { deviceIDs.contains($0.key) } : [:]
        bleInRange = bleInRange.filter { deviceIDs.contains($0.key) }
        heardHistories = heardHistories.filter { deviceIDs.contains($0.key) }

        let gateways = networkReader?.gateways ?? []
        var networkState: AwaySignalState?
        if enabled, !networks.isEmpty {
            let observation: PresenceObservation = networkReader?.hasRead == true
                ? NetworkPresence.observation(gateways: gateways, trustedMACs: trustedMACs)
                : .unknown
            let previous = networkTracker.state
            let state = networkTracker.update(observation, now: now, settleUntil: settleUntil)
            if state.isPresent, previous.isAway {
                cameBack = cameBack ?? .network
                let label = networks.first { network in gateways.contains { $0.hardwareAddress == network.gatewayMAC } }?.label
                returned = returned ?? AwayReturn(title: label.map { "Back on \($0)" } ?? "Back on a trusted network", symbol: "wifi")
            }
            networkState = state
        } else {
            networkTracker = PresenceTracker()
        }

        if cameBack != nil {
            let wasSuspended = nagGuard.isSuspended
            nagGuard.signalBecamePresent()
            if wasSuspended, !nagGuard.isSuspended {
                logger.log("Away mode resumed: a trusted device or network is back")
            }
        }

        let deviceRule = settings.awayDeviceRule
        let evaluation = AwayPolicy.evaluate(devices: signals, network: networkState, rule: deviceRule)
        let networkFact: AwayNetworkState? = networkState.map { state in
            switch explained(state, grace: AwayDefaults.graceSeconds, now: now) {
            case .here:
                let label = networks.first { network in gateways.contains { $0.hardwareAddress == network.gatewayMAC } }?.label
                return .on(label ?? "a trusted network")
            case .leaving(let remaining):
                return .leaving(remaining: remaining)
            case .gone:
                return .off
            case .checking:
                return .checking
            }
        }
        let newExplanation = enabled && (!deviceFacts.isEmpty || networkFact != nil)
            ? AwayExplanation(devices: deviceFacts, network: networkFact, rule: deviceRule)
            : nil
        if newExplanation != explanation {
            explanation = newExplanation
        }
        // Only a pause Lock Anyway started on its own reads the idle time, since it lapses while the Mac sits idle.
        let idle = nagGuard.isSuspended ? (try? idleReader.idleSeconds()) : nil
        let pauseHolds = nagGuard.holds(idleSeconds: idle)
        let lapsed = nagGuard.isSuspended && !pauseHolds
        if lapsed != pauseLapsed {
            pauseLapsed = lapsed
            if lapsed {
                logger.log("No keyboard or mouse use for \(DurationFormatter.menuDelayLabel(AwayDefaults.pauseLapsesAfterIdleSeconds)); away mode pause lapsed")
            } else if nagGuard.isSuspended {
                logger.log("Keyboard or mouse used; away mode paused again")
            }
        }
        let isAway = enabled && evaluation.isAway && !pauseHolds
        let newAway = AwayState(
            isAway: isAway,
            reason: isAway ? evaluation.reasons.first : nil,
            symbol: isAway ? evaluation.symbol : nil
        )
        let deviceAdvice = isAway ? evaluation.triggeringDevice.map(AwayNotice.DeviceAdvice.init(signal:)) : nil

        var newStatus = AwayStatus()
        newStatus.isEnabled = enabled
        newStatus.hasSignals = !devices.isEmpty || !networks.isEmpty
        newStatus.isAway = isAway
        newStatus.suspension = enabled && pauseHolds ? nagGuard.suspension : nil
        newStatus.reasons = isAway ? evaluation.reasons : []

        let newNetworkRows = networks.map { network in
            TrustedNetworkRow(network: network, isConnected: gateways.contains { $0.hardwareAddress == network.gatewayMAC })
        }
        let newCurrentNetwork = gateways.lazy.compactMap(\.hardwareAddress).first.map { mac in
            CurrentNetwork(
                gatewayMAC: mac,
                interfaceName: gateways.first { $0.hardwareAddress == mac }?.interfaceName ?? "",
                isTrusted: trustedMACs.contains(mac)
            )
        }

        if rows != deviceRows {
            deviceRows = rows
        }
        if newNetworkRows != networkRows {
            networkRows = newNetworkRows
        }
        if newCurrentNetwork != currentNetwork {
            currentNetwork = newCurrentNetwork
        }

        let previousSuspension = status.suspension
        let statusChanged = newStatus != status
        if statusChanged {
            status = newStatus
        }

        let previousAway = currentAway
        if newAway != currentAway {
            let previous = currentAway
            currentAway = newAway
            if newAway.isAway {
                let verb = previous.isAway ? "Away reason changed" : "Away mode on"
                let details = goneDetails.isEmpty ? "" : " (\(goneDetails.joined(separator: "; ")))"
                logger.log("\(verb): \(evaluation.reasons.joined(separator: "; "))\(details); idle delay \(Int(settings.effectiveAwayDelaySeconds))s")
            } else {
                logger.log("Away mode off")
            }
            let clearedBy: AwayClearCause?
            if previous.isAway, !newAway.isAway {
                clearedBy = enabled ? (cameBack ?? pendingClearCause ?? .other) : .disabled
            } else {
                clearedBy = nil
            }
            onAwayChange?(AwayChange(previous: previous, current: newAway, clearedBy: clearedBy, cameBack: cameBack))
        } else if cameBack != nil {
            // Away mode stays on for another reason, but a device or network coming back still ends an away countdown.
            onAwayChange?(AwayChange(previous: newAway, current: newAway, clearedBy: nil, cameBack: cameBack))
        }

        let noticeEvent = AwayNotice.event(
            previousAway: previousAway,
            currentAway: newAway,
            previousSuspension: previousSuspension,
            currentSuspension: newStatus.suspension,
            missingSymbol: evaluation.symbol,
            returned: returned,
            awayDelay: settings.effectiveAwayDelaySeconds,
            normalDelay: settings.lockDelaySeconds,
            deviceAdvice: deviceAdvice,
            previousDeviceAdvice: noticeDeviceAdvice
        )
        noticeDeviceAdvice = deviceAdvice
        if let noticeEvent {
            onNotice?(noticeEvent)
        }

        if statusChanged {
            onStatusChange?()
        }
    }

    /// A signal's state in the words away mode uses, with the seconds left before a missing signal counts as gone.
    private func explained(_ state: AwaySignalState, grace: TimeInterval, now: Date) -> AwayDeviceState {
        switch state {
        case .present:
            return .here
        case .away:
            return .gone
        case .unknown:
            return .checking
        case .missing(let since):
            let graceLeft = grace - now.timeIntervalSince(since)
            let settleLeft = settleUntil.map { $0.timeIntervalSince(now) } ?? 0
            return .leaving(remaining: max(graceLeft, settleLeft, 0))
        }
    }
}
