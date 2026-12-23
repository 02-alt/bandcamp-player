import SwiftUI

#if os(iOS)
/// Now Playing is the First Listen screen, following whatever plays (the Mac redesign's only
/// Now Playing). Kept as a name so every presenter (root, map, recap) stays unchanged.
struct NowPlayingView: View {
    var body: some View { FirstListenView() }
}
#endif

/// Now Playing's one effects surface, opened from the effects icon under the cover (or the cover's
/// touch-and-hold menu): a calm card per effect on a Liquid Glass sheet. Each card has its switch
/// in the header, presets or rooms as pills, and ruler sliders for the amounts. The last row holds
/// Compare (hold to hear the song dry) and Mix. Every control acts live.
struct EffectsSheet: View {
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var state: AppState
    /// The sheet's detent, so the Equalizer page can open the sheet to full height.
    var detent: Binding<PresentationDetent>? = nil
    @State private var cellularAsk = false
    /// The Equalizer page is pushed. QA hook: YOIN_FX_EQ=1 opens it with the sheet.
    @State private var eqOpen = ProcessInfo.processInfo.environment["YOIN_FX_EQ"] != nil
    /// The playing song is a local file: pitch + reverb (the varispeed engine) can run on it.
    private var fileBacked: Bool { player.current?.streamURL.isFileURL ?? true }
    private var fxAlbum: Album? { state.album(id: player.current?.albumID) }
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    private var roomActive: Bool { player.roomEnabled && !Room.preset(named: player.roomPresetName).isNeutral }
    private var anythingOn: Bool { player.djMode || roomActive || player.vinylCrackle }

