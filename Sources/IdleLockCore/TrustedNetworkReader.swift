import CoreLocation
import CoreWLAN
import Foundation
import SystemConfiguration

/// Reads the routers this Mac uses from the network configuration that macOS already publishes. macOS
/// resolves each router's hardware address itself, so no permission is needed and nothing is sent.
public enum GatewayFingerprintReader {
    public static func currentGateways() -> [GatewayObservation] {
        guard let store = SCDynamicStoreCreate(nil, "LockAnyway" as CFString, nil, nil) else {
            return []
        }
        return gateways(in: store)
    }

    static func gateways(in store: SCDynamicStore) -> [GatewayObservation] {
        let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        let primaryService = global?["PrimaryService"] as? String
        let keys = (SCDynamicStoreCopyKeyList(store, "State:/Network/Service/[^/]+/IPv4" as CFString) as? [String]) ?? []

        var entries: [(isPrimary: Bool, gateway: GatewayObservation)] = []
        for key in keys {
            guard let service = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let gateway = gateway(fromServiceIPv4: service)
            else {
                continue
            }
            let components = key.split(separator: "/")
            let serviceID = components.count >= 4 ? String(components[3]) : nil
            entries.append((serviceID != nil && serviceID == primaryService, gateway))
        }

        return entries
            .sorted { lhs, rhs in
                if lhs.isPrimary != rhs.isPrimary {
                    return lhs.isPrimary
                }
                return lhs.gateway.interfaceName < rhs.gateway.interfaceName
            }
            .map(\.gateway)
    }

    /// Ethernet and Wi-Fi interfaces are named en0, en1, and so on. VPN tunnels and bridges are skipped.
    public static func gateway(fromServiceIPv4 service: [String: Any]) -> GatewayObservation? {
        guard let interfaceName = service["InterfaceName"] as? String,
              interfaceName.hasPrefix("en"),
              let router = service["Router"] as? String,
              !router.isEmpty
        else {
            return nil
        }

        var hardwareAddress: String?
        let resolvedIP = service["ARPResolvedIPAddress"] as? String
        if resolvedIP == nil || resolvedIP == router,
           let raw = service["ARPResolvedHardwareAddress"] as? String {
            hardwareAddress = MACAddress.normalize(raw)
        }
        if hardwareAddress == nil, let signature = service["NetworkSignature"] as? String {
            hardwareAddress = self.hardwareAddress(fromSignature: signature, router: router)
        }

        return GatewayObservation(interfaceName: interfaceName, routerAddress: router, hardwareAddress: hardwareAddress)
    }

    /// Parses "IPv4.Router=192.168.1.1;IPv4.RouterHardwareAddress=aa:bb:cc:dd:ee:ff".
    public static func hardwareAddress(fromSignature signature: String, router: String? = nil) -> String? {
        var values: [String: String] = [:]
        for pair in signature.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1)
            if parts.count == 2 {
                values[String(parts[0])] = String(parts[1])
            }
        }
        if let router, let signedRouter = values["IPv4.Router"], signedRouter != router {
            return nil
        }
        return values["IPv4.RouterHardwareAddress"].flatMap(MACAddress.normalize)
    }
}

@MainActor
final class TrustedNetworkReader {
    var onChange: (() -> Void)?
    private(set) var gateways: [GatewayObservation] = []
    private(set) var hasRead = false

    private var store: SCDynamicStore?
    private var runLoopSource: CFRunLoopSource?
    private var timer: Timer?

    init() {}

    deinit {
        MainActor.assumeIsolated {
            stop()
        }
    }

