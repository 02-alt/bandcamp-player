import SwiftUI
import TipKit

// Trip Mix on the Mac (same rules as iPhone): a one-time tip on Playlists, "Add Trip Mix" in the
// header + menu, a short intro sheet whose last step asks the hours with the Pile, a small row
// once it exists, and its page — the compact Pile, download rings, Swap / Remove, Back? Clear.
// Never clears on its own.

// MARK: - Discovery

/// "Going somewhere?" — the first-visit card on Playlists, pointing at + ▸ Add Trip Mix.
struct TripMixTip: Tip {
    @Parameter static var libraryCount: Int = 0
    @Parameter static var created: Bool = false

    var title: Text { Text("Going somewhere?") }
    var message: Text? {
        Text("Add a Trip Mix from +. Cabin picks music for the trip, saves it offline and clears it when you're back.")
    }
    var image: Image? { Image(systemName: "airplane") }
    var actions: [Action] { [Action(id: "add", title: "Add Trip Mix…")] }
    var rules: [Rule] {
        [#Rule(Self.$libraryCount) { $0 >= 8 }, #Rule(Self.$created) { $0 == false }]
    }
    var options: [any TipOption] { MaxDisplayCount(3) }
}

/// The tip's layout: the airplane on the title's first baseline, 10 pt from the text (HIG icon +
/// label spacing), message and action under the title, a close button top-right.
struct TripTipStyle: TipViewStyle {
    @Environment(\.palette) private var p
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.image?
                .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                configuration.title?.font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                configuration.message?.font(.uiBody).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(configuration.actions) { action in
                    Button(action: action.handler) { action.label() }
                        .modifier(GlassButton())
                        .controlSize(.large)
                        .padding(.top, Space.s2)
                }
            }
            Spacer(minLength: 0)
            Button { configuration.tip.invalidate(reason: .tipClosed) } label: {
                Image(systemName: "xmark").font(.uiCallout.weight(.semibold)).frame(width: 16, height: 16)
            }
            .glassIconButton(side: 28)
            .accessibilityLabel("Close")
        }
        .padding(Space.s4)
    }
}

/// The + menu's entry on Playlists: opens the intro sheet (straight to the hours question once
/// the intro was seen). Hidden while a Trip Mix exists.
struct AddTripMixMenuItems: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if !state.hasTripMix {
            Button("Add Trip Mix…", systemImage: "airplane") { state.tripMixIntroOpen = true }
        }
    }
}

// MARK: - Progress

/// Where the mix is, in hours.
struct TripMixSummary {
    var hours: Int
    var total: Int
    var saved: Int
    var savedHours: Double
    var totalHours: Double

    var fraction: Double { totalHours > 0 ? min(1, savedHours / totalHours) : 0 }
    var packing: Bool { saved < total }

    /// "3.2 of 7 hours saved" / "Ready offline · 7 hours".
    var line: String {
        if total == 0 { return "\(hours) hours · nothing to pack" }
        if packing { return AppState.tripHoursText(saved: savedHours, of: totalHours) }
        let h = abs(totalHours - totalHours.rounded()) <= 0.25 ? totalHours.rounded() : totalHours
        return "Ready offline · \(h.formatted(.number.precision(.fractionLength(0...1)))) hours"
    }

    @MainActor init?(state: AppState) {
        guard let hours = state.tripMixHours else { return nil }
        let mix = state.tripMixAlbums
        self.hours = hours
        total = mix.count
        saved = mix.filter(\.isDownloaded).count
        totalHours = mix.reduce(0) { $0 + state.tripRuntime($1) } / 3600
        savedHours = mix.filter(\.isDownloaded).reduce(0) { $0 + state.tripRuntime($1) } / 3600
    }
}

