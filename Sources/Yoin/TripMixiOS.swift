#if os(iOS)
import SwiftUI
import TipKit

// Trip Mix: a smart playlist Cabin fills with N hours of music and downloads for a trip. Found
// through a one-time tip on Playlists and the + menu ("Add Trip Mix"); the first add plays a
// short bottom-sheet intro whose last step is the one question, hours, asked with the Pile.
// Never clears on its own: "Back? Clear X GB" is always there, plus a gentle reminder.

// MARK: - Discovery

/// "Going somewhere?" — the first-visit card on Playlists, pointing at + ▸ Add Trip Mix.
/// Shown once the library has a few albums; gone for good once a Trip Mix is added.
struct TripMixTip: Tip {
    @Parameter static var libraryCount: Int = 0
    @Parameter static var created: Bool = false

    var title: Text { Text("Going somewhere?") }
    var message: Text? {
        Text("Add a Trip Mix from +. Cabin picks music for the trip, saves it offline and clears it when you're back.")
    }
    var image: Image? { Image(systemName: "airplane") }
    var actions: [Action] { [Action(id: "add", title: "Add Trip Mix")] }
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
                .font(.title3.weight(.semibold)).foregroundStyle(p.text)
                .frame(minWidth: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.s1) {
                configuration.title?.font(.headline).foregroundStyle(p.text)
                configuration.message?.font(.subheadline).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(configuration.actions) { action in
                    Button(action: action.handler) { action.label().frame(maxWidth: .infinity) }
                        .buttonStyle(.glass)
                        .tint(nil).foregroundStyle(p.text)
                        .padding(.top, Space.s2)
                }
            }
            Button { configuration.tip.invalidate(reason: .tipClosed) } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(p.muted)
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(Space.s4)
    }
}

/// The + menu's entry: opens the intro sheet (straight to the hours question once the intro
/// was seen). Hidden while a Trip Mix exists (its row offers Remove Trip Mix).
struct AddTripMixMenuItem: View {
    @EnvironmentObject private var state: AppState
    let showIntro: () -> Void

    var body: some View {
        if !state.hasTripMix {
            Button(action: showIntro) { Label("Add Trip Mix…", systemImage: "airplane") }
        }
    }
}

// MARK: - Progress

/// Where the mix is, in hours: what's saved of what it holds, and the line the row shows.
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
        if packing { return BackgroundDownloads.hoursText(saved: savedHours, of: totalHours) }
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

extension AppState {
    /// "12 albums · 112 songs · 3.9 GB" for a pick.
    func tripMixLine(_ albums: [Album]) -> String {
        let songs = albums.reduce(0) { $0 + estimatedTrackCount($1) }
        let bytes = albums.reduce(Int64(0)) { $0 + (downloadSizes[$1.id] ?? estimatedSizeBytes($1)) }
        let gb = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "\(albums.count) album\(albums.count == 1 ? "" : "s") · \(songs) songs · \(gb)"
    }
}

/// A download ring, monochrome: a filled check when saved, an arc while downloading, dotted
/// while queued.
struct TripRing: View {
    enum Phase: Equatable { case saved, downloading(Double), queued, failed }
    let phase: Phase
    var size: CGFloat = 26
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            switch phase {
            case .saved:
                Image(systemName: "checkmark.circle.fill")
                    .resizable().scaledToFit()
                    .foregroundStyle(p.text)
            case .downloading(let f):
                Circle().stroke(p.text.opacity(0.18), lineWidth: 2.5)
                Circle().trim(from: 0, to: max(0.04, f))
                    .stroke(p.text, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: f)
                RoundedRectangle(cornerRadius: 1.5).fill(p.text).frame(width: size * 0.28, height: size * 0.28)
            case .queued:
                Circle().stroke(p.muted, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.5, 4.5]))
            case .failed:
                Image(systemName: "exclamationmark.circle")
                    .resizable().scaledToFit()
                    .foregroundStyle(p.muted)
            }
        }
        .frame(width: size, height: size)
        .accessibilityElement()
        .accessibilityLabel(label)
    }

    private var label: String {
        switch phase {
        case .saved: "Saved offline"
        case .downloading(let f): "Downloading, \(Int(f * 100)) percent"
        case .queued: "Waiting to download"
        case .failed: "Couldn't download"
        }
    }
}

