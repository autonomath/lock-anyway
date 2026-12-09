import AppKit
import SwiftUI

/// A window that places nearby Bluetooth devices, tags, and Wi-Fi networks around the Mac by signal strength.
@MainActor
final class RadarWindowController: NSObject, NSWindowDelegate {
    private let awayMonitor: AwayMonitor
    private var window: NSWindow?
    /// Between show() and close. A minimized window still counts as open.
    private var isOpen = false

    init(awayMonitor: AwayMonitor) {
        self.awayMonitor = awayMonitor
        super.init()
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SignalRadarView(away: awayMonitor))
            let created = NSWindow(contentViewController: hosting)
            created.title = "Signal Radar"
            created.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            created.setContentSize(NSSize(width: 1_050, height: 700))
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            window = created
        }
        isOpen = true
        awayMonitor.beginRadar()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        awayMonitor.endRadar()
    }

    /// The radar's full Bluetooth scan and once-a-second refresh run only while some of the window is on screen,
    /// so a minimized radar, one on another Space, or one hidden behind other windows costs nothing.
    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard isOpen, let window else {
            return
        }
        if window.occlusionState.contains(.visible) {
            awayMonitor.beginRadar()
        } else {
            awayMonitor.endRadar()
        }
    }
}

private enum RadarFilter: String, CaseIterable, Identifiable {
    case all
    case trusted
    case tags
    case wifi
    case devices

    var id: String {
        rawValue
    }

    var title: String {
        switch self {
        case .all:
            return "All"
        case .trusted:
            return "Trusted"
        case .tags:
            return "Tags"
        case .wifi:
            return "Wi-Fi"
        case .devices:
            return "Devices"
        }
    }

    func includes(_ blip: RadarBlip) -> Bool {
        switch self {
        case .all:
            return true
        case .trusted:
            return blip.isTrusted
        case .tags:
            return blip.kind.isTag
        case .wifi:
            return blip.kind == .wifi
        case .devices:
            return !blip.kind.isTag && blip.kind != .wifi
        }
    }

    /// Unnamed devices and networks are listed only when the list is narrowed to them.
    var listsUnnamed: Bool {
        self == .wifi || self == .devices
    }

    /// The kinds this filter shows, which share the circle between them.
    var kinds: [RadarKind] {
        switch self {
        case .all, .trusted:
            return RadarKind.allCases
        case .tags:
            return [.findMy, .smartTag]
        case .wifi:
            return [.wifi]
        case .devices:
            return RadarKind.allCases.filter { !$0.isTag && $0 != .wifi }
        }
    }
}

/// What away mode decides from what the radar shows, in words: on or off, why, and the rule.
struct RadarDecision: Equatable {
    var tone: AwayStatusLine.Tone
    var headline: String
    var rule: String?

    init(status: AwayStatus, explanation: AwayExplanation?) {
        if !status.isEnabled {
            tone = .off
            headline = "Away mode is off. Turn it on in Preferences \u{2192} Away to lock sooner when these devices are gone."
            rule = nil
            return
        }
        guard let explanation else {
            tone = .off
            headline = "Away mode has nothing to watch yet. Click Add\u{2026} on a device in the list to trust it."
            rule = nil
            return
        }
        rule = explanation.rule
        if status.isSuspended {
            tone = .attention
            if case .paused = status.suspension {
                headline = "Away mode is paused until this Mac next locks."
            } else {
                headline = "Away mode is paused until a trusted device or network is back or \(AwaySuspension.idleLapse)."
            }
        } else if status.isAway {
            tone = .away
            headline = "Away now: \(explanation.reason)."
        } else {
            tone = .ready
            let reason = explanation.reason
            headline = reason.isEmpty ? "Not away." : "Not away: \(reason)."
        }
    }
}

private struct RadarDecisionView: View {
    let decision: RadarDecision

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 7) {
                Circle()
                    .fill(decision.tone.color)
                    .frame(width: 9, height: 9)
                Text(decision.headline)
                    .font(.callout.weight(.semibold))
            }
            if let rule = decision.rule {
                Text(rule)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 560)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(decision.tone.color.opacity(0.12)))
        .accessibilityElement(children: .combine)
    }
}


/// The radar's symbol in menus and buttons.
enum RadarSymbol {
    static let name = DeviceSymbol.available("scope", fallback: "dot.radiowaves.left.and.right")
}

/// A small, read-only radar of the trusted devices, drawn like the full radar from the signals away mode
/// already reads. Preferences shows it as the way into the full radar.
struct SignalRadarThumbnail: View {
    @ObservedObject var away: AwayMonitor
    let size: CGFloat

