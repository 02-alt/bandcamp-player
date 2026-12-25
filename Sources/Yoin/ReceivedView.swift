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
    @State private var start: Date?
    @State private var settled = false
    @State private var bloomFired = 0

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
                } else {
                    TimelineView(.animation(paused: start == nil || Self.freeze != nil)) { ctx in
                        let t = Self.freeze ?? start.map { ctx.date.timeIntervalSince($0) } ?? 0
                        let v = (reduceMotion ? BloomValues.reducedTimeline : BloomValues.timeline).value(time: t)
                        stage(v, insets: insets, width: g.size.width)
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

    private func stage(_ v: BloomValues, insets: EdgeInsets, width: CGFloat) -> some View {
        // The light comes out of the Dynamic Island (y ≈ 30), or the top edge without one.
        let origin = CGPoint(x: width / 2, y: insets.top > 51 ? 30 : 0)
        return ZStack {
            // What was on screen: the app, dimmed (the light needs something to land on).
            Color.black.opacity(0.55 * (reduceMotion ? min(1, v.cardOpacity * 3) : min(1, v.time / 0.3)))
            screen(insets: insets, live: false)
                // Rounded while inset, square once it fills the screen.
                .clipShape(.rect(cornerRadius: max(0, 48 * (1 - v.cardScale) / 0.4)))
                .scaleEffect(v.cardScale, anchor: .top)
                .blur(radius: v.cardBlur)
                .opacity(v.cardOpacity)
            if reduceMotion {
                ProximityBloomReducedGlow(sky: .dusk, opacity: v.glowOverlay)
            }
        }
        .clipped()
        .proximityBloom(time: v.time, origin: origin, sky: .dusk, isEnabled: !reduceMotion)
        .allowsHitTesting(false)
    }

    /// QA: CABIN_BLOOM_AT=<seconds> holds the bloom at that moment (screenshots).
    private static let freeze = ProcessInfo.processInfo.environment["CABIN_BLOOM_AT"].flatMap(Double.init)

    private func play() async {
        if Self.freeze != nil { start = .now; return }
        if !reduceMotion { await ProximityBloom.precompile(size: UIScreen.main.bounds.size) }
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

    // MARK: The screen

    private func screen(insets: EdgeInsets, live: Bool) -> some View {
        ReceivedHero(albums: albums, macName: batch.macName, facts: batch.facts, live: live,
                     open: open, play: playHero, done: { dismiss() })
            .padding(.top, insets.top)
            .padding(.bottom, max(insets.bottom, Space.s3))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Now Playing's ambient background, from the hero album's cover.
            .background { CabinBackground(album: albums.first).clipped() }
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

/// One big square cover with its title, songs · format · size, Play and Done; the rest of the
/// batch as a row of thumbnails.
private struct ReceivedHero: View {
    let albums: [Album]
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
                    AlbumArt(album: hero, corner: 0)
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
                        AlbumArt(album: a, corner: 0).frame(width: 56, height: 56)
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