extension AppState {
    /// One album's ring in the mix.
    func tripRingPhase(_ album: Album, progress: [UUID: DownloadProgress]) -> TripRing.Phase {
        if album.isDownloaded { return .saved }
        switch downloads[album.id] {
        case .downloading:
            let f = progress[album.id].map { $0.total > 0 ? Double($0.received) / Double($0.total) : 0 } ?? 0
            return .downloading(min(1, f))
        case .failed: return .failed
        default: return .queued
        }
    }
}

// MARK: - The Pile (the hours control)

/// Sleeves of real covers stacked bottom-up, one per album in the pick. New ones drop onto the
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

/// How much music: drag the glass bar and the pile grows, a light tap as each sleeve lands.
/// One adjustable element for VoiceOver. `preview(hours)` is the pick at that size.
struct TripPileControl: View {
    @Binding var hours: Int
    let preview: (Int) -> [Album]
    var compact = false
    /// Called when a change settles (drag ends, VoiceOver adjust) — the page commits it then.
    var onCommit: (Int) -> Void = { _ in }
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p

    var body: some View {
        let pick = preview(hours)
        VStack(spacing: compact ? Space.s3 : Space.s4) {
            TripPile(albums: pick, side: compact ? 84 : 118, step: compact ? 5 : 7, maxShown: compact ? 12 : 16)
            bar
            Text(state.tripMixLine(pick))
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(p.muted)
                .contentTransition(.numericText())
                .animation(.snappy, value: pick.count)
        }
        .sensoryFeedback(trigger: pick.count) { old, new in new > old ? .impact(weight: .light) : nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hours of music")
        .accessibilityValue("\(hours) hours, \(pick.count) albums")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(hours + 1)
            case .decrement: set(hours - 1)
            @unknown default: break
            }
            onCommit(hours)
        }
    }

    private func set(_ h: Int) {
        hours = min(AppState.tripMixHourRange.upperBound, max(AppState.tripMixHourRange.lowerBound, h))
    }

    private var bar: some View {
        let height: CGFloat = compact ? 46 : 56
        let range = AppState.tripMixHourRange
        let frac = Double(hours) / Double(range.upperBound)
        return GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(p.text.opacity(0.92))
                    .frame(width: max(height, geo.size.width * frac))
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Spacer()
                    Text("\(hours)")
                        .font(.system(size: compact ? 24 : 30, weight: .bold, design: .default).monospacedDigit())
                        .contentTransition(.numericText(value: Double(hours)))
                    Text(hours == 1 ? "hour" : "hours").font(.headline)
                }
                .foregroundStyle(frac > 0.72 ? p.accentInk : p.text)
                .padding(.horizontal, Space.s5)
            }
            .frame(height: height)
            .glass(in: Capsule(), interactive: true)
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
    }
}

// MARK: - The row on Playlists (once a Trip Mix exists)