    /// The Mac's speed presets (SettingsView's pill row).
    private let speedPresets: [(name: String, value: Double)] = [
        ("Slowed", 0.80), ("Screwed", 0.75), ("Normal", 1.0), ("Fast", 1.25)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: Space.s3) {
                    // Holding Compare dims the cards: the settings are only set aside, not changed.
                    Group {
                        slowedCard
                        roomCard
                        crackleCard
                        eqRow
                    }
                    .opacity(player.fxBypass ? 0.45 : 1)
                    .animation(.easeOut(duration: 0.12), value: player.fxBypass)
                    bypassCard
                    Text("Speed, Room and Vinyl Crackle work on streams; pitch and reverb need the album on this iPhone. Mix sets how much reverb, room and crackle you hear.")
                        .font(.footnote).foregroundStyle(p.muted2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Space.s2)
                }
                .padding(.horizontal, Space.s4)
                .padding(.bottom, Space.s5)
            }
            .scrollIndicators(.hidden)
            .navigationDestination(isPresented: $eqOpen) {
                EQRingPage(detent: detent, close: { dismiss() })
            }
            .navigationTitle("Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") { resetAll() }
                        .disabled(!anythingOn)
                        .accessibilityHint("Turns every effect off")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark", role: .confirm) { dismiss() }
                }
            }
        }
        .tint(p.accent)
        .onDisappear { player.fxBypass = false }
    }

    // MARK: Cards

    private var slowedCard: some View {
        FXCard {
            FXHeader(title: "Slowed + Reverb", isOn: Binding(get: { player.djMode }, set: { setSlowed($0) }))
            FXPills(items: speedPresets.map(\.name),
                    selected: player.djMode ? speedPresets.firstIndex { abs($0.value - player.speed) < 0.005 } : nil) { i in
                if !player.djMode {
                    player.djMode = true
                    if player.reverbMix == 0 { player.reverbMix = 40 }
                }
                player.speed = speedPresets[i].value
            }
            FXDivider()
            Group {
                RulerSlider(title: "Speed", value: $player.speed, range: 0.5...1.5, detent: 1, ticks: 21,
                            majorEvery: 5, accessibilityStep: 0.05,
                            readout: { String(format: "%.2f×", $0) },
                            spoken: { String(format: "%.2f times", $0) })
            }
            .disabled(!player.djMode)
            // Outside the Slowed switch's dimming: you can fetch the album before turning it on.
            if !fileBacked {
                FXDivider()
                needsAlbumRow
            }
            Group {
                FXDivider()
                RulerSlider(title: "Pitch", value: $player.pitch, range: -12...12, step: 1, detent: 0, ticks: 25,
                            majorEvery: 6, accessibilityStep: 1,
                            readout: { $0 == 0 ? "0 st" : String(format: "%+.0f st", $0) },
                            spoken: { $0 == 0 ? "No shift" : String(format: "%+.0f semitones", $0) })
                    .disabled(!fileBacked)
                FXDivider()
                RulerSlider(title: "Reverb", value: $player.reverbMix, range: 0...100, step: 1, detent: 0, ticks: 21,
                            majorEvery: 5, accessibilityStep: 5,
                            readout: { String(format: "%.0f %%", $0) },
                            spoken: { String(format: "%.0f percent", $0) })
                    .disabled(!fileBacked)
            }
            .disabled(!player.djMode)
        }
    }

    private var roomCard: some View {
        FXCard {
            FXHeader(title: "Room", isOn: Binding(get: { roomActive }, set: { on in
                if on, Room.preset(named: player.roomPresetName).isNeutral,
                   let first = Room.presets.first { player.roomPresetName = first.name }
                player.roomEnabled = on
                Haptics.selection()
            }))
            FXPills(items: Room.presets.map(\.name),
                    selected: roomActive ? Room.presets.firstIndex { $0.name == player.roomPresetName } : nil) { i in
                player.roomPresetName = Room.presets[i].name
                player.roomEnabled = true
            }
            FXDivider()
            RulerSlider(title: "Amount", value: $player.roomAmount, range: 0...1, detent: 0, ticks: 21,
                        majorEvery: 5, accessibilityStep: 0.05,
                        readout: { "\(Int(($0 * 100).rounded())) %" },
                        spoken: { "\(Int(($0 * 100).rounded())) percent" })
                .disabled(!roomActive)
        }
    }

    private var crackleCard: some View {
        FXCard {
            FXHeader(title: "Vinyl Crackle", isOn: Binding(get: { player.vinylCrackle }, set: {
                player.vinylCrackle = $0
                Haptics.selection()
            }))
            FXDivider()
            RulerSlider(title: "Level", value: $player.crackleLevel, range: 0...1, detent: 0, ticks: 21,
                        majorEvery: 5, accessibilityStep: 0.05,
                        readout: { "\(Int(($0 * 100).rounded())) %" },
                        spoken: { "\(Int(($0 * 100).rounded())) percent" })
                .disabled(!player.vinylCrackle)
        }
    }

    /// "Equalizer · <preset> ›": opens the Groove ring.
    private var eqRow: some View {
        FXCard {
            Button { eqOpen = true } label: {
                HStack(spacing: Space.s2) {
                    Text("Equalizer").font(.headline).foregroundStyle(p.text)
                    Spacer(minLength: Space.s2)
                    Text(player.eqEnabled ? EQRingPage.label(player.eqActivePreset, genre: fxAlbum?.genre) : "Off")
                        .font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                }
                .padding(.horizontal, Space.s4)
                .frame(minHeight: 52)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the Groove ring")
        }
    }

    /// Compare + Mix: hold Compare to hear the song as it is; Mix scales the wet effects together.
    private var bypassCard: some View {
        FXCard {
            HStack(spacing: 0) {
                CompareButton(active: player.fxBypass) { player.fxBypass = $0 }
                    .padding(.leading, Space.s4)
                RulerSlider(title: "Mix", showsLabel: false, value: $player.fxMix, range: 0...1, detent: 0,
                            ticks: 21, majorEvery: 5, accessibilityStep: 0.05,
                            readout: { "\(Int(($0 * 100).rounded())) %" },
                            spoken: { "\(Int(($0 * 100).rounded())) percent" })
                    .padding(.leading, -Space.s1)
            }
            .disabled(!anythingOn)
        }
    }

    // MARK: Pitch + reverb need the album

    /// The one row that says why Pitch and Reverb are off on a stream, and fixes it: download the
    /// album (real byte progress), then playback moves onto the file and they come on.
    @ViewBuilder private var needsAlbumRow: some View {
        let album = fxAlbum
        // QA hook: YOIN_FX_ROW=notowned|offline|downloading|failed|cellular forces a state (screenshots).
        let qa = ProcessInfo.processInfo.environment["YOIN_FX_ROW"]
        let owned = qa == "notowned" ? false : album.map { state.ownsAlbum($0) && player.current?.isPreview != true } ?? false
        let dl: AppState.DownloadState? = qa == "downloading" ? .downloading : qa == "failed" ? .failed("qa")
            : album.flatMap { state.downloads[$0.id] }
        let online = qa == "offline" ? false : state.isOnline
        Group {
            if !owned {
                fxNote("Pitch and reverb work on albums you own.", icon: "lock")
            } else if let album, dl == .downloading {
                let prog = qa == "downloading"
                    ? AppState.DownloadProgress(received: 173_000_000, total: 412_000_000) : state.downloadProgress[album.id]
                let got = prog?.received ?? 0, total = prog?.total ?? 0
                // Preparing (fetching the download link) → bytes (percent when the size is known,
                // MB with a moving bar when it isn't) → finishing (unpacking the files).
                let phase = got == 0 ? "Preparing…" : (total > 0 && got >= total ? "Finishing…" : "Downloading…")
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack {
                        Text(phase).font(.subheadline.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            .contentTransition(.opacity)
                        Spacer()
                        if got > 0 {
                            Text(total > 0 ? "\(Int(min(1, Double(got) / Double(total)) * 100)) % · \(Self.mb(got)) of \(Self.mb(total))"
                                           : Self.mb(got))
                                .font(.footnote.monospacedDigit()).foregroundStyle(p.muted)
                                .contentTransition(.numericText())
                        }
                    }
                    if got > 0, total > 0, got < total {
                        ProgressView(value: min(1, Double(got) / Double(total)))
                            .tint(p.text)
                            .animation(.linear(duration: 0.2), value: got)
                    } else {
                        IndeterminateBar()
                    }
                }
                .padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
                .accessibilityElement(children: .combine)
            } else if !online {
                fxNote("You're offline. Download when you're back online.", icon: "wifi.slash")
            } else if let album, album.canDownload || qa != nil {
                let failed: Bool = { if case .failed = dl { return true }; return false }()
                HStack(spacing: Space.s3) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(failed ? "Couldn't download" : "Pitch and reverb need the album")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(p.text)
                        if !failed, let bytes = state.downloadSizes[album.id] {
                            Text(Self.mb(bytes)).font(.footnote).foregroundStyle(p.muted)
                        }
                    }
                    Spacer(minLength: Space.s2)
                    Button(failed ? "Retry" : "Download") { startDownload(album) }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
                .task(id: album.id) {
                    await state.fetchDownloadSize(album)
                    if qa == "cellular" { try? await Task.sleep(for: .seconds(1)); cellularAsk = true }
                    // QA hook: YOIN_FX_DOWNLOAD=1 presses Download once (the real flow, no forcing).
                    if ProcessInfo.processInfo.environment["YOIN_FX_DOWNLOAD"] != nil, !Self.qaDownloadPressed {
                        Self.qaDownloadPressed = true
                        try? await Task.sleep(for: .seconds(1.5))
                        startDownload(album)
                    }
                }
                .confirmationDialog(cellularTitle(album), isPresented: $cellularAsk, titleVisibility: .visible) {
                    Button("Download") { state.download(album) }
                    Button("Cancel", role: .cancel) {}
                }
            } else if album?.isDownloaded == true {
                fxNote("Album downloaded. Pitch and reverb start with the next song.", icon: "checkmark.circle")
            } else {
                fxNote("Pitch and reverb work on downloaded albums.", icon: "arrow.down.circle")
            }
        }
        .animation(.easeOut(duration: 0.2), value: dl)
    }

    private func fxNote(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(.footnote).foregroundStyle(p.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.s4).padding(.vertical, Space.s3)
    }

    private func startDownload(_ album: Album) {
        if state.isCellular { cellularAsk = true } else { state.download(album) }
    }

    private func cellularTitle(_ album: Album) -> String {
        if let bytes = state.downloadSizes[album.id] { return "Download \(Self.mb(bytes)) on cellular?" }
        return "Download this album on cellular?"
    }

    nonisolated(unsafe) private static var qaDownloadPressed = false

    static func mb(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: Actions

    /// On from dry lands on the classic Slowed + Reverb (0.80×, 40 % reverb), like the Mac's
    /// preset; a reverb you dialled in before is kept. Off puts the speed back to 1×.
    private func setSlowed(_ on: Bool) {
        guard on != player.djMode else { return }
        player.djMode = on
        if on {
            if player.speed == 1 { player.speed = 0.80 }
            if player.reverbMix == 0 { player.reverbMix = 40 }
        }
        Haptics.selection()
    }

    private func resetAll() {
        player.djMode = false
        player.pitch = 0
        player.reverbMix = 0
        player.roomEnabled = false
        player.vinylCrackle = false
        player.fxMix = 1
        Haptics.selection()
    }
}

