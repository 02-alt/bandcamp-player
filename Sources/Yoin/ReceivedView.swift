#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

/// What a received album was: its size and audio format ("8 songs · FLAC 24-bit · 412 MB").
struct ReceivedFacts: Sendable, Equatable {
    var bytes: Int64
    var format: String

    /// Read from the album's first file: codec, and bit depth or sample rate.
    static func read(_ album: Album, bytes: Int64) -> ReceivedFacts {
        ReceivedFacts(bytes: bytes, format: album.localTracks?.first.map(format(of:)) ?? "")
    }

    private static func format(of url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        guard let file = try? AVAudioFile(forReading: url) else { return ext.uppercased() }
        let settings = file.fileFormat.settings
        let id = (settings[AVFormatIDKey] as? NSNumber)?.uint32Value
        let codec: String
        switch id {
        case kAudioFormatFLAC: codec = "FLAC"
        case kAudioFormatAppleLossless: codec = "ALAC"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE: codec = "AAC"
        case kAudioFormatMPEGLayer3: codec = "MP3"
        case kAudioFormatLinearPCM: codec = ext == "aif" || ext == "aiff" ? "AIFF" : "WAV"
        default: codec = ext.uppercased()
        }
        let lossless = ["FLAC", "ALAC", "WAV", "AIFF"].contains(codec)
        if lossless, let bits = (settings[AVLinearPCMBitDepthKey] as? NSNumber)?.intValue
            ?? (settings[AVEncoderBitDepthHintKey] as? NSNumber)?.intValue, bits > 0 {
            return "\(codec) \(bits)-bit"
        }
        let khz = file.fileFormat.sampleRate / 1000
        return khz > 0 ? "\(codec) · \(khz.formatted(.number.precision(.fractionLength(0...1)))) kHz" : codec
    }
}

/// One "Received" moment: every album that finished in a batch from the Mac.
struct ReceivedBatch: Identifiable, Equatable {
    let id = UUID()
    /// The phone's albums, in the order they arrived. The first is the hero.
    let albumIDs: [UUID]
    /// Where they came from: the Mac's name, or "AirDrop" / "Files" for `.cabinalbum` files.
    let macName: String
    var facts: [UUID: ReceivedFacts] = [:]
    /// The header's symbol; nil = the Mac's (`MacSymbol`).
    var symbol: String? = nil
    /// QA: albums shown as they are, not looked up in the library (CABIN_RECEIVED_FILE).
    var previewAlbums: [Album] = []

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

/// QA: CABIN_FRAMELOG=1 logs frame pacing over the Received entrance (CADisplayLink), as
/// "[frames] …" on stderr: frames, hitches (a frame late by more than half an interval), worst.
@MainActor
final class FrameLog: NSObject {
    static let enabled = ProcessInfo.processInfo.environment["CABIN_FRAMELOG"] != nil
    static let shared = FrameLog()
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var end: CFTimeInterval = 0
    private var frames = 0, hitches = 0, missed = 0
    private var worst: CFTimeInterval = 0