    var body: some View {
        // Tags report every few seconds; redraw on that rhythm as well as on away mode's own changes.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            plot(away.trustedRadarBlips())
        }
        .frame(width: size, height: size)
    }

    private func plot(_ blips: [RadarBlip]) -> some View {
        let radius = size / 2 - 2
        let center = CGPoint(x: size / 2, y: size / 2)
        let sectors = RadarKind.sectors(showing: RadarKind.allCases)
        let points = RadarLayout.points(for: blips, spacing: 20 / radius, sectors: sectors)
        let kinds = RadarKind.allCases.filter { kind in blips.contains { $0.kind == kind } }
        let placed = blips.filter { points[$0.id] != nil }

        return ZStack {
            RadarBackground(center: center, radius: radius, kinds: kinds, sectors: sectors)

            ForEach(blips.filter { $0.rangeThreshold != nil }) { blip in
                let edge = radius * CGFloat(RadarScale.fraction(forRSSI: blip.rangeThreshold ?? BLERange.normal.threshold))
                Circle()
                    .stroke(blip.kind.color.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: edge * 2, height: edge * 2)
                    .position(center)
            }

            Image(systemName: "laptopcomputer")
                .font(.system(size: 10, weight: .medium))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                .position(center)

            ForEach(placed) { blip in
                let point = points[blip.id] ?? RadarPoint(x: 0, y: 0)
                RadarBadge(blip: blip, size: 16)
                    .position(x: center.x + point.x * radius, y: center.y + point.y * radius)
            }

            if placed.isEmpty {
                Text(blips.isEmpty ? "No trusted devices" : "Listening\u{2026}")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
                    .position(x: center.x, y: center.y + 28)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(Self.summary(blips))
    }

    private static func summary(_ blips: [RadarBlip]) -> String {
        guard !blips.isEmpty else {
            return "Signal radar, no trusted devices"
        }
        return "Signal radar: " + blips.map { "\($0.title), \($0.status ?? "no reading")" }.joined(separator: "; ")
    }
}

private extension RadarKind {
    var color: Color {
        switch self {
        case .findMy:
            return Color(red: 0.96, green: 0.26, blue: 0.52)
        case .smartTag:
            return Color(red: 0.62, green: 0.32, blue: 0.87)
        case .wifi:
            return Color(red: 0.13, green: 0.68, blue: 0.86)
        case .phone:
            return Color(red: 0.0, green: 0.46, blue: 0.98)
        case .computer:
            return Color(red: 0.36, green: 0.36, blue: 0.80)
        case .audio:
            return Color(red: 0.98, green: 0.58, blue: 0.0)
        case .home:
            return Color(red: 0.60, green: 0.47, blue: 0.32)
        case .other:
            return Color(red: 0.55, green: 0.56, blue: 0.60)
        }
    }

    var shape: AnyShape {
        self == .wifi ? AnyShape(RoundedRectangle(cornerRadius: 6, style: .continuous)) : AnyShape(Circle())
    }
}

private enum RadarStatusColor {
    static let present = Color.green
    static let away = Color.red
    static let checking = Color.gray

    static func color(for isPresent: Bool?) -> Color {
        switch isPresent {
        case true?:
            return present
        case false?:
            return away
        case nil:
            return checking
        }
    }
}

private extension RadarBlip {
    var markerSize: CGFloat {
        if isTrusted {
            return 30
        }
        return isNamed ? 22 : 9
    }

    /// Shows how long ago a broadcast was last heard. Trusted tags also say "not heard yet" before their first one.
    var showsHeardTime: Bool {
        reportWindow != nil || lastHeard != nil
    }

    /// True once a trusted tag has been quiet longer than away mode allows.
    func isOverdue(now: Date) -> Bool {
        guard let lastHeard, let reportWindow else {
            return false
        }
        return ReportClock.isOverdue(lastHeard: lastHeard, window: reportWindow, now: now)
    }

    var heardHelp: String {
        guard let reportWindow else {
            return kind.isTag ? "Time since this tag\u{2019}s last report." : "Time since this device\u{2019}s broadcast was last heard."
        }
        return "Time since this tag\u{2019}s last report. After \(ReportClock.clock(reportWindow)) without one, away mode counts it as gone and the time turns red."
    }

    /// "Counts as nearby at −58 dBm or stronger…" for trusted devices and tags with a range.
    var edgeHelp: String? {
        rangeThreshold.map { "Counts as nearby at \(SignalFormatter.dBm($0)) or stronger. Select it, then drag its dashed ring to change that edge." }
    }

    /// Signal, distance, and broadcast name, such as "−48 dBm · ≈50 cm · Helix-611". Trusted items lead with
    /// their status, which carries the signal for Bluetooth: "Out of range (−66 dBm) · ≈2.3 m".
    var signalLine: String {
        var parts: [String] = []
        if isTrusted, let status {
            parts.append(status)
        }
        if let rssi {
            if !(isTrusted && medium == .bluetooth) {
                parts.append(SignalFormatter.dBm(rssi))
            }
            parts.append(RadarScale.distanceText(forRSSI: rssi, medium: medium))
        }
        if let detail {
            parts.append(detail)
        }
        return parts.isEmpty ? (status ?? "No signal reading") : parts.joined(separator: " \u{00B7} ")
    }
}

private extension RadarBlip.Action {
    var buttonTitle: String {
        isRemoval ? "Remove" : "Add"
    }

    var menuTitle: String {
        switch self {
        case .addTag, .addDevice:
            return "Add to Trusted Devices"
        case .removeDevice:
            return "Remove from Trusted Devices"
        case .removeNetwork:
            return "Remove from Trusted Networks"
        }
    }
}

/// Right-click actions for a radar item, matching its Add or Remove button.
private struct RadarActionMenu: ViewModifier {
    let action: RadarBlip.Action?
    let perform: (RadarBlip.Action, Int?) -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            if let action {
                Button(action.menuTitle) {
                    perform(action, nil)
                }
            }
        }
    }
}

