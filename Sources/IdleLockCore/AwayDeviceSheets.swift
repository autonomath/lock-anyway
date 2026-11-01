import AppKit
import SwiftUI

/// The three lists in Add Device, one at a time so each gets the full height.
private enum DevicePickerList: String, CaseIterable, Identifiable {
    case paired
    case nearby
    case trackers

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .paired:
            return "Paired accessories"
        case .nearby:
            return "Nearby devices"
        case .trackers:
            return "Item trackers"
        }
    }

    var hint: String {
        switch self {
        case .paired:
            return "Headphones, keyboards, and mice count as nearby while connected."
        case .nearby:
            return "iPhones, Apple Watches, and other devices count as nearby by signal strength. Bring yours next to the Mac; it moves to the top."
        case .trackers:
            return "AirTags, Find My items, and SmartTags count as nearby by signal strength. Hold yours against the Mac; it moves to the top. SmartTags can take a minute to show up."
        }
    }
}

struct DevicePickerSheet: View {
    @ObservedObject var away: AwayMonitor
    @Binding var isPresented: Bool
    let showRadar: () -> Void
    @State private var filter = ""
    @AppStorage("devicePickerList") private var list: DevicePickerList = .paired

    /// Tall enough for a dozen rows, but never taller than the screen allows.
    private var sheetHeight: CGFloat {
        let available = (NSScreen.main?.visibleFrame.height ?? 900) - 160
        return min(680, max(440, available))
    }

    private var accessories: [PairedAccessory] {
        away.pickerAccessories.filter { matches($0.name) }
    }

    private var trackers: [NearbyTracker] {
        away.pickerTrackers.filter { matches($0.type.pickerTitle) }
    }

    private var nearby: [NearbyBLEDevice] {
        away.pickerNearby.filter { matches($0.label.title) || matches($0.displayName) || matches($0.detail) }
    }

    private func count(_ list: DevicePickerList) -> Int {
        switch list {
        case .paired:
            return accessories.count
        case .nearby:
            return nearby.count
        case .trackers:
            return trackers.count
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Text("Add a Trusted Device")
                    .font(.title3.weight(.semibold))
                Spacer()
                TextField("Filter by name", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
            }

            if let notice = away.bluetoothNotice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(notice)
                        .fixedSize(horizontal: false, vertical: true)
                    if BluetoothAccess.isDenied {
                        Button("Open Settings") {
                            away.openBluetoothSettings()
                        }
                    }
                }
                .font(.callout)
            }

            Picker("List", selection: $list) {
                ForEach(DevicePickerList.allCases) { item in
                    Text("\(item.title) (\(count(item)))").tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Text(list.hint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch list {
                    case .paired:
                        pairedRows
                    case .nearby:
                        nearbyRows
                    case .trackers:
                        trackerRows
                    }
                }
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(Color(nsColor: .separatorColor))
            )

            HStack {
                Button("Show Radar", action: showRadar)
                    .help("See every device and tag by signal strength, and add or remove them there")
                Spacer()
                Button("Done") {
                    isPresented = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: PreferencesLayout.width, height: sheetHeight)
        .onAppear {
            away.beginDevicePicker()
        }
        .onDisappear {
            away.endDevicePicker()
        }
    }

    @ViewBuilder
    private var pairedRows: some View {
        if accessories.isEmpty {
            placeholder(filter.isEmpty ? "No paired accessories found." : "No matches.")
        }
        ForEach(accessories) { accessory in
            row(symbol: accessory.symbol, title: accessory.name, detail: accessory.isConnected ? "Connected" : "Not connected") {
                if away.isTrusted(accessory) {
                    removeButton(id: accessory.address)
                } else {
                    // Accessories count as nearby while connected, so there is no range to choose.
                    Button("Add") {
                        away.addAccessory(accessory)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var nearbyRows: some View {
        if nearby.isEmpty {
            placeholder(filter.isEmpty ? "Looking for nearby devices\u{2026}" : "No matches.")
        }
        ForEach(nearby) { device in
            row(symbol: device.symbol, title: device.label.title, detail: "\(device.detail) \u{00B7} \(RadarScale.distanceText(forRSSI: device.rssi))") {
                if away.isTrusted(device) {
                    removeButton(id: device.identifier.uuidString)
                } else {
                    AddDeviceButton(
                        name: device.label.title,
                        isTag: false,
                        signal: { away.pickerNearby.first { $0.identifier == device.identifier }?.rssi },
                        add: { away.addNearbyDevice(device, threshold: $0) }
                    )
                    .disabled(device.name == nil)
                }
            }
        }
    }

    @ViewBuilder
    private var trackerRows: some View {
        if trackers.isEmpty {
            placeholder(filter.isEmpty ? "Listening for AirTags and SmartTags\u{2026}" : "No matches.")
        }
        ForEach(trackers) { tag in
            row(symbol: tag.type.symbol, title: tag.type.pickerTitle, detail: "\(SignalFormatter.dBm(tag.rssi)) \u{00B7} \(RadarScale.distanceText(forRSSI: tag.rssi))") {
                if tag.isFollowed {
                    if let id = tag.followedBy {
                        removeButton(id: id)
                    } else {
                        Text("Added")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    AddDeviceButton(
                        name: tag.type.nextName(existing: []),
                        isTag: true,
                        signal: { away.pickerTrackers.first { $0.identifier == tag.identifier }?.rssi },
                        add: { away.addTracker(tag, threshold: $0) }
                    )
                }
            }
        }
    }

    private func matches(_ text: String) -> Bool {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return query.isEmpty || text.localizedCaseInsensitiveContains(query)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
    }

    private func removeButton(id: String) -> some View {
        Button("Remove") {
            away.removeDevice(id: id)
        }
        .help("Remove from trusted devices")
    }

    private func row<Trailing: View>(symbol: String, title: String, detail: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
    }
}

struct TrustNetworkSheet: View {
    @ObservedObject var away: AwayMonitor
    let candidate: NetworkTrustCandidate
    let close: () -> Void
    @State private var label: String

    init(away: AwayMonitor, candidate: NetworkTrustCandidate, close: @escaping () -> Void) {
        self._away = ObservedObject(wrappedValue: away)
        self.candidate = candidate
        self.close = close
        self._label = State(initialValue: candidate.suggestedLabel)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Trust This Network")
                .font(.title3.weight(.semibold))
            Text("Lock Anyway recognizes this network by its router. Give it a name you will recognize.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: $label)
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Trust") {
                    away.trustNetwork(gatewayMAC: candidate.gatewayMAC, label: label)
                    close()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(label.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onReceive(away.$pendingNetworkName) { name in
            if let name, label == candidate.suggestedLabel {
                label = name
            }
        }
    }
}
