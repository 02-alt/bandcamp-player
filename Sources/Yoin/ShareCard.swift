#if os(iOS)
import SwiftUI
import UIKit
import AVFoundation

// Share cards on iPhone: gathers each card's data (every image resolved to pixels first, since
// ImageRenderer can't wait on loads), renders it offscreen at Story and post size, and offers both
// in a small native sheet (a Story / Post switch, the preview, Share). The layouts themselves are
// in ShareCardLayouts.swift.

/// What to make a card of.
enum ShareCardSubject {
    case album(Album)
    case track(Track, Album?)
    case artist(String)

    var title: String {
        switch self {
        case .album(let a): return a.title
        case .track(let t, _): return t.title
        case .artist(let name): return name
        }
    }
}

/// Presents the share-card sheet over whatever is on screen (Now Playing, an album page…), so any
/// menu can offer it without owning sheet state.
enum ShareCardPresenter {
    @MainActor static func present(_ subject: ShareCardSubject, state: AppState, palette: Palette) {
        guard let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let host = UIHostingController(rootView: ShareCardSheet(subject: subject)
            .environmentObject(state)
            .environment(\.palette, palette))
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = false
        }
        top.present(host, animated: true)
    }
}

struct ShareCardSheet: View {
    let subject: ShareCardSubject
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var size: ShareCardSize = .story
    @State private var images: [ShareCardSize: UIImage] = [:]
    @State private var link: URL?
    @State private var failed = false

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.s5) {
                Picker("Size", selection: $size) {
                    ForEach(ShareCardSize.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 320)

                ZStack {
                    if let img = images[size] {
                        Image(uiImage: img).resizable().scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(p.text.opacity(0.10), lineWidth: 1))
                            .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                            .accessibilityLabel("\(subject.title) share card, \(size.label) size")
                            .transition(.opacity)
                    } else if failed {
                        Text("Couldn't create the card.").scaledFont(14).foregroundStyle(p.muted)
                    } else {
                        OrbLoadingRow(text: "Making the card…", size: 48)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeOut(duration: 0.2), value: images.count)
            }
            .padding(.horizontal, Space.s5)
            .padding(.vertical, Space.s4)
            .navigationTitle("Share")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        guard let img = images[size] else { return }
                        PlatformShare.present([img] + (link.map { [ShareCardLink(url: $0)] } ?? []))
                    } label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .disabled(images[size] == nil)
                }
            }
        }
        .tint(p.text)
        .task { await make() }
    }

    private func make() async {
        guard images.isEmpty else { return }
        let made = await state.renderShareCards(subject)
        link = made.link
        if made.images.isEmpty { failed = true } else { images = made.images }
    }
}

/// The page link that goes along with the image — except to apps that take a single image (story
/// and photo apps drop the image, or refuse the share, when a link comes with it).
final class ShareCardLink: NSObject, UIActivityItemSource {
    let url: URL
    init(url: URL) { self.url = url }

    func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }

    func activityViewController(_ c: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? {
        guard let raw = type?.rawValue.lowercased() else { return url }
        let imageOnly = ["instagram", "snapchat", "facebook", "tiktok", "savetocameraroll", "assigntocontact", "print"]
        return imageOnly.contains(where: raw.contains) ? nil : url
    }
}

// MARK: - Building the cards

extension AppState {
    struct RenderedShareCards { var images: [ShareCardSize: UIImage]; var link: URL? }