/// A monochrome download ring: check when saved, a spinning arc while downloading, dotted queued.
struct TripRing: View {
    enum Phase: Equatable { case saved, downloading, queued, failed, progress(Double) }
    let phase: Phase
    var size: CGFloat = 20
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        ZStack {
            switch phase {
            case .saved:
                Image(systemName: "checkmark.circle.fill").resizable().scaledToFit().foregroundStyle(p.text)
            case .downloading:
                Circle().stroke(p.text.opacity(0.18), lineWidth: 2)
                Circle().trim(from: 0, to: 0.3)
                    .stroke(p.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(spin ? 360 : 0))
                    .animation(reduceMotion ? nil : .linear(duration: 1.1).repeatForever(autoreverses: false), value: spin)
                    .onAppear { spin = true }
            case .progress(let f):
                Circle().stroke(p.text.opacity(0.18), lineWidth: 2)
                Circle().trim(from: 0, to: max(0.04, f))
                    .stroke(p.text, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            case .queued:
                Circle().stroke(p.muted, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [0.5, 4]))
            case .failed:
                Image(systemName: "exclamationmark.circle").resizable().scaledToFit().foregroundStyle(p.muted)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var label: String {
        switch phase {
        case .saved: "Saved offline"
        case .downloading: "Downloading"
        case .progress(let f): "Packing, \(Int(f * 100)) percent"
        case .queued: "Waiting to download"
        case .failed: "Couldn't download"
        }
    }
}

extension AppState {
    func tripRingPhase(_ album: Album) -> TripRing.Phase {
        if album.isDownloaded { return .saved }
        switch downloads[album.id] {
        case .downloading: return .downloading
        case .failed: return .failed
        default: return .queued
        }
    }
}

// MARK: - The Pile (the hours control)

/// Sleeves of real covers stacked bottom-up, one per album in the pick; new ones drop onto the
/// pile (Reduce Motion: they fade in place).
struct TripPile: View {
    let albums: [Album]
    var side: CGFloat = 118
    var step: CGFloat = 7
    var maxShown = 16
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = Array(albums.prefix(maxShown))
        ZStack(alignment: .bottom) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { i, album in
                AlbumArt(album: album, corner: side * 0.08)
                    .frame(width: side, height: side)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 4)
                    .rotationEffect(.degrees(Double((i * 53) % 7 - 3) * 0.8))
                    .offset(x: CGFloat((i * 37) % 9 - 4), y: -CGFloat(i) * step)
                    .zIndex(Double(i))
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
            }
        }
        .frame(height: side + CGFloat(maxShown - 1) * step, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.72),
                   value: shown.map(\.id))
        .accessibilityHidden(true)
    }
}

/// How much music: drag the glass bar (or use ← →) and the pile grows. One adjustable element
/// for VoiceOver. `preview(hours)` is the pick at that size.
struct TripPileControl: View {
    @Binding var hours: Int
    let preview: (Int) -> [Album]
    var compact = false
    /// Called when a change settles (drag ends, a key, VoiceOver adjust).
    var onCommit: (Int) -> Void = { _ in }
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        let pick = preview(hours)
        VStack(alignment: compact ? .leading : .center, spacing: compact ? Space.s3 : Space.s4) {
            if !compact {
                TripPile(albums: pick)
            }
            bar
            Text(state.tripMixLine(pick))
                .font(.uiBody.weight(.medium).monospacedDigit())
                .foregroundStyle(p.muted)
                .contentTransition(.numericText())
                .animation(.snappy, value: pick.count)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hours of music")
        .accessibilityValue("\(hours) hours, \(pick.count) albums")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: step(+1)
            case .decrement: step(-1)
            @unknown default: break
            }
        }
    }

    private func set(_ h: Int) {
        hours = min(AppState.tripMixHourRange.upperBound, max(AppState.tripMixHourRange.lowerBound, h))
    }
    private func step(_ d: Int) {
        withAnimation(.snappy) { set(hours + d) }
        onCommit(hours)
    }

    private var bar: some View {
        let height: CGFloat = compact ? 40 : 50
        let range = AppState.tripMixHourRange
        let frac = Double(hours) / Double(range.upperBound)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(p.text.opacity(0.92))
                    .frame(width: max(height, geo.size.width * frac))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Spacer()
                    Text("\(hours)")
                        .font(.system(size: compact ? 20 : 26, weight: .bold).monospacedDigit())
                        .contentTransition(.numericText(value: Double(hours)))
                    Text(hours == 1 ? "hour" : "hours").font(.uiTitle3.weight(.semibold))
                }
                .foregroundStyle(frac > 0.72 ? p.accentInk : p.text)
                .padding(.horizontal, Space.s4)
            }
            .frame(height: height)
            .glass(in: Capsule())
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        let f = max(0, min(1, v.location.x / max(1, geo.size.width)))
                        let h = Int((f * Double(range.upperBound)).rounded())
                        withAnimation(.snappy) { set(h) }
                    }
                    .onEnded { _ in onCommit(hours) }
            )
        }
        .frame(height: height)
        .focusable()
        .onKeyPress(.rightArrow) { step(+1); return .handled }
        .onKeyPress(.upArrow) { step(+1); return .handled }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.downArrow) { step(-1); return .handled }
    }
}

