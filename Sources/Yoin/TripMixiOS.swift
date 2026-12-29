#if os(iOS)
import SwiftUI
import TipKit

// Trip Mix (v4 design): a smart playlist Cabin picks and downloads itself for a trip, then
// clears. Found through a one-time tip on Playlists and the + menu ("Add Trip Mix"); the first
// add plays a 3-step intro, then the length. Once it exists, a small row sits above Made for you.
// The engine is step 1's: the trip set, the background batch, the card and the Live Activity.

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

/// The + menu's entry: the intro the first time, then the lengths straight away. Hidden while a
/// Trip Mix exists (its row offers Remove Trip Mix).
struct AddTripMixMenuItem: View {
    @EnvironmentObject private var state: AppState
    let showIntro: () -> Void
    var onCreate: () -> Void = {}

    var body: some View {
        if !state.hasTripMix {
            if state.tripMixIntroSeen {
                Menu {
                    ForEach(AppState.TripMixLength.allCases) { length in
                        Button(length.title) { state.createTripMix(length); onCreate() }
                    }
                } label: { Label("Add Trip Mix", systemImage: "airplane") }
            } else {
                Button(action: showIntro) { Label("Add Trip Mix…", systemImage: "airplane") }
            }
        }
    }
}

// MARK: - Progress

/// Where the mix is: saved of total, downloading, and the line the row and page show.
struct TripMixSummary {
    var total: Int
    var saved: Int
    var length: AppState.TripMixLength
    var ends: Date?
    var isOver: Bool

    var fraction: Double { total > 0 ? Double(saved) / Double(total) : 0 }
    var packing: Bool { saved < total }

    /// "For a week · packing 9 of 24" / "Ready offline · clears Jan 11" / "Always · 24 albums".
    var line: String {
        if isOver { return "Trip's over · clear the space?" }
        if total == 0 { return "\(length.phrase) · nothing to pack" }
        if packing { return "\(length.phrase) · packing \(saved) of \(total)" }
        if length == .always { return "Always ready · \(total) albums" }
        if let ends { return "Ready offline · clears \(ends.formatted(.dateTime.month(.abbreviated).day()))" }
        return "Ready offline"
    }

    @MainActor init?(state: AppState) {
        guard let length = state.tripMixLength else { return nil }
        let mix = state.tripMixAlbums
        self.length = length
        total = mix.count
        saved = mix.filter(\.isDownloaded).count
        ends = length == .always ? nil : state.trip.ends
        isOver = state.trip.isOver()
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

// MARK: - The row on Playlists (once a Trip Mix exists)

struct TripMixRow: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    let open: () -> Void
    @State private var confirmRemove = false

    var body: some View {
        if let summary = TripMixSummary(state: state) {
            Button(action: open) {
                HStack(spacing: Space.s3) {
                    Image(systemName: "airplane")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(p.text)
                        .frame(width: 40, height: 40)
                        .glass(in: Circle())
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Trip Mix").font(.body.weight(.semibold)).foregroundStyle(p.text)
                        Text(summary.line).font(.subheadline).foregroundStyle(p.muted)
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
            .glass(radius: 22)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Trip Mix, \(summary.line)")
            .accessibilityAddTraits(.isButton)
            .accessibilityHint("Opens the Trip Mix")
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
        }
    }
}

// MARK: - The 3-step intro (first Add Trip Mix only)

struct TripMixIntro: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    /// Called with the chosen length once the mix is made (the caller opens its page).
    let onCreate: () -> Void
    @State private var page = 0
    @State private var loved: [Album] = []
    @State private var fresh: [Album] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.body.weight(.semibold)).foregroundStyle(p.text)
                        .frame(width: 40, height: 40)
                        .glass(in: Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                Spacer()
                if page < 2 {
                    Button("Skip") { withAnimation(.smooth) { page = 2 } }
                        .foregroundStyle(p.muted)
                }
            }
            .padding(.horizontal, Space.s5)
            .padding(.top, Space.s5)

            TabView(selection: $page) {
                step(art: AnyView(fanArt), title: "Music for the road",
                     text: "A Trip Mix is a playlist Cabin saves offline, for flights, trains and dead zones.").tag(0)
                step(art: AnyView(picksArt), title: "Cabin picks for you",
                     text: "Mostly what you love, plus a few albums you haven't played. Swap any you don't want.").tag(1)
                step(art: AnyView(tidyArt), title: "Tidies up after",
                     text: "When the trip's over, Cabin asks before clearing the space. Choose how long next.").tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .never))

