import Charts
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
    /// How long the device may be missing before it counts as gone, and how to save a new choice.
    let saveGoneAfter: (TimeInterval) -> Void
    /// When the device was heard lately, for the chart of its silences.
    let heard: () -> HeardHistory?
    @State private var draft: Double
    @State private var goneAfter: TimeInterval?

    init(
        name: String,
        isTag: Bool,
        threshold: Int,
        goneAfter: TimeInterval? = nil,
        signal: @escaping () -> Int?,
        save: @escaping (Int) -> Void,
        saveGoneAfter: @escaping (TimeInterval) -> Void = { _ in },
        heard: @escaping () -> HeardHistory? = { nil }
    ) {
        self.name = name
        self.isTag = isTag
        self.signal = signal
        self.save = save
        self.saveGoneAfter = saveGoneAfter
        self.heard = heard
        _draft = State(initialValue: Double(threshold))
        _goneAfter = State(initialValue: goneAfter)
    }

    init(device: TrustedDevice, away: AwayMonitor) {
        self.init(
            name: device.label.title,
            isTag: device.kind == .tracker,
            threshold: device.rangeThreshold,
            goneAfter: device.goneAfter,
            signal: { away.currentSignal(forDeviceID: device.id) },
            save: { away.setRangeThreshold($0, forDeviceID: device.id) },
            saveGoneAfter: { away.setGoneAfter($0, forDeviceID: device.id) },
            heard: { away.heardHistory(forDeviceID: device.id) }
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
            if let goneAfter {
                Divider()
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let history = heard() {
                        HeardGapChart(name: name, isTag: isTag, history: history, goneAfter: goneAfter, now: context.date)
                    }
                }
                if isTag {
                    Picker("Counts as gone after", selection: Binding(get: { goneAfter }, set: { self.goneAfter = $0; saveGoneAfter($0) })) {
                        ForEach(AwayDefaults.trackerGoneAfterChoices, id: \.self) { seconds in
                            Text("\(ReportClock.clock(seconds)) without a report").tag(seconds)
                        }
                    }
                } else {
                    goneAfterControls(goneAfter)
                }
                Text(isTag
                    ? "Longer means fewer false alarms when the tag is slow to report, but away mode can only start this long after you leave, so keep it well under your normal lock delay."
                    : "Away mode starts this long after \(name) drops out of range or goes quiet. Dots above the red line would have started it, so set it just above the ones from times you were at this Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(width: 360)
        .onDisappear {
            commit()
            if let goneAfter {
                saveGoneAfter(goneAfter)
            }
        }
    }

    private func commit() {
        save(BLERange.clamped(Int(draft.rounded())))
    }

    /// A slider in 1-second steps, with arrows for single seconds. The chart's red line follows while dragging,
    /// and the time is saved when the drag ends.
    private func goneAfterControls(_ seconds: TimeInterval) -> some View {
        let range = AwayDefaults.deviceGoneAfterRange
        // A time saved before this range existed stays in effect until changed; the controls show its nearest end.
        let shown = min(max(seconds, range.lowerBound), range.upperBound)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Counts as gone after")
                Spacer()
                Text(DurationFormatter.menuDelayLabel(seconds))
                    .font(.title3.weight(.semibold).monospacedDigit())
                Stepper(
                    "Counts as gone after",
                    value: Binding(get: { shown }, set: { goneAfter = $0; saveGoneAfter($0) }),
                    in: range,
                    step: 1
                )
                .labelsHidden()
                .help("Change it 1 second at a time")
            }
            Slider(value: Binding(get: { shown }, set: { goneAfter = $0 }), in: range, step: 1) {
                Text("Counts as gone after")
            } minimumValueLabel: {
                Text("\(Int(range.lowerBound)) s")
            } maximumValueLabel: {
                Text("\(Int(range.upperBound)) s")
            } onEditingChanged: { editing in
                if !editing, let goneAfter {
                    saveGoneAfter(goneAfter)
                }
            }
            .labelsHidden()
            .font(.caption)
        }
    }
}

/// How long a device went unheard over the last half hour, one dot per silence, with a red line where a silence
/// makes it count as gone. The dot at the right edge is the silence going on now.
struct HeardGapChart: View {
    let name: String
    let isTag: Bool
    let history: HeardHistory
    let goneAfter: TimeInterval
    let now: Date

    var body: some View {
        let gaps = history.gaps(now: now)
        let limit = history.staleAfter + goneAfter
        let longest = gaps.map(\.seconds).max() ?? 0
        VStack(alignment: .leading, spacing: 6) {
            Text(isTag ? "Time between reports, last 30 min" : "Time between broadcasts, last 30 min")
                .font(.subheadline.weight(.semibold))
            if gaps.count < 2 {
                Text("Not heard enough yet. Keep this open, or check back after \(name) has been near this Mac for a few minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Chart {
                    ForEach(gaps) { gap in
                        PointMark(x: .value("Heard again", gap.end), y: .value("Silence", gap.seconds))
                            .foregroundStyle(gap.seconds > limit ? Color.red : Color.accentColor)
                            .symbolSize(16)
                    }
                    RuleMark(y: .value("Counts as gone", limit))
                        .foregroundStyle(Color.red)
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
                .chartYScale(domain: 0 ... max(limit, longest) * 1.15)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.hour().minute())
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading) { value in
                        AxisGridLine()
                        AxisValueLabel {
                            if let seconds = value.as(Double.self) {
                                Text("\(Int(seconds)) s")
                            }
                        }
                    }
                }
                .frame(height: 110)
                Text(summary(gaps: gaps, limit: limit, longest: longest))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func summary(gaps: [HeardGap], limit: TimeInterval, longest: TimeInterval) -> String {
        // The last silence is still going on, so it doesn't count toward the usual pace or the red dots.
        let finished = gaps.dropLast().map(\.seconds).sorted()
        let usual = finished[finished.count / 2]
        let gone = finished.filter { $0 > limit }.count
        var text = "Usually heard every \(Self.seconds(usual)). Longest silence: \(Self.seconds(longest)). Red dots counted as gone: \(gone)."
        if history.staleAfter > 0 {
            text += " The red line is at \(Self.seconds(limit)) because a sighting still counts for \(Self.seconds(history.staleAfter)) before the \(DurationFormatter.menuDelayLabel(goneAfter)) wait starts."
        }
        return text
    }

    private static func seconds(_ value: TimeInterval) -> String {
        value < 10 ? String(format: "%.1f s", value) : "\(Int(value.rounded())) s"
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

