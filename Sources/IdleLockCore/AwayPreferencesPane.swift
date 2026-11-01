import AppKit
import SwiftUI

struct AwayPane: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var away: AwayMonitor
    let monitor: IdleMonitor
    let showRadar: () -> Void
    let previewAway: () -> Void

    @State private var showingDevicePicker = false
    @State private var networkCandidate: NetworkTrustCandidate?
    @State private var preparingNetwork = false

    var body: some View {
        Form {
            Section {
                header
                if settings.awayModeEnabled {
                    AwayStatusLabel(tone: line.tone, text: line.title, detail: line.detail)
                        .padding(.vertical, 2)
                    if let rule = away.explanation?.rule {
                        Label(rule, systemImage: "info.circle")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if settings.awayModeEnabled {
                radarCard
                timing
                devices
                networks
            } else {
                introduction
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .frame(width: PreferencesLayout.width)
        .sheet(isPresented: $showingDevicePicker) {
            DevicePickerSheet(away: away, isPresented: $showingDevicePicker, showRadar: showRadar)
        }
        .sheet(item: $networkCandidate) { candidate in
            TrustNetworkSheet(away: away, candidate: candidate) {
                networkCandidate = nil
            }
        }
    }

    private var line: AwayStatusLine {
        AwayStatusLine(
            status: away.status,
            normalDelay: settings.lockDelaySeconds,
            awayDelay: settings.effectiveAwayDelaySeconds,
            explanation: away.explanation
        )
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            AwayIcon(size: 44)
            VStack(alignment: .leading, spacing: 4) {
                Text("Lock sooner when away")
                    .font(.title3.weight(.semibold))
                Text("When the devices or networks you trust are gone, an idle Mac locks after a shorter delay. It never locks while you use the keyboard or mouse.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("Lock sooner when away", isOn: enabledBinding)
                .labelsHidden()
        }
        .padding(.vertical, 4)
    }

    private var introduction: some View {
        Section {
            AwaySignalRow(
                symbol: "headphones",
                title: "Headphones and accessories",
                detail: "Away when they disconnect from this Mac."
            )
            AwaySignalRow(
                symbol: "iphone",
                title: "iPhone or Apple Watch",
                detail: "Away when it moves out of Bluetooth range."
            )
            AwaySignalRow(
                symbol: "wifi",
                title: "Trusted Wi-Fi networks",
                detail: "Away when this Mac leaves your trusted networks."
            )
            AwaySignalRow(
                symbol: TrackerType.findMy.symbol,
                title: "AirTag or SmartTag",
                detail: "Away when it\u{2019}s no longer heard near this Mac."
            )
        } header: {
            Text("What counts as away")
        } footer: {
            Text(away.status.hasSignals
                ? "Your trusted devices and networks are saved. Turn away mode on to use them again."
                : "Turn away mode on to choose devices and networks. macOS asks for Bluetooth or Location access only when you add one.")
        }
    }

    private var timing: some View {
        Section {
            DurationChoice(
                title: "Lock after",
                customTitle: "Custom delay",
                presets: AwayDefaults.delayPresetSeconds,
                value: settings.awayLockDelaySeconds,
                customSeed: settings.awayLockDelaySeconds,
                parseError: "Could not parse the away delay.",
                choosePreset: setAwayDelay,
                chooseCustom: setAwayDelay
            )

            Picker("Countdown", selection: awayCountdownBinding) {
                ForEach(AwayDefaults.countdownPresetSeconds, id: \.self) { seconds in
                    Text(DurationFormatter.menuDelayLabel(seconds)).tag(seconds)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent {
                Button("Preview", action: previewAway)
            } label: {
                Text("Alert and countdown")
                Text("A card names the missing device as soon as it\u{2019}s gone.")
            }
        } header: {
            Text("When you\u{2019}re away")
        } footer: {
            if let note = awayLimitNote {
                Text(note)
            }
        }
    }

    /// The radar is where devices are added, removed, and given a range, so it leads the Away tab.
    private var radarCard: some View {
        Section {
            HStack(alignment: .center, spacing: 16) {
                Button(action: showRadar) {
                    SignalRadarThumbnail(away: away, size: 128)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Open the signal radar")

                VStack(alignment: .leading, spacing: 6) {
                    Text("Signal Radar")
                        .font(.title3.weight(.semibold))
                    Text("See every device, tag, and network around this Mac by signal strength. Add or remove trusted devices there, and drag a device\u{2019}s ring to set how close it must be.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button(action: showRadar) {
                        Label("Open Radar", systemImage: RadarSymbol.name)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 2)
                }
            }
            .padding(.vertical, 6)
        }
    }

    private var devices: some View {
        Section {
            if away.deviceRows.isEmpty {
                Text("None yet. Away mode starts when every trusted device is gone.")
                    .foregroundStyle(.secondary)
            }

            // With one device the two rules are the same, so the choice appears once there are two.
            if away.deviceRows.count > 1 {
                Picker("Start away mode when", selection: deviceRuleBinding) {
                    ForEach(AwayDeviceRule.allCases) { rule in
                        Text(rule.title).tag(rule)
                    }
                }
                .pickerStyle(.segmented)
                .help("All are gone: one device nearby keeps the normal delay. Any one is gone: the shorter delay starts as soon as one device leaves.")
            }

            ForEach(away.deviceRows) { row in
                TrustedDeviceRowView(row: row, away: away)
            }

            if let verdict = away.explanation?.deviceVerdict {
                GroupVerdict(text: verdict, state: deviceVerdictState)
            }

            if away.deviceRows.contains(where: { $0.device.kind == .tracker }) {
                Text("Tags change their Bluetooth identity every 15 minutes and carry nothing that names their owner, so any tag of the same kind clearly inside the range counts as yours.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 12) {
                Text("Headphones and wearables make the best trusted devices. Keyboards and mice can disconnect while idle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button("Add Device\u{2026}") {
                    showingDevicePicker = true
                }
            }
        } header: {
            SectionRuleHeader(title: "Trusted devices", rule: away.explanation?.deviceRule)
        }
    }

    private var deviceVerdictState: GroupVerdict.State {
        guard let explanation = away.explanation else {
            return .waiting
        }
        if explanation.devicesAway {
            return .away
        }
        return away.deviceRows.contains { $0.isPresent } ? .keepsOff : .waiting
    }

    private var deviceRuleBinding: Binding<AwayDeviceRule> {
        Binding(
            get: { settings.awayDeviceRule },
            set: { rule in
                away.setDeviceRule(rule)
                monitor.refreshSoon()
            }
        )
    }

    private var networks: some View {
        Section {
            if away.networkRows.isEmpty {
                Text("None yet. Away mode starts when this Mac leaves every trusted network.")
                    .foregroundStyle(.secondary)
            }

            ForEach(away.networkRows) { row in
                HStack(spacing: 10) {
                    Image(systemName: "wifi")
                        .frame(width: 22)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.network.label)
                        Text(row.isConnected ? "Connected now" : "Not connected")
                            .font(.caption)
                            .foregroundStyle(row.isConnected ? Color.green : Color.secondary)
                    }
                    Spacer(minLength: 8)
                    Button("Remove") {
                        away.removeNetwork(gatewayMAC: row.network.gatewayMAC)
                    }
                }
            }

            if let verdict = away.explanation?.networkVerdict {
                GroupVerdict(
                    text: verdict,
                    state: away.explanation?.networkAway == true ? .away : away.networkRows.contains { $0.isConnected } ? .keepsOff : .waiting
                )
            }

            HStack(spacing: 12) {
                Text(networkHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Button("Trust Current Network") {
                    trustCurrentNetwork()
                }
                .disabled(away.currentNetwork == nil || away.currentNetwork?.isTrusted == true || preparingNetwork)
            }
        } header: {
            SectionRuleHeader(title: "Trusted networks", rule: away.explanation?.networkRule)
        }
    }

    private var networkHint: String {
        guard let current = away.currentNetwork else {
            return "No network"
        }
        if current.isTrusted {
            return "This network is trusted."
        }
        return "Lock Anyway recognizes a network by its router."
    }

    private var awayLimitNote: String? {
        if settings.effectiveAwayDelaySeconds < settings.awayLockDelaySeconds {
            return "Uses \(DurationFormatter.compact(settings.effectiveAwayDelaySeconds)) because the normal delay is shorter."
        }
        if settings.effectiveAwayCountdownSeconds < settings.awayCountdownSeconds {
            return "The countdown is shortened to \(DurationFormatter.compact(settings.effectiveAwayCountdownSeconds)) to fit the away delay."
        }
        return nil
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { settings.awayModeEnabled },
            set: { enabled in
                away.setEnabled(enabled)
                monitor.refreshSoon()
            }
        )
    }

    private var awayCountdownBinding: Binding<TimeInterval> {
        Binding(
            get: { settings.awayCountdownSeconds },
            set: { value in
                away.setAwayCountdown(value)
                monitor.refreshSoon()
            }
        )
    }

    private func setAwayDelay(_ seconds: TimeInterval) {
        away.setAwayDelay(seconds)
        monitor.refreshSoon()
    }

    private func trustCurrentNetwork() {
        preparingNetwork = true
        away.prepareNetworkTrust { candidate in
            preparingNetwork = false
            if let candidate {
                networkCandidate = candidate
            } else {
                presentErrorAlert("Lock Anyway could not identify the current network's router.")
            }
        }
    }
}

private struct AwaySignalRow: View {
    let symbol: String
    let title: String
    let detail: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

/// A section heading with its away rule on the right, such as "Away when all 2 are gone".
private struct SectionRuleHeader: View {
    let title: String
    let rule: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
            Spacer(minLength: 12)
            if let rule {
                Text(rule)
                    .fontWeight(.regular)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Where a group of trusted devices or networks stands right now.
private struct GroupVerdict: View {
    enum State {
        /// Something here keeps away mode off.
        case keepsOff
        /// The group counts as away.
        case away
        /// Out of range and counting down, or still checking.
        case waiting
    }

    let text: String
    let state: State

    var body: some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
        .font(.callout)
    }

    private var symbol: String {
        switch state {
        case .keepsOff:
            return "checkmark.circle.fill"
        case .away:
            return "figure.walk.departure"
        case .waiting:
            return "clock"
        }
    }

    private var color: Color {
        switch state {
        case .keepsOff:
            return .green
        case .away:
            return .orange
        case .waiting:
            return .yellow
        }
    }
}

private struct TrustedDeviceRowView: View {
    let row: TrustedDeviceRow
    let away: AwayMonitor

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: row.device.symbol)
                .frame(width: 22)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.device.label.title)
                    if let subtitle = row.device.label.subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if row.device.trackerType != nil {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        statusLine(heard: away.lastReport(forDeviceID: row.device.id).map {
                            ReportClock.heardText(lastHeard: $0, now: context.date)
                        })
                    }
                } else {
                    statusLine(heard: nil)
                }
            }
            .help(rowHelp)
            Spacer(minLength: 8)
            if row.needsBluetoothAccess {
                Button("Open Settings") {
                    away.openBluetoothSettings()
                }
            }
            if row.device.kind == .ble || row.device.kind == .tracker {
                RangeButton(device: row.device, away: away)
            }
            Button("Remove") {
                away.removeDevice(id: row.device.id)
            }
        }
    }

    /// "Nearby −48 dBm", followed for tags by how long ago they last reported, such as "heard 12 s ago".
    private func statusLine(heard: String?) -> some View {
        Text(row.statusText + (heard.map { " \u{00B7} \($0)" } ?? ""))
            .font(.caption.monospacedDigit())
            .foregroundStyle(row.isPresent ? Color.green : Color.secondary)
    }

    private var rowHelp: String {
        switch row.device.trackerType {
        case .smartTag:
            return "Shows how long ago this tag last reported. SmartTags report rarely, so it counts as gone only after \(ReportClock.clock(TrackerType.smartTag.reportWindow)) without a report."
        case .findMy:
            return "Shows how long ago this tag last reported. It counts as gone after \(ReportClock.clock(TrackerType.findMy.reportWindow)) without a report."
        case nil:
            return ""
        }
    }
}

/// Shows a device's range edge, such as "Near" or "−58 dBm", and opens the editor.
private struct RangeButton: View {
    let device: TrustedDevice
    let away: AwayMonitor
    @State private var isEditing = false

    var body: some View {
        Button {
            isEditing.toggle()
        } label: {
            HStack(spacing: 4) {
                Text(BLERange.title(threshold: device.rangeThreshold))
                    .monospacedDigit()
                Image(systemName: "slider.horizontal.3")
                    .font(.caption)
            }
            .frame(minWidth: 76)
        }
        .help("\(device.label.title) counts as nearby while its signal is \(SignalFormatter.dBm(device.rangeThreshold)) or stronger. Click to change it.")
        .popover(isPresented: $isEditing, arrowEdge: .bottom) {
            RangeEditor(device: device, away: away)
        }
    }
}