            Group {
                if page < 2 {
                    Button { withAnimation(.smooth) { page += 1 } } label: {
                        Text("Continue").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                } else {
                    Menu {
                        ForEach(AppState.TripMixLength.allCases) { length in
                            Button(length.title) {
                                state.createTripMix(length)
                                dismiss()
                                onCreate()
                            }
                        }
                    } label: {
                        Text("Choose Length").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                }
            }
            .font(.body.weight(.semibold))
            .lineLimit(1)
            .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
            .controlSize(.large)
            .padding(.horizontal, Space.s5)
            .padding(.bottom, Space.s5)
        }
        .background(p.page.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .onAppear {
            state.tripMixIntroSeen = true
            let picks = state.tripPrepCandidates(count: 16)
            let plays = state.albumPlayCounts()
            loved = Array(picks.filter { (plays[$0.id] ?? 0) > 0 }.prefix(4))
            fresh = Array(picks.filter { (plays[$0.id] ?? 0) == 0 }.prefix(4))
            if loved.isEmpty { loved = Array(state.albums.prefix(4)) }
            if fresh.isEmpty { fresh = Array(state.albums.dropFirst(4).prefix(4)) }
        }
    }

    private func step(art: AnyView, title: String, text: String) -> some View {
        VStack(spacing: Space.s5) {
            Spacer(minLength: 0)
            // Art and title as one group, a standard gap apart, centred in the page.
            art.frame(maxHeight: 280)
            VStack(spacing: Space.s2) {
                Text(title).font(.title.weight(.bold)).foregroundStyle(p.text)
                    .multilineTextAlignment(.center)
                Text(text).font(.body).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, Space.s6)
            .accessibilityElement(children: .combine)
            Spacer(minLength: Space.s8)
        }
    }

    /// Step 1: a fan of the user's own covers under an airplane badge.
    private var fanArt: some View {
        let covers = Array((loved + fresh).prefix(7))
        // Badge above, then a bigger fan (52 + 12 + 156 ≈ 220 pt), clear of each other.
        return VStack(spacing: Space.s3) {
            Image(systemName: "airplane")
                .font(.title3.weight(.semibold)).foregroundStyle(p.text)
                .frame(width: 52, height: 52)
                .glass(in: Circle())
            ZStack {
                ForEach(Array(covers.enumerated()), id: \.element.id) { i, a in
                    let mid = Double(covers.count - 1) / 2
                    let off = Double(i) - mid
                    AlbumArt(album: a, corner: 14)
                        .frame(width: 156, height: 156)
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 4)
                        .offset(x: off * 38)
                        .zIndex(-abs(off))
                        .scaleEffect(1 - abs(off) * 0.06)
                }
            }
            .frame(height: 156)
        }
        .accessibilityHidden(true)
    }

    /// Step 2: "You love" and "New to you", as two mosaics of real picks.
    private var picksArt: some View {
        HStack(alignment: .top, spacing: Space.s5) {
            mosaic(loved, title: "You love", detail: "most-played & recent", filled: true)
            mosaic(fresh, title: "New to you", detail: "never played yet", filled: false)
        }
        .accessibilityHidden(true)
    }

    private func mosaic(_ albums: [Album], title: String, detail: String, filled: Bool) -> some View {
        VStack(spacing: Space.s2) {
            let side: CGFloat = 130
            let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
            LazyVGrid(columns: cols, spacing: 0) {
                ForEach(albums.prefix(4)) { AlbumArt(album: $0, corner: 0).frame(width: side / 2, height: side / 2) }
            }
            .frame(width: side, height: side)
            .background(p.glassFill)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            HStack(spacing: 5) {
                Image(systemName: filled ? "circle.fill" : "circle").font(.system(size: 7))
                Text(title).font(.subheadline.weight(.semibold))
            }
            .foregroundStyle(p.text)
            Text(detail).font(.footnote).foregroundStyle(p.muted)
        }
    }