struct TripMixRow: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    let open: () -> Void
    @State private var confirmRemove = false
    @State private var confirmClear = false
    @State private var bytes: Int64 = 0
    /// Checked off the render path (it reads the listening history).
    @State private var reminderDue = false

    var body: some View {
        if let summary = TripMixSummary(state: state) {
            VStack(spacing: 0) {
                Button(action: open) {
                    HStack(spacing: Space.s3) {
                        TripPile(albums: state.tripMixAlbums, side: 34, step: 3, maxShown: 4)
                            .frame(width: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Trip Mix").font(.body.weight(.semibold)).foregroundStyle(p.text)
                            Text(summary.line).font(.subheadline.monospacedDigit()).foregroundStyle(p.muted)
                                .lineLimit(2)
                                .contentTransition(.numericText())
                        }
                        Spacer(minLength: Space.s2)
                        if summary.packing, summary.total > 0 {
                            TripRing(phase: .downloading(summary.fraction), size: 24)
                        } else if summary.total > 0 {
                            TripRing(phase: .saved, size: 22)
                        }
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(p.muted2)
                    }
                    .padding(.horizontal, Space.s4)
                    .padding(.vertical, Space.s3)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Trip Mix, \(summary.line)")
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Opens the Trip Mix")

                if reminderDue {
                    TripMixReminder(bytes: bytes, clear: { confirmClear = true },
                                    keep: { state.snoozeTripMixReminder(); withAnimation { reminderDue = false } })
                        .padding([.horizontal, .bottom], Space.s4)
                        .transition(.opacity)
                }
            }
            .glass(radius: 22)
            .task(id: summary.saved) {
                bytes = state.tripMixBytes()
                reminderDue = state.tripMixReminderDue()
            }
            .contextMenu {
                Button { open() } label: { Label("Open Trip Mix", systemImage: "airplane") }
                Button(role: .destructive) { confirmRemove = true } label: {
                    Label("Remove Trip Mix", systemImage: "trash")
                }
            }
            .confirmationDialog("Remove Trip Mix?", isPresented: $confirmRemove, titleVisibility: .visible) {
                Button("Remove Trip Mix", role: .destructive) { state.clearTripMix() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay.")
            }
            .confirmationDialog(bytes > 0 ? "Clear \(TripMixPage.size(bytes))?" : "Clear Trip Mix?",
                                isPresented: $confirmClear, titleVisibility: .visible) {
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
        VStack(alignment: .leading, spacing: Space.s3) {
            Text("Back from the trip?").font(.headline).foregroundStyle(p.text)
            HStack(spacing: Space.s3) {
                Button(action: clear) {
                    Text(bytes > 0 ? "Clear \(TripMixPage.size(bytes))" : "Clear").frame(maxWidth: .infinity).lineLimit(1)
                }
                .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                Button(action: keep) { Text("Keep").frame(maxWidth: .infinity).lineLimit(1) }
                    .buttonStyle(.glass).foregroundStyle(p.text)
                    .accessibilityHint("Hides this reminder for two weeks")
            }
            .font(.body.weight(.semibold))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The intro (a bottom sheet sized to its content; first Add Trip Mix)

struct TripMixIntro: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Called once the mix is made (the caller opens its page).
    let onCreate: () -> Void
    @State private var page = 0
    @State private var hours = 7
    @State private var candidates: [Album] = []
    @State private var picks: [Int: [Album]] = [:]
    @State private var loved: [Album] = []
    @State private var fresh: [Album] = []
    @State private var height: CGFloat = 560

    var body: some View {
        VStack(spacing: 0) {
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
                HStack(spacing: 8) {
                    ForEach(0..<3) { i in
                        Circle().fill(i == page ? p.text : p.text.opacity(0.3)).frame(width: 7, height: 7)
                    }
                }
                .padding(.vertical, Space.s4)
                .accessibilityElement()
                .accessibilityLabel("Step \(page + 1) of 3")
            }

            Button {
                if page < 2 { withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth) { page += 1 } }
                else { state.createTripMix(hours: hours); dismiss(); onCreate() }
            } label: {
                Text(page < 2 ? "Continue" : "Make Trip Mix").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
            .controlSize(.large)
            .padding(.top, page < 2 ? 0 : Space.s5)

            Button("Not Now") { dismiss() }
                .font(.body)
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s6)
        .padding(.bottom, Space.s2)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
        .onAppear {
            if state.tripMixIntroSeen { page = 2 }
            state.tripMixIntroSeen = true
            candidates = state.tripMixCandidates()
            var table: [Int: [Album]] = [:]
            for h in AppState.tripMixHourRange { table[h] = state.tripMixFill(candidates, seconds: TimeInterval(h) * 3600) }
            picks = table
            let plays = state.albumPlayCounts()
            loved = Array(candidates.filter { (plays[$0.id] ?? 0) > 0 }.prefix(4))
            fresh = Array(candidates.filter { (plays[$0.id] ?? 0) == 0 }.prefix(4))
            if loved.isEmpty { loved = Array(state.albums.prefix(4)) }
            if fresh.isEmpty { fresh = Array(state.albums.dropFirst(4).prefix(4)) }
        }
    }

    private func step<Art: View>(title: String, text: String, @ViewBuilder art: () -> Art) -> some View {
        VStack(spacing: Space.s5) {
            art()
            VStack(spacing: Space.s2) {
                Text(title).font(.title.weight(.bold)).foregroundStyle(p.text)
                    .multilineTextAlignment(.center)
                Text(text).font(.body).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Step 3: the one question, asked with the Pile.
    private var question: some View {
        VStack(spacing: Space.s4) {
            TripPileControl(hours: $hours, preview: { picks[$0] ?? [] })
            VStack(spacing: Space.s2) {
                Text("How much music?").font(.title.weight(.bold)).foregroundStyle(p.text)
                Text("A 7-hour flight? Pick 7 hours. Cabin keeps it until you clear it.")
                    .font(.body).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Step 1: a fan of the user's own covers.
    private var fanArt: some View {
        let covers = Array((loved + fresh).prefix(7))
        return ZStack {
            ForEach(Array(covers.enumerated()), id: \.element.id) { i, a in
                let off = Double(i) - Double(covers.count - 1) / 2
                AlbumArt(album: a, corner: 14)
                    .frame(width: 150, height: 150)
                    .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
                    .offset(x: off * 36)
                    .zIndex(-abs(off))
                    .scaleEffect(1 - abs(off) * 0.07)
            }
        }
        .frame(height: 160)
        .accessibilityHidden(true)
    }

    /// Step 2: "You love" and "New to you", as two mosaics of real picks.
    private var picksArt: some View {
        HStack(alignment: .top, spacing: Space.s5) {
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
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(.bottom, Space.s1)
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
            Text(detail).font(.footnote).foregroundStyle(p.muted)
        }
    }
}

// MARK: - The Trip Mix page

struct TripMixPage: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var player: PlayerEngine
    @ObservedObject private var store: DownloadProgressStore
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var bytes: Int64 = 0
    @State private var plays: [UUID: Int] = [:]
    @State private var confirmClear = false
    @State private var confirmRemoveMix = false
    /// ••• ▸ Change Hours… opens the Pile in a sheet.
    @State private var changeHours = false
    @State private var reminderDue = false

    init(store: DownloadProgressStore) { self.store = store }

    var body: some View {
        let mix = state.tripMixAlbums
        let summary = TripMixSummary(state: state)
        List {
            Section {
                header(mix)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if reminderDue {
                    TripMixReminder(bytes: bytes, clear: { confirmClear = true },
                                    keep: { state.snoozeTripMixReminder(); withAnimation { reminderDue = false } })
                        .padding(Space.s4)
                        .glass(radius: 22)
                        .listRowInsets(EdgeInsets(top: Space.s2, leading: 0, bottom: Space.s2, trailing: 0))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            Section {
                ForEach(mix) { album in
                    row(album)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { withAnimation { state.removeTripMixAlbum(album.id) } } label: {
                                Label("Remove", systemImage: "trash")
                            }
                            Button { withAnimation { state.swapTripMixAlbum(album.id) } } label: {
                                Label("Swap", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .tint(.gray)
                        }
                        .contextMenu {
                            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
                            Button { state.swapTripMixAlbum(album.id) } label: {
                                Label("Swap", systemImage: "arrow.triangle.2.circlepath")
                            }
                            Button(role: .destructive) { state.removeTripMixAlbum(album.id) } label: {
                                Label("Remove from Trip Mix", systemImage: "trash")
                            }
                        }
                }
            } header: {
                if let summary, summary.total > 0 {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Albums").font(.title3.weight(.bold)).foregroundStyle(p.text)
                        Spacer()
                        Text(summary.line)
                            .font(.subheadline.monospacedDigit()).foregroundStyle(p.muted)
                            .contentTransition(.numericText())
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, Space.s5, for: .scrollContent)
        .contentMargins(.bottom, Space.s5, for: .scrollContent)
        // The download card rides above the tab bar (and the mini player): the list's bottom
        // inset grows by its height, so it never covers a row or slides under the bar.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let status = state.batchStatus, !status.phase.isFinal, status.isTrip {
                DownloadProgressCard(status: status, store: state.downloadProgressStore)
                    .padding(.horizontal, Space.s5)
                    .padding(.bottom, Space.s2)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.smooth, value: state.batchStatus.map { !$0.phase.isFinal && $0.isTrip } ?? false)
        .navigationTitle("Trip Mix")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { changeHours = true } label: {
                        Label("Change Hours…", systemImage: "clock")
                    }
                    Divider()
                    Button { confirmClear = true } label: {
                        Label(bytes > 0 ? "Back? Clear \(Self.size(bytes))" : "Back? Clear Trip Mix", systemImage: "trash")
                    }
                    Divider()
                    Button(role: .destructive) { confirmRemoveMix = true } label: {
                        Label("Remove Trip Mix", systemImage: "xmark.circle")
                    }
                } label: {
                    // The album page's ••• glyph; the toolbar gives it the round glass.
                    Image(systemName: "ellipsis").scaledFont(17, weight: .semibold)
                }
                .tint(p.text)
                .accessibilityLabel("More")
            }
        }
        .cabinPage()
        .batchDownloadPrompts()
        .sheet(isPresented: $changeHours) {
            TripMixHoursSheet().environment(\.palette, p)
        }
        .onAppear {
            // QA: CABIN_TRIPMIX=hours opens Change Hours on the page.
            if ProcessInfo.processInfo.environment["CABIN_TRIPMIX"] == "hours" { changeHours = true }
        }
        .task(id: mix.filter(\.isDownloaded).map(\.id)) {
            plays = state.albumPlayCounts()
            reminderDue = state.tripMixReminderDue()
            let footprints = Array(state.downloadFootprints(state.tripAlbumsOnDevice).values)
            bytes = await Task.detached(priority: .utility) {
                footprints.reduce(Int64(0)) { $0 + AppState.bytesOnDisk($1) }
            }.value
        }
        .onChange(of: state.hasTripMix) { _, has in if !has { dismiss() } }
        .confirmationDialog(bytes > 0 ? "Clear \(Self.size(bytes))?" : "Clear Trip Mix?",
                            isPresented: $confirmClear, titleVisibility: .visible) {
            Button(bytes > 0 ? "Clear \(Self.size(bytes))" : "Clear", role: .destructive) { state.clearTripMix() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay. Next time, Cabin picks fresh.")
        }
        .confirmationDialog("Remove Trip Mix?", isPresented: $confirmRemoveMix, titleVisibility: .visible) {
            Button("Remove Trip Mix", role: .destructive) { state.clearTripMix() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears what Cabin saved for it. Albums you downloaded yourself stay.")
        }
    }

    static func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    // Header: the mix's pile, title, one quiet line, Play / Shuffle. Hours change in ••• ▸ Change Hours….
    @ViewBuilder
    private func header(_ mix: [Album]) -> some View {
        VStack(spacing: Space.s4) {
            Text("Trip Mix").font(.title.weight(.bold)).foregroundStyle(p.text)
                .padding(.top, Space.s4)
            TripPile(albums: mix, side: 120, step: 5, maxShown: 10)
            Text(headerLine(mix))
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(p.muted)
                .contentTransition(.numericText())
                .multilineTextAlignment(.center)

            HStack(spacing: Space.s3) {
                Button { play(mix, shuffled: false) } label: {
                    Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity).lineLimit(1)
                }
                .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                Button { play(mix, shuffled: true) } label: {
                    Image(systemName: "shuffle").frame(width: 24)
                }
                .buttonStyle(.glass).foregroundStyle(p.text)
                .accessibilityLabel("Shuffle")
            }
            .font(.body.weight(.semibold))
            .controlSize(.large)
            .disabled(mix.isEmpty)
            .padding(.bottom, Space.s2)
        }
        .frame(maxWidth: .infinity)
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
        state.playSet(set, on: player, shuffled: shuffled)
    }

    private func row(_ album: Album) -> some View {
        let loved = (plays[album.id] ?? 0) > 0
        return Button { state.openedAlbumID = album.id } label: {
            HStack(spacing: Space.s3) {
                AlbumArt(album: album, corner: 8).frame(width: 52, height: 52)
                VStack(alignment: .leading, spacing: 2) {
                    Text(album.title).font(.body).foregroundStyle(p.text).lineLimit(1)
                    Text("\(album.artist) · \(loved ? "you love" : "new to you")")
                        .font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                TripRing(phase: state.tripRingPhase(album, progress: store.progress))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the album. Swipe left to swap or remove.")
        .accessibilityAction(named: "Swap") { state.swapTripMixAlbum(album.id) }
        .accessibilityAction(named: "Remove") { state.removeTripMixAlbum(album.id) }
    }
}

// MARK: - Change Hours (••• on the Trip Mix page)

/// The intro's hours step on its own: the Pile, sized to its content. Update tops up or trims.
struct TripMixHoursSheet: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @State private var hours = 7
    @State private var topUp: [Album] = []
    @State private var height: CGFloat = 520

    var body: some View {
        let current = state.tripMixHours ?? 7
        VStack(spacing: 0) {
            TripPileControl(hours: $hours, preview: preview)
            VStack(spacing: Space.s2) {
                Text("Change Hours").font(.title.weight(.bold)).foregroundStyle(p.text)
                Text(hours > current ? "Cabin adds albums to fill \(hours) hours."
                     : hours < current ? "Cabin takes the last albums off and clears what it saved for them."
                     : "Drag to change how much music the trip gets.")
                    .font(.body).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            .padding(.top, Space.s4)
            .accessibilityElement(children: .combine)

            Button {
                state.setTripMixHours(hours)
                dismiss()
            } label: {
                Text("Update Trip Mix").frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
            .controlSize(.large)
            .disabled(hours == current)
            .padding(.top, Space.s5)

            Button("Cancel") { dismiss() }
                .font(.body)
                .foregroundStyle(p.muted)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s6)
        .padding(.bottom, Space.s2)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .presentationDetents([.height(height)])
        .presentationDragIndicator(.visible)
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
#endif