    /// Both sizes of a card, rendered offscreen at 1080 px wide.
    func renderShareCards(_ subject: ShareCardSubject) async -> RenderedShareCards {
        var out: [ShareCardSize: UIImage] = [:]
        var link: URL?
        func render<V: View>(_ v: V) -> UIImage? {
            let r = ImageRenderer(content: v.environment(\.colorScheme, .dark))
            r.scale = 1
            return r.uiImage
        }
        switch subject {
        case .album(let album):
            let d = await albumCardData(album)
            link = album.bandcampItemURL.flatMap(URL.init(string:))
            for s in ShareCardSize.allCases { out[s] = render(AlbumShareCard(data: d, size: s)) }
        case let .track(track, album):
            let a = album ?? track.albumID.flatMap { id in albums.first { $0.id == id } }
            let d = await trackCardData(track, album: a)
            link = (track.previewSourceURL ?? a?.bandcampItemURL).flatMap(URL.init(string:))
            for s in ShareCardSize.allCases { out[s] = render(TrackShareCard(data: d, size: s)) }
        case .artist(let name):
            let d = await artistCardData(name)
            link = d.host.flatMap { URL(string: "https://\($0)") }
            for s in ShareCardSize.allCases { out[s] = render(ArtistShareCard(data: d, size: s)) }
        }
        return RenderedShareCards(images: out.compactMapValues { $0 }, link: link)
    }

    // MARK: Album

    func albumCardData(_ album: Album) async -> AlbumCardData {
        var tracks = cachedTracks(for: album) ?? []
        if tracks.isEmpty { tracks = await resolveTracks(for: album) }
        var rows: [(title: String, duration: String)] = []
        var total: TimeInterval = 0
        for t in tracks {
            var d = t.duration
            if d == nil, t.streamURL.isFileURL { d = await ShareCardAudio.duration(t.streamURL) }
            total += d ?? 0
            rows.append((t.title, d.map(cardClock) ?? ""))
        }
        let minutes = Int((total / 60).rounded())
        let kind = tracks.count <= 1 ? "Single" : (tracks.count <= 6 && total < 30 * 60 ? "EP" : "LP")
        let cover = await shareCardCover(album)
        let background: ShareCardBackground
        if let cover {
            let palette = await ShareCardPaletteStore.shared.palette(for: album, cover: cover)
            background = palette?.background(tiny: ShareCardPalette.blurSource(cover)) ?? .black
        } else {
            background = .black
        }
        return AlbumCardData(title: album.title, artist: album.artist, year: Self.cardYear(album.year),
                             kind: kind, tracks: rows, totalMinutes: minutes,
                             host: Self.bandcampHost(album.bandcampItemURL), cover: cover, background: background)
    }

    // MARK: Track

    func trackCardData(_ track: Track, album: Album?) async -> TrackCardData {
        var list: [Track] = []
        if let album {
            list = cachedTracks(for: album) ?? []
            if list.isEmpty { list = await resolveTracks(for: album) }
        }
        let index = track.trackIndex
            ?? list.firstIndex(where: { $0.title == track.title })
            ?? 0
        var duration = track.duration ?? (list.indices.contains(index) ? list[index].duration : nil)
        if duration == nil, track.streamURL.isFileURL { duration = await ShareCardAudio.duration(track.streamURL) }
        let format = track.streamURL.isFileURL
            ? await ShareCardAudio.format(track.streamURL)
            : "Streaming · Bandcamp"
        let host = Self.bandcampHost(track.previewSourceURL ?? album?.bandcampItemURL)
        var cover: CGImage?
        if let d = track.artworkData { cover = ArtworkCache.image(for: track.albumID ?? track.id, data: d)?.cgImage }
        if cover == nil, let album { cover = await shareCardCover(album) }
        if cover == nil, let url = track.artworkURL { cover = await Self.cardImage(url) }
        return TrackCardData(title: track.title, artist: track.artist, album: album?.title ?? "",
                             year: album.flatMap { Self.cardYear($0.year) },
                             number: index + 1, count: max(list.count, index + 1),
                             duration: duration ?? 0, format: format, host: host,
                             isLocalFile: host == nil, cover: cover)
    }

    // MARK: Artist