    /// Step 3: what the clean-up does.
    private var tidyArt: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "calendar").frame(minWidth: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("For a week").font(.body.weight(.semibold))
                    Text("Clears \(Date().addingTimeInterval(7 * 86_400).formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.subheadline).foregroundStyle(p.muted)
                }
            }
            .padding(Space.s4)
            Divider().overlay(p.edgeSoft).padding(.horizontal, Space.s4)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "trash").frame(minWidth: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Frees the space").font(.body.weight(.semibold))
                    Text("Your own downloads stay").font(.subheadline).foregroundStyle(p.muted)
                }
            }
            .padding(Space.s4)
        }
        .foregroundStyle(p.text)
        .frame(maxWidth: 300, alignment: .leading)
        .glass(radius: 24)
        .accessibilityHidden(true)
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

    init(store: DownloadProgressStore) { self.store = store }

    var body: some View {
        let mix = state.tripMixAlbums
        let summary = TripMixSummary(state: state)
        List {
            Section {
                header(mix, summary: summary)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                if summary?.isOver == true {
                    welcomeBack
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
                        Text("\(summary.saved) of \(summary.total) saved\(state.isCellular ? "" : " · Wi‑Fi")")
                            .font(.subheadline.monospacedDigit()).foregroundStyle(p.muted)
                            .contentTransition(.numericText())
                    }
                    .textCase(nil)
                }
            }
            if let status = state.batchStatus, !status.phase.isFinal, status.isTrip {
                Section {
                    DownloadProgressCard(status: status, store: state.downloadProgressStore)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .contentMargins(.horizontal, Space.s5, for: .scrollContent)
        .contentMargins(.bottom, 120, for: .scrollContent)
        .navigationTitle("Trip Mix")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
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
        .task(id: mix.filter(\.isDownloaded).map(\.id)) {
            plays = state.albumPlayCounts()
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

    // Header: mosaic with the airplane badge, title, facts, the length menu, Play / Shuffle.
    @ViewBuilder
    private func header(_ mix: [Album], summary: TripMixSummary?) -> some View {
        VStack(spacing: Space.s4) {
            ZStack(alignment: .bottomTrailing) {
                let side: CGFloat = 200
                let cols = [GridItem(.fixed(side / 2), spacing: 0), GridItem(.fixed(side / 2), spacing: 0)]
                Group {
                    if mix.count >= 4 {
                        LazyVGrid(columns: cols, spacing: 0) {
                            ForEach(mix.prefix(4)) { AlbumArt(album: $0, corner: 0).frame(width: side / 2, height: side / 2) }
                        }
                    } else if let first = mix.first {
                        AlbumArt(album: first, corner: 0)
                    } else {
                        Image(systemName: "airplane").font(.system(size: 54, weight: .semibold)).foregroundStyle(p.muted2)
                    }
                }
                .frame(width: side, height: side)
                .background(p.glassFill)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 16, y: 8)
                Image(systemName: "airplane")
                    .font(.footnote.weight(.semibold)).foregroundStyle(p.text)
                    .frame(width: 34, height: 34)
                    .glass(in: Circle())
                    .padding(10)
            }
            .accessibilityHidden(true)
            .padding(.top, Space.s4)

            VStack(spacing: 4) {
                Text("Trip Mix").font(.title.weight(.bold)).foregroundStyle(p.text)
                Text(facts(mix)).font(.subheadline).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
            }

            if let length = state.tripMixLength {
                Menu {
                    Picker("Length", selection: Binding(get: { length }, set: { state.setTripMixLength($0) })) {
                        ForEach(AppState.TripMixLength.allCases) { l in
                            Text(l.title).tag(l)
                        }
                    }
                } label: {
                    Label(length.title, systemImage: "calendar")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(.glass)
                .foregroundStyle(p.text)
                .accessibilityLabel("Length, \(length.title)")
            }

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

    private func facts(_ mix: [Album]) -> String {
        var parts = ["Cabin's pick", "\(mix.count) album\(mix.count == 1 ? "" : "s")"]
        let tracks = mix.reduce(0) { $0 + state.estimatedTrackCount($1) }
        if tracks > 0 { parts.append("\(tracks) songs") }
        if bytes > 0 { parts.append(Self.size(bytes)) }
        return parts.joined(separator: " · ")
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

    /// When the trip's over: clear or keep another stretch.
    private var welcomeBack: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s3) {
                Image(systemName: "airplane").font(.body.weight(.semibold)).foregroundStyle(p.text)
                    .frame(width: 44, height: 44).glass(in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome back").font(.headline).foregroundStyle(p.text)
                    Text("Clear what Cabin saved for the trip?").font(.subheadline).foregroundStyle(p.muted)
                }
            }
            Text("\(bytes > 0 ? "This frees \(Self.size(bytes)). " : "")Albums you downloaded yourself stay. Next time, Cabin picks fresh.")
                .font(.subheadline).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: Space.s3) {
                Button { state.clearTripMix() } label: {
                    Label(bytes > 0 ? "Clear \(Self.size(bytes))" : "Clear", systemImage: "trash")
                        .frame(maxWidth: .infinity).lineLimit(1)
                }
                .buttonStyle(.glassProminent).tint(p.text).foregroundStyle(p.accentInk)
                Button { state.extendTripMix() } label: {
                    Text(state.tripMixLength == .weekend ? "Keep Another Weekend"
                         : state.tripMixLength == .twoWeeks ? "Keep 2 More Weeks" : "Keep Another Week")
                        .frame(maxWidth: .infinity).lineLimit(1)
                }
                .buttonStyle(.glass).foregroundStyle(p.text)
            }
            .font(.body.weight(.semibold))
            .controlSize(.large)
        }
        .padding(Space.s4)
        .glass(radius: 24)
    }
}
#endif
