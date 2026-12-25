#if os(iOS)
import SwiftUI
import UIKit

/// What a received album was: its size and audio format (the liner-notes concept shows them).
struct ReceivedFacts: Sendable, Equatable {
    var bytes: Int64
    var format: String
}

/// One "Received" moment: every album that finished in a batch from the Mac.
struct ReceivedBatch: Identifiable, Equatable {
    let id = UUID()
    /// The phone's albums, in the order they arrived.
    let albumIDs: [UUID]
    let macName: String
    var facts: [UUID: ReceivedFacts] = [:]
    /// QA: albums shown as they are, not looked up in the library (CABIN_RECEIVED_FILE).
    var previewAlbums: [Album] = []

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// The three looks on trial (CABIN_RECEIVED_STYLE=deck|hero|notes).
enum ReceivedStyle: String {
    case deck, hero, notes
    static var current: ReceivedStyle {
        ProcessInfo.processInfo.environment["CABIN_RECEIVED_STYLE"].flatMap(ReceivedStyle.init) ?? .deck
    }
}

/// The SF Symbol for the Mac, from its name (the TXT record doesn't carry the model yet).
enum MacSymbol {
    static func name(for mac: String) -> String {
        let n = mac.lowercased()
        if n.contains("mini") { return "macmini" }
        if n.contains("studio") { return "macstudio" }
        if n.contains("imac") { return "desktopcomputer" }
        if n.contains("macbook") { return "laptopcomputer" }
        if n.contains("mac pro") { return "macpro.gen3" }
        return "desktopcomputer"
    }
}

/// Presents the "Received" screen once a batch from the Mac is done. Applied once, at the root.
struct ReceivedPresenter: ViewModifier {
    var p: Palette
    @ObservedObject private var downloads = MacDownloads.shared
    @State private var shown: ReceivedBatch?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $shown) { batch in
                ReceivedView(batch: batch, style: .current).environment(\.palette, p)
            }
            .onChange(of: downloads.received) { _, batch in
                guard let batch else { return }
                downloads.received = nil
                present(batch)
            }
            // QA: CABIN_RECEIVED_FILE=<json of {albums, info}> [CABIN_RECEIVED_N=n] shows Received
            // for those albums without a transfer.
            .task {
                let env = ProcessInfo.processInfo.environment
                guard let path = env["CABIN_RECEIVED_FILE"],
                      let batch = Self.previewBatch(path, count: env["CABIN_RECEIVED_N"].flatMap(Int.init) ?? 1)
                else { return }
                try? await Task.sleep(for: .seconds(1.5))
                present(batch)
            }
    }

    private func present(_ batch: ReceivedBatch) {
        // No slide-up: the bloom is the entrance.
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { shown = batch }
    }

    private struct PreviewFile: Decodable {
        struct Info: Decodable { var bytes: Int64; var format: String }
        var albums: [Album]
        var info: [String: Info]
    }

    private static func previewBatch(_ path: String, count: Int) -> ReceivedBatch? {
        guard let data = FileManager.default.contents(atPath: path) else {
            FileHandle.standardError.write(Data("[received] can't read \(path)\n".utf8)); return nil
        }
        let file: PreviewFile
        do { file = try JSONDecoder().decode(PreviewFile.self, from: data) } catch {
            FileHandle.standardError.write(Data("[received] decode: \(error)\n".utf8)); return nil
        }
        let albums = Array(file.albums.prefix(max(1, count)))
        var facts: [UUID: ReceivedFacts] = [:]
        for a in albums { if let i = file.info[a.id.uuidString] { facts[a.id] = ReceivedFacts(bytes: i.bytes, format: i.format) } }
        return ReceivedBatch(albumIDs: albums.map(\.id), macName: "Mp02’s Mac mini", facts: facts, previewAlbums: albums)
    }
}

/// "Received": the albums that just came over from the Mac, blooming in from the Dynamic Island in
/// a set sky. Tap an album to open it; Done closes.
///
/// A layer effect can't draw UIKit-backed views (scroll views, glass), so the 1.2 s bloom plays
/// over a static copy of the screen, then the live one takes its place (they look the same).
struct ReceivedView: View {
    let batch: ReceivedBatch
    var style: ReceivedStyle = .deck
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?
    @State private var settled = false
    @State private var bloomFired = 0
    /// Hero: the cover's own colours, darkest → brightest (the sky and the bloom take them).
    @State private var coverRamp: [Color] = []

    private var albums: [Album] {
        if !batch.previewAlbums.isEmpty { return batch.previewAlbums }
        return batch.albumIDs.compactMap { id in state.albums.first { $0.id == id } }
    }

