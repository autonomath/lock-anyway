import SwiftUI

/// The controls for a range edge: the exact value, a slider, 1 dB steps, presets, and the device's live signal
/// against the edge. Used to change a trusted device's range and to choose one while adding a device.
struct RangeControls: View {
    let name: String
    let isTag: Bool
    /// The device's signal right now, read once a second.
    let signal: () -> Int?
    @Binding var draft: Double
    /// Called when a change is finished: a slider drag ends, a step, a preset, or Set Edge Here.
    let changed: () -> Void

    private var threshold: Int {
        BLERange.clamped(Int(draft.rounded()))
    }

    private var limits: ClosedRange<Double> {
        Double(BLERange.thresholdLimits.lowerBound) ... Double(BLERange.thresholdLimits.upperBound)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(SignalFormatter.dBm(threshold))
                    .font(.title2.weight(.semibold).monospacedDigit())
                Text("or stronger")
                    .foregroundStyle(.secondary)
                Spacer()
                Stepper("Edge", value: stepperBinding, in: BLERange.thresholdLimits, step: 1)
                    .labelsHidden()
                    .help("Move the edge 1 dB at a time")
            }

            Slider(value: $draft, in: limits, step: 1) {
                Text("Edge")
            } minimumValueLabel: {
                Text("Farther")
            } maximumValueLabel: {
                Text("Closer")
            } onEditingChanged: { editing in
                if !editing {
                    changed()
                }
            }
            .labelsHidden()
            .font(.caption)

            HStack(spacing: 6) {
                // Farthest first, matching the slider.
                ForEach(Array(BLERange.allCases.reversed())) { range in
                    Button {
                        draft = Double(range.threshold)
                        changed()
                    } label: {
                        VStack(spacing: 0) {
                            Text(range.title)
                            Text(SignalFormatter.dBm(range.threshold))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.accentColor, lineWidth: threshold == range.threshold ? 2 : 0)
                    )
                    .help("\(range.title): about \(RadarScale.distanceText(forRSSI: range.threshold).dropFirst()) for a typical device")
                }
            }

            Divider()

            TimelineView(.periodic(from: .now, by: 1)) { _ in
                liveSignal(signal())
            }

            Text("Each device transmits at its own strength, so choose the edge by signal rather than distance. Once out of range, \(name) counts as nearby again at \(SignalFormatter.dBm(min(threshold + AwayDefaults.rangeHysteresis, BLERange.thresholdLimits.upperBound))).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var stepperBinding: Binding<Int> {
        Binding(
            get: { threshold },
            set: { value in
                draft = Double(value)
                changed()
            }
        )
    }