// MARK: - Effects sheet pieces

/// A thin bar with a segment sliding back and forth: work is happening, amount unknown.
private struct IndeterminateBar: View {
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var moving = false
    var body: some View {
        GeometryReader { g in
            Capsule().fill(p.text.opacity(0.15))
                .overlay(alignment: .leading) {
                    Capsule().fill(p.text)
                        .frame(width: g.size.width * 0.3)
                        .offset(x: reduceMotion ? g.size.width * 0.35 : (moving ? g.size.width * 0.7 : 0))
                        .opacity(reduceMotion ? (moving ? 1 : 0.35) : 1)
                }
                .clipShape(Capsule())
        }
        .frame(height: 4)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { moving = true }
        }
        .accessibilityLabel("In progress")
    }
}

/// A calm rounded card (Cabin's card surface: white on the light wall, a faint glass tint in dark).
private struct FXCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.bottom, Space.s1)
            .cardSurface(22)
    }
}

/// The card's title with its on/off switch.
private struct FXHeader: View {
    let title: String
    @Binding var isOn: Bool
    @Environment(\.palette) private var p
    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).font(.headline).foregroundStyle(p.text)
        }
        // Monochrome like the rest of Cabin; in dark a mid grey so the white knob still reads.
        .tint(p.scheme == .dark ? Color(white: 0.58) : p.accent)
        .padding(.horizontal, Space.s4)
        .frame(minHeight: 52)
    }
}

private struct FXDivider: View {
    @Environment(\.palette) private var p
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(p.text.opacity(0.08)).frame(height: 1 / scale).padding(.leading, Space.s4)
    }
}