private struct SignalRadarView: View {
    @ObservedObject var away: AwayMonitor

    var body: some View {
        SignalRadarContent(
            blips: away.radarBlips,
            notice: away.bluetoothNotice,
            decision: RadarDecision(status: away.status, explanation: away.explanation),
            perform: { action, threshold in
                away.performRadarAction(action, threshold: threshold)
            },
            setRange: { id, threshold in
                away.setRangeThreshold(threshold, forDeviceID: id)
                away.refreshRadar()
            },
            setGoneAfter: { id, seconds in
                away.setGoneAfter(seconds, forDeviceID: id)
                away.refreshRadar()
            },
            signal: { id in
                away.currentSignal(forDeviceID: id)
            },
            heard: { id in
                away.heardHistory(forDeviceID: id)
            }
        )
    }
}

private struct SignalRadarContent: View {
    let blips: [RadarBlip]
    let notice: String?
    let decision: RadarDecision
    let perform: (RadarBlip.Action, Int?) -> Void
    /// Saves a trusted device's range edge, in dBm.
    let setRange: (String, Int) -> Void
    /// Saves how long a trusted tag may go without a report.
    let setGoneAfter: (String, TimeInterval) -> Void
    /// A trusted device's signal right now, for the range editor.
    let signal: (String) -> Int?
    /// When a trusted device was heard lately, for the range editor's chart.
    let heard: (String) -> HeardHistory?
    @State private var filter: RadarFilter = .all
    @State private var selection: String?
    /// The row just clicked in the list. It is already in view, so selecting it must not scroll the list.
    @State private var clickedRow: String?
    @State private var heldMeters: [String: Double] = [:]
    @State private var heldAt = Date.distantPast
    @State private var isPointerOverList = false

    private var visible: [RadarBlip] {
        blips.filter(filter.includes)
    }

    private var rows: [RadarBlip] {
        SignalRadar.listed(visible, includeUnnamed: filter.listsUnnamed, selected: selection, heldMeters: heldMeters)
    }

