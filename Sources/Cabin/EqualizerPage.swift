import AppKit
import SwiftUI
import CabinCore

// MARK: - Equalizer: one curve + a preset library (the Effects panel's Equalizer page)

/// The Effects panel's Equalizer page, ported from the iPhone's: the 10-band EQ as one thin curve
/// on a dot grid, low on the left to high on the right. Point at a point to see what it does, hold
/// the click to hear that part of the sound on its own, drag it up or down to change it,
/// double-click to put it back. The switch compares with the original. Below: keep this EQ for the
/// album, then the presets as a list (by genre, or classic sounds), each with its own little curve.
/// Same engine + state as Settings › Equalizer and the right-click Equalizer menu; every change is live.
struct EqualizerPage: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var dragging: Int?
    @State private var peek: Int?
    @State private var listening = false
    @State private var tab: Tab = .genre
    /// The preset list's height, set from the window's on appear (2 to 6 rows).
    @State private var listHeight: CGFloat = 210

    enum Tab: Hashable { case genre, classic }

    private var album: Album? { player.current?.albumID.flatMap { state.album(id: $0) } }
    private var autoStyle: EQPreset? { album?.genre.flatMap(EQ.style(forGenre:)) }

    /// The curve in play, in words, for the info row when no point is selected.
    private var currentName: String {
        guard player.eqEnabled else { return "Off" }
        switch player.eqActivePreset {
        case "Album":  return "This album’s curve"
        case "Custom": return "Your curve"
        case let name: return EQ.label(name, genre: album?.genre)
        }
    }

    private var currentNote: String {
        guard player.eqEnabled else { return "Playing the original sound" }
        switch player.eqActivePreset {
        case "Album", "Custom": return "Point at a dot to see what it does"
        case "Auto": return autoStyle?.note ?? "No genre matched this album’s tags"
        case let name: return EQ.preset(named: name).note
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            // The panel's tab already says Equalizer: this row is just its switch.
            HStack(alignment: .center) {
                Text(player.eqEnabled ? "On · turn off to hear the original" : "Off · the original sound")
                    .font(.uiCallout).foregroundStyle(p.muted)
                Spacer()
                Toggle("Equalizer", isOn: $player.eqEnabled)
                    .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }

            EQCurveEditor(gains: player.eqGains, enabled: player.eqEnabled,
                          dragging: $dragging, peek: $peek, listening: $listening,
                          onChange: { band, db in player.setEQBand(band, db) },
                          onAudition: { player.eqAudition = $0 })
                .frame(height: 150)

            infoRow

            Toggle(isOn: Binding(get: { player.albumEQ != nil }, set: { player.keepEQForAlbum($0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Keep for this album").font(.uiCallout.weight(.medium)).foregroundStyle(p.text)
                    Text(album?.title ?? "Play an album to keep its own EQ")
                        .font(.uiCaption).foregroundStyle(p.muted).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch).controlSize(.small)
            .disabled(player.current?.albumID == nil)

            VStack(spacing: 0) {
                Picker("Presets", selection: $tab) {
                    Text("By genre").tag(Tab.genre)
                    Text("Classic sounds").tag(Tab.classic)
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, Space.s2).padding(.vertical, 6)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if tab == .genre {
                            presetRow("Auto", gains: (autoStyle ?? EQ.flat).gains,
                                      note: autoStyle.map { "From the album’s tags · \($0.name)" } ?? "No tag matched · stays flat",
                                      shown: EQ.label("Auto", genre: album?.genre))
                            ForEach(EQ.styles) { presetRow($0.name, gains: $0.gains, note: $0.note) }
                        } else {
                            ForEach(EQ.classicList) { presetRow($0.name, gains: $0.gains, note: $0.note) }
                        }
                    }
                    .padding(.horizontal, Space.s1)
                    .padding(.bottom, Space.s1)
                }
                .frame(height: listHeight)
                .scrollIndicators(.automatic)
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.text.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.text.opacity(0.08), lineWidth: 1))

            HStack(alignment: .firstTextBaseline) {
                Text("Hold a dot to hear it · drag to change · double-click to reset")
                    .font(.uiCaption).foregroundStyle(p.muted2)
                    .lineLimit(1).minimumScaleFactor(0.9)
                Spacer(minLength: Space.s2)
                Button("Back to Flat") {
                    withAnimation(.spring(duration: 0.45, bounce: 0.2)) { player.selectEQPreset("Flat") }
                }
                .font(.uiCallout)
                .foregroundStyle(p.muted)
                .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                .disabled(player.eqActivePreset == "Flat")
                .opacity(player.eqActivePreset == "Flat" ? 0.4 : 1)
            }
        }
        .onAppear {
            player.eqPageOpen = true
            // The sheet doesn't scroll: the list takes whatever height the window leaves it.
            let window = NSApp.mainWindow?.frame.height ?? 800
            listHeight = min(252, max(84, window - 542))
            // Open on the tab holding the preset in play.
            let active = player.eqActivePreset
            if EQ.classicList.contains(where: { $0.name == active }) { tab = .classic }
        }
        .onDisappear { player.eqPageOpen = false }   // also drops any audition
    }

    /// Under the curve, like a row of fields: the pointed-at band's name · frequency · level and
    /// what it does — or, with no point under the pointer, the curve in play and where it comes from.
    private var infoRow: some View {
        let band = dragging ?? peek
        return VStack(alignment: .leading, spacing: Space.s1) {
            HStack(spacing: 0) {
                if let i = band, player.eqGains.indices.contains(i) {
                    Text(EQ.bandNames[i])
                        .font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    fieldDivider
                    Text(EQCurveEditor.hzLong(EQ.bands[i]))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, Space.s3)
                    fieldDivider
                    Text(EQCurveEditor.db(player.eqGains[i]))
                        .contentTransition(.numericText())
                        .frame(maxWidth: .infinity, alignment: .trailing)
                } else {
                    Text(currentName)
                        .font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                        .contentTransition(.interpolate)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.uiCallout.monospacedDigit())
            .foregroundStyle(p.muted)
            .lineLimit(1)
            .padding(.horizontal, Space.s3)
            .frame(height: 34)
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.text.opacity(0.14), lineWidth: 1))
            Text(band.map { listening ? "Listening to just this part…" : EQ.bandHints[$0] } ?? currentNote)
                .font(.uiCaption).foregroundStyle(p.muted2)
                .lineLimit(1)
                .padding(.horizontal, Space.s1)
        }
        .animation(.easeOut(duration: 0.15), value: band)
        .animation(.easeOut(duration: 0.15), value: listening)
        .accessibilityElement(children: .combine)
    }

    private var fieldDivider: some View {
        Rectangle().fill(p.text.opacity(0.14)).frame(width: 1, height: 34)
    }

    /// One preset in the list: its little curve, its name, one plain line; a tick when it's playing.
    private func presetRow(_ name: String, gains: [Float], note: String, shown: String? = nil) -> some View {
        let on = player.eqEnabled && player.eqActivePreset == name
        return Button {
            withAnimation(.spring(duration: 0.45, bounce: 0.2)) { player.selectEQPreset(name, enable: true) }
        } label: {
            HStack(spacing: Space.s3) {
                MiniCurve(gains: gains)
                    .stroke(p.text.opacity(on ? 1 : 0.6), style: StrokeStyle(lineWidth: 1.3, lineCap: .round))
                    .padding(.horizontal, 4).padding(.vertical, 5)
                    .frame(width: 44, height: 28)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(p.text.opacity(0.05)))
                VStack(alignment: .leading, spacing: 1) {
                    Text(shown ?? name).font(.uiCallout.weight(on ? .semibold : .regular)).foregroundStyle(p.text)
                    Text(note).font(.uiCaption).foregroundStyle(p.muted)
                }
                .lineLimit(1)
                Spacer(minLength: Space.s2)
                Image(systemName: "checkmark")
                    .font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                    .opacity(on ? 1 : 0)
            }
            .padding(.horizontal, Space.s2)
            .frame(minHeight: 42)
            .contentShape(Rectangle())
        }
        .buttonStyle(PresetRowStyle())
        .accessibilityAddTraits(on ? [.isSelected] : [])
        .accessibilityHint(note)
    }
}