/// Segmented pills inside a card row: one (or none) lit. Tapping one commits it with a tick.
private struct FXPills: View {
    let items: [String]
    let selected: Int?
    let pick: (Int) -> Void
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: 2) {
            ForEach(items.indices, id: \.self) { i in
                let on = i == selected
                Button {
                    pick(i)
                    Haptics.selection()
                } label: {
                    Text(items[i])
                        .font(.subheadline.weight(on ? .semibold : .medium))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(on ? p.text : p.muted)
                        .padding(.horizontal, Space.s1)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background {
                            if on {
                                Capsule().fill(p.scheme == .dark ? Color.white.opacity(0.16) : .white)
                                    .shadow(color: .black.opacity(p.scheme == .dark ? 0 : 0.1), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(p.text.opacity(p.scheme == .dark ? 0.05 : 0.05)))
        .padding(.horizontal, Space.s3)
        .padding(.bottom, Space.s3)
        .animation(.easeOut(duration: 0.15), value: selected)
    }
}

/// Hold to hear the song without effects; let go and they're back. VoiceOver toggles it instead.
private struct CompareButton: View {
    let active: Bool
    let set: (Bool) -> Void
    @Environment(\.palette) private var p
    var body: some View {
        Text("COMPARE")
            .font(.caption.weight(.semibold).monospaced()).kerning(0.6)
            .foregroundStyle(active ? p.accentInk : p.muted)
            .padding(.horizontal, Space.s3)
            .frame(minHeight: 32)
            .background(Capsule().fill(active ? p.accent : p.text.opacity(0.08)))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: .infinity, maximumDistance: 40) {
            } onPressingChanged: { down in
                if down { Haptics.threshold() }
                set(down)
            }
            .animation(.easeOut(duration: 0.12), value: active)
            .accessibilityElement()
            .accessibilityLabel("Compare")
            .accessibilityValue(active ? "On, effects off" : "Off")
            .accessibilityHint("Hear the song without effects. Hold, or double-tap to toggle.")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { set(!active) }
    }
}

/// The tick-mark ruler slider: label on the left, a ruler with a long detent tick (1×, 0 st, 0 %),
/// the ticks between the detent and the value lit, a solid thumb, and a monospaced readout.
/// Drag sideways anywhere on the ruler to move it (relative, for fine control); tap to jump.
/// Ticks under the finger on the detent. VoiceOver: adjustable, swipe up/down by `accessibilityStep`.
private struct RulerSlider: View {
    let title: String
    /// Off when something else names the row (the Compare button beside Mix); VoiceOver still reads it.
    var showsLabel = true
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    let detent: Double
    var ticks: Int = 21
    var majorEvery: Int = 5
    let accessibilityStep: Double
    let readout: (Double) -> String
    let spoken: (Double) -> String

    @Environment(\.palette) private var p
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var labelWidth: CGFloat = 62
    @ScaledMetric(relativeTo: .subheadline) private var readoutWidth: CGFloat = 60
    @State private var rulerWidth: CGFloat = 1
    @State private var dragStart: Double?

    private var span: Double { range.upperBound - range.lowerBound }
    private func fraction(_ v: Double) -> Double { (min(range.upperBound, max(range.lowerBound, v)) - range.lowerBound) / span }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                // Big type: the label and value get their own line, the ruler the full width.
                VStack(alignment: .leading, spacing: Space.s1) {
                    HStack { if showsLabel { label }; Spacer(); value(readout) }
                    ruler
                }
                .padding(.vertical, Space.s2)
            } else {
                HStack(spacing: Space.s3) {
                    if showsLabel { label.frame(width: labelWidth, alignment: .leading) }
                    ruler
                    value(readout).frame(minWidth: readoutWidth, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, Space.s4)
        .frame(minHeight: 52)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(spoken(value))
        .accessibilityAdjustableAction { dir in
            guard isEnabled else { return }
            switch dir {
            case .increment: set(value + accessibilityStep)
            case .decrement: set(value - accessibilityStep)
            @unknown default: break
            }
        }
    }

    private var label: some View {
        Text(title).font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
    }

    private func value(_ f: (Double) -> String) -> some View {
        Text(f(value)).font(.subheadline.weight(.medium).monospaced()).foregroundStyle(p.text)
            .lineLimit(1)
            .contentTransition(.numericText(value: value))
    }

    private var ruler: some View {
        let f = fraction(value), d = fraction(detent)
        return Canvas { ctx, size in
            let mid = size.height / 2
            let lo = min(f, d), hi = max(f, d)
            for i in 0..<ticks {
                let t = Double(i) / Double(ticks - 1)
                let x = (size.width - 2) * t + 1
                let isDetent = abs(t - d) < 0.0001
                let major = i % majorEvery == 0
                let lit = t >= lo - 0.0001 && t <= hi + 0.0001
                let h: CGFloat = isDetent ? 20 : (major ? 14 : 9)
                let alpha = isDetent ? 0.75 : lit ? 0.62 : (major ? 0.3 : 0.17)
                let r = CGRect(x: x - 0.75, y: mid - h / 2, width: 1.5, height: h)
                ctx.fill(Path(roundedRect: r, cornerRadius: 0.75), with: .color(p.text.opacity(alpha)))
            }
        }
        .overlay(alignment: .leading) {
            Capsule().fill(p.text)
                .frame(width: 3.5, height: dragStart == nil ? 26 : 30)
                .shadow(color: .black.opacity(p.scheme == .dark ? 0.5 : 0.18), radius: 3)
                .offset(x: (rulerWidth - 2) * f + 1 - 1.75)
                .animation(.easeOut(duration: 0.12), value: dragStart == nil)
        }
        .frame(height: 44)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { rulerWidth = max(1, $0) }
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { e in
            set(range.lowerBound + Double(e.location.x / rulerWidth) * span, magnet: true)
        })
        .gesture(HorizontalPan { phase, dx in
            switch phase {
            case .began: dragStart = value
            case .changed:
                if let s = dragStart { set(s + Double(dx / rulerWidth) * span, magnet: true) }
            case .ended: dragStart = nil
            }
        })
    }

    /// Clamp, snap to the step, and pull onto the detent when within 2 % of it (with a tick).
    private func set(_ raw: Double, magnet: Bool = false) {
        var v = min(range.upperBound, max(range.lowerBound, raw))
        if let step { v = (v / step).rounded() * step }
        if magnet, abs(v - detent) < span * 0.02 { v = detent }
        guard v != value else { return }
        if v == detent || v == range.lowerBound || v == range.upperBound { Haptics.selection() }
        value = v
    }
}

/// A pan that only starts when the drag is more horizontal than vertical, so the sheet still
/// scrolls (and pulls down to close) when a vertical drag starts on a ruler. Reports the horizontal
/// translation.
private struct HorizontalPan: UIGestureRecognizerRepresentable {
    enum Phase { case began, changed, ended }
    var onChange: (Phase, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let g = UIPanGestureRecognizer()
        g.delegate = context.coordinator
        g.maximumNumberOfTouches = 1
        return g
    }

    func handleUIGestureRecognizerAction(_ g: UIPanGestureRecognizer, context: Context) {
        let dx = g.translation(in: g.view).x
        switch g.state {
        case .began: onChange(.began, 0)
        case .changed: onChange(.changed, dx)
        case .ended, .cancelled, .failed: onChange(.ended, dx)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return true }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y)
        }
    }
}

#if os(iOS)
import AVKit
/// Native AirPlay route picker (speaker/AirPods/etc.), drawn as the app's plain glyph so it
/// can sit inside a `circleButton`-styled chrome like the other Now Playing header actions.
struct AirPlayRoutePicker: UIViewRepresentable {
    var tint: UIColor
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        v.tintColor = tint
        v.activeTintColor = tint
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) { v.tintColor = tint; v.activeTintColor = tint }
}
#endif

/// The left "column" of the desktop Now Playing, adapted to a single swipeable panel:
/// an ARTIST / ALBUM / CREDITS segmented switcher over a Wikipedia bio, the album's
/// tracklist (tap to jump), and the current song's Genius credits. Used by First Listen.
struct NowPlayingInfoPanel: View {
    let album: Album
    let title: String
    let artist: String
    /// Put the Artist / Album / Credits switcher at the bottom as a native segmented control —
    /// within thumb reach when the panel is a tall bottom sheet.
    var tabsAtBottom = false

    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    enum Tab: String, CaseIterable { case artist = "Artist", album = "Album", credits = "Credits" }
    @State private var tab: Tab = ProcessInfo.processInfo.environment["YOIN_NP_PERSON"] != nil ? .credits : .artist
    @Namespace private var segNS

    @State private var bio: ArtistBio?
    @State private var bioLoading = false
    @State private var bioKey = ""

    @State private var credits: [GeniusCredit]?
    @State private var creditsLoading = false
    /// A credited person's page, opened from the Credits tab.
    @State private var personSheet: CreditPersonRoute?
    @State private var creditsKey = ""