    /// Re-sorts the list by the latest distances at most every 10 seconds, and not while the pointer is over it.
    /// New items keep the distance they first showed up with until the next re-sort.
    private func holdOrder() {
        let now = Date()
        if !isPointerOverList, now.timeIntervalSince(heldAt) >= 10 {
            heldAt = now
            heldMeters = Dictionary(blips.compactMap { blip in blip.meters.map { (blip.id, $0) } }, uniquingKeysWith: { first, _ in first })
        } else {
            for blip in blips where heldMeters[blip.id] == nil {
                heldMeters[blip.id] = blip.meters
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 12) {
                RadarPlot(
                    blips: visible,
                    sectors: RadarKind.sectors(showing: filter.kinds),
                    selection: $selection,
                    isEmpty: blips.isEmpty,
                    perform: perform,
                    setRange: setRange
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                RadarDecisionView(decision: decision)
                if let rangeHint {
                    Label(rangeHint, systemImage: "hand.draw")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                RadarLegend()
                Text("Distance from the Mac is estimated from signal strength; walls, pockets, and bodies make things look farther away, and Wi-Fi distances are rougher. Bluetooth can\u{2019}t tell direction, so each kind gets its own slice of the circle.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560)
            }
            .padding(20)

            Divider()

            // The filter picker needs about 360 points. Squeezed narrower, it redraws wider than the sidebar for a
            // moment after every click, so the sidebar stays wide enough to hold it at full size.
            sidebar
                .frame(width: 400)
        }
        .frame(minWidth: 970, minHeight: 640)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Show", selection: $filter) {
                ForEach(RadarFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if let notice {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(notice)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(rows) { blip in
                            RadarRow(
                                blip: blip,
                                isSelected: selection == blip.id,
                                select: {
                                    clickedRow = blip.id
                                    selection = blip.id
                                },
                                perform: perform,
                                setRange: setRange,
                                setGoneAfter: setGoneAfter,
                                currentSignal: signal,
                                heard: heard
                            )
                            .id(blip.id)
                        }
                    }
                }
                // Readings wobble every second; re-sorting that often makes rows jump under the pointer.
                .onHover { isPointerOverList = $0 }
                .onAppear(perform: holdOrder)
                .onChange(of: blips) { _ in holdOrder() }
                .onChange(of: selection) { id in
                    defer {
                        clickedRow = nil
                    }
                    // Only a dot clicked on the radar brings its row into view; a clicked row is already in view.
                    guard let id, id != clickedRow else {
                        return
                    }
                    proxy.scrollTo(id, anchor: .center)
                }
            }

            if let footnote {
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
    }

    private var footnote: String? {
        var lines: [String] = []
        if !filter.listsUnnamed {
            let devices = visible.filter { !$0.isNamed && $0.kind != .wifi }.count
            let networks = visible.filter { !$0.isNamed && $0.kind == .wifi }.count
            var dots: [String] = []
            if devices > 0 {
                dots.append("\(devices) unnamed \(devices == 1 ? "device" : "devices")")
            }
            if networks > 0 {
                dots.append("\(networks) unnamed Wi-Fi \(networks == 1 ? "network" : "networks")")
            }
            if !dots.isEmpty {
                lines.append(dots.joined(separator: " and ") + " are small dots on the radar. Click one, or choose Devices or Wi-Fi, to list them.")
            }
        }
        if visible.contains(where: { $0.kind == .wifi && !$0.isNamed && !$0.isTrusted }) {
            lines.append("macOS shows Wi-Fi network names only to apps allowed to use Location.")
        }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }

    /// Tells people they can drag a trusted device's range ring.
    private var rangeHint: String? {
        if let selected = visible.first(where: { $0.id == selection && $0.isTrusted && $0.rangeThreshold != nil }) {
            return "Drag the dashed ring to set how close \(selected.title) must be. It snaps to Desk, Near, Normal, and Far."
        }
        if visible.contains(where: { $0.isTrusted && $0.rangeThreshold != nil }) {
            return "Select a trusted device to see its range ring, then drag the ring to change it."
        }
        return nil
    }
}

private struct RadarPlot: View {
    let blips: [RadarBlip]
    let sectors: [RadarKind: ClosedRange<Double>]
    @Binding var selection: String?
    let isEmpty: Bool
    let perform: (RadarBlip.Action, Int?) -> Void
    let setRange: (String, Int) -> Void
    /// The edge being dragged, shown until it is saved on release.
    @State private var dragging: (id: String, threshold: Int)?

    private static let space = "radarPlot"

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            let radius = max(min(side / 2 - 24, geometry.size.width / 2 - 76), 40)
            let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
            let points = RadarLayout.points(for: blips, spacing: 27 / radius, sectors: sectors)
            let kinds = RadarKind.allCases.filter { kind in blips.contains { $0.kind == kind && points[$0.id] != nil } }

            ZStack {
                RadarBackground(center: center, radius: radius, kinds: kinds, sectors: sectors)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        selection = nil
                    }

                SectorLabels(kinds: kinds, sectors: sectors, center: center, radius: radius)

                if let selected = blips.first(where: { $0.id == selection && $0.isTrusted }), let savedEdge = selected.rangeThreshold {
                    let isDragging = dragging?.id == selected.id
                    let edge = isDragging ? (dragging?.threshold ?? savedEdge) : savedEdge
                    let selectedSector = sectors[selected.kind] ?? selected.kind.sector
                    let edgeAngle = Self.edgeLabelAngle(
                        near: points[selected.id].map { atan2($0.y, $0.x) }
                            ?? (selectedSector.lowerBound + selectedSector.upperBound) / 2 * Double.pi / 180
                    )
                    EdgeRing(blip: selected, threshold: edge, center: center, radius: radius, angle: edgeAngle, part: .ring, isDragging: isDragging)
                        .gesture(edgeDrag(for: selected, center: center, radius: radius))
                        .zIndex(0.5)
                    EdgeRing(blip: selected, threshold: edge, center: center, radius: radius, angle: edgeAngle, part: .label, isDragging: isDragging)
                        .gesture(edgeDrag(for: selected, center: center, radius: radius))
                        .zIndex(7)
                }

                Image(systemName: "laptopcomputer")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(Circle().stroke(Color.secondary.opacity(0.5), lineWidth: 1))
                    .position(center)
                    .help("This Mac")
                    .accessibilityLabel("This Mac")

                ForEach(blips.filter { points[$0.id] != nil }) { blip in
                    let point = points[blip.id] ?? RadarPoint(x: 0, y: 0)
                    RadarMarker(blip: blip, isSelected: selection == blip.id)
                        .position(x: center.x + point.x * radius, y: center.y + point.y * radius)
                        .zIndex(selection == blip.id ? 3 : blip.isTrusted ? 2 : 1)
                        .onTapGesture {
                            selection = blip.id
                        }
                        .modifier(RadarActionMenu(action: blip.action, perform: perform))
                }

                ForEach(blips.filter { points[$0.id] != nil && ($0.isTrusted || selection == $0.id) }) { blip in
                    let point = points[blip.id] ?? RadarPoint(x: 0, y: 0)
                    let offset = RadarLayout.labelOffset(for: blip, at: point, spacing: 27 / radius)
                    MarkerLabel(blip: blip)
                        .position(x: center.x + (point.x + offset.x) * radius, y: center.y + (point.y + offset.y) * radius)
                        .zIndex(selection == blip.id ? 6 : 5)
                        .allowsHitTesting(false)
                }

                RingLabels(center: center, radius: radius)
                    .zIndex(4)

                if isEmpty {
                    Text("Listening for nearby devices\u{2026}")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .position(x: center.x, y: center.y + 44)
                }
            }
            .coordinateSpace(name: Self.space)
            .animation(.easeInOut(duration: 0.8), value: points)
        }
    }

