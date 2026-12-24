import AppKit
import SwiftUI
import CabinCore

// MARK: - Set card backgrounds (Edit Cover › Background)
//
// The presets live in CabinCore (`SetBackdrop`), so the Mac and the iPhone draw the same skies and a
// set's choice (`Playlist.setBackground`, Liked Albums: `cabin.likedAlbumsBackground`) carries over.

extension SetBackdrop.RGB {
    var swiftUI: Color { Color(.sRGB, red: r, green: g, blue: b, opacity: 1) }
    init(color: Color) {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .gray
        self.init(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent))
    }
}

extension SetBackdrop {
    /// The records' spine colours, for Auto. The Mac's `SleeveTone` is nil until a cover decodes,
    /// so this waits a little (up to ~3 s) for the pile's covers to come in.
    @MainActor static func tones(of albums: [Album]) async -> [RGB] {
        var found: [UUID: RGB] = [:]
        for _ in 0..<20 {
            for a in albums where found[a.id] == nil {
                if let t = SleeveTone.top(of: a) { found[a.id] = RGB(color: t.color) }
            }
            if found.count == albums.count || Task.isCancelled { break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return albums.compactMap { found[$0.id] }
    }
}

/// Draws a `SetBackdrop`: the sky from the top of the card down to `horizon` (a share of the height,
/// where the pile starts), the ground below it, its lights, and a light film grain. Auto blends the
/// set's own spine colours (`tones`).
struct SetBackdropView: View {
    let backdrop: SetBackdrop
    let horizon: CGFloat
    var tones: [SetBackdrop.RGB] = []

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let hz = min(1, max(0.08, horizon))
            ZStack(alignment: .topLeading) {
                if backdrop == .auto {
                    autoSky(w: w, h: h)
                } else {
                    LinearGradient(stops: backdrop.sky.map { .init(color: $0.color.swiftUI, location: $0.at * hz) }
                                   + [.init(color: backdrop.ground.swiftUI, location: min(1, hz + 0.001))],
                                   startPoint: .top, endPoint: .bottom)
                }
                ForEach(Array(backdrop.glows.enumerated()), id: \.offset) { _, light in
                    EllipticalGradient(colors: [light.color.swiftUI.opacity(light.opacity), .clear])
                        .frame(width: w * light.width, height: h * light.height)
                        .position(x: w * light.x, y: h * (hz - light.dy))
                }
                FilmGrain().opacity(backdrop.grain).blendMode(.overlay)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Three soft lights in the set's most colourful spine tones, over a dark base.
    private func autoSky(w: CGFloat, h: CGFloat) -> some View {
        let c = SetBackdrop.autoPalette(tones).map(\.swiftUI)
        return ZStack {
            LinearGradient(colors: [SetBackdrop.RGB(26, 26, 32).swiftUI, backdrop.ground.swiftUI],
                           startPoint: .top, endPoint: .bottom)
            EllipticalGradient(colors: [c[0], .clear]).frame(width: w * 1.6, height: h * 1.3).position(x: w * 0.12, y: h * 0.08)
            EllipticalGradient(colors: [c[1], .clear]).frame(width: w * 1.4, height: h * 1.2).position(x: w * 0.95, y: h * 0.32)
            EllipticalGradient(colors: [c[2], .clear]).frame(width: w * 1.6, height: h * 1.0).position(x: w * 0.5, y: h * 0.88)
        }
    }
}

/// A light, static film grain (one tiled noise texture, made once).
struct FilmGrain: View {
    nonisolated(unsafe) private static let tile: CGImage? = {
        let n = 128
        var px = [UInt8](repeating: 0, count: n * n * 4)
        for i in 0..<(n * n) {
            let v = UInt8.random(in: 0...255)
            px[i * 4] = v; px[i * 4 + 1] = v; px[i * 4 + 2] = v; px[i * 4 + 3] = 255
        }
        return px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                      space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }()

    var body: some View {
        if let t = Self.tile {
            Image(decorative: t, scale: 2).resizable(resizingMode: .tile)
        }
    }
}

// MARK: - Edit Cover sheet

/// Edit Cover for a set, the macOS 26 way: a live preview of the card on top, then a grouped form
/// with the Background swatches (Dusk by default) and the photo row, Done as a large prominent
/// glass capsule.
/// Picking a background saves it at once. Choose Photo… runs the Mac's own flow (open panel, then
/// the square crop sheet); a photo replaces the spines, as before.
struct SetCoverSheet: View {
    let playlistID: UUID
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var tones: [SetBackdrop.RGB] = []
    @State private var crop: CropImage?
    /// The sheet's height, set from the window's on appear so it always fits.
    @State private var height: CGFloat = 610
    /// An image is being dragged over the photo well.
    @State private var dropTargeted = false

    private struct CropImage: Identifiable { let id = UUID(); let image: NSImage }

    private var playlist: Playlist? {
        playlistID == AppState.likedAlbumsID ? state.likedAlbumsSet : state.playlists.first { $0.id == playlistID }
    }

    var body: some View {
        VStack(spacing: 0) {
            Text("Edit Cover")
                .font(.headline)
                .padding(.top, 18)

            if let pl = playlist {
                // The live preview sits above the form, not in it, so it never scrolls or crops.
                preview(pl)
                    .padding(.top, 14)
                    .padding(.bottom, 4)

                Form {
                    Section {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: SetBackdrop.allCases.count),
                                  spacing: 10) {
                            ForEach(SetBackdrop.allCases) { swatch($0, pl) }
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text("Background")
                    } footer: {
                        Text(pl.coverImageData != nil ? "Your photo shows instead. Remove it to use a background."
                                                      : "Auto mixes the colours of the set’s own records.")
                            .foregroundStyle(.secondary)
                    }
                    if pl.id != AppState.likedAlbumsID {
                        Section("Photo") { photoRow(pl) }
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .defaultScrollAnchor(.top)
            }

            HStack {
                Spacer()
                Button { dismiss() } label: { Text("Done").frame(minWidth: 56) }
                    .modifier(SheetButton(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .frame(width: 520, height: height)
        .onAppear {
            let window = NSApp.mainWindow?.frame.height ?? 800
            height = min(Self.idealHeight(liked: playlistID == AppState.likedAlbumsID), max(440, window - 80))
        }
        // Native control shapes and materials, in Cabin's monochrome (never system blue).
        .tint(p.text)
        .task(id: playlist?.albumRefs.prefix(13).map(\.id) ?? []) {
            guard let pl = playlist else { return }
            tones = await SetBackdrop.tones(of: pl.albumRefs.prefix(13).map(album))
        }
        .sheet(item: $crop) { req in
            ProfileCropSheet(image: req.image, square: true, title: "Crop cover",
                             onCancel: { crop = nil },
                             onCrop: { data in
                state.setPlaylistCover(playlistID, data: data)
                crop = nil
            })
            .environment(\.palette, p)
        }
    }

    /// Tall enough for everything without scrolling (title, preview, backgrounds, photo, Done).
    private static func idealHeight(liked: Bool) -> CGFloat { liked ? 500 : 610 }

    /// The photo row as in System Settings / Contacts on macOS 26: a small square photo well (the
    /// photo, or a dashed placeholder you can drop an image file on), a caption, and Liquid Glass
    /// capsules — Choose… always, Remove only when there's a photo.
    private func photoRow(_ pl: Playlist) -> some View {
        let has = pl.coverImageData != nil
        return HStack(spacing: 12) {
            Button { choosePhoto() } label: { photoWell(pl) }
                .buttonStyle(.plain)
                .help("Choose a photo, or drop an image here")
                .accessibilityLabel(has ? "Set photo" : "Add a photo")
                .dropDestination(for: URL.self) { urls, _ in
                    guard let url = urls.first, let img = NSImage(contentsOf: url) else { return false }
                    crop = CropImage(image: img)
                    return true
                } isTargeted: { dropTargeted = $0 }

            VStack(alignment: .leading, spacing: 2) {
                Text(has ? "Custom photo" : "No photo")
                Text(has ? "It replaces the spines on the card." : "Drop an image here or choose one.")
                    .font(.uiCaption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if has {
                Button("Remove", role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.25)) { state.setPlaylistCover(pl.id, data: nil) }
                }
                .modifier(GlassCapsule())
            }
            Button("Choose…") { choosePhoto() }
                .modifier(GlassCapsule())
        }
        .padding(.vertical, 2)
        .animation(.easeInOut(duration: 0.2), value: has)
    }

    private func photoWell(_ pl: Playlist) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return ZStack {
            if let data = pl.coverImageData, let img = NSImage(data: data) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                shape.fill(p.text.opacity(dropTargeted ? 0.14 : 0.05))
                shape.strokeBorder(p.text.opacity(dropTargeted ? 0.7 : 0.28),
                                   style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                Image(systemName: "photo.badge.plus")
                    .font(.system(size: 17))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(shape)
        .overlay(shape.strokeBorder(p.text.opacity(dropTargeted ? 0.7 : 0), lineWidth: 2))
        .contentShape(shape)
    }

    private func choosePhoto() { pickImageFile { crop = CropImage(image: $0) } }

    private func preview(_ pl: Playlist) -> some View {
        let side: CGFloat = 150
        let spine = StackDeck.boardShare * side
        let backdrop = state.setBackdrop(of: pl)
        return Group {
            if let custom = pl.coverImageData {
                PlaylistMosaic(tracks: [], side: side, custom: custom)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
            } else {
                SetSpineCard(name: pl.name,
                             albums: pl.albumRefs.prefix(SetSpineCard.lines(side: side, spine: spine)).map(album),
                             count: pl.albumRefs.count,
                             liked: pl.id == AppState.likedAlbumsID,
                             backdrop: backdrop,
                             side: side, spine: spine)
            }
        }
        .shadow(color: .black.opacity(0.3), radius: 12, y: 6)
        .animation(.easeInOut(duration: 0.25), value: backdrop)
    }

    private func swatch(_ b: SetBackdrop, _ pl: Playlist) -> some View {
        let on = state.setBackdrop(of: pl) == b
        return Button {
            state.setSetBackdrop(pl.id, b)
        } label: {
            VStack(spacing: 6) {
                SetBackdropView(backdrop: b, horizon: 0.78, tones: tones)
                    .frame(width: 40, height: 40)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(.white.opacity(0.14), lineWidth: 1))
                    .padding(3)
                    .overlay(Circle().strokeBorder(p.text, lineWidth: 2).opacity(on ? 1 : 0))
                Text(b.name)
                    .font(.uiCaption.weight(on ? .semibold : .regular))
                    .foregroundStyle(on ? p.text : p.muted)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(b.name)
        .accessibilityLabel(b.name)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// A set's record as a library album (the live one, or rebuilt from what the set stored).
    private func album(_ ref: SetAlbum) -> Album {
        if let live = state.album(id: ref.id) { return live }
        var a = Album(title: ref.title, artist: ref.artist, year: "", format: "", lossless: false, g0: ref.g0, g1: ref.g1)
        a.id = ref.id
        a.artworkURL = ref.artworkURL
        a.artworkData = ref.artworkData
        return a
    }
}

/// A small Liquid Glass capsule push button (macOS 26), clear glass with the system label colour;
/// a bordered capsule on older systems.
private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glass).buttonBorderShape(.capsule).tint(nil)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }
}