/// A preset row: a soft highlight under the pointer, a little darker while pressed.
private struct PresetRowStyle: ButtonStyle {
    @Environment(\.palette) private var p
    @State private var hover = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.text.opacity(configuration.isPressed ? 0.10 : hover ? 0.06 : 0)))
            .onHover { hover = $0 }
            .animation(.easeOut(duration: 0.12), value: hover)
    }
}

/// A preset's shape in a small box (±9 dB to the edges, so gentle presets still show), for the list rows.
struct MiniCurve: Shape {
    let gains: [Float]
    func path(in r: CGRect) -> Path {
        guard gains.count > 1 else { return Path() }
        let pts = gains.indices.map { i in
            CGPoint(x: r.minX + CGFloat(i) * r.width / CGFloat(gains.count - 1),
                    y: r.midY - CGFloat(max(-9, min(9, gains[i]))) / 9 * r.height / 2)
        }
        var path = Path()
        path.move(to: pts[0])
        for i in 0..<(pts.count - 1) {
            let cx = (pts[i].x + pts[i + 1].x) / 2
            path.addCurve(to: pts[i + 1], control1: CGPoint(x: cx, y: pts[i].y), control2: CGPoint(x: cx, y: pts[i + 1].y))
        }
        return path
    }
}

/// The curve itself: a thin line on a dot grid, 0 dB across the middle, ±12 dB to the edges, the
/// 10 bands spread low → high as small square points. The pointer picks the nearest band's column
/// (so each point's target is its whole column): hovering shows it, holding the click plays it on
/// its own, dragging moves it relative to where the click began. Double-click a point to reset it.
private struct EQCurveEditor: View {
    let gains: [Float]
    let enabled: Bool
    @Binding var dragging: Int?
    /// The band under the pointer (or just clicked), shown in the info row without changing anything.
    @Binding var peek: Int?
    /// The held band is being heard on its own.
    @Binding var listening: Bool
    let onChange: (Int, Float) -> Void
    /// Hold a point to hear its band (lifted for a moment); nil when it ends or becomes a drag.
    let onAudition: (Int?) -> Void