    func artistCardData(_ name: String) async -> ArtistCardData {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func matches(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key }
        var seen = Set<String>()
        let mine = albums.filter { matches($0.artist) && seen.insert($0.dedupeKey).inserted }
            .sorted {
                let y0 = Int($0.year) ?? 0, y1 = Int($1.year) ?? 0
                return y0 != y1 ? y0 > y1 : ($0.dateAdded ?? .distantPast) > ($1.dateAdded ?? .distantPast)
            }
        let plays = HistoryStore.load().reduce(0) { $0 + (($1.isRealListen && matches($1.artist)) ? 1 : 0) }
        let location = ArtistLocationStore.shared.location(forArtist: name)
        var tags: [String] = [], seenTags = Set<String>()
        for a in mine {
            for raw in (a.genre ?? "").components(separatedBy: CharacterSet(charactersIn: ",·/;|")) {
                let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !t.isEmpty, seenTags.insert(t.lowercased()).inserted,
                      !(location?.localizedCaseInsensitiveContains(t) ?? false) else { continue }
                tags.append(t)
            }
        }
        let itemURL = mine.lazy.compactMap(\.bandcampItemURL).first
        let host = Self.bandcampHost(itemURL)
        var photo: CGImage?
        if let host { photo = await ArtistPhotoStore.shared.photo(host: host) }
        var fallback: CGImage?
        if photo == nil, let newest = mine.first { fallback = await shareCardCover(newest) }
        return ArtistCardData(name: name, location: location, tags: Array(tags.prefix(3)),
                              releases: mine.map { (title: $0.title, year: Self.cardYear($0.year)) },
                              releaseCount: mine.count, plays: plays, host: host,
                              photo: photo, fallbackCover: fallback)
    }

    // MARK: Helpers

    /// The album's cover as pixels: embedded art, else the hi-res Bandcamp cover (1200 px), else
    /// the cover URL as stored.
    func shareCardCover(_ album: Album) async -> CGImage? {
        if let d = album.artworkData, let img = ArtworkCache.image(for: album.id, data: d)?.cgImage { return img }
        guard let url = album.artworkURL else { return nil }
        if let hi = Self.hiResCover(url), hi != url, let img = await Self.cardImage(hi) { return img }
        return await Self.cardImage(url)
    }

    static func cardImage(_ url: URL) async -> CGImage? {
        guard let data = await CoverStore.shared.data(for: url) else { return nil }
        return downsample(data, maxPixel: 1200)?.cgImage
    }

    /// Bandcamp's CDN serves sizes by suffix: `_10` is 1200 px.
    static func hiResCover(_ url: URL) -> URL? {
        guard url.host?.hasSuffix("bcbits.com") == true else { return nil }
        let s = url.absoluteString.replacingOccurrences(of: #"_\d+\.(jpg|png)$"#, with: "_10.jpg",
                                                         options: .regularExpression)
        return URL(string: s)
    }

    static func bandcampHost(_ itemURL: String?) -> String? {
        itemURL.flatMap { URL(string: $0)?.host }.flatMap { $0.isEmpty ? nil : $0 }
    }

    static func cardYear(_ y: String) -> String? {
        let t = y.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == "0" ? nil : t
    }

    /// Now Playing's "Share": the track card.
    @MainActor func shareNowPlaying(_ track: Track, album: Album, palette: Palette) {
        ShareCardPresenter.present(.track(track, album), state: self, palette: palette)
    }
}

// MARK: - Audio file facts

enum ShareCardAudio {
    static func duration(_ url: URL) async -> TimeInterval? {
        guard let d = try? await AVURLAsset(url: url).load(.duration), d.isNumeric else { return nil }
        let s = d.seconds
        return s > 0 ? s : nil
    }