    @State private var about: String?
    @State private var aboutSource: String?   // "Bandcamp", "Wikipedia", "Genius" …
    @State private var aboutLoading = false
    @State private var aboutKey = ""

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            if !tabsAtBottom { segments }
            ScrollView {
                VStack(alignment: .leading, spacing: Space.s3) {
                    switch tab {
                    case .artist: artistBody
                    case .album: albumBody
                    case .credits: creditsBody
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, Space.s4)
            }
            .scrollIndicators(.hidden)
            if tabsAtBottom {
                Picker("Section", selection: $tab.animation(Motion.glide)) {
                    ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .padding(.bottom, Space.s3)
            }
        }
        .task(id: "\(artist)|\(title)|\(tab.rawValue)") { await loadForTab() }
        #if os(iOS)
        // A credited person's page over Now Playing — its own NavigationStack so Worked With
        // pushes further; opening an album/artist closes this sheet and Now Playing first.
        .sheet(item: $personSheet) { route in
            NavigationStack {
                CreditProfileView(key: route.key)
                    .creditDestinations()
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) { Button(role: .close) { personSheet = nil } }
                    }
            }
            .environment(\.palette, p)
            .environment(\.creditLeave) { action in
                personSheet = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    player.expanded = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { action() }
                }
            }
        }
        #endif
    }

    // MARK: Segmented switcher

    private var segments: some View {
        HStack(spacing: 3) {
            ForEach(Tab.allCases, id: \.self) { t in
                let on = tab == t
                Button { withAnimation(Motion.glide) { tab = t } } label: {
                    Text(t.rawValue.uppercased()).font(.system(size: 11, weight: .bold)).kerning(0.6)
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(on ? p.text : p.muted)
                        .padding(.vertical, 6).padding(.horizontal, 12)
                        // A single pill that slides between segments (matchedGeometry), the way
                        // Apple's segmented controls move the selection rather than cross-fading it.
                        .background {
                            if on {
                                Capsule().fill(p.glassFill)
                                    .overlay(Capsule().strokeBorder(p.edge, lineWidth: 1))
                                    .matchedGeometryEffect(id: "segPill", in: segNS)
                            }
                        }
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
        }
    }

    // MARK: Artist (Wikipedia bio)

    @ViewBuilder private var artistBody: some View {
        Text(artist.uppercased()).font(.system(size: 12, weight: .bold)).kerning(1)
            .foregroundStyle(p.muted2)
        if let bio {
            Text(bio.text).font(.system(size: 13)).foregroundStyle(p.text)
                .fixedSize(horizontal: false, vertical: true)
            if let urlStr = bio.sourceURL, let url = URL(string: urlStr) {
                Link(destination: url) {
                    Text("via \(bio.sourceName)").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(p.muted).underline()
                }.padding(.top, 2)
            } else {
                Text("via \(bio.sourceName)").font(.system(size: 11)).foregroundStyle(p.muted2)
            }
        } else if bioLoading {
            OrbLoadingRow(text: "Finding artist…", size: 44)
        } else {
            emptyNote(icon: "person.crop.circle", text: "No artist info found")
        }
    }

    // MARK: Album (details + tracklist)

    @ViewBuilder private var albumBody: some View {
        Text(album.title).font(.system(size: 15, weight: .bold)).foregroundStyle(p.text)
            .fixedSize(horizontal: false, vertical: true)
        let meta = [album.year, album.label, album.genre]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        if !meta.isEmpty {
            Text(meta).font(.system(size: 12)).foregroundStyle(p.muted)
        }
        // The album's presentation text — Bandcamp notes, else the artist's Wikipedia/Genius blurb.
        if let about, !about.isEmpty {
            Text(about).font(.system(size: 13)).foregroundStyle(p.text.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
            if let src = aboutSource {
                Text("via \(src)").font(.system(size: 11)).foregroundStyle(p.muted2)
            }
        } else if aboutLoading {
            OrbLoadingRow(text: "Finding album notes…", size: 44)
        }
        if !player.queue.isEmpty {
            Divider().overlay(p.edgeSoft).padding(.vertical, 2)
            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, tr in
                let playing = i == player.index
                Button { player.jump(to: i) } label: {
                    HStack(spacing: Space.s3) {
                        Text("\(i + 1)").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.muted2).frame(width: 18, alignment: .trailing)
                        Text(tr.title).font(.system(size: 13, weight: playing ? .semibold : .regular))
                            .foregroundStyle(playing ? p.text : p.muted).lineLimit(1)
                        Spacer(minLength: 0)
                        if playing {
                            Image(systemName: "waveform").font(.system(size: 11)).foregroundStyle(p.accent)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
            }
        }
    }

    // MARK: Credits (current song, Genius)

    @ViewBuilder private var creditsBody: some View {
        Text(title.uppercased()).font(.system(size: 12, weight: .bold)).kerning(1)
            .foregroundStyle(p.muted2).lineLimit(2)
        if let credits, !credits.isEmpty {
            ForEach(Array(credits.enumerated()), id: \.offset) { _, c in
                HStack(alignment: .top, spacing: Space.s4) {
                    Text(c.role).font(.system(size: 12)).foregroundStyle(p.muted2)
                    Spacer(minLength: Space.s3)
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(Array(CreditNames.splitList(c.names).enumerated()), id: \.offset) { _, n in
                            // No NavigationStack in the panel: a credited name opens its page in a sheet.
                            CreditName(name: n, font: .system(size: 13, weight: .medium)) { personSheet = $0 }
                        }
                    }
                }
            }
        } else if creditsLoading {
            OrbLoadingRow(text: "Finding credits…", size: 44)
        } else {
            emptyNote(icon: "person.2", text: "No credits found for this song")
        }
    }

    private func emptyNote(icon: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            Image(systemName: icon).font(.system(size: 22)).foregroundStyle(p.muted2)
            Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(p.muted)
        }.padding(.top, Space.s3)
    }

    // MARK: Loading

    private func loadForTab() async {
        switch tab {
        case .artist: await loadBio()
        case .credits: await loadCredits()
        case .album: await loadAbout()
        }
    }

    private func loadAbout() async {
        guard aboutKey != album.id.uuidString else { return }
        aboutKey = album.id.uuidString
        about = nil; aboutSource = nil; aboutLoading = true
        // 1. Bandcamp "about" — the album's own presentation text (best when present).
        if let identity = state.identity, let itemURL = album.bandcampItemURL,
           let text = (try? await BandcampClient(identity: identity).albumExtras(forItemURL: itemURL))?.about,
           !text.isEmpty {
            about = text; aboutSource = "Bandcamp"
        }
        // 2. Fallback — the artist's Wikipedia/Genius description, so there's always context above
        //    the tracklist even when Bandcamp has no album notes.
        if (about ?? "").isEmpty {
            let owned = state.albums.filter { $0.artist == album.artist }.map(\.title)
            if let bio = await ArtistBioService.bio(artist: album.artist, ownedAlbumTitles: owned,
                                                    bandcampItemURL: album.bandcampItemURL, identity: state.identity),
               !bio.text.isEmpty {
                about = bio.text; aboutSource = bio.sourceName
            }
        }
        aboutLoading = false
    }

    private func loadBio() async {
        guard bioKey != artist.lowercased() else { return }
        bioKey = artist.lowercased()
        bio = nil; bioLoading = true
        let owned = state.albums.filter { $0.artist == artist }.map(\.title)
        bio = await ArtistBioService.bio(artist: artist, ownedAlbumTitles: owned,
                                         bandcampItemURL: album.bandcampItemURL, identity: state.identity)
        bioLoading = false
    }

    private func loadCredits() async {
        let key = "\(artist)|\(title)".lowercased()
        guard creditsKey != key else { return }
        creditsKey = key
        credits = nil; creditsLoading = true
        let songKey = title.lowercased()
        if let saved = state.album(id: player.current?.albumID)?.geniusCredits?[songKey],
           !saved.isEmpty {
            credits = saved
        } else {
            let c = await GeniusService.credits(artist: artist, title: title, album: album.title) ?? []
            if let id = player.current?.albumID { state.cacheGeniusCredits(albumID: id, key: songKey, credits: c) }
            credits = c
        }
        creditsLoading = false
        // QA hook (YOIN_NP_PERSON): open the first credited person who has a page.
        if ProcessInfo.processInfo.environment["YOIN_NP_PERSON"] != nil, personSheet == nil,
           let person = (credits ?? []).flatMap({ CreditNames.splitList($0.names) })
               .lazy.compactMap({ CreditIndex.shared.profile(for: $0) }).first {
            personSheet = CreditPersonRoute(key: person.key)
        }
    }
}


// MARK: - Equalizer: the Groove ring

/// The Effects sheet's Equalizer page: the album's record with the EQ drawn as a ring around it.
/// Each band is a point on the ring; drag it out to boost, in to cut. Below: keep this EQ for the
/// album, and the presets. Same engine + state as Settings › Equalizer, and every change is live.
private struct EQRingPage: View {
    var detent: Binding<PresentationDetent>?
    let close: () -> Void
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var dragging: Int?

    private var album: Album? { state.album(id: player.current?.albumID) }

    /// The preset row: the album's own curve, Auto (by genre), Flat, then the named presets.
    private var presetNames: [String] {
        var names = ["Album", "Auto"] + EQ.presets.map(\.name)
        if player.eqActivePreset == "Custom" { names.insert("Custom", at: 2) }
        return names
    }

    /// What a preset is called on screen: "Auto · Rock" names the genre it follows.
    static func label(_ preset: String, genre: String?) -> String {
        guard preset == "Auto" else { return preset }
        guard let g = genre?.split(separator: ",").first.map({ $0.trimmingCharacters(in: .whitespaces) }),
              !g.isEmpty else { return "Auto" }
        return "Auto · \(g.capitalized)"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Space.s3) {
                GrooveRing(gains: player.eqGains, album: album, track: player.current,
                           spinning: player.isPlaying, dragging: $dragging) { band, db in
                    player.setEQBand(band, db)
                }
                .padding(.horizontal, Space.s2)
                readout
                FXCard {
                    Toggle(isOn: Binding(get: { player.albumEQ != nil }, set: {
                        player.keepEQForAlbum($0)
                        Haptics.selection()
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Keep for this album").font(.headline).foregroundStyle(p.text)
                            if let album {
                                Text(album.title).font(.footnote).foregroundStyle(p.muted).lineLimit(1)
                            }
                        }
                    }
                    .tint(p.scheme == .dark ? Color(white: 0.58) : p.accent)
                    .padding(.horizontal, Space.s4)
                    .frame(minHeight: 56)
                    .disabled(player.current?.albumID == nil)
                    FXDivider()
                    presetChips
                        .padding(.vertical, Space.s3)
                }
                Text("Drag a point out to boost that band, in to cut it. Kept EQs come back whenever the album plays. Settings › Equalizer shows the same curve.")
                    .font(.footnote).foregroundStyle(p.muted2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s2)
            }
            .padding(.horizontal, Space.s4)
            .padding(.bottom, Space.s5)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done", systemImage: "checkmark", role: .confirm) { close() }
            }
        }
        .onAppear { if detent?.wrappedValue != .large { detent?.wrappedValue = .large } }
    }

    /// While dragging: the band and its gain. Otherwise: the preset in effect.
    private var readout: some View {
        Group {
            if let i = dragging, player.eqGains.indices.contains(i) {
                Text("\(GrooveRing.hz(EQ.bands[i]))  ·  \(GrooveRing.db(player.eqGains[i]))")
                    .contentTransition(.numericText())
            } else {
                Text(player.eqEnabled ? Self.label(player.eqActivePreset, genre: album?.genre) : "Off · drag a point to start")
            }
        }
        .font(.subheadline.weight(.semibold).monospacedDigit())
        .foregroundStyle(p.text)
        .padding(.horizontal, Space.s4)
        .frame(minHeight: 34)
        .background(Capsule().fill(p.text.opacity(0.06)))
        .animation(.easeOut(duration: 0.12), value: dragging)
        .accessibilityHidden(dragging != nil)
    }

    private var presetChips: some View {
        let active = player.eqEnabled ? player.eqActivePreset : nil
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: Space.s2) {
                    ForEach(presetNames, id: \.self) { name in
                        let on = name == active
                        Button {
                            withAnimation(.spring(duration: 0.45, bounce: 0.3)) {
                                player.selectEQPreset(name, enable: true)
                            }
                            Haptics.selection()
                        } label: {
                            Text(Self.label(name, genre: album?.genre))
                                .font(.subheadline.weight(on ? .semibold : .medium))
                                .foregroundStyle(on ? p.text : p.muted)
                                .lineLimit(1)
                                .padding(.horizontal, Space.s3)
                                .frame(minHeight: 38)
                                .background {
                                    Capsule().fill(on ? (p.scheme == .dark ? Color.white.opacity(0.16) : .white)
                                                      : p.text.opacity(0.05))
                                        .shadow(color: .black.opacity(on && p.scheme != .dark ? 0.1 : 0), radius: 3, y: 1)
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
                        .accessibilityAddTraits(on ? [.isSelected] : [])
                        .accessibilityHint(name == "Album" ? "Keeps this curve for the album" : "")
                        .id(name)
                    }
                }
                .padding(.horizontal, Space.s3)
                .animation(.easeOut(duration: 0.15), value: active)
            }
            .scrollIndicators(.hidden)
            .onAppear { if let active { proxy.scrollTo(active, anchor: .center) } }
        }
    }
}