    @Environment(\.palette) private var p
    @State private var dragStart: (band: Int, gain: Float, y: CGFloat)?
    /// The pointer has moved: this click is an edit.
    @State private var moved = false
    @State private var hovering = false
    @State private var holdTask: Task<Void, Never>?
    @State private var peekTask: Task<Void, Never>?

    nonisolated private static let range: Float = 12
    nonisolated private static let n = 10

    static func hz(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
    static func hzLong(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000)) kHz" : "\(Int(f)) Hz" }
    static func db(_ g: Float) -> String { abs(g) < 0.05 ? "0 dB" : String(format: "%+.1f dB", g) }

    /// Where things sit in a plot of `size`.
    struct Geo {
        let size: CGSize
        static let inset: CGFloat = 16, top: CGFloat = 10, bottom: CGFloat = 22
        var plotH: CGFloat { size.height - Self.top - Self.bottom }
        var mid: CGFloat { Self.top + plotH / 2 }
        var perDB: CGFloat { plotH / 2 / CGFloat(EQCurveEditor.range) }
        func x(_ i: Int) -> CGFloat { Self.inset + CGFloat(i) * (size.width - 2 * Self.inset) / CGFloat(EQCurveEditor.n - 1) }
        func y(_ g: Float) -> CGFloat { mid - CGFloat(max(-EQCurveEditor.range, min(EQCurveEditor.range, g))) * perDB }
    }