// MARK: - The row on Playlists

struct TripMixRow: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    @State private var confirmRemove = false
    @State private var confirmClear = false
    @State private var bytes: Int64 = 0
    /// Checked off the render path (it reads the listening history).
    @State private var reminderDue = false

    var body: some View {
        if let summary = TripMixSummary(state: state) {
            VStack(spacing: 0) {
                Button { withAnimation(Motion.glide) { state.tripMixOpen = true } } label: {
                    HStack(spacing: Space.s3) {
                        TripPile(albums: state.tripMixAlbums, side: 30, step: 3, maxShown: 4)
                            .frame(width: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Trip Mix").font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                            Text(summary.line).font(.uiBody.monospacedDigit()).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: Space.s2)
                        if summary.total > 0 {
                            TripRing(phase: summary.packing ? .progress(summary.fraction) : .saved, size: 20)
                        }
                        Image(systemName: "chevron.right").font(.uiCallout.weight(.bold)).foregroundStyle(p.muted2)
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0.04))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Trip Mix, \(summary.line)")
                .accessibilityAddTraits(.isButton)

                if reminderDue {
                    TripMixReminder(bytes: bytes, clear: { confirmClear = true },
                                    keep: { state.snoozeTripMixReminder(); withAnimation { reminderDue = false } })
                        .padding([.horizontal, .bottom], Space.s4)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)
            .glass(radius: 18)
            .frame(maxWidth: 560, alignment: .leading)
            .task(id: summary.saved) {
                bytes = state.tripMixBytes()
                reminderDue = state.tripMixReminderDue()
            }
            .contextMenu {
                Button("Open Trip Mix") { withAnimation(Motion.glide) { state.tripMixOpen = true } }
                Divider()
                Button("Remove Trip Mix…", role: .destructive) { confirmRemove = true }
            }
            .confirmationDialog("Remove Trip Mix?", isPresented: $confirmRemove) {
                Button("Remove Trip Mix", role: .destructive) { state.clearTripMix() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay.")
            }
            .confirmationDialog(bytes > 0 ? "Clear \(TripMixPage.size(bytes))?" : "Clear Trip Mix?", isPresented: $confirmClear) {
                Button(bytes > 0 ? "Clear \(TripMixPage.size(bytes))" : "Clear", role: .destructive) { state.clearTripMix() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay.")
            }
        }
    }
}

/// "Back from the trip? Clear 3.9 GB · Keep" — the gentle reminder (row and page).
struct TripMixReminder: View {
    let bytes: Int64
    let clear: () -> Void
    let keep: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        HStack(spacing: Space.s3) {
            Text("Back from the trip?").font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
            Spacer(minLength: Space.s3)
            Button("Keep", action: keep)
                .modifier(GlassButton())
                .help("Hides this reminder for two weeks")
            Button(bytes > 0 ? "Clear \(TripMixPage.size(bytes))" : "Clear", action: clear)
                .modifier(GlassButton(prominent: true))
        }
        .controlSize(.large)
    }
}

// MARK: - The intro (a sheet sized to its content; first Add Trip Mix)

struct TripMixIntro: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var hours = 7
    @State private var picks: [Int: [Album]] = [:]
    @State private var loved: [Album] = []
    @State private var fresh: [Album] = []

    var body: some View {
        VStack(spacing: Space.s5) {
            Group {
                switch page {
                case 0:
                    step(title: "Music for the trip",
                         text: "A playlist Cabin saves offline, for flights, trains and dead zones.") { fanArt }
                case 1:
                    step(title: "Picked from your shelves",
                         text: "Mostly what you love, plus a few you haven't heard. Swap any.") { picksArt }
                default:
                    question
                }
            }
            .id(page)
            .transition(reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                              removal: .move(edge: .leading).combined(with: .opacity)))

            if page < 2 {
                HStack(spacing: 6) {
                    ForEach(0..<3) { i in
                        Circle().fill(i == page ? p.text : p.text.opacity(0.3)).frame(width: 6, height: 6)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel("Step \(page + 1) of 3")
            }

            HStack(spacing: Space.s3) {
                Button("Not Now") { dismiss() }
                    .modifier(GlassButton())
                    .keyboardShortcut(.cancelAction)
                Button(page < 2 ? "Continue" : "Make Trip Mix") {
                    if page < 2 { withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth) { page += 1 } }
                    else {
                        state.createTripMix(hours: hours)
                        dismiss()
                        withAnimation(Motion.glide) { state.tripMixOpen = true }
                    }
                }
                .modifier(GlassButton(prominent: true))
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding(Space.s6)
        .frame(width: 460)
        .clipped()
        .onAppear {
            let env = ProcessInfo.processInfo.environment
            if state.tripMixIntroSeen { page = 2 }
            state.tripMixIntroSeen = true
            let candidates = state.tripMixCandidates()
            var table: [Int: [Album]] = [:]
            for h in AppState.tripMixHourRange { table[h] = state.tripMixFill(candidates, seconds: TimeInterval(h) * 3600) }
            picks = table
            let plays = state.albumPlayCounts()
            loved = Array(candidates.filter { (plays[$0.id] ?? 0) > 0 }.prefix(4))
            fresh = Array(candidates.filter { (plays[$0.id] ?? 0) == 0 }.prefix(4))
            if loved.isEmpty { loved = Array(state.albums.prefix(4)) }
            if fresh.isEmpty { fresh = Array(state.albums.dropFirst(4).prefix(4)) }
            // QA: CABIN_TRIPMIX_STEP=0…2 picks the step, CABIN_TRIPMIX_HOURS the Pile's hours.
            if let s = env["CABIN_TRIPMIX_STEP"], let n = Int(s) { page = max(0, min(2, n)) }
            if let s = env["CABIN_TRIPMIX_HOURS"], let n = Int(s) { hours = n }
        }
    }

    private func step<Art: View>(title: String, text: String, @ViewBuilder art: () -> Art) -> some View {
        VStack(spacing: Space.s5) {
            art()
            VStack(spacing: Space.s2) {
                Text(title).font(.system(size: 24, weight: .bold)).foregroundStyle(p.text)
                Text(text).font(.uiTitle3).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var question: some View {
        VStack(spacing: Space.s4) {
            TripPileControl(hours: $hours, preview: { picks[$0] ?? [] })
            VStack(spacing: Space.s2) {
                Text("How much music?").font(.system(size: 24, weight: .bold)).foregroundStyle(p.text)
                Text("A 7-hour flight? Pick 7 hours. Cabin keeps it until you clear it.")
                    .font(.uiTitle3).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var fanArt: some View {
        let covers = Array((loved + fresh).prefix(7))
        return ZStack {
            ForEach(Array(covers.enumerated()), id: \.element.id) { i, a in
                let off = Double(i) - Double(covers.count - 1) / 2
                AlbumArt(album: a, corner: 12)
                    .frame(width: 150, height: 150)
                    .tileShadow()
                    .offset(x: off * 44)
                    .zIndex(-abs(off))
                    .scaleEffect(1 - abs(off) * 0.06)
            }
        }
        .frame(height: 160)
        .accessibilityHidden(true)
    }

    private var picksArt: some View {
        HStack(alignment: .top, spacing: Space.s6) {
            mosaic(loved, title: "You love", detail: "most played, recent")
            mosaic(fresh, title: "New to you", detail: "never played yet")
        }
        .accessibilityHidden(true)
    }

    private func mosaic(_ albums: [Album], title: String, detail: String) -> some View {
        VStack(spacing: Space.s1) {
            let side: CGFloat = 130
            let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
            LazyVGrid(columns: cols, spacing: 0) {
                ForEach(albums.prefix(4)) { AlbumArt(album: $0, corner: 0).frame(width: side / 2, height: side / 2) }
            }
            .frame(width: side, height: side)
            .background(p.glassFill)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.bottom, Space.s1)
            Text(title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
            Text(detail).font(.uiCallout).foregroundStyle(p.muted)
        }
    }
}

// MARK: - The Trip Mix page

struct TripMixPage: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.palette) private var p
    @State private var bytes: Int64 = 0
    @State private var plays: [UUID: Int] = [:]
    @State private var hovered: UUID?
    @State private var confirmClear = false
    /// ••• ▸ Change Hours… opens the Pile in a sheet.
    @State private var changeHours = false
    @State private var reminderDue = false

    var body: some View {
        let mix = state.tripMixAlbums
        let summary = TripMixSummary(state: state)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                header(mix, summary: summary)
                if reminderDue {
                    TripMixReminder(bytes: bytes, clear: { confirmClear = true },
                                    keep: { state.snoozeTripMixReminder(); withAnimation { reminderDue = false } })
                        .padding(Space.s4)
                        .glass(radius: 18)
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Albums").font(.uiTitle2.weight(.bold)).foregroundStyle(p.text)
                        Spacer()
                        if let summary, summary.total > 0 {
                            Text("\(summary.saved) of \(summary.total) saved")
                                .font(.uiBody.monospacedDigit()).foregroundStyle(p.muted)
                        }
                    }
                    VStack(spacing: 0) {
                        ForEach(mix) { album in
                            row(album)
                            if album.id != mix.last?.id { Divider().padding(.leading, 64) }
                        }
                    }
                }
            }
            .padding(.horizontal, Space.page)
            .padding(.top, Space.s5)
            .padding(.bottom, Space.s5 + state.playerBarHeight)
            .frame(maxWidth: 900, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .sheet(isPresented: $changeHours) { TripMixHoursSheet() }
        .onAppear {
            // QA: CABIN_TRIPMIX=hours opens Change Hours on the page.
            if ProcessInfo.processInfo.environment["CABIN_TRIPMIX"] == "hours" { changeHours = true }
        }
        .task(id: mix.filter(\.isDownloaded).map(\.id)) {
            plays = state.albumPlayCounts()
            bytes = state.tripMixBytes()
            reminderDue = state.tripMixReminderDue()
        }
        .confirmationDialog(bytes > 0 ? "Clear \(Self.size(bytes))?" : "Clear Trip Mix?", isPresented: $confirmClear) {
            Button(bytes > 0 ? "Clear \(Self.size(bytes))" : "Clear", role: .destructive) { state.clearTripMix() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay. Next time, Cabin picks fresh.")
        }
    }

    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// The album-page header: the mix's pile on the left; one quiet line, the title, Play /
    /// Shuffle and ••• on the right. Hours change in ••• ▸ Change Hours….
    private func header(_ mix: [Album], summary: TripMixSummary?) -> some View {
        HStack(alignment: .bottom, spacing: Space.s6) {
            TripPile(albums: mix, side: 150, step: 5, maxShown: 12)
                .frame(width: 190)

            VStack(alignment: .leading, spacing: Space.s3) {
                Text("Trip Mix").font(.system(size: 34, weight: .bold)).foregroundStyle(p.text)
                Text(headerLine(mix))
                    .font(.uiBody.weight(.medium).monospacedDigit()).foregroundStyle(p.muted)
                    .contentTransition(.numericText())
                HStack(spacing: Space.s3) {
                    Button { play(mix, shuffled: false) } label: { Label("Play", systemImage: "play.fill").frame(minWidth: 90) }
                        .modifier(GlassButton(prominent: true))
                    Button { play(mix, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .modifier(GlassButton())
                    Menu {
                        Button("Change Hours…", systemImage: "clock") { changeHours = true }
                        Divider()
                        Button(bytes > 0 ? "Back? Clear \(Self.size(bytes))…" : "Back? Clear Trip Mix…", systemImage: "trash") { confirmClear = true }
                        Divider()
                        Button("Remove Trip Mix…", systemImage: "xmark.circle", role: .destructive) { confirmClear = true }
                    } label: {
                        // The album page's ••• (circleButton): same glyph size and round glass.
                        Image(systemName: "ellipsis").font(.system(size: 14)).frame(width: 22, height: 22)
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .glassIconButton(side: 40)
                    .fixedSize()
                    .accessibilityLabel("More actions")
                }
                .controlSize(.large)
                .disabled(mix.isEmpty)
            }
            Spacer(minLength: 0)
        }
    }

    /// "2 hours · 2 albums · 20 songs · 1.47 GB".
    private func headerLine(_ mix: [Album]) -> String {
        guard let h = state.tripMixHours else { return state.tripMixLine(mix) }
        return "\(h) hour\(h == 1 ? "" : "s") · \(state.tripMixLine(mix))"
    }

    private func play(_ mix: [Album], shuffled: Bool) {
        var set = Playlist(name: "Trip Mix", kind: .set)
        set.albumRefs = mix.map { SetAlbum(id: $0.id, title: $0.title, artist: $0.artist,
                                           artworkURL: $0.artworkURL, artworkData: $0.artworkData, g0: $0.g0, g1: $0.g1) }
        player.shuffle = false
        state.playSet(set, on: player, shuffled: shuffled)
    }

    private func row(_ album: Album) -> some View {
        let loved = (plays[album.id] ?? 0) > 0
        let hover = hovered == album.id
        return HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: 6).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.uiTitle3).foregroundStyle(p.text).lineLimit(1)
                Text("\(album.artist) · \(loved ? "you love" : "new to you")").font(.uiBody).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s3)
            if hover {
                Button("Swap", systemImage: "arrow.triangle.2.circlepath") { state.swapTripMixAlbum(album.id) }
                    .modifier(GlassButton())
                Button("Remove", systemImage: "trash", role: .destructive) { state.removeTripMixAlbum(album.id) }
                    .modifier(GlassButton())
            }
            TripRing(phase: state.tripRingPhase(album))
        }
        .padding(.vertical, Space.s2)
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? album.id : (hovered == album.id ? nil : hovered) }
        .onTapGesture(count: 2) { state.play(album, on: player) }
        .contextMenu {
            Button("Play", systemImage: "play.fill") { state.play(album, on: player) }
            Button("Swap", systemImage: "arrow.triangle.2.circlepath") { state.swapTripMixAlbum(album.id) }
            Divider()
            Button("Remove from Trip Mix", systemImage: "trash", role: .destructive) { state.removeTripMixAlbum(album.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Swap") { state.swapTripMixAlbum(album.id) }
        .accessibilityAction(named: "Remove") { state.removeTripMixAlbum(album.id) }
    }
}

// MARK: - Change Hours (••• on the Trip Mix page)

/// The intro's hours step on its own: the Pile in a sheet sized to its content. Update tops up
/// or trims (drag the bar or use ← →).
struct TripMixHoursSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @State private var hours = 7
    @State private var topUp: [Album] = []

    var body: some View {
        let current = state.tripMixHours ?? 7
        VStack(spacing: Space.s5) {
            TripPileControl(hours: $hours, preview: preview)
            VStack(spacing: Space.s2) {
                Text("Change Hours").font(.system(size: 24, weight: .bold)).foregroundStyle(p.text)
                Text(hours > current ? "Cabin adds albums to fill \(hours) hours."
                     : hours < current ? "Cabin takes the last albums off and clears what it saved for them."
                     : "Drag or use the arrow keys to change how much music the trip gets.")
                    .font(.uiTitle3).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 360)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: Space.s3) {
                Button("Cancel") { dismiss() }
                    .modifier(GlassButton())
                    .keyboardShortcut(.cancelAction)
                Button("Update Trip Mix") { state.setTripMixHours(hours); dismiss() }
                    .modifier(GlassButton(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(hours == current)
            }
            .controlSize(.large)
        }
        .padding(Space.s6)
        .frame(width: 460)
        .onAppear {
            hours = current
            topUp = state.tripMixCandidates(excluding: Set(state.tripMixOrder))
            if let s = ProcessInfo.processInfo.environment["CABIN_TRIPMIX_HOURS"], let n = Int(s) { hours = n }
        }
    }

    private func preview(_ h: Int) -> [Album] {
        h == state.tripMixHours ? state.tripMixAlbums : state.tripMixPreview(hours: h, candidates: topUp)
    }
}