/// The record with the EQ ring around it. The ring's zero line sits just outside the record; each
/// band's point moves along its spoke (out = boost, in = cut, ±12 dB). A drag anywhere picks the
/// nearest spoke, so the touch targets are whole wedges, and moves it relative to where it began.
private struct GrooveRing: View {
    let gains: [Float]
    let album: Album?
    let track: Track?
    let spinning: Bool
    @Binding var dragging: Int?
    let onChange: (Int, Float) -> Void

    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStart: (band: Int, gain: Float, dist: CGFloat)?

    private static let range: Float = 12
    private static let n = EQ.bands.count

    static func hz(_ f: Double) -> String { f >= 1000 ? "\(Int(f / 1000))k" : "\(Int(f))" }
    static func db(_ g: Float) -> String { abs(g) < 0.05 ? "0 dB" : String(format: "%+.1f dB", g) }
    static func angle(_ i: Int) -> Double { -Double.pi / 2 + Double(i) * 2 * .pi / Double(n) }

    /// Radii for a ring of side `side`.
    struct Geo {
        let side: CGFloat
        var half: CGFloat { side / 2 }
        var span: CGFloat { side * 0.085 }              // 12 dB in points
        var zero: CGFloat { half - 34 - span }          // the 0 dB line
        var disc: CGFloat { zero - span - 9 }           // the record's radius
        var labels: CGFloat { half - 13 }
        func r(_ g: Float) -> CGFloat { zero + CGFloat(max(-GrooveRing.range, min(GrooveRing.range, g)) / GrooveRing.range) * span }
        func point(_ i: Int, _ g: Float, _ c: CGPoint) -> CGPoint {
            let a = GrooveRing.angle(i), rr = r(g)
            return CGPoint(x: c.x + cos(a) * rr, y: c.y + sin(a) * rr)
        }
    }

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let geo = Geo(side: side)
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            ZStack {
                // Guides: the 0 dB line, and faint ±12 dB bounds.
                Circle().stroke(p.text.opacity(0.06), lineWidth: 1).frame(width: geo.r(12) * 2, height: geo.r(12) * 2)
                Circle().stroke(p.text.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [2, 4]))
                    .frame(width: geo.zero * 2, height: geo.zero * 2)
                // Spokes, lit while their band is held.
                ForEach(0..<Self.n, id: \.self) { i in
                    Path { path in
                        path.move(to: geo.point(i, -12, c))
                        path.addLine(to: geo.point(i, 12, c))
                    }
                    .stroke(p.text.opacity(dragging == i ? 0.35 : 0.07), lineWidth: dragging == i ? 2 : 1)
                }
                // The curve: a soft fill under the record, its outline on top.
                RingShape(radii: AnimatableVector(gains.map { Double(geo.r($0)) }))
                    .fill(p.text.opacity(0.10))
                RecordDisc(album: album, track: track, spinning: spinning && !reduceMotion)
                    .frame(width: geo.disc * 2, height: geo.disc * 2)
                    .shadow(color: p.shadow(0.35), radius: 14, y: 6)
                    .accessibilityHidden(true)
                RingShape(radii: AnimatableVector(gains.map { Double(geo.r($0)) }))
                    .stroke(p.text, style: StrokeStyle(lineWidth: 2.5, lineJoin: .round))
                ForEach(0..<Self.n, id: \.self) { i in
                    let gi = gains.indices.contains(i) ? gains[i] : 0
                    handle(i, gain: gi).position(geo.point(i, gi, c))
                    Text(Self.hz(EQ.bands[i]))
                        .font(.system(size: 10, weight: dragging == i ? .bold : .medium, design: .monospaced))
                        .foregroundStyle(dragging == i ? p.text : p.muted2)
                        .position(x: c.x + cos(Self.angle(i)) * geo.labels, y: c.y + sin(Self.angle(i)) * geo.labels)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .contentShape(Rectangle())
            .gesture(drag(geo: geo, center: c))
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 420)
    }

    private func handle(_ i: Int, gain: Float) -> some View {
        let held = dragging == i
        return ZStack {
            Circle().fill(p.text.opacity(held ? 0.16 : 0)).frame(width: 40, height: 40)
            Circle().fill(p.text).frame(width: 15, height: 15)
                .overlay(Circle().fill(p.page).frame(width: 5, height: 5))
                .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
        }
        .frame(width: 44, height: 44)
        .scaleEffect(held ? 1.15 : 1)
        .animation(.spring(duration: 0.25, bounce: 0.4), value: held)
        .accessibilityElement()
        .accessibilityLabel("\(Self.hz(EQ.bands[i])) hertz")
        .accessibilityValue(Self.db(gain))
        .accessibilityAdjustableAction { dir in
            switch dir {
            case .increment: onChange(i, min(Self.range, gain + 1))
            case .decrement: onChange(i, max(-Self.range, gain - 1))
            @unknown default: break
            }
        }
    }

    private func drag(geo: Geo, center c: CGPoint) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let dx = v.location.x - c.x, dy = v.location.y - c.y
                let dist = (dx * dx + dy * dy).squareRoot()
                if dragStart == nil {
                    let sx = v.startLocation.x - c.x, sy = v.startLocation.y - c.y
                    let a = atan2(Double(sy), Double(sx))
                    // Nearest spoke by angle: each band owns a 36° wedge.
                    let band = (0..<Self.n).min { lhs, rhs in
                        Self.wrapped(a - Self.angle(lhs)) < Self.wrapped(a - Self.angle(rhs))
                    } ?? 0
                    let start = gains.indices.contains(band) ? gains[band] : 0
                    dragStart = (band, start, (sx * sx + sy * sy).squareRoot())
                    dragging = band
                    Haptics.selection()
                }
                guard let s = dragStart else { return }
                var g = s.gain + Float((dist - s.dist) / geo.span) * Self.range
                g = max(-Self.range, min(Self.range, (g * 2).rounded() / 2))   // half-dB steps
                if abs(g) < 0.75 { g = 0 }                                      // a detent at 0 dB
                let old = gains.indices.contains(s.band) ? gains[s.band] : 0
                guard g != old else { return }
                if (g == 0) != (old == 0) || abs(g) == Self.range { Haptics.threshold() }
                onChange(s.band, g)
            }
            .onEnded { _ in
                dragStart = nil
                dragging = nil
            }
    }

    private static func wrapped(_ a: Double) -> Double {
        let x = abs(a).truncatingRemainder(dividingBy: 2 * .pi)
        return min(x, 2 * .pi - x)
    }
}