    /// Dragging the ring or its label moves the edge to wherever the pointer is, and saves it on release.
    private func edgeDrag(for blip: RadarBlip, center: CGPoint, radius: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
            .onChanged { value in
                let distance = hypot(value.location.x - center.x, value.location.y - center.y)
                dragging = (blip.id, RadarScale.edge(forFraction: Double(distance / radius)))
            }
            .onEnded { _ in
                if let dragging, dragging.id == blip.id {
                    setRange(blip.id, dragging.threshold)
                }
                dragging = nil
            }
    }

    /// Beside the item's dot on its edge ring, on whichever side keeps clear of the range labels at the top
    /// and bottom.
    private static func edgeLabelAngle(near angle: Double) -> Double {
        func clearance(_ candidate: Double) -> Double {
            var degrees = (candidate * 180 / .pi).truncatingRemainder(dividingBy: 360)
            if degrees < 0 {
                degrees += 360
            }
            return min(abs(degrees - 90), abs(degrees - 270))
        }
        let options = [angle + 0.45, angle - 0.45]
        return options.max { clearance($0) < clearance($1) } ?? angle
    }
}

private struct RadarBackground: View {
    let center: CGPoint
    let radius: CGFloat
    let kinds: [RadarKind]
    let sectors: [RadarKind: ClosedRange<Double>]

    private static let fills: [BLERange: Double] = [.far: 0.05, .normal: 0.07, .near: 0.09, .desk: 0.14]

    var body: some View {
        Canvas { context, _ in
            let outer = circle(fraction: 1)
            context.fill(outer, with: .color(Color.secondary.opacity(0.06)))
            for kind in kinds {
                context.fill(wedge(sectors[kind] ?? kind.sector), with: .color(kind.color.opacity(0.07)))
            }
            context.stroke(outer, with: .color(Color.secondary.opacity(0.35)), lineWidth: 1)

            for range in BLERange.allCases.reversed() {
                let path = circle(fraction: RadarScale.fraction(forRSSI: range.threshold))
                context.fill(path, with: .color(Color.accentColor.opacity(Self.fills[range] ?? 0.05)))
                let dash: [CGFloat] = range == .desk ? [] : [4, 4]
                context.stroke(path, with: .color(Color.accentColor.opacity(range == .desk ? 0.7 : 0.45)), style: StrokeStyle(lineWidth: range == .desk ? 1.5 : 1, dash: dash))
            }
        }
        .accessibilityHidden(true)
    }