    var body: some View {
        GeometryReader { g in
            let geo = Geo(size: g.size)
            let shown = dragging ?? peek
            ZStack(alignment: .topLeading) {
                dotGrid(geo)
                Rectangle().fill(p.text.opacity(0.2)).frame(height: 1).offset(y: geo.mid)
                if listening, let i = dragging {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(p.text.opacity(0.07))
                        .frame(width: 30, height: geo.plotH + 12)
                        .position(x: geo.x(i), y: geo.mid)
                        .transition(.opacity)
                }
                CurveShape(gains: AnimatableVector(gains.map(Double.init)), geo: geo)
                    .stroke(p.text.opacity(enabled ? 1 : 0.35),
                            style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                if listening, let i = dragging, gains.indices.contains(i) {
                    BandRipple(color: p.text).position(x: geo.x(i), y: geo.y(gains[i]))
                }
                ForEach(0..<Self.n, id: \.self) { i in
                    let gi = gains.indices.contains(i) ? gains[i] : 0
                    handle(i, gain: gi, held: shown == i).position(x: geo.x(i), y: geo.y(gi))
                    Text(Self.hz(EQ.bands[i]))
                        .font(.system(size: 10, weight: shown == i ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(shown == i ? p.text : p.muted2)
                        .position(x: geo.x(i), y: g.size.height - 7)
                        .accessibilityHidden(true)
                }
            }
            .animation(.easeOut(duration: 0.15), value: dragging)
            .animation(.easeOut(duration: 0.15), value: peek)
            .animation(.easeOut(duration: 0.15), value: listening)
            .frame(width: g.size.width, height: g.size.height, alignment: .topLeading)
            .contentShape(Rectangle())
            .onContinuousHover { phase in hover(phase, geo: geo) }
            .gesture(drag(geo))
            .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { v in reset(at: v.location, geo: geo) })
        }
        .task {
            // QA hook: CABIN_EQ_AUDITION=<band> holds that point for 10 s (screenshots), then lets go.
            guard let b = ProcessInfo.processInfo.environment["CABIN_EQ_AUDITION"].flatMap(Int.init),
                  (0..<Self.n).contains(b) else { return }
            try? await Task.sleep(for: .seconds(1))
            dragging = b; listening = true; onAudition(b)
            try? await Task.sleep(for: .seconds(10))
            if listening { onAudition(nil) }
            listening = false; dragging = nil
        }
    }

    /// Faint dots every few points across the plot, eight rows from +12 to −12 dB.
    private func dotGrid(_ geo: Geo) -> some View {
        Canvas { ctx, size in
            let rows = 8, step: CGFloat = 14
            let color = p.text.opacity(0.16)
            for r in 0...rows {
                let y = Geo.top + CGFloat(r) * geo.plotH / CGFloat(rows)
                var x = Geo.inset - 4
                while x <= size.width - Geo.inset + 4 {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 0.8, y: y - 0.8, width: 1.6, height: 1.6)), with: .color(color))
                    x += step
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func handle(_ i: Int, gain: Float, held: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(p.text.opacity(held ? 0.12 : 0)).frame(width: 24, height: 24)
            Rectangle().fill(p.text).frame(width: held ? 9 : 6, height: held ? 9 : 6)
        }
        .frame(width: 30, height: 30)
        .animation(.spring(duration: 0.25, bounce: 0.35), value: held)
        .accessibilityElement()
        .accessibilityLabel("\(EQ.bandNames[i]), \(Self.hzLong(EQ.bands[i])), \(EQ.bandHints[i])")
        .accessibilityValue(Self.db(gain))
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: onChange(i, min(Self.range, gain + 1))
            case .decrement: onChange(i, max(-Self.range, gain - 1))
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Reset to 0 dB") { onChange(i, 0) }
    }

    /// The band whose column is nearest to `x`.
    private func band(atX x: CGFloat, geo: Geo) -> Int {
        (0..<Self.n).min { abs(geo.x($0) - x) < abs(geo.x($1) - x) } ?? 0
    }

    /// The pointer over the plot shows the nearest point in the info row (a resize cursor says it
    /// can be dragged); leaving lets the info row go back to the curve's name.
    private func hover(_ phase: HoverPhase, geo: Geo) {
        switch phase {
        case .active(let loc):
            if !hovering { hovering = true; NSCursor.resizeUpDown.push() }
            guard dragStart == nil else { return }
            peekTask?.cancel()
            let b = band(atX: loc.x, geo: geo)
            if peek != b { peek = b }
        case .ended:
            if hovering { hovering = false; NSCursor.pop() }
            guard dragStart == nil else { return }
            showPeek(peek)
        }
    }

    /// Double-click near a point: back to 0 dB, with a springy pop.
    private func reset(at loc: CGPoint, geo: Geo) {
        let i = band(atX: loc.x, geo: geo)
        guard gains.indices.contains(i), gains[i] != 0, abs(loc.y - geo.y(gains[i])) < 30 else { return }
        withAnimation(.spring(duration: 0.4, bounce: 0.45)) { onChange(i, 0) }
        NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
    }

    /// One click, three meanings: a quick click shows the point in the info row; holding still
    /// (past `holdDelay`) plays its band on its own; moving it up or down edits it (and ends any
    /// listening).
    private func drag(_ geo: Geo) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if dragStart == nil {
                    let b = band(atX: v.startLocation.x, geo: geo)
                    dragStart = (b, gains.indices.contains(b) ? gains[b] : 0, v.startLocation.y)
                    dragging = b
                    moved = false
                    peekTask?.cancel()
                    peek = nil
                    holdTask?.cancel()
                    holdTask = Task { @MainActor in
                        try? await Task.sleep(for: Self.holdDelay)
                        guard !Task.isCancelled, dragStart?.band == b, !moved else { return }
                        listening = true
                        onAudition(b)       // hold = hear this band
                    }
                }
                guard var s = dragStart else { return }
                if !moved {
                    // Still a click or a hold until it moves: then it's an edit, measured from here.
                    guard abs(v.location.y - s.y) > 3 else { return }
                    moved = true
                    holdTask?.cancel()
                    if listening { listening = false; onAudition(nil) }
                    s.y = v.location.y
                    dragStart = s
                }
                var g = s.gain + Float((s.y - v.location.y) / geo.perDB)
                g = max(-Self.range, min(Self.range, (g * 2).rounded() / 2))   // half-dB steps
                if abs(g) < 0.75 { g = 0 }                                      // a detent at 0 dB
                let old = gains.indices.contains(s.band) ? gains[s.band] : 0
                guard g != old else { return }
                if (g == 0) != (old == 0) || abs(g) == Self.range {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                }
                onChange(s.band, g)
            }
            .onEnded { _ in
                holdTask?.cancel()
                let shownAfter = dragStart?.band
                if listening { onAudition(nil) }
                listening = false
                moved = false
                dragStart = nil
                dragging = nil
                if hovering { peek = shownAfter } else { showPeek(shownAfter) }
            }
    }