/// The closed, smooth outline through each band's point (a Catmull-Rom loop). Its radii animate,
/// so a preset change morphs the ring instead of snapping.
private struct RingShape: Shape {
    var radii: AnimatableVector
    var animatableData: AnimatableVector {
        get { radii }
        set { radii = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let n = radii.values.count
        guard n > 2 else { return Path() }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let pts: [CGPoint] = (0..<n).map { i in
            let a = -Double.pi / 2 + Double(i) * 2 * .pi / Double(n)
            return CGPoint(x: c.x + cos(a) * radii.values[i], y: c.y + sin(a) * radii.values[i])
        }
        var path = Path()
        path.move(to: pts[0])
        for i in 0..<n {
            let p0 = pts[(i - 1 + n) % n], p1 = pts[i], p2 = pts[(i + 1) % n], p3 = pts[(i + 2) % n]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        path.closeSubpath()
        return path
    }
}

/// A list of numbers SwiftUI can interpolate (the ring's radii).
private struct AnimatableVector: VectorArithmetic {
    var values: [Double]
    init(_ values: [Double]) { self.values = values }

    static var zero: AnimatableVector { AnimatableVector([]) }
    static func + (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { combine(l, r, +) }
    static func - (l: AnimatableVector, r: AnimatableVector) -> AnimatableVector { combine(l, r, -) }
    mutating func scale(by rhs: Double) { values = values.map { $0 * rhs } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    private static func combine(_ l: AnimatableVector, _ r: AnimatableVector,
                                _ op: (Double, Double) -> Double) -> AnimatableVector {
        let n = max(l.values.count, r.values.count)
        return AnimatableVector((0..<n).map { i in
            op(i < l.values.count ? l.values[i] : 0, i < r.values.count ? r.values[i] : 0)
        })
    }
}

/// The playing album as a record: black vinyl with grooves, the cover as its label. Turns slowly
/// while the song plays.
private struct RecordDisc: View {
    let album: Album?
    let track: Track?
    let spinning: Bool

    var body: some View {
        TimelineView(.animation(paused: !spinning)) { ctx in
            let turn = ctx.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 9) / 9 * 360
            disc.rotationEffect(.degrees(spinning ? turn : 0))
        }
    }

    private var disc: some View {
        GeometryReader { g in
            let d = min(g.size.width, g.size.height)
            ZStack {
                Circle().fill(RadialGradient(colors: [Color(white: 0.13), Color(white: 0.03)],
                                             center: .center, startRadius: d * 0.1, endRadius: d * 0.5))
                ForEach(0..<7, id: \.self) { i in
                    Circle().strokeBorder(Color.white.opacity(i % 2 == 0 ? 0.06 : 0.035), lineWidth: 1)
                        .padding(d * 0.04 + CGFloat(i) * d * 0.026)
                }
                Circle().fill(AngularGradient(colors: [.clear, .white.opacity(0.07), .clear, .clear, .white.opacity(0.05), .clear],
                                              center: .center))
                label.frame(width: d * 0.5, height: d * 0.5).clipShape(Circle())
                Circle().fill(Color(white: 0.04)).frame(width: d * 0.035, height: d * 0.035)
            }
            .frame(width: d, height: d)
        }
    }

    @ViewBuilder private var label: some View {
        if let album {
            AlbumArt(album: album, corner: 0)
        } else if let url = track?.artworkURL {
            CachedRemoteImage(url: url) { Color(white: 0.3) }
        } else {
            Color(white: 0.3)
        }
    }
}