    private func circle(fraction: Double) -> Path {
        let size = radius * fraction
        return Path(ellipseIn: CGRect(x: center.x - size, y: center.y - size, width: size * 2, height: size * 2))
    }

    /// A kind's slice, from just outside the Mac to the radar's edge.
    private func wedge(_ sector: ClosedRange<Double>) -> Path {
        let inner = radius * CGFloat(RadarScale.innerFraction)
        let steps = 24
        let span = sector.upperBound - sector.lowerBound
        let angles: [Double] = (0...steps).map { step in
            let degrees = sector.lowerBound + span * Double(step) / Double(steps)
            return degrees * Double.pi / 180
        }
        var path = Path()
        path.move(to: point(angles[0], inner))
        for angle in angles {
            path.addLine(to: point(angle, radius))
        }
        for angle in angles.reversed() {
            path.addLine(to: point(angle, inner))
        }
        path.closeSubpath()
        return path
    }

    private func point(_ angle: Double, _ distance: CGFloat) -> CGPoint {
        CGPoint(x: center.x + distance * CGFloat(cos(angle)), y: center.y + distance * CGFloat(sin(angle)))
    }
}

/// Names each kind's slice just outside the radar's edge.
private struct SectorLabels: View {
    let kinds: [RadarKind]
    let sectors: [RadarKind: ClosedRange<Double>]
    let center: CGPoint
    let radius: CGFloat

