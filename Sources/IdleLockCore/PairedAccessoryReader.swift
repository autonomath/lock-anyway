import Foundation
import IOBluetooth

public struct PairedAccessory: Equatable, Identifiable {
    /// Lowercase Bluetooth address such as "20-f4-d4-4d-ee-f0".
    public var address: String
    public var name: String
    public var isConnected: Bool
    public var majorClass: UInt32
    public var minorClass: UInt32
    /// Signal strength of a connected accessory, when macOS reports one.
    public var rssi: Int?

    public init(address: String, name: String, isConnected: Bool, majorClass: UInt32 = 0, minorClass: UInt32 = 0, rssi: Int? = nil) {
        self.address = address
        self.name = name
        self.isConnected = isConnected
        self.majorClass = majorClass
        self.minorClass = minorClass
        self.rssi = rssi
    }

    public var id: String {
        address
    }

    public var symbol: String {
        DeviceSymbol.symbol(forName: name, majorClass: majorClass, minorClass: minorClass)
    }
}

/// Reads the connection state of paired Bluetooth devices. Create it only after Bluetooth access is
/// granted, because IOBluetooth calls count as Bluetooth use.
public final class PairedAccessoryReader: NSObject {
    public var onChange: (() -> Void)?
    public private(set) var accessories: [PairedAccessory] = []
    public private(set) var hasRead = false
    /// Reads the signal strength of connected accessories too, for the signal radar.
    public var readsSignal = false

    private var timer: Timer?
    private var connectNotification: IOBluetoothUserNotification?
    private var disconnectNotifications: [String: IOBluetoothUserNotification] = [:]

    public var isRunning: Bool {
        timer != nil
    }

    deinit {
        stop()
    }

    public func start() {
        guard timer == nil else {
            return
        }

        connectNotification = IOBluetoothDevice.register(
            forConnectNotifications: self,
            selector: #selector(deviceDidConnect(_:device:))
        )
        let timer = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        connectNotification?.unregister()
        connectNotification = nil
        disconnectNotifications.values.forEach { $0.unregister() }
        disconnectNotifications.removeAll()
        accessories = []
        hasRead = false
    }

    public func accessory(address: String) -> PairedAccessory? {
        let address = address.lowercased()
        return accessories.first { $0.address == address }
    }

    public func refresh() {
        let devices = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        var result: [PairedAccessory] = []

        for device in devices {
            guard let rawAddress = device.addressString, !rawAddress.isEmpty else {
                continue
            }
            let address = rawAddress.lowercased()
            let connected = device.isConnected()
            if connected, isRunning, disconnectNotifications[address] == nil,
               let notification = device.register(forDisconnectNotification: self, selector: #selector(deviceDidDisconnect(_:device:))) {
                disconnectNotifications[address] = notification
            }
            result.append(PairedAccessory(
                address: address,
                name: device.name ?? rawAddress,
                isConnected: connected,
                majorClass: device.deviceClassMajor,
                minorClass: device.deviceClassMinor,
                rssi: connected && readsSignal ? Self.signal(device.rawRSSI()) : nil
            ))
        }

        result.sort {
            if $0.isConnected != $1.isConnected {
                return $0.isConnected
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        let changed = !hasRead || result != accessories
        hasRead = true
        accessories = result
        if changed {
            onChange?()
        }
    }

    /// macOS reports 0 or 127 when it has no reading, for example for Bluetooth LE mice.
    static func signal(_ raw: BluetoothHCIRSSIValue) -> Int? {
        let value = Int(raw)
        return (-126 ... -1).contains(value) ? value : nil
    }

    @objc private func deviceDidConnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        refresh()
    }

    @objc private func deviceDidDisconnect(_ notification: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        notification.unregister()
        if let address = device.addressString?.lowercased() {
            disconnectNotifications[address] = nil
        }
        refresh()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard self?.isRunning == true else {
                return
            }
            self?.refresh()
        }
    }
}
