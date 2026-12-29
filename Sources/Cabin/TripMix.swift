import SwiftUI
import TipKit

// Trip Mix on the Mac (v4 design, same rules as iPhone): a one-time tip on Playlists, "Add Trip
// Mix" in the header + menu, a 3-step intro the first time, a small row once it exists, and its
// page — length menu, download rings, Swap / Remove, Back? Clear X GB (`clearTrip`).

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

/// The + menu's entries on Playlists: the intro the first time, then the lengths straight away.
/// Hidden while a Trip Mix exists.
struct AddTripMixMenuItems: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        if !state.hasTripMix {
            if state.tripMixIntroSeen {
                Menu("Add Trip Mix", systemImage: "airplane") {
                    ForEach(AppState.TripMixLength.allCases) { length in
                        Button(length.title) {
                            state.createTripMix(length)
                            withAnimation(Motion.glide) { state.tripMixOpen = true }
                        }
                    }
                }
            } else {
                Button("Add Trip Mix…", systemImage: "airplane") { state.tripMixIntroOpen = true }
            }
        }
    }
}

// MARK: - Progress

struct TripMixSummary {
    var total: Int
    var saved: Int
    var length: AppState.TripMixLength
    var ends: Date?
    var isOver: Bool

    var fraction: Double { total > 0 ? Double(saved) / Double(total) : 0 }
    var packing: Bool { saved < total }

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

// MARK: - The row on Playlists

struct TripMixRow: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    @State private var confirmRemove = false

    var body: some View {
        if let summary = TripMixSummary(state: state) {
            Button { withAnimation(Motion.glide) { state.tripMixOpen = true } } label: {
                HStack(spacing: Space.s3) {
                    Image(systemName: "airplane")
                        .font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                        .frame(width: 34, height: 34)
                        .glass(in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Trip Mix").font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                        Text(summary.line).font(.uiBody).foregroundStyle(p.muted)
                    }
                    Spacer(minLength: Space.s2)
                    if summary.total > 0 {
                        TripRing(phase: summary.packing ? .progress(summary.fraction) : .saved, size: 20)
                    }
                    Image(systemName: "chevron.right").font(.uiCallout.weight(.bold)).foregroundStyle(p.muted2)
                }
                .padding(.horizontal, Space.s4)
                .padding(.vertical, Space.s3)
                .frame(maxWidth: 560, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0.04))
            .glass(radius: 18)
            .frame(maxWidth: 560, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Trip Mix, \(summary.line)")
            .accessibilityAddTraits(.isButton)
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
        }
    }
}

// MARK: - The 3-step intro

struct TripMixIntro: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = 0
    @State private var loved: [Album] = []
    @State private var fresh: [Album] = []

    private let steps = [
        ("Music for the road", "A Trip Mix is a playlist Cabin saves offline, for flights, trains and dead zones."),
        ("Cabin picks for you", "Mostly what you love, plus a few albums you haven't played. Swap any you don't want."),
        ("Tidies up after", "When the trip's over, Cabin asks before clearing the space. Choose how long next."),
    ]