    private var sky: SkyPalette {
        guard style == .hero, coverRamp.count >= 3 else { return .dusk }
        return SkyPalette(core: coverRamp[coverRamp.count - 1], mid: coverRamp[coverRamp.count / 2], outer: coverRamp[0])
    }

    var body: some View {
        GeometryReader { g in
            let insets = g.safeAreaInsets
            Group {
                if settled {
                    screen(insets: insets, size: g.size, live: true)
                } else {
                    TimelineView(.animation(paused: start == nil || Self.freeze != nil)) { ctx in
                        let t = Self.freeze ?? start.map { ctx.date.timeIntervalSince($0) } ?? 0
                        let v = (reduceMotion ? BloomValues.reducedTimeline : BloomValues.timeline).value(time: t)
                        stage(v, insets: insets, size: g.size)
                    }
                }
            }
            .ignoresSafeArea()
        }
        .presentationBackground(.clear)
        .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: bloomFired)
        .task { await play() }
    }

    // MARK: The bloom

    private func stage(_ v: BloomValues, insets: EdgeInsets, size: CGSize) -> some View {
        // The light comes out of the Dynamic Island (y ≈ 30), or the top edge without one.
        let origin = CGPoint(x: size.width / 2, y: insets.top > 51 ? 30 : 0)
        return ZStack {
            // What was on screen: the app, dimmed (the light needs something to land on).
            Color.black.opacity(0.55 * (reduceMotion ? min(1, v.cardOpacity * 3) : min(1, v.time / 0.3)))
            screen(insets: insets, size: size, live: false)
                // Rounded while inset, square once it fills the screen.
                .clipShape(.rect(cornerRadius: max(0, 48 * (1 - v.cardScale) / 0.4)))
                .scaleEffect(v.cardScale, anchor: .top)
                .blur(radius: v.cardBlur)
                .opacity(v.cardOpacity)
            if reduceMotion {
                ProximityBloomReducedGlow(sky: sky, opacity: v.glowOverlay)
            }
        }
        .clipped()
        .proximityBloom(time: v.time, origin: origin, sky: sky, isEnabled: !reduceMotion)
        .allowsHitTesting(false)
    }

    /// QA: CABIN_BLOOM_AT=<seconds> holds the bloom at that moment (screenshots).
    private static let freeze = ProcessInfo.processInfo.environment["CABIN_BLOOM_AT"].flatMap(Double.init)

    private func play() async {
        if style == .hero, let first = albums.first { coverRamp = await Self.ramp(for: first) }
        if Self.freeze != nil { start = .now; return }
        if !reduceMotion { await ProximityBloom.precompile(size: UIScreen.main.bounds.size, sky: sky) }
        start = .now
        let n = albums.count
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.05 : 0.6))
            bloomFired += 1   // the haptic lands on the bloom frame
            AccessibilityNotification.Announcement(
                "Received \(n == 1 ? "1 album" : "\(n) albums") from \(batch.macName)").post()
        }
        try? await Task.sleep(for: .seconds(reduceMotion ? BloomValues.reducedDuration : BloomValues.duration))
        settled = true
    }

    /// The cover's colours, darkest → brightest, kept dark enough for white text.
    private static func ramp(for album: Album) async -> [Color] {
        var image: UIImage?
        if let d = album.artworkData { image = await ArtworkCache.embedded(id: album.id, data: d) }
        else if let u = album.artworkURL { image = await ArtworkCache.remote(u) }
        guard let cg = image?.cgImage else { return [] }
        let box = CGImageBox(cg)
        return await Task.detached(priority: .userInitiated) { AmbientColor.palette(from: box.image) }.value
    }

    // MARK: The screen

    @ViewBuilder
    private func screen(insets: EdgeInsets, size: CGSize, live: Bool) -> some View {
        let content = Group {
            switch style {
            case .deck: ReceivedDeck(albums: albums, macName: batch.macName, live: live, open: open, done: { dismiss() })
            case .hero: ReceivedHero(albums: albums, macName: batch.macName, facts: batch.facts, live: live,
                                     open: open, play: playFirst, done: { dismiss() })
            case .notes: ReceivedNotes(albums: albums, macName: batch.macName, facts: batch.facts, live: live,
                                       open: open, done: { dismiss() })
            }
        }
        content
            .padding(.top, insets.top)
            .padding(.bottom, max(insets.bottom, Space.s3))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background { backdrop }
            .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var backdrop: some View {
        if style == .hero, coverRamp.count >= 3 {
            ZStack {
                // Dark and quiet: the cover's mid colour at the top, sinking to black.
                LinearGradient(colors: [coverRamp[coverRamp.count / 2], coverRamp[0], .black],
                               startPoint: .top, endPoint: .bottom)
                    .saturation(0.7)
                    .brightness(-0.32)
                FilmGrain().opacity(0.08).blendMode(.overlay)
            }
        } else {
            // The whole Dusk set sky, top to a low horizon, with the dark ground under it.
            SetBackdropView(backdrop: .dusk, horizon: 0.86)
        }
    }

    private func open(_ album: Album) {
        dismiss()
        // After the cover is gone, so the album opens in the tab underneath.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { state.openedAlbumID = album.id }
    }

    private func playFirst() {
        guard let a = albums.first else { return }
        state.play(a, on: player)
        dismiss()
    }
}