    var body: some View {
        ForEach(kinds) { kind in
            HStack(spacing: 4) {
                Circle()
                    .fill(kind.color)
                    .frame(width: 7, height: 7)
                Text(kind.sectorTitle)
                    .foregroundStyle(.secondary)
            }
            .font(.caption2.weight(.semibold))
            .fixedSize()
            .position(position(for: kind))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Just outside the edge, pushed out by half the label's estimated size so it never covers the circle.
    private func position(for kind: RadarKind) -> CGPoint {
        let sector = sectors[kind] ?? kind.sector
        let middle: Double = (sector.lowerBound + sector.upperBound) / 2 * Double.pi / 180
        let dx = CGFloat(cos(middle))
        let dy = CGFloat(sin(middle))
        let halfWidth = CGFloat(kind.sectorTitle.count) * 3.3 + 8
        let reach: CGFloat = radius + 6 + halfWidth * abs(dx) + 8 * abs(dy)
        return CGPoint(x: center.x + reach * dx, y: center.y + reach * dy)
    }
}

/// The selected trusted item's own range edge: inside this ring it counts as nearby. Drag the ring or its label
/// to move the edge.
private struct EdgeRing: View {
    enum Part {
        case ring
        case label
    }

    let blip: RadarBlip
    let threshold: Int
    let center: CGPoint
    let radius: CGFloat
    /// Where the label sits on the ring, in radians, next to the item's own dot.
    let angle: Double
    /// The ring sits under the dots and the label above everything.
    let part: Part
    let isDragging: Bool

    private var labelText: String {
        let preset = BLERange.preset(threshold: threshold).map { "\($0.title) " } ?? ""
        let distance = isDragging ? " \u{00B7} \(RadarScale.distanceText(forRSSI: threshold))" : ""
        return "\(blip.title) edge \(preset)\(SignalFormatter.dBm(threshold))\(distance)"
    }

    var body: some View {
        let size = radius * CGFloat(RadarScale.fraction(forRSSI: threshold))
        Group {
            switch part {
            case .ring:
                Circle()
                    .stroke(blip.kind.color, style: StrokeStyle(lineWidth: isDragging ? 3 : 2, dash: [6, 4]))
                    .frame(width: size * 2, height: size * 2)
                    .contentShape(RingBand(width: 18))
                    .modifier(GrabCursor())
                    .position(center)
            case .label:
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
                        .font(.system(size: 8, weight: .bold))
                    Text(labelText)
                        .monospacedDigit()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Capsule().fill(blip.kind.color))
                .fixedSize()
                .contentShape(Capsule())
                .modifier(GrabCursor())
                .help("Drag to change how close \(blip.title) must be to count as nearby")
                .position(x: center.x + size * CGFloat(cos(angle)), y: center.y + size * CGFloat(sin(angle)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// A band along a circle's outline, so a thin ring can be grabbed without hitting the area inside it.
private struct RingBand: Shape {
    let width: CGFloat

    func path(in rect: CGRect) -> Path {
        Path(ellipseIn: rect).strokedPath(StrokeStyle(lineWidth: width))
    }
}

/// Shows an open hand while the pointer is over something that can be dragged.
private struct GrabCursor: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                guard inside != isHovering else {
                    return
                }
                isHovering = inside
                if inside {
                    NSCursor.openHand.push()
                } else {
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if isHovering {
                    isHovering = false
                    NSCursor.pop()
                }
            }
    }
}

/// The range labels sit on their rings above the dots, alternating top and bottom so neighbors don't touch.
private struct RingLabels: View {
    let center: CGPoint
    let radius: CGFloat

    var body: some View {
        ForEach(Array(BLERange.allCases.enumerated()), id: \.element) { index, range in
            let offset = radius * RadarScale.fraction(forRSSI: range.threshold)
            Text("\(range.title) \(RadarScale.distanceText(forRSSI: range.threshold))")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
                .overlay(Capsule().stroke(Color.accentColor.opacity(0.35), lineWidth: 0.5))
                .fixedSize()
                .position(x: center.x, y: index.isMultiple(of: 2) ? center.y - offset : center.y + offset)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A colored badge for one item, with a status ring for trusted items. On a trusted tag the ring drains as its
/// report countdown runs out.
private struct RadarBadge: View {
    let blip: RadarBlip
    let size: CGFloat

    var body: some View {
        ZStack {
            blip.kind.shape
                .fill(blip.kind.color.opacity(blip.isNamed ? 1 : 0.55))
            if blip.isNamed {
                Image(systemName: blip.symbol)
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .overlay {
            if blip.isTrusted {
                StatusRing(blip: blip)
                    .padding(-max(3, size * 0.16))
            }
        }
    }
}

private struct StatusRing: View {
    let blip: RadarBlip

    var body: some View {
        if let lastHeard = blip.lastHeard, let window = blip.reportWindow {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let fraction = ReportClock.remainingFraction(lastHeard: lastHeard, window: window, now: context.date)
                ZStack {
                    Circle()
                        .stroke(fraction > 0 ? Color.secondary.opacity(0.25) : RadarStatusColor.away, lineWidth: 3)
                    Circle()
                        .trim(from: 0, to: fraction)
                        .stroke(RadarStatusColor.present, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
            }
        } else {
            Circle()
                .stroke(RadarStatusColor.color(for: blip.isPresent), lineWidth: 3)
        }
    }
}

private struct RadarMarker: View {
    let blip: RadarBlip
    let isSelected: Bool

    var body: some View {
        let size = blip.markerSize
        RadarBadge(blip: blip, size: size)
            .overlay(
                Circle()
                    .stroke(Color.primary.opacity(isSelected ? 0.9 : 0), lineWidth: 2)
                    .padding(-9)
            )
            .shadow(color: .black.opacity(blip.isNamed ? 0.2 : 0), radius: 2, y: 1)
            // Things beyond the Far ring, like a tag across the street, recede so nearby devices stand out.
            .opacity(blip.isTrusted || isSelected || (blip.meters ?? 0) <= RadarScale.farMeters ? 1 : 0.45)
            .help("\(blip.title) (\(blip.kind.legendTitle))\n\(blip.signalLine)" + (blip.edgeHelp.map { "\n" + $0 } ?? ""))
            .accessibilityElement()
            .accessibilityLabel("\(blip.title), \(blip.kind.legendTitle), \(blip.signalLine)")
            .accessibilityAddTraits(.isButton)
    }
}

private struct MarkerLabel: View {
    let blip: RadarBlip

    var body: some View {
        Group {
            if blip.isTrusted, let lastHeard = blip.lastHeard, let window = blip.reportWindow {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let overdue = ReportClock.isOverdue(lastHeard: lastHeard, window: window, now: context.date)
                    (Text(blip.title + " ") + Text(ReportClock.agoText(lastHeard: lastHeard, now: context.date))
                        .foregroundColor(overdue ? RadarStatusColor.away : .secondary))
                        .monospacedDigit()
                }
            } else {
                Text(blip.title)
            }
        }
        .font(.caption2.weight(.medium))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(Capsule().fill(Color(nsColor: .windowBackgroundColor).opacity(0.9)))
    }
}

private struct RadarLegend: View {
    var body: some View {
        HStack(spacing: 16) {
            RingSample(trim: 1, color: RadarStatusColor.present, title: "Trusted, nearby")
            RingSample(trim: 1, color: RadarStatusColor.away, title: "Trusted, away")
            RingSample(trim: 1, color: RadarStatusColor.checking, title: "Trusted, checking")
            RingSample(trim: 0.6, color: RadarStatusColor.present, title: "Tag ring empties between reports")
        }
        .font(.caption)
        .frame(maxWidth: 600)
    }
}

private struct RingSample: View {
    let trim: Double
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().stroke(Color.secondary.opacity(0.25), lineWidth: 2.5)
                Circle()
                    .trim(from: 0, to: trim)
                    .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 13, height: 13)
            Text(title)
                .foregroundStyle(.secondary)
        }
    }
}

private struct RadarRow: View {
    let blip: RadarBlip
    let isSelected: Bool
    let select: () -> Void
    let perform: (RadarBlip.Action, Int?) -> Void
    let setRange: (String, Int) -> Void
    let setGoneAfter: (String, TimeInterval) -> Void
    let currentSignal: (String) -> Int?
    let heard: (String) -> HeardHistory?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            mainLine
            // A trusted device's range gets its own line, so the top line keeps room for its name.
            if blip.isTrusted, let edge = blip.rangeThreshold {
                HStack(spacing: 6) {
                    Text("Nearby at")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    RadarRangeButton(
                        blip: blip,
                        threshold: edge,
                        select: select,
                        setRange: setRange,
                        setGoneAfter: setGoneAfter,
                        signal: currentSignal,
                        heard: heard
                    )
                }
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .modifier(RadarActionMenu(action: blip.action, perform: perform))
    }

    private var mainLine: some View {
        HStack(spacing: 10) {
            RadarBadge(blip: blip, size: blip.isNamed ? 22 : 12)
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 1) {
                Text(blip.title)
                    .lineLimit(1)
                signal
            }

            Spacer(minLength: 6)

            VStack(alignment: .trailing, spacing: 3) {
                if blip.showsHeardTime {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(ReportClock.heardText(lastHeard: blip.lastHeard, now: context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(blip.isOverdue(now: context.date) ? RadarStatusColor.away : Color.secondary)
                    }
                    .help(blip.heardHelp)
                }
                if let action = blip.action, action.isRemoval {
                    Button(action.buttonTitle) {
                        perform(action, nil)
                    }
                    .controlSize(.small)
                    .help(action.menuTitle)
                } else if let action = blip.action {
                    AddDeviceButton(
                        name: blip.kind.isTag ? blip.kind.legendTitle : blip.title,
                        isTag: blip.kind.isTag,
                        signal: { blip.rssi },
                        add: { perform(action, $0) },
                        controlSize: .small
                    )
                } else if blip.kind.isTag {
                    Text("Hold closer")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // Signal strength and distance are the point of the radar, so the line wraps instead of trimming them.
    private var signal: some View {
        Text(blip.signalLine)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A trusted device's range edge, such as "Near" or "−58 dBm". Clicking it selects the device, so its ring
/// shows on the radar, and opens the same editor as the Away tab.
private struct RadarRangeButton: View {
    let blip: RadarBlip
    let threshold: Int
    let select: () -> Void
    let setRange: (String, Int) -> Void
    let setGoneAfter: (String, TimeInterval) -> Void
    let signal: (String) -> Int?
    let heard: (String) -> HeardHistory?
    @State private var isEditing = false

    var body: some View {
        Button {
            select()
            isEditing.toggle()
        } label: {
            HStack(spacing: 3) {
                Text(BLERange.title(threshold: threshold))
                    .monospacedDigit()
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2)
            }
        }
        .controlSize(.small)
        .help("\(blip.title) counts as nearby at \(SignalFormatter.dBm(threshold)) or stronger. Click to change it, or drag its ring on the radar.")
        .popover(isPresented: $isEditing, arrowEdge: .leading) {
            RangeEditor(
                name: blip.title,
                isTag: blip.kind.isTag,
                threshold: threshold,
                goneAfter: blip.goneAfter,
                signal: { signal(blip.id) },
                save: { setRange(blip.id, $0) },
                saveGoneAfter: { setGoneAfter(blip.id, $0) },
                heard: { heard(blip.id) }
            )
        }
    }
}