    private func liveSignal(_ signal: Int?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SignalMeter(signal: signal, threshold: threshold)
            HStack {
                if let signal {
                    let zone = SignalZone(signal: signal, threshold: threshold)
                    Text("Signal now: \(SignalFormatter.dBm(signal))")
                        .monospacedDigit()
                    HStack(spacing: 4) {
                        Circle()
                            .fill(zone.color)
                            .frame(width: 8, height: 8)
                        Text(zone.title)
                            .foregroundStyle(.secondary)
                    }
                    .help(zone.help)
                } else {
                    Text("No signal reading yet")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Set Edge Here") {
                    if let signal {
                        draft = Double(signal)
                        changed()
                    }
                }
                .disabled(signal == nil)
                .help("Uses the current signal as the edge")
            }
            .font(.callout)
            Text(isTag
                ? "Hold \(name) where nearby should end, wait for a couple of reports, then click Set Edge Here."
                : "Hold \(name) where nearby should end, wait a few seconds, then click Set Edge Here.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Changes a trusted device's range edge, saving each change as it is made. Used from the Away tab and the radar.
struct RangeEditor: View {
    let name: String
    let isTag: Bool
    let signal: () -> Int?
    let save: (Int) -> Void
    @State private var draft: Double

    init(name: String, isTag: Bool, threshold: Int, signal: @escaping () -> Int?, save: @escaping (Int) -> Void) {
        self.name = name
        self.isTag = isTag
        self.signal = signal
        self.save = save
        _draft = State(initialValue: Double(threshold))
    }

    init(device: TrustedDevice, away: AwayMonitor) {
        self.init(
            name: device.label.title,
            isTag: device.kind == .tracker,
            threshold: device.rangeThreshold,
            signal: { away.currentSignal(forDeviceID: device.id) },
            save: { away.setRangeThreshold($0, forDeviceID: device.id) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(name) counts as nearby at")
                .font(.headline)
            RangeControls(
                name: name,
                isTag: isTag,
                signal: signal,
                draft: $draft,
                changed: commit
            )
        }
        .padding(16)
        .frame(width: 360)
        .onDisappear(perform: commit)
    }

    private func commit() {
        save(BLERange.clamped(Int(draft.rounded())))
    }
}

/// An Add button that first asks how close the new device must be to count as nearby.
struct AddDeviceButton: View {
    let name: String
    let isTag: Bool
    let signal: () -> Int?
    let add: (Int) -> Void
    var controlSize: ControlSize = .regular
    @State private var isPresented = false

    var body: some View {
        Button("Add\u{2026}") {
            isPresented = true
        }
        .controlSize(controlSize)
        .help("Choose how close \(name) must be to count as nearby, then add it")
        .popover(isPresented: $isPresented, arrowEdge: .leading) {
            AddDevicePanel(name: name, isTag: isTag, signal: signal) { threshold in
                isPresented = false
                add(threshold)
            } cancel: {
                isPresented = false
            }
        }
    }
}

/// Chooses the range edge for a device about to be added. It starts at Normal, or 5 dB below the device's
/// current signal when it already reads weaker, so a device added from across the room starts out nearby.
struct AddDevicePanel: View {
    let name: String
    let isTag: Bool
    let signal: () -> Int?
    let add: (Int) -> Void
    let cancel: () -> Void
    @State private var draft: Double

    init(name: String, isTag: Bool, signal: @escaping () -> Int?, add: @escaping (Int) -> Void, cancel: @escaping () -> Void) {
        self.name = name
        self.isTag = isTag
        self.signal = signal
        self.add = add
        self.cancel = cancel
        _draft = State(initialValue: Double(BLERange.suggestedThreshold(forSignal: signal())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add \(name)")
                .font(.headline)
            Text("Counts as nearby at")
                .font(.callout)
                .foregroundStyle(.secondary)
            RangeControls(name: name, isTag: isTag, signal: signal, draft: $draft, changed: {})

            if isTag, let current = signal(), current < AwayDefaults.trackerHeldCloseRSSI {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                    Text("Tags nearby all look alike. If this one is yours, its signal gets stronger as you bring it closer, and in the radar its dot moves toward the middle.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button("Add") {
                    add(BLERange.clamped(Int(draft.rounded())))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

/// Where a signal sits against an edge. Between the edge and 5 dB above it, a device keeps whichever state it
/// had, so it doesn't flicker at the boundary.
enum SignalZone {
    case nearby
    case edge
    case outOfRange

    init(signal: Int, threshold: Int) {
        if signal >= threshold + AwayDefaults.rangeHysteresis {
            self = .nearby
        } else if signal >= threshold {
            self = .edge
        } else {
            self = .outOfRange
        }
    }

    var title: String {
        switch self {
        case .nearby:
            return "nearby"
        case .edge:
            return "at the edge"
        case .outOfRange:
            return "out of range"
        }
    }

    var color: Color {
        switch self {
        case .nearby:
            return .green
        case .edge:
            return .yellow
        case .outOfRange:
            return .orange
        }
    }

    var help: String {
        switch self {
        case .nearby:
            return "Strong enough to count as nearby."
        case .edge:
            return "Within 5 dB above the edge: a nearby device stays nearby and an out-of-range one stays out until it reads stronger."
        case .outOfRange:
            return "Weaker than the edge: counts as gone after its grace period."
        }
    }
}

/// A bar from -100 dBm to -30 dBm, filled up to the current signal, with a tick at the edge and a shaded band
/// for the 5 dB above it where a device keeps its state.
struct SignalMeter: View {
    let signal: Int?
    let threshold: Int

    private func fraction(_ value: Int) -> CGFloat {
        let limits = BLERange.thresholdLimits
        return CGFloat(BLERange.clamped(value) - limits.lowerBound) / CGFloat(limits.upperBound - limits.lowerBound)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.18))
                if let signal {
                    Capsule()
                        .fill(SignalZone(signal: signal, threshold: threshold).color)
                        .frame(width: max(8, width * fraction(signal)))
                }
                Rectangle()
                    .fill(Color.primary.opacity(0.18))
                    .frame(width: width * (fraction(threshold + AwayDefaults.rangeHysteresis) - fraction(threshold)), height: 16)
                    .offset(x: width * fraction(threshold))
                Rectangle()
                    .fill(Color.primary)
                    .frame(width: 2, height: 16)
                    .offset(x: width * fraction(threshold) - 1)
            }
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel(signal.map { "Signal \(SignalFormatter.dBm($0)), edge \(SignalFormatter.dBm(threshold))" } ?? "No signal reading, edge \(SignalFormatter.dBm(threshold))")
    }
}