// MARK: - Shared pieces

/// "From <Mac>" with the Mac's own symbol, over the big "Received".
private struct ReceivedHeader: View {
    let macName: String
    var count: Int
    var centered = false

    var body: some View {
        VStack(alignment: centered ? .center : .leading, spacing: Space.s1) {
            Label(macName, systemImage: MacSymbol.name(for: macName))
                .font(.uiSubheadline.weight(.semibold))
                .foregroundStyle(.white.opacity(0.72))
            Text("Received").font(.uiLargeTitle.weight(.bold)).kerning(-0.4).foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Received \(count == 1 ? "1 album" : "\(count) albums") from \(macName)")
        .accessibilityAddTraits(.isHeader)
    }
}

/// A square cover, like the rest of the app.
private struct SquareCover: View {
    let album: Album
    var body: some View {
        AlbumArt(album: album, corner: 0).aspectRatio(1, contentMode: .fit)
    }
}

/// System buttons at the bottom. Glass can't be drawn inside the bloom, so they come in as it
/// settles (their room is kept, so nothing moves).
private struct ReceivedButtons: View {
    var live: Bool
    var play: (() -> Void)?
    var done: () -> Void

    var body: some View {
        HStack(spacing: Space.s3) {
            if let play {
                Button(action: play) {
                    Label("Play", systemImage: "play.fill").font(.uiBody.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(.white)
                .foregroundStyle(.black)
            }
            Button(action: done) {
                Text("Done").font(.uiBody.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .tint(.white)
        }
        .controlSize(.large)
        .padding(.horizontal, Space.s5)
        .opacity(live ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: live)
    }
}

// MARK: - A: Sky deck

/// The covers arrive as one deck, then fan out like a hand of sleeves over the whole sky.
private struct ReceivedDeck: View {
    let albums: [Album]
    let macName: String
    var live: Bool
    var open: (Album) -> Void
    var done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var fanned = false

    private var shown: [Album] { Array(albums.prefix(5)) }

    var body: some View {
        VStack(spacing: 0) {
            ReceivedHeader(macName: macName, count: albums.count)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s5)
            Spacer(minLength: Space.s4)
            GeometryReader { g in
                let w = min(g.size.width * (shown.count == 1 ? 0.72 : 0.56), 300)
                ZStack {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { i, album in
                        card(album, index: i, width: w)
                    }
                }
                .frame(width: g.size.width, height: g.size.height)
            }
            .frame(maxHeight: 420)
            caption
                .padding(.top, Space.s5)
                .padding(.horizontal, Space.s5)
            Spacer(minLength: Space.s4)
            ReceivedButtons(live: live, done: done)
        }
        .onAppear {
            guard live else { return }
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.7, bounce: 0.22).delay(0.05)) {
                fanned = true
            }
        }
    }

    private func card(_ album: Album, index i: Int, width w: CGFloat) -> some View {
        let n = shown.count
        let c = Double(i) - Double(n - 1) / 2
        let angle = n == 1 ? (fanned ? 0 : -3) : (fanned ? c * 6 : c * 1.2)
        return Button { open(album) } label: {
            SquareCover(album: album)
                .frame(width: w, height: w)
                .shadow(color: .black.opacity(0.45), radius: 22, y: 14)
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(angle), anchor: UnitPoint(x: 0.5, y: 1.7))
        .offset(y: n == 1 ? 0 : (fanned ? abs(c) * 6 : -Double(n - 1 - i) * 4))
        .zIndex(Double(n - i))
        .accessibilityLabel("\(album.title), \(album.artist)")
        .accessibilityHint("Opens the album")
    }

    private var caption: some View {
        VStack(spacing: 2) {
            Text(albums.first?.title ?? "").font(.uiTitle3.weight(.bold)).foregroundStyle(.white).lineLimit(1)
            Text(albums.count == 1 ? (albums.first?.artist ?? "") : "and \(albums.count - 1) more")
                .font(.uiCallout).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
}

// MARK: - B: Hero cover

/// One big square cover on a sky made of its own colours, with Play and Done; the rest as a row.
private struct ReceivedHero: View {
    let albums: [Album]
    let macName: String
    let facts: [UUID: ReceivedFacts]
    var live: Bool
    var open: (Album) -> Void
    var play: () -> Void
    var done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    var body: some View {
        VStack(spacing: 0) {
            ReceivedHeader(macName: macName, count: albums.count, centered: true)
                .padding(.top, Space.s5)
            Spacer(minLength: Space.s4)
            if let hero = albums.first {
                Button { open(hero) } label: {
                    SquareCover(album: hero)
                        .frame(maxWidth: 320)
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Space.s6)
                .scaleEffect(landed ? 1 : 0.94)
                .accessibilityLabel("\(hero.title), \(hero.artist)")
                .accessibilityHint("Opens the album")
                VStack(spacing: 3) {
                    Text(hero.title).font(.uiTitle2.weight(.bold)).foregroundStyle(.white).lineLimit(2)
                    Text(hero.artist).font(.uiBody).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                    if let line = detail(hero) {
                        Text(line).font(.uiSubheadline).foregroundStyle(.white.opacity(0.55)).padding(.top, 2)
                    }
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s4)
            }
            if albums.count > 1 { more.padding(.top, Space.s5) }
            Spacer(minLength: Space.s4)
            ReceivedButtons(live: live, play: play, done: done)
        }
        .onAppear {
            guard live else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.25)) { landed = true }
        }
    }

    private func detail(_ a: Album) -> String? {
        let tracks = a.localTracks?.count ?? 0
        var parts = [tracks == 1 ? "1 song" : "\(tracks) songs"]
        if let f = facts[a.id] {
            parts.append(f.format)
            parts.append(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private var more: some View {
        VStack(spacing: Space.s2) {
            Text("and \(albums.count - 1) more").font(.uiSubheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.7))
            HStack(spacing: Space.s2) {
                ForEach(albums.dropFirst().prefix(4)) { a in
                    Button { open(a) } label: { SquareCover(album: a).frame(width: 56, height: 56) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(a.title), \(a.artist)")
                }
            }
        }
    }
}

// MARK: - C: Liner notes

/// Each album as a liner-notes card whose facts type themselves in.
private struct ReceivedNotes: View {
    let albums: [Album]
    let macName: String
    let facts: [UUID: ReceivedFacts]
    var live: Bool
    var open: (Album) -> Void
    var done: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var typingStart: Date?

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if live {
                    ScrollView { stack }.scrollIndicators(.hidden)
                } else {
                    stack.frame(maxHeight: .infinity, alignment: .top)
                }
            }
            ReceivedButtons(live: live, done: done).padding(.top, Space.s2)
        }
        .onAppear { if live { typingStart = .now } }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            ReceivedHeader(macName: macName, count: albums.count)
            TimelineView(.animation(paused: typingStart == nil || reduceMotion)) { ctx in
                let t = reduceMotion ? 99 : typingStart.map { ctx.date.timeIntervalSince($0) } ?? 0
                VStack(spacing: Space.s3) {
                    ForEach(Array(albums.enumerated()), id: \.element.id) { i, a in
                        // Cards type one after another; each field ~35 characters a second.
                        card(a, typed: max(0, t - Double(i) * 0.35) * 38, single: albums.count == 1)
                    }
                }
            }
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s5)
        .padding(.bottom, Space.s4)
    }

