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
    let macName: String
    var facts: [UUID: ReceivedFacts] = [:]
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
            .onChange(of: downloads.received) { _, batch in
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

/// "Received": the albums that just came over from the Mac. It blooms in from the Dynamic Island in
/// Cabin's Dusk sky, then settles on the hero album's own ambient background (Now Playing's), with
/// one big square cover, Play and Done; the rest of the batch sits under it as thumbnails.
///
/// A layer effect can't draw UIKit-backed views (glass), so the 1.2 s bloom plays over a static
/// copy of the screen, then the live one takes its place (they look the same).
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
    /// the covers, the hero's wash, the ambient background rendered once, and the still copy the
    /// bloom plays over.
    @State private var covers: [UUID: UIImage] = [:]
    @State private var background: UIImage?
    @State private var still: UIImage?
    private let haptics = BloomHaptics()

    private var albums: [Album] {
        if !batch.previewAlbums.isEmpty { return batch.previewAlbums }
        return batch.albumIDs.compactMap { id in state.albums.first { $0.id == id } }
    }

    var body: some View {
        GeometryReader { g in
            let insets = g.safeAreaInsets
            Group {
                if settled {
                    screen(insets: insets, live: true)
                } else if start != nil {
                    TimelineView(.animation(paused: Self.freeze != nil)) { ctx in
                        let t = Self.freeze ?? start.map { ctx.date.timeIntervalSince($0) } ?? 0
                        let v = (reduceMotion ? BloomValues.reducedTimeline : BloomValues.timeline).value(time: t)
                        stage(v, insets: insets, width: g.size.width)
                    }
                } else {
                    // Getting ready (a few frames): the app stays as it was.
                    Color.clear
                }
            }
            .ignoresSafeArea()
            .task { await play(insets: insets, size: g.size) }
        }
        .presentationBackground(.clear)
    }

    // MARK: The bloom

    private func stage(_ v: BloomValues, insets: EdgeInsets, width: CGFloat) -> some View {
        // The light comes out of the Dynamic Island (y ≈ 30), or the top edge without one.
        let origin = CGPoint(x: width / 2, y: insets.top > 51 ? 29.5 : 0)
        return ZStack {
            // What was on screen: the app, dimmed (the light needs something to land on).
            Color.black.opacity(0.55 * (reduceMotion ? min(1, v.cardOpacity * 3) : min(1, v.time / 0.3)))
            Group {
                // One bitmap per frame instead of the whole screen and its 140 pt blurs.
                if let still { Image(uiImage: still).resizable() } else { screen(insets: insets, live: false) }
            }
            // Rounded while inset, square once it fills the screen.
            .clipShape(.rect(cornerRadius: max(0, 48 * (1 - v.cardScale) / 0.4)))
            .scaleEffect(v.cardScale, anchor: .top)
            .blur(radius: v.cardBlur)
            .opacity(v.cardOpacity)
            if reduceMotion {
                ProximityBloomReducedGlow(sky: Self.bloom.sky, opacity: v.glowOverlay)
            }
        }
        .clipped()
        .proximityBloom(time: v.time, origin: origin, style: Self.bloom,
                        parameters: .init(amplitude: 14, frequency: 15, decay: 7, speed: 1500, glow: 0.8),
                        isEnabled: !reduceMotion)
        .allowsHitTesting(false)
    }

    /// Sky Grain in Dusk (colours read from CabinCore `SetBackdrop`).
    static let bloom: ProximityBloomStyle = .skyGrain(.dusk)

    /// QA: CABIN_BLOOM_AT=<seconds> holds the bloom at that moment (screenshots).
    private static let freeze = ProcessInfo.processInfo.environment["CABIN_BLOOM_AT"].flatMap(Double.init)

    private func play(insets: EdgeInsets, size: CGSize) async {
        guard start == nil else { return }
        if FrameLog.enabled { FrameLog.shared.start(seconds: 3) }
        // Decode, read and render everything first (the shader compiles meanwhile).
        async let compiled: Void = reduceMotion ? () : ProximityBloom.precompile(size: size, style: Self.bloom)
        await preload(size: size)
        _ = await compiled
        still = render(screen(insets: insets, live: false), size: size)
        haptics.prepare()
        start = .now
        if Self.freeze != nil { return }
        haptics.play(reduceMotion: reduceMotion)
        let n = albums.count
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.05 : 0.6))
            AccessibilityNotification.Announcement(
                "Received \(n == 1 ? "1 album" : "\(n) albums") from \(batch.macName)").post()
        }
        try? await Task.sleep(for: .seconds(reduceMotion ? BloomValues.reducedDuration : BloomValues.duration))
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

    // MARK: The screen

    private func screen(insets: EdgeInsets, live: Bool) -> some View {
        ReceivedHero(albums: albums, covers: covers, macName: batch.macName, facts: batch.facts, live: live,
                     open: open, play: playHero, done: { dismiss() })
            .padding(.top, insets.top)
            .padding(.bottom, max(insets.bottom, Space.s3))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if let background {
                    Image(uiImage: background).resizable()
                } else {
                    CabinBackground(album: albums.first).clipped()
                }
            }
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