    private static let holdDelay: Duration = .milliseconds(280)

    /// Keep the point in the info row for a moment after the pointer leaves or the click ends.
    private func showPeek(_ b: Int?) {
        peekTask?.cancel()
        guard let b else { peek = nil; return }
        peek = b
        peekTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled, !hovering { peek = nil }
        }
    }
}

/// Squares spreading from a held point while its band plays on its own. One still square with
/// Reduce Motion.
private struct BandRipple: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<(reduceMotion ? 1 : 3), id: \.self) { k in
                    let ph = reduceMotion ? 0.5 : (t / 1.3 + Double(k) / 3).truncatingRemainder(dividingBy: 1)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .stroke(color.opacity(0.45 * (1 - ph)), lineWidth: 1)
                        .frame(width: 16 + 50 * ph, height: 16 + 50 * ph)
                }
            }
        }
        .frame(width: 70, height: 70)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The curve through the 10 points (flat tangents at each point, so it never overshoots a band).
/// Its gains animate, so a preset morphs the curve.
private struct CurveShape: Shape {
    var gains: AnimatableVector
    let geo: EQCurveEditor.Geo
    var animatableData: AnimatableVector {
        get { gains }
        set { gains = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let n = gains.values.count
        guard n > 1 else { return Path() }
        let pts = (0..<n).map { CGPoint(x: geo.x($0), y: geo.y(Float(gains.values[$0]))) }
        var path = Path()
        path.move(to: pts[0])
        for i in 0..<(n - 1) {
            let cx = (pts[i].x + pts[i + 1].x) / 2
            path.addCurve(to: pts[i + 1], control1: CGPoint(x: cx, y: pts[i].y), control2: CGPoint(x: cx, y: pts[i + 1].y))
        }
        return path
    }
}

/// A list of numbers SwiftUI can interpolate (the curve's gains).
private struct AnimatableVector: VectorArithmetic {
    var values: [Double]
    init(_ values: [Double]) { self.values = values }

    static var zero: AnimatableVector { AnimatableVector([]) }
    static func + (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { combine(l, r, +) }
    static func - (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { combine(l, r, -) }
    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    private static func combine(_ l: AnimatableVector, _ r: AnimatableVector,
                                _ op: (Double, Double) -> Double) -> AnimatableVector {
        let n = max(l.values.count, r.values.count)
        return AnimatableVector((0..<n).map { i in
            op(i < l.values.count ? l.values[i] : 0, i < r.values.count ? r.values[i] : 0)
        })
    }
}