    private func fields(_ a: Album) -> [(String, String)] {
        let tracks = a.localTracks?.count ?? 0
        var out = [("Artist", a.artist), ("Title", a.title), ("Tracks", "\(tracks)")]
        if let f = facts[a.id] {
            out.append(("Format", f.format))
            out.append(("Size", ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file)))
        }
        return out
    }

    private func card(_ a: Album, typed: Double, single: Bool) -> some View {
        let rows = fields(a)
        // How many characters each field shows: they type in order.
        var budget = Int(typed)
        let shown: [String] = rows.map { _, v in
            let n = min(v.count, max(0, budget)); budget -= v.count + 4; return String(v.prefix(n))
        }
        let notes = VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                    Text(row.0.uppercased())
                        .font(.uiCaption.weight(.semibold)).kerning(0.8)
                        .foregroundStyle(.white.opacity(0.5))
                        .frame(width: 58, alignment: .leading)
                    Text(shown[i].isEmpty ? " " : shown[i])
                        .font(.uiSubheadline.monospaced())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
        }
        return Button { open(a) } label: {
            Group {
                if single {
                    VStack(alignment: .leading, spacing: Space.s4) {
                        SquareCover(album: a)
                        notes
                    }
                } else {
                    HStack(alignment: .top, spacing: Space.s3) {
                        SquareCover(album: a).frame(width: 92, height: 92)
                        notes
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(Space.s3)
            .background(.black.opacity(0.32), in: .rect(cornerRadius: Radius.sm))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm).strokeBorder(.white.opacity(0.1), lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rows.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        .accessibilityHint("Opens the album")
    }
}
#endif