    func start() {
        guard store == nil else {
            return
        }

        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        // The run loop source is on the main run loop, so the callback runs there and can refresh directly.
        // Removing the source in stop() guarantees no callback outlives the reader.
        guard let store = SCDynamicStoreCreate(nil, "LockAnyway" as CFString, { _, _, info in
            guard let info else {
                return
            }
            MainActor.assumeIsolated {
                Unmanaged<TrustedNetworkReader>.fromOpaque(info).takeUnretainedValue().refresh()
            }
        }, &context) else {
            return
        }

        SCDynamicStoreSetNotificationKeys(
            store,
            ["State:/Network/Global/IPv4"] as CFArray,
            ["State:/Network/Service/[^/]+/IPv4"] as CFArray
        )
        if let source = SCDynamicStoreCreateRunLoopSource(nil, store, 0) {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = source
        }
        self.store = store

        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
            self.runLoopSource = nil
        }
        if let store {
            SCDynamicStoreSetNotificationKeys(store, nil, nil)
        }
        store = nil
        gateways = []
        hasRead = false
    }

    func refresh() {
        guard let store else {
            return
        }
        let current = GatewayFingerprintReader.gateways(in: store)
        let changed = !hasRead || current != gateways
        hasRead = true
        gateways = current
        if changed {
            onChange?()
        }
    }
}

enum WiFiInfo {
    static func interfaceNames() -> Set<String> {
        Set(CWWiFiClient.shared().interfaceNames() ?? [])
    }

    /// macOS returns the network name only to apps allowed to use Location.
    static func ssid(onInterface name: String) -> String? {
        guard let ssid = CWWiFiClient.shared().interface(withName: name)?.ssid(), !ssid.isEmpty else {
            return nil
        }
        return ssid
    }

    /// The joined Wi-Fi network and the others this Mac can hear, from the scan macOS already keeps. It never
    /// starts a scan or asks for Location, so names and router addresses stay hidden unless Location is allowed.
    static func sightings() -> [WiFiSighting] {
        guard let interface = CWWiFiClient.shared().interface(), interface.powerOn() else {
            return []
        }
        var result: [WiFiSighting] = []
        let currentRSSI = interface.rssiValue()
        if currentRSSI != 0, let channel = interface.wlanChannel()?.channelNumber {
            result.append(WiFiSighting(
                id: "wifi-current",
                ssid: nonEmpty(interface.ssid()),
                bssid: nonEmpty(interface.bssid()),
                rssi: currentRSSI,
                channel: channel,
                isCurrent: true
            ))
        }

        let heard = (interface.cachedScanResults() ?? []).compactMap { network -> (network: CWNetwork, channel: Int)? in
            guard let channel = network.wlanChannel?.channelNumber, network.rssiValue != 0 else {
                return nil
            }
            return (network, channel)
        }
        // Without a router address, a network is known by its channel and its rank there.
        var rankInChannel: [Int: Int] = [:]
        for entry in heard.sorted(by: { $0.network.rssiValue > $1.network.rssiValue }) {
            let rank = rankInChannel[entry.channel, default: 0]
            rankInChannel[entry.channel] = rank + 1
            let bssid = nonEmpty(entry.network.bssid)
            result.append(WiFiSighting(
                id: bssid.map { "wifi-" + $0 } ?? "wifi-ch\(entry.channel)-\(rank)",
                ssid: nonEmpty(entry.network.ssid),
                bssid: bssid,
                rssi: entry.network.rssiValue,
                channel: entry.channel,
                isCurrent: false
            ))
        }
        return result
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else {
            return nil
        }
        return text
    }
}

/// Asks for Location only so macOS reveals the Wi-Fi network name. It never requests a location.
final class LocationPermissionRequester: NSObject, CLLocationManagerDelegate {
    var onAuthorizationChange: ((Bool) -> Void)?

    private var manager: CLLocationManager?
    private var pending: [(Bool) -> Void] = []

    func requestIfNeeded(timeout: TimeInterval, completion: @escaping (Bool) -> Void) {
        let manager = self.manager ?? CLLocationManager()
        self.manager = manager
        manager.delegate = self

        switch manager.authorizationStatus {
        case .notDetermined:
            pending.append(completion)
            manager.requestWhenInUseAuthorization()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                self?.flush()
            }
        case .authorizedAlways:
            completion(true)
        default:
            completion(false)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        guard status != .notDetermined else {
            return
        }
        flush()
        onAuthorizationChange?(status == .authorizedAlways)
    }

    private func flush() {
        guard !pending.isEmpty else {
            return
        }
        let granted = manager?.authorizationStatus == .authorizedAlways
        let callbacks = pending
        pending.removeAll()
        callbacks.forEach { $0(granted) }
    }
}