    /// "MP3 · 192 kbps", "FLAC · 1,024 kbps": the codec and bitrate, read from the file.
    static func format(_ url: URL) async -> String {
        let ext = url.pathExtension.lowercased()
        let asset = AVURLAsset(url: url)
        var codec = ext.uppercased()
        var bitrate: Double = 0
        if let track = try? await asset.loadTracks(withMediaType: .audio).first {
            if let desc = (try? await track.load(.formatDescriptions))?.first {
                codec = name(CMFormatDescriptionGetMediaSubType(desc), ext: ext)
            }
            bitrate = Double((try? await track.load(.estimatedDataRate)) ?? 0)
        }
        if bitrate <= 0,
           let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           let secs = await duration(url) {
            bitrate = Double(bytes) * 8 / secs
        }
        guard bitrate > 0 else { return codec }
        let kbps = NumberFormatter.localizedString(from: NSNumber(value: Int((bitrate / 1000).rounded())), number: .decimal)
        return "\(codec) · \(kbps) kbps"
    }

    private static func name(_ fourCC: FourCharCode, ext: String) -> String {
        switch fourCC {
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
             kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD: return "AAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatOpus: return "Opus"
        case kAudioFormatLinearPCM: return (ext == "aif" || ext == "aiff") ? "AIFF" : "WAV"
        default: return ext.isEmpty ? "Audio" : ext.uppercased()
        }
    }
}

// MARK: - Caches

/// Each cover's backdrop facts (lightness + most vivid colour), computed once and kept on disk next
/// to the downloaded covers, keyed by the album and its artwork.
@MainActor final class ShareCardPaletteStore {
    static let shared = ShareCardPaletteStore()
    private var map: [String: ShareCardPalette]
    private static let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Covers/share-palettes.json")

    private init() {
        map = (try? JSONDecoder().decode([String: ShareCardPalette].self, from: Data(contentsOf: Self.file))) ?? [:]
    }

    private static func key(_ a: Album) -> String {
        let art = a.artworkData.map { "d\($0.count)" } ?? a.artworkURL?.absoluteString ?? "none"
        return "\(a.id.uuidString)|\(art)"
    }

    func palette(for album: Album, cover: CGImage) async -> ShareCardPalette? {
        let k = Self.key(album)
        if let hit = map[k] { return hit }
        let box = CGImageBox(cover)
        let p = await Task.detached(priority: .userInitiated) { ShareCardPalette(cover: box.image) }.value
        guard let p else { return nil }
        map[k] = p
        if let data = try? JSONEncoder().encode(map) {
            let file = Self.file
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
        return p
    }
}

/// Artist photos: the Bandcamp "bio pic" from `<artist>.bandcamp.com/music`, kept on disk per artist
/// (Caches/ArtistPhotos). Looked up again after a month; a page with no photo is remembered too.
actor ArtistPhotoStore {
    static let shared = ArtistPhotoStore()
    private static let refresh: TimeInterval = 30 * 24 * 3600
    private static let dir: URL = {
        let d = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ArtistPhotos", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func photo(host: String) async -> CGImage? {
        let safe = host.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }
        let jpg = Self.dir.appendingPathComponent(safe + ".jpg")
        let none = Self.dir.appendingPathComponent(safe + ".none")
        let fm = FileManager.default
        func fresh(_ u: URL) -> Bool {
            guard let d = (try? fm.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date else { return false }
            return Date().timeIntervalSince(d) < Self.refresh
        }
        if fresh(none) { return nil }
        if fresh(jpg), let d = try? Data(contentsOf: jpg) { return downsample(d, maxPixel: 1200)?.cgImage }

        let found = await BandcampClient.artistPhoto(host: host)
        if let url = found.url,
           let (data, resp) = try? await URLSession.shared.data(from: url),
           (resp as? HTTPURLResponse)?.statusCode == 200, let img = downsample(data, maxPixel: 1200)?.cgImage {
            try? data.write(to: jpg, options: .atomic)
            try? fm.removeItem(at: none)
            return img
        }
        // No photo now (or offline): keep any older copy; remember a miss only when the page loaded.
        if let d = try? Data(contentsOf: jpg) { return downsample(d, maxPixel: 1200)?.cgImage }
        if found.reached { fm.createFile(atPath: none.path, contents: nil) }
        return nil
    }
}
#endif