    var body: some View {
        VStack(spacing: Space.s5) {
            HStack {
                Spacer()
                if page < 2 {
                    Button("Skip") { withAnimation(reduceMotion ? nil : .smooth) { page = 2 } }
                        .buttonStyle(.plain).foregroundStyle(p.muted)
                }
            }
            Group {
                switch page {
                case 0: fanArt
                case 1: picksArt
                default: tidyArt
                }
            }
            .frame(height: 220)
            .transition(.opacity)
            .id(page)

            VStack(spacing: Space.s2) {
                Text(steps[page].0).font(.system(size: 24, weight: .bold)).foregroundStyle(p.text)
                Text(steps[page].1).font(.uiTitle3).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 6) {
                ForEach(0..<3) { i in
                    Capsule().fill(i == page ? p.text : p.muted2)
                        .frame(width: i == page ? 18 : 6, height: 6)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Step \(page + 1) of 3")

            HStack(spacing: Space.s3) {
                Button("Not Now") { dismiss() }
                    .modifier(GlassButton())
                    .keyboardShortcut(.cancelAction)
                if page < 2 {
                    Button("Continue") { withAnimation(reduceMotion ? nil : .smooth) { page += 1 } }
                        .modifier(GlassButton(prominent: true))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Menu("Choose Length") {
                        ForEach(AppState.TripMixLength.allCases) { length in
                            Button(length.title) {
                                state.createTripMix(length)
                                dismiss()
                                withAnimation(Motion.glide) { state.tripMixOpen = true }
                            }
                        }
                    }
                    .menuStyle(.button)
                    .modifier(GlassButton(prominent: true))
                    .fixedSize()
                }
            }
            .controlSize(.large)
        }
        .padding(Space.s6)
        .frame(width: 520)
        .onAppear {
            state.tripMixIntroSeen = true
            let picks = state.tripPrepCandidates(count: 16)
            let plays = state.albumPlayCounts()
            loved = Array(picks.filter { (plays[$0.id] ?? 0) > 0 }.prefix(4))
            fresh = Array(picks.filter { (plays[$0.id] ?? 0) == 0 }.prefix(4))
            if loved.isEmpty { loved = Array(state.albums.prefix(4)) }
            if fresh.isEmpty { fresh = Array(state.albums.dropFirst(4).prefix(4)) }
            if let s = ProcessInfo.processInfo.environment["CABIN_TRIPMIX_STEP"], let n = Int(s) { page = max(0, min(2, n)) }
        }
    }

    private var fanArt: some View {
        let covers = Array((loved + fresh).prefix(7))
        // Badge above, then the fan filling the art area (46 + 12 + 160 = the 220 pt slot), so the
        // covers sit one standard gap above the title.
        return VStack(spacing: Space.s3) {
            Image(systemName: "airplane").font(.uiTitle2.weight(.semibold)).foregroundStyle(p.text)
                .frame(width: 46, height: 46).glass(in: Circle())
            ZStack {
                ForEach(Array(covers.enumerated()), id: \.element.id) { i, a in
                    let off = Double(i) - Double(covers.count - 1) / 2
                    AlbumArt(album: a, corner: 12)
                        .frame(width: 160, height: 160)
                        .tileShadow()
                        .offset(x: off * 50)
                        .zIndex(-abs(off))
                        .scaleEffect(1 - abs(off) * 0.06)
                }
            }
            .frame(height: 160)
        }
        .accessibilityHidden(true)
    }

    private var picksArt: some View {
        HStack(alignment: .top, spacing: Space.s6) {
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
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            HStack(spacing: 5) {
                Image(systemName: filled ? "circle.fill" : "circle").font(.system(size: 6))
                Text(title).font(.uiBody.weight(.semibold))
            }
            .foregroundStyle(p.text)
            Text(detail).font(.uiCallout).foregroundStyle(p.muted)
        }
    }

    private var tidyArt: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "calendar").frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("For a week").font(.uiTitle3.weight(.semibold))
                    Text("Clears \(Date().addingTimeInterval(7 * 86_400).formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.uiBody).foregroundStyle(p.muted)
                }
            }
            .padding(Space.s4)
            Divider().padding(.horizontal, Space.s4)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "trash").frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Frees the space").font(.uiTitle3.weight(.semibold))
                    Text("Your own downloads stay").font(.uiBody).foregroundStyle(p.muted)
                }
            }
            .padding(Space.s4)
        }
        .foregroundStyle(p.text)
        .frame(width: 300, alignment: .leading)
        .glass(radius: 18)
        .accessibilityHidden(true)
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

    var body: some View {
        let mix = state.tripMixAlbums
        let summary = TripMixSummary(state: state)
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                header(mix, summary: summary)
                if summary?.isOver == true { welcomeBack }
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
        .task(id: mix.filter(\.isDownloaded).map(\.id)) {
            plays = state.albumPlayCounts()
            bytes = state.tripMixBytes()
        }
        .confirmationDialog(bytes > 0 ? "Clear \(size(bytes))?" : "Clear Trip Mix?", isPresented: $confirmClear) {
            Button(bytes > 0 ? "Clear \(size(bytes))" : "Clear", role: .destructive) { state.clearTripMix() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Clears what Cabin saved for the trip. Albums you downloaded yourself stay. Next time, Cabin picks fresh.")
        }
    }

    private func size(_ b: Int64) -> String { ByteCountFormatter.string(fromByteCount: b, countStyle: .file) }

    /// The album-page header: mosaic + airplane badge on the left; title, facts, length menu,
    /// Play / Shuffle and ••• on the right.
    private func header(_ mix: [Album], summary: TripMixSummary?) -> some View {
        HStack(alignment: .bottom, spacing: Space.s5) {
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
                        Image(systemName: "airplane").font(.system(size: 50, weight: .semibold)).foregroundStyle(p.muted2)
                    }
                }
                .frame(width: side, height: side)
                .background(p.glassFill)
                .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                .heroShadow()
                Image(systemName: "airplane").font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                    .frame(width: 30, height: 30).glass(in: Circle()).padding(8)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.s3) {
                Text(summary?.line ?? "Trip Mix").font(.uiBody.weight(.semibold)).foregroundStyle(p.muted)
                Text("Trip Mix").font(.system(size: 34, weight: .bold)).foregroundStyle(p.text)
                Text(facts(mix)).font(.uiTitle3).foregroundStyle(p.muted)
                HStack(spacing: Space.s3) {
                    Button { play(mix, shuffled: false) } label: { Label("Play", systemImage: "play.fill").frame(minWidth: 90) }
                        .modifier(GlassButton(prominent: true))
                    Button { play(mix, shuffled: true) } label: { Label("Shuffle", systemImage: "shuffle") }
                        .modifier(GlassButton())
                    if let length = state.tripMixLength {
                        Menu {
                            Picker("Length", selection: Binding(get: { length }, set: { state.setTripMixLength($0) })) {
                                ForEach(AppState.TripMixLength.allCases) { Text($0.title).tag($0) }
                            }
                            .pickerStyle(.inline)
                        } label: { Label(length.title, systemImage: "calendar") }
                        .menuStyle(.button)
                        .modifier(GlassButton())
                        .fixedSize()
                        .accessibilityLabel("Length, \(length.title)")
                    }
                    Menu {
                        Button(bytes > 0 ? "Back? Clear \(size(bytes))…" : "Back? Clear Trip Mix…", systemImage: "trash") { confirmClear = true }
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
                .disabled(mix.isEmpty && state.tripMixLength == nil)
            }
            Spacer(minLength: 0)
        }
    }

    private func facts(_ mix: [Album]) -> String {
        var parts = ["Cabin's pick", "\(mix.count) album\(mix.count == 1 ? "" : "s")"]
        let tracks = mix.reduce(0) { $0 + state.estimatedTrackCount($1) }
        if tracks > 0 { parts.append("\(tracks) songs") }
        if bytes > 0 { parts.append(size(bytes)) }
        return parts.joined(separator: " · ")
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

    private var welcomeBack: some View {
        HStack(alignment: .center, spacing: Space.s4) {
            Image(systemName: "airplane").font(.uiTitle2.weight(.semibold)).foregroundStyle(p.text)
                .frame(width: 44, height: 44).glass(in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Welcome back").font(.uiTitle2.weight(.semibold)).foregroundStyle(p.text)
                Text("\(bytes > 0 ? "Clearing frees \(size(bytes)). " : "")Albums you downloaded yourself stay. Next time, Cabin picks fresh.")
                    .font(.uiBody).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: Space.s3)
            Button(state.tripMixLength == .weekend ? "Keep Another Weekend" : state.tripMixLength == .twoWeeks ? "Keep 2 More Weeks" : "Keep Another Week") {
                state.extendTripMix()
            }
            .modifier(GlassButton())
            Button { state.clearTripMix() } label: { Label(bytes > 0 ? "Clear \(size(bytes))" : "Clear", systemImage: "trash") }
                .modifier(GlassButton(prominent: true))
        }
        .controlSize(.large)
        .padding(Space.s4)
        .glass(radius: 18)
    }
}
