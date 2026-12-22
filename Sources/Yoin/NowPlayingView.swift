import SwiftUI

#if os(iOS)
/// Now Playing is the First Listen screen, following whatever plays (the Mac redesign's only
/// Now Playing). Kept as a name so every presenter (root, map, recap) stays unchanged.
struct NowPlayingView: View {
    var body: some View { FirstListenView() }
}
#endif

/// Now Playing's one effects surface, opened from the effects icon under the cover (or the cover's
/// touch-and-hold menu). The Mac's Slowed + Reverb and Room & vinyl cards on one sheet: how much
/// to slow down, how deep to pitch, how much reverb; which room and how strongly; and the crackle
/// level. Every control acts live, so you hear it while you drag.
struct EffectsSheet: View {
    @EnvironmentObject var player: PlayerEngine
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
            Form {
                slowedSection
                roomSection
                crackleSection
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") { resetAll() }
                        .disabled(!anythingOn)
                        .accessibilityHint("Turns every effect off")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .tint(p.accent)
            .animation(.easeOut(duration: 0.2), value: player.djMode)
            .animation(.easeOut(duration: 0.2), value: roomActive)
            .animation(.easeOut(duration: 0.2), value: player.vinylCrackle)
        }
    }

    // MARK: Slowed + Reverb

    private var slowedSection: some View {
        Section {
            Toggle("Slowed + Reverb", isOn: Binding(
                get: { player.djMode },
                set: { setSlowed($0) }))
            // The common path first: one tap on a speed, the engine comes on with it.
            HStack(spacing: Space.s2) {
                ForEach(speedPresets, id: \.value) { preset in
                    chip(preset.name, detail: String(format: "%.2g×", preset.value),
                         on: player.djMode && abs(player.speed - preset.value) < 0.005) {
                        if !player.djMode {
                            player.djMode = true
                            if player.reverbMix == 0 { player.reverbMix = 40 }
                        }
                        player.speed = preset.value
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            sliderRow("Speed", value: String(format: "%.2f×", player.speed)) {
                Slider(value: $player.speed, in: 0.5...1.5, step: 0.01) {
                    Text("Speed")
                } minimumValueLabel: {
                    Image(systemName: "tortoise.fill").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "hare.fill").accessibilityHidden(true)
                }
                .accessibilityValue(String(format: "%.2f times", player.speed))
            }
            sliderRow("Extra Pitch", value: pitchText) {
                Slider(value: $player.pitch, in: -12...12, step: 1) {
                    Text("Extra pitch")
                } minimumValueLabel: {
                    Text("−12").font(.caption).monospacedDigit()
                } maximumValueLabel: {
                    Text("+12").font(.caption).monospacedDigit()
                }
                .accessibilityValue(player.pitch == 0 ? "No shift"
                                    : String(format: "%+.0f semitones", player.pitch))
            }
            sliderRow("Reverb", value: String(format: "%.0f%%", player.reverbMix)) {
                Slider(value: $player.reverbMix, in: 0...100, step: 1) {
                    Text("Reverb")
                } minimumValueLabel: {
                    Text("Dry").font(.caption)
                } maximumValueLabel: {
                    Text("Wet").font(.caption)
                }
                .accessibilityValue(String(format: "%.0f percent wet", player.reverbMix))
            }
        } header: {
            Text("Slowed + Reverb")
        } footer: {
            Text("Speed bends the pitch like a turntable; Extra Pitch goes deeper without changing the tempo. Pitch and reverb apply to downloaded songs; speed works on streams too.")
        }
    }

    private var pitchText: String {
        player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch)
    }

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

    // MARK: Room

    private var roomSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: Space.s2), GridItem(.flexible())],
                      spacing: Space.s2) {
                ForEach([Room.off] + Room.presets) { r in
                    let isOff = r.name == Room.off.name
                    chip(r.name, on: isOff ? !roomActive : (player.roomEnabled && player.roomPresetName == r.name)) {
                        if isOff { player.roomEnabled = false }
                        else { player.roomPresetName = r.name; player.roomEnabled = true }
                    }
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))

            sliderRow("Amount", value: "\(Int((player.roomAmount * 100).rounded()))%") {
                Slider(value: $player.roomAmount, in: 0...1) {
                    Text("Room amount")
                } minimumValueLabel: {
                    Text("Subtle").font(.caption)
                } maximumValueLabel: {
                    Text("Full").font(.caption)
                }
                .accessibilityValue("\(Int((player.roomAmount * 100).rounded())) percent")
            }
            .disabled(!roomActive)
        } header: {
            Text("Room")
        } footer: {
            Text("Tube Warmth adds analog saturation, Old Radio squeezes the music through a small speaker, Through a Wall plays it from the next apartment.")
        }
    }

    // MARK: Vinyl crackle

    private var crackleSection: some View {
        Section {
            Toggle("Vinyl Crackle", isOn: $player.vinylCrackle)
            sliderRow("Level", value: "\(Int((player.crackleLevel * 100).rounded()))%") {
                Slider(value: $player.crackleLevel, in: 0...1) {
                    Text("Crackle level")
                } minimumValueLabel: {
                    Image(systemName: "speaker.fill").accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "speaker.wave.3.fill").accessibilityHidden(true)
                }
                .accessibilityValue("\(Int((player.crackleLevel * 100).rounded())) percent")
            }
            .disabled(!player.vinylCrackle)
        } footer: {
            Text("A recording of a record’s surface under everything you play, on its own or with the effects above.")
        }
    }

    private func resetAll() {
        player.djMode = false
        player.pitch = 0
        player.reverbMix = 0
        player.roomEnabled = false
        player.vinylCrackle = false
        Haptics.selection()
    }

    // MARK: Pieces

    /// A titled slider: the name and its live value on one line, the bar under it. Dimmed (not
    /// hidden) while its effect is off, so what it would do stays visible.
    private func sliderRow<S: View>(_ title: String, value: String, @ViewBuilder slider: () -> S) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer()
                Text(value).monospacedDigit().foregroundStyle(.secondary)
                    .contentTransition(.numericText())
            }
            .accessibilityHidden(true)   // the slider carries the label + value
            slider()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    /// A choice capsule (speed presets, rooms): filled with the accent when it's the one in play.
    private func chip(_ name: String, detail: String? = nil, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button {
            action()
            Haptics.selection()
        } label: {
            VStack(spacing: 1) {
                Text(name).font(.subheadline.weight(.semibold))
                if let detail {
                    Text(detail).font(.caption2.weight(.medium)).monospacedDigit()
                        .opacity(0.75)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.75)
            .foregroundStyle(on ? p.accentInk : p.text)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 6)
            .background(Capsule().fill(on ? p.accent : p.glassFill))
            .overlay(Capsule().strokeBorder(on ? .clear : p.edgeSoft, lineWidth: 1))
            .contentShape(Capsule())
            .animation(.easeOut(duration: 0.15), value: on)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityLabel(detail.map { "\(name), \($0)" } ?? name)
        .accessibilityAddTraits(on ? [.isSelected] : [])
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
    @State private var tab: Tab = .artist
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
    }
}