    func start(seconds: Double) {
        link?.invalidate()
        frames = 0; hitches = 0; missed = 0; worst = 0; last = 0
        end = CACurrentMediaTime() + seconds
        let l = CADisplayLink(target: self, selector: #selector(tick(_:)))
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ l: CADisplayLink) {
        let expected = l.targetTimestamp - l.timestamp
        if last > 0 {
            let dt = l.timestamp - last
            frames += 1
            worst = max(worst, dt)
            if dt > expected * 1.5 { hitches += 1; missed += max(1, Int((dt / expected).rounded()) - 1) }
        }
        last = l.timestamp
        if l.timestamp >= end {
            l.invalidate(); link = nil
            let line = String(format: "[frames] %d frames, %d hitches, %d missed, worst %.1f ms, interval %.1f ms\n",
                              frames, hitches, missed, worst * 1000, expected * 1000)
            FileHandle.standardError.write(Data(line.utf8))
            print(line, terminator: "")
        }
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
    @EnvironmentObject private var state: AppState
    @ObservedObject private var downloads = MacDownloads.shared
    @State private var shown: ReceivedBatch?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $shown) { batch in
                ReceivedView(batch: batch).environment(\.palette, p)
            }
            // initial: an album opened from AirDrop can finish before the root first draws.
            .onChange(of: downloads.received, initial: true) { _, batch in
                guard let batch else { return }
                downloads.received = nil
                present(batch)
            }
            // QA: CABIN_RECEIVED_FILE=<json of {albums, info}> [CABIN_RECEIVED_N=n] shows Received
            // for those albums without a transfer.
            .task {
                let env = ProcessInfo.processInfo.environment
                // QA on a device: CABIN_RECEIVED_LOCAL=n shows Received for the first n albums
                // already on this iPhone.
                if let n = env["CABIN_RECEIVED_LOCAL"].flatMap(Int.init) {
                    try? await Task.sleep(for: .seconds(3))
                    let local = state.albums.filter { $0.localTracks?.isEmpty == false }.prefix(n)
                    guard !local.isEmpty else { return }
                    present(ReceivedBatch(albumIDs: local.map(\.id), macName: "Mp02’s Mac mini"))
                    return
                }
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

/// "Received": the albums that just came over from the Mac. A black drop swells out of the Dynamic
/// Island and pinches off as the hero cover blooms out round it, landing on the heavy tap; the hero
/// album's own ambient background (Now Playing's) washes in from all four screen edges as a soft wave
/// (Ambient Wave, AW2); the rest of the batch follows.
///
/// One live view from the first frame to the last: the wave shader runs only on the backdrop layer
/// (a bitmap), and the covers, text and glass buttons sit above it, moved by `ReceivedArrival`. No
/// still → live handoff, so nothing can jump when the bloom ends.
struct ReceivedView: View {
    let batch: ReceivedBatch
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var start: Date?
    @State private var settled = false
    /// Everything the screen draws, ready before the bloom starts so no frame waits on a decode:
    /// the covers, the hero's wash and the ambient background rendered once.
    @State private var covers: [UUID: UIImage] = [:]
    @State private var background: UIImage?
    /// The hero cover's resting frame (layout only; the drop falls toward it).
    @State private var heroFrame: CGRect?
    private let haptics = BloomHaptics()

    private var albums: [Album] {
        if !batch.previewAlbums.isEmpty { return batch.previewAlbums }
        return batch.albumIDs.compactMap { id in state.albums.first { $0.id == id } }
    }

    /// Thumbnails under the hero (the rest of the batch, at most 5).
    private var thumbCount: Int { min(5, max(0, albums.count - 1)) }

    var body: some View {
        GeometryReader { g in
            let insets = g.safeAreaInsets
            // The light comes out of the Dynamic Island (y ≈ 29.5), or the top edge without one.
            let origin = CGPoint(x: g.size.width / 2, y: insets.top > 51 ? 29.5 : 0)
            Group {
                if start != nil {
                    TimelineView(.animation(paused: Self.freeze != nil || settled)) { ctx in
                        let t = settled ? 60 : Self.freeze ?? start.map { ctx.date.timeIntervalSince($0) / Self.slow } ?? 0
                        stage(t, insets: insets, origin: origin)
                    }
                } else {
                    // Getting ready (a few frames): the app stays as it was.
                    Color.clear
                }
            }
            .ignoresSafeArea()
            .coordinateSpace(.named(ReceivedArrival.space))
            .task { await play(size: g.size) }
        }
        .presentationBackground(.clear)
    }

    // MARK: The bloom

    private func stage(_ t: Double, insets: EdgeInsets, origin: CGPoint) -> some View {
        // The Island makes the cover only where there is one (origin y 0 = no Dynamic Island).
        let drop = !reduceMotion && origin.y > 0
        // The wave needs the ambient rendered; without it, the old cross-fade.
        let wave = !reduceMotion && background != nil
        let a = ReceivedArrival.at(t, thumbs: thumbCount, reduceMotion: reduceMotion, wave: wave, drop: drop)
        return ZStack {
            // The layer the wave runs on: the app dimmed (so its text never sits under the header),
            // then the hero's ambient background. The shader reveals the ambient from the edges and
            // ends on it exactly, so at 1.2 s the layer shows that same image and the shader stops.
            ZStack {
                Color.black.opacity(a.dim)
                Group {
                    if let background { Image(uiImage: background).resizable() } else { CabinBackground(album: albums.first).clipped() }
                }
                .scaleEffect(wave ? 1 : 1.04 - 0.04 * a.backdrop)
                .opacity(a.backdrop)
            }
            .clipped()
            .compositingGroup()     // one premultiplied layer, so the dim stays see-through ahead of the wave
            .ambientWave(time: t, island: origin, ambient: Image(uiImage: background ?? UIImage()), isEnabled: wave)

            ReceivedHero(albums: albums, covers: covers, macName: batch.macName, symbol: batch.symbol, facts: batch.facts,
                         arrival: a, heroFrom: drop ? IslandDrop.heroOrigin(island: origin) : origin,
                         heroScale: drop ? IslandDrop.heroScale : 0.3,
                         open: open, play: playHero, done: { dismiss() }, coverFrame: { heroFrame = $0 })
                .padding(.top, insets.top)
                .padding(.bottom, max(insets.bottom, Space.s3))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if drop, t < IslandDrop.end, let heroFrame {
                IslandDrop(time: t, island: origin, cover: heroFrame)
            }
        }
        .allowsHitTesting(settled)
    }

    #if DEBUG
    /// Debug builds only. CABIN_BLOOM_AT=<seconds> holds the bloom at that moment (screenshots).
    private static let freeze = ProcessInfo.processInfo.environment["CABIN_BLOOM_AT"].flatMap(Double.init)
    /// Debug builds only. CABIN_BLOOM_SLOW=<factor> plays the bloom that many times slower (10 = Slow ×10).
    static let slow = max(1, ProcessInfo.processInfo.environment["CABIN_BLOOM_SLOW"].flatMap(Double.init) ?? 1)
    #else
    private static let freeze: Double? = nil
    static let slow: Double = 1
    #endif

    private func play(size: CGSize) async {
        guard start == nil else { return }
        if FrameLog.enabled { FrameLog.shared.start(seconds: 3) }
        // Decode, read and render everything first, then build the wave shader with the real ambient.
        await preload(size: size)
        if !reduceMotion, let background {
            await AmbientWave.precompile(size: size, island: CGPoint(x: size.width / 2, y: 29.5),
                                         ambient: Image(uiImage: background))
        }
        haptics.prepare()
        start = .now
        if Self.freeze != nil { return }
        haptics.play(reduceMotion: reduceMotion, thumbs: thumbCount)
        let n = albums.count
        Task { @MainActor in
            try? await Task.sleep(for: .seconds((reduceMotion ? 0.05 : 0.6) * Self.slow))
            AccessibilityNotification.Announcement(
                "Received \(n == 1 ? "1 album" : "\(n) albums") from \(batch.macName)").post()
        }
        try? await Task.sleep(for: .seconds((reduceMotion ? BloomValues.reducedDuration : BloomValues.duration) * Self.slow))
        settled = true
    }

    /// The covers at the sizes they show, the hero's wash, then the ambient background, once.
    private func preload(size: CGSize) async {
        let list = albums
        guard let hero = list.first else { return }
        var images: [UUID: UIImage] = [:]
        for (i, a) in list.prefix(6).enumerated() {
            let px = ArtworkCache.bucket(forPoints: i == 0 ? 320 : 56, scale: displayScale)
            var img: UIImage?
            if let d = a.artworkData { img = await ArtworkCache.embedded(id: a.id, data: d, maxPixel: px) }
            else if let u = a.artworkURL { img = await ArtworkCache.remote(u, maxPixel: px) }
            if let img { images[a.id] = img }
        }
        covers = images
        let wash = await CoverWash.load(hero)
        // Now Playing's ambient background, from the hero album's cover, drawn once.
        let art = images[hero.id]
        background = render(CabinBackground(album: hero, wash: wash, art: art).clipped(), size: size)
    }

    private func render(_ view: some View, size: CGSize) -> UIImage? {
        let r = ImageRenderer(content: view.frame(width: size.width, height: size.height)
            .environmentObject(state).environmentObject(player).environment(\.palette, p)
            .environment(\.colorScheme, colorScheme))
        r.scale = displayScale
        r.isOpaque = true
        return r.uiImage
    }

    private func open(_ album: Album) {
        dismiss()
        // After the cover is gone, so the album opens in the tab underneath.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { state.openedAlbumID = album.id }
    }

    private func playHero() {
        guard let a = albums.first else { return }
        state.play(a, on: player)
        dismiss()
    }
}

/// Where everything on the Received screen is at bloom time `t`. Pure functions of `t`, so a frozen
/// or slowed clock shows exactly what plays.
///
/// - The hero cover blooms out of the Island's drop at 0.17 s (critically damped, ω 11, from 12%):
///   ~95% home at 0.6 s, where the heavy tap lands, and still by 1.2 s. Without a Dynamic Island it
///   leaves the top edge at 0.08 s (ω 9.2, from 30%), landing on the same tap.
/// - The thumbnails follow once the hero is home, staggered 0.07 s from 0.5 s, rising into place just under the hero
///   (not from the Island, so they never cross it); each lands on a soft tap.
/// - The header and details fade in as the hero gets close; the glass buttons come last.
struct ReceivedArrival {
    static let space = "received"
    static let heroStart = 0.08
    static func thumbStart(_ i: Int) -> Double { 0.5 + 0.07 * Double(i) }
    static let thumbOmega = 11.0
    /// x ≈ 0.95 is where a critically damped move reads as landed (ωu ≈ 4.74).
    static func landing(start: Double, omega: Double) -> Double { start + 4.74 / omega }

    var hero: Double
    var heroOpacity: Double
    var thumbs: [Double]
    var thumbOpacity: [Double]
    var header: Double
    var details: Double
    var buttons: Double
    var backdrop: Double
    var dim: Double

    /// `wave`: the Ambient Wave reveals the backdrop (it shows outright at 1.2 s). `drop`: the hero
    /// comes out of the Island's drop.
    static func at(_ t: Double, thumbs n: Int, reduceMotion: Bool, wave: Bool, drop: Bool) -> ReceivedArrival {
        if reduceMotion {
            // Cross-fade at rest: no position, scale or blur.
            let f = BloomArrival.ramp(t, 0, 0.3)
            return .init(hero: 1, heroOpacity: f, thumbs: Array(repeating: 1, count: n),
                         thumbOpacity: Array(repeating: f, count: n), header: f, details: f,
                         buttons: BloomArrival.ramp(t, 0.15, 0.45), backdrop: f, dim: 0.8 * f)
        }
        let h = drop ? BloomArrival.x(t, start: IslandDrop.heroStart, omega: IslandDrop.heroOmega)
                     : BloomArrival.x(t, start: heroStart)
        let th = (0..<n).map { BloomArrival.x(t, start: thumbStart($0), omega: thumbOmega) }
        return .init(hero: h,
                     heroOpacity: drop ? BloomArrival.ramp(t, 0.17, 0.28) : min(1, h / 0.4),   // opacity leads
                     thumbs: th, thumbOpacity: th.map { min(1, $0 / 0.4) },
                     header: BloomArrival.ramp(t, 0.3, 0.62),
                     details: BloomArrival.ramp(t, 0.5, 0.85),
                     buttons: BloomArrival.ramp(t, 0.85, 1.15),
                     backdrop: wave ? (t >= BloomValues.duration ? 1 : 0) : BloomArrival.ramp(t, 0.3, 0.85),
                     dim: 0.8 * BloomArrival.ramp(t, 0, 0.35))
    }
}

/// Moves a view from the bloom origin (or `rise` pt below its place, with no origin) to where layout
/// put it: position, scale (`from` → 1) and blur (24 pt → 0, gone by x 0.7) all from one progress `x`. The resting frame comes from
/// `visualEffect`'s proxy (layout, before the effect), so the motion never feeds back into layout.
private struct ArriveFromOrigin: ViewModifier {
    var x: Double
    var opacity: Double
    var origin: CGPoint?
    var rise: CGFloat = 0
    var from: CGFloat

    func body(content: Content) -> some View {
        let x = self.x, origin = self.origin, rise = self.rise, from = self.from
        content
            .visualEffect { c, proxy in
                let f = proxy.frame(in: .named(ReceivedArrival.space))
                let k = CGFloat(1 - x)
                let start = origin.map { CGPoint(x: $0.x - f.midX, y: $0.y - f.midY) } ?? CGPoint(x: 0, y: rise)
                return c
                    .scaleEffect(from + (1 - from) * CGFloat(x))
                    .offset(x: start.x * k, y: start.y * k)
            }
            .blur(radius: 24 * max(0, 1 - x / 0.7))
            .opacity(opacity)
    }
}

/// The bloom, felt (the skill's haptics pattern, landing-synced): a light tap as the edge glows, soft
/// taps rising while the hero cover travels, the heavy tap as it lands with the bloom peak (0.6 s), a
/// soft tap per thumbnail landing, and success at the settle. With Reduce Motion, only the last.
/// UIKit generators, all prepared before the bloom, so the system Haptics switch is respected.
@MainActor
final class BloomHaptics {
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    private let done = UINotificationFeedbackGenerator()

    func prepare() {
        light.prepare(); heavy.prepare(); soft.prepare(); done.prepare()
    }

    func play(reduceMotion: Bool, thumbs: Int) {
        let settle = reduceMotion ? BloomValues.reducedDuration : BloomValues.duration
        if !reduceMotion {
            at(0.05) { self.light.impactOccurred(intensity: 0.3) }                 // edge glow
            for (n, t) in [0.15, 0.25, 0.35, 0.45].enumerated() {                // the cover travels
                at(t) { self.soft.impactOccurred(intensity: 0.25 + 0.1 * Double(n)) }
            }
            at(0.6) { self.heavy.impactOccurred(intensity: 1) }                   // hero lands, bloom peak
            for i in 0..<min(thumbs, 3) {                                         // the rest land
                let t = ReceivedArrival.landing(start: ReceivedArrival.thumbStart(i), omega: ReceivedArrival.thumbOmega)
                at(t) { self.soft.impactOccurred(intensity: 0.4) }
            }
        }
        at(settle) { self.done.notificationOccurred(.success) }
    }

    private func at(_ seconds: Double, _ fire: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds * ReceivedView.slow))
            fire()
        }
    }
}

/// One big square cover with its title, songs · format · size, Play and Done; the rest of the
/// batch as a row of thumbnails. Its layout never changes during the arrival (everything moves by
/// render effects), so the resting places are known from the first frame.
private struct ReceivedHero: View {
    let albums: [Album]
    /// Decoded before the screen shows (drawn from the first frame).
    let covers: [UUID: UIImage]
    let macName: String
    let symbol: String?
    let facts: [UUID: ReceivedFacts]
    var arrival: ReceivedArrival
    /// Where the hero cover starts, and at what scale.
    var heroFrom: CGPoint
    var heroScale: CGFloat
    var open: (Album) -> Void
    var play: () -> Void
    var done: () -> Void
    /// The hero cover's resting frame, in `ReceivedArrival.space`.
    var coverFrame: (CGRect) -> Void
    @Environment(\.palette) private var p

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.top, Space.s5)
                .opacity(arrival.header)
            Spacer(minLength: Space.s4)
            if let hero = albums.first {
                Button { open(hero) } label: {
                    AlbumArt(album: hero, corner: 0, image: covers[hero.id])
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 320)
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ReceivedArrival.space)) } action: { coverFrame($0) }
                .modifier(ArriveFromOrigin(x: arrival.hero, opacity: arrival.heroOpacity, origin: heroFrom, from: heroScale))
                .padding(.horizontal, Space.s6)
                .accessibilityLabel("\(hero.title), \(hero.artist)")
                .accessibilityHint("Opens the album")
                VStack(spacing: 3) {
                    Text(hero.title).font(.uiTitle2.weight(.bold)).foregroundStyle(p.text).lineLimit(2)
                    Text(hero.artist).font(.uiBody).foregroundStyle(p.muted).lineLimit(1)
                    Text(detail(hero)).font(.uiSubheadline).foregroundStyle(p.muted2).padding(.top, 2)
                }
                .multilineTextAlignment(.center)
                .padding(.horizontal, Space.s5)
                .padding(.top, Space.s4)
                .opacity(arrival.details)
                .offset(y: 10 * (1 - arrival.details))
            }
            if albums.count > 1 { more.padding(.top, Space.s5) }
            Spacer(minLength: Space.s4)
            buttons
        }
    }

    private var header: some View {
        VStack(spacing: Space.s1) {
            Label(macName, systemImage: symbol ?? MacSymbol.name(for: macName))
                .font(.uiSubheadline.weight(.semibold))
                .foregroundStyle(p.muted)
            Text("Received").font(.uiLargeTitle.weight(.bold)).kerning(-0.4).foregroundStyle(p.text)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Received \(albums.count == 1 ? "1 album" : "\(albums.count) albums") from \(macName)")
        .accessibilityAddTraits(.isHeader)
    }

    private func detail(_ a: Album) -> String {
        let tracks = a.localTracks?.count ?? 0
        var parts = [tracks == 1 ? "1 song" : "\(tracks) songs"]
        if let f = facts[a.id] {
            if !f.format.isEmpty { parts.append(f.format) }
            if f.bytes > 0 { parts.append(ByteCountFormatter.string(fromByteCount: f.bytes, countStyle: .file)) }
        }
        return parts.joined(separator: " · ")
    }

    private var more: some View {
        VStack(spacing: Space.s2) {
            Text("and \(albums.count - 1) more").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted)
                .opacity(arrival.details)
            HStack(spacing: Space.s2) {
                ForEach(Array(albums.dropFirst().prefix(5).enumerated()), id: \.element.id) { i, a in
                    Button { open(a) } label: {
                        AlbumArt(album: a, corner: 0, image: covers[a.id]).frame(width: 56, height: 56)
                    }
                    .buttonStyle(.plain)
                    .modifier(ArriveFromOrigin(x: i < arrival.thumbs.count ? arrival.thumbs[i] : 1,
                                               opacity: i < arrival.thumbOpacity.count ? arrival.thumbOpacity[i] : 1,
                                               origin: nil, rise: 28, from: 0.6))
                    .accessibilityLabel("\(a.title), \(a.artist)")
                    .accessibilityHint("Opens the album")
                }
            }
        }
    }

    /// System buttons, last (glass draws live above the bloom layer).
    private var buttons: some View {
        HStack(spacing: Space.s3) {
            Button(action: play) {
                Label("Play", systemImage: "play.fill").font(.uiBody.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .tint(p.text)
            .foregroundStyle(p.accentInk)
            Button(action: done) {
                Text("Done").font(.uiBody.weight(.semibold)).frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .tint(p.text)
        }
        .controlSize(.large)
        .padding(.horizontal, Space.s5)
        .opacity(arrival.buttons)
    }
}
#endif