/// The bloom, felt: a light tap as the edge starts to glow, the main heavy tap as the sky light
/// blooms (t ≈ 0.6, per the skill), two fading soft taps as it spreads, and a success tap as the
/// card settles. With Reduce Motion, only the last. UIKit feedback
/// generators, so the system Haptics switch (and devices without a Taptic Engine) are respected.
@MainActor
final class BloomHaptics {
    private let light = UIImpactFeedbackGenerator(style: .light)
    private let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private let soft = UIImpactFeedbackGenerator(style: .soft)
    private let done = UINotificationFeedbackGenerator()

    func prepare() {
        light.prepare(); heavy.prepare(); soft.prepare(); done.prepare()
    }

    func play(reduceMotion: Bool) {
        let settle = reduceMotion ? BloomValues.reducedDuration : BloomValues.duration
        if !reduceMotion {
            at(0.02) { self.light.impactOccurred(intensity: 0.5) }          // prime: the edge glows
            at(0.6) { self.heavy.impactOccurred(intensity: 0.9) }            // bloom: the sky light peaks
            at(0.72) { self.soft.impactOccurred(intensity: 0.45) }           // the wash spreads…
            at(0.84) { self.soft.impactOccurred(intensity: 0.25) }           // …and fades with the grain
        }
        at(settle) { self.done.notificationOccurred(.success) }                // the card lands
    }

    private func at(_ seconds: Double, _ fire: @escaping @MainActor () -> Void) {
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            fire()
        }
    }
}

/// One big square cover with its title, songs · format · size, Play and Done; the rest of the
/// batch as a row of thumbnails.
private struct ReceivedHero: View {
    let albums: [Album]
    /// Decoded before the screen shows (drawn from the first frame).
    let covers: [UUID: UIImage]
    let macName: String
    let facts: [UUID: ReceivedFacts]
    var live: Bool
    var open: (Album) -> Void
    var play: () -> Void
    var done: () -> Void
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var landed = false

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.top, Space.s5)
            Spacer(minLength: Space.s4)
            if let hero = albums.first {
                Button { open(hero) } label: {
                    AlbumArt(album: hero, corner: 0, image: covers[hero.id])
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 320)
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, Space.s6)
                .scaleEffect(landed ? 1 : 0.94)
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
            }
            if albums.count > 1 { more.padding(.top, Space.s5) }
            Spacer(minLength: Space.s4)
            buttons
        }
        .onAppear {
            guard live else { return }
            withAnimation(reduceMotion ? nil : .spring(duration: 0.6, bounce: 0.25)) { landed = true }
        }
    }

    private var header: some View {
        VStack(spacing: Space.s1) {
            Label(macName, systemImage: MacSymbol.name(for: macName))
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
            HStack(spacing: Space.s2) {
                ForEach(albums.dropFirst().prefix(5)) { a in
                    Button { open(a) } label: {
                        AlbumArt(album: a, corner: 0, image: covers[a.id]).frame(width: 56, height: 56)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(a.title), \(a.artist)")
                    .accessibilityHint("Opens the album")
                }
            }
        }
    }

    /// System buttons. Glass can't be drawn inside the bloom, so they come in as it settles (their
    /// room is kept, so nothing moves).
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
        .opacity(live ? 1 : 0)
        .animation(.easeOut(duration: 0.3), value: live)
    }
}
#endif
