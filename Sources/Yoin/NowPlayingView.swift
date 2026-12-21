import SwiftUI

/// Full-window Now Playing screen: flat square cover (lyrics can take its place), ambient
/// blurred backdrop, clean transport. First Listen replaces it in a later step.
struct NowPlayingView: View {
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var basePalette
    /// Ink-adjusted for the album's bespoke skin (e.g. dark navy on the light-sky skin) so the
    /// transport, scrubber times and title stay legible against the themed background.
    private var p: Palette { AlbumTheme.ink(over: basePalette, for: album) ?? basePalette }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    @State private var dragOffset: CGFloat = 0   // swipe-down-to-dismiss

    // Top-right actions.
    @State private var creditsShown = false
    @State private var fxShown = false               // Effects (room, crackle, slowed + reverb)
    @State private var showQueue = false            // Up Next — presented locally (a root-level
                                                    // sheet would open UNDER this full-screen cover)
    @State private var addChooser: AppState.AddToChooser?    // Add-to-playlist chooser, likewise local
    @State private var showLyrics = false          // lyrics replace the cover when true
    @State private var lyrics: SyncedLyrics? = nil
    @State private var lyricsLoading = false
    @State private var lyricsTrackKey = ""
    @State private var songCredits: [GeniusCredit]? = nil
    @State private var songCreditsLoading = false
    /// Cover-derived palette for the bespoke album skin (empty → the skin's built-in ramp).
    @State private var themePalette: [Color] = []

    /// The album of the track that's actually playing. Prefer the current track's own `albumID`
    /// (correct even for playlist/mix/set contexts, where `nowPlayingAlbumID` is deliberately nil);
    /// only then fall back to the app-level now-playing pointer, and lastly `state.current`.
    private var album: Album {
        if let id = player.current?.albumID, let a = state.album(id: id) { return a }
        return state.nowPlayingAlbum ?? state.current
    }
    private var title: String { player.current?.title ?? album.title }
    private var artist: String { player.current?.artist ?? album.artist }
    /// True when `album` actually belongs to the current track. For a not-owned / external track
    /// whose album isn't in the library, `album` falls back to the *previous* now-playing album —
    /// unrelated art. Guard against it so a friend's preview shows its own cover, not the last one.
    private var albumMatchesTrack: Bool {
        guard let id = player.current?.albumID else { return true }   // nothing playing → show `album`
        return album.id == id
    }
    private var coverImage: PlatformImage? {
        // Cached decode — read by the cover and the backdrop.
        if let t = player.current, let d = t.artworkData { return ArtworkCache.image(for: t.albumID ?? t.id, data: d) }
        return albumMatchesTrack ? album.artwork : nil
    }
    private var coverURL: URL? { player.current?.artworkURL ?? (albumMatchesTrack ? album.artworkURL : nil) }

    /// The current track streams from music the user doesn't own — drives preview-mode UI
    /// (a PREVIEW pill, a Buy button, and hidden library actions).
    private var isPreview: Bool { player.current?.isPreview ?? false }
    private var buyURL: URL? { player.current?.previewSourceURL.flatMap { URL(string: $0) } }

    var body: some View {
        GeometryReader { geo in
            #if os(iOS)
            // Phone: a large cover and near-full-width controls (the macOS half-width layout
            // leaves huge side gutters on a narrow screen).
            let art = min(min(geo.size.width * 0.72, geo.size.height * 0.42), 440)
            let content = geo.size.width - Space.s5 * 2
            let pagePad = Space.s5
            #else
            let art = min(min(geo.size.width * 0.5, geo.size.height * 0.44), 420)
            let content = art + 120
            let pagePad = Space.s7
            #endif
            ZStack {
                VStack(spacing: Space.s6) {
                    VStack(spacing: Space.s3) {
                        // Drag grabber — signals swipe-down to dismiss (Apple-Music-style).
                        Capsule().fill(p.text.opacity(0.35)).frame(width: 40, height: 5)
                        header
                    }

                    // No top Spacer → the cover rides high like Apple Music; the single bottom
                    // Spacer lets the title/scrubber/controls fill the lower half.
                    // Hero: the cover, or lyrics in its place (same footprint).
                    if showLyrics {
                        lyricsHero.frame(width: content, height: art + 28)
                    } else {
                        coverPage.frame(width: art + 28, height: art + 28)
                    }

                    titleBlock.frame(maxWidth: content)

                    scrubber.frame(maxWidth: content)

                    transport

                    // Volume sits just under the transport (Apple-Music-style) rather than pinned
                    // to the very bottom; the trailing Spacer takes the leftover space below.
                    bottomBar.frame(maxWidth: content)

                    Spacer(minLength: 0)
                }
                // Extra bottom inset lifts the whole player (cover → volume row) off the
                // home-indicator edge so the volume slider isn't awkward to hit; the header
                // stays put via the equal top padding.
                .padding(.horizontal, pagePad)
                // Clear the status bar / Dynamic Island: sit inside the top safe area (HIG), then
                // the usual page padding. `safeAreaInsets.top` is 0 when the reader already insets.
                .padding(.top, pagePad + geo.safeAreaInsets.top)
                .padding(.bottom, pagePad + 36)
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .offset(y: dragOffset)
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { v in dragOffset = max(0, v.translation.height) }
                    .onEnded { v in
                        // Follow the flick: dismiss on a fast downward gesture even if it hasn't
                        // travelled far (predictedEndTranslation carries the release velocity),
                        // the way an iOS sheet does — not a bare distance threshold.
                        if v.translation.height > 160 || v.predictedEndTranslation.height > 320 {
                            collapse()
                        } else {
                            withAnimation(Motion.settle) { dragOffset = 0 }
                        }
                    }
            )
        }
        // Page fill + ambient blurred-cover backdrop, both full-bleed so no bare
        // strip shows at the window's bottom edge (the backdrop must cover the same
        // area as the page, safe areas included).
        .background {
            playerBackdrop
                .clipped()
                .ignoresSafeArea()
        }
        .onChange(of: player.current?.id) { _, _ in
            // New track: refresh whatever's currently open.
            if showLyrics { Task { await loadLyrics() } }
            if creditsShown { Task { await loadSongCredits() } }
        }
        #if os(iOS)
        .previewWallHost(state, active: true)   // Now Playing is the top screen when shown
        #endif
        .sheet(isPresented: $creditsShown) {
            creditsSheetStack
                .environment(\.creditLeave) { action in
                    // Leaving a credit profile for an album/artist page: close credits and Now Playing.
                    creditsShown = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        player.expanded = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { action() }
                    }
                }
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $fxShown) {
            fxSheet
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showQueue) {
            QueueView().environment(\.palette, p)
        }
        .sheet(item: $addChooser) { chooser in
            AddToChooserSheet(chooser: chooser).environment(\.palette, p)
        }
    }

    // MARK: Effects (FX) bottom sheet — room, crackle, slowed + reverb

    private var roomActive: Bool { player.roomEnabled && !Room.preset(named: player.roomPresetName).isNeutral }

    /// The full effects card, opened from the cover's press menu or a customizable player button:
    /// room effect presets + strength, the vinyl-crackle toggle, and the slowed + reverb chain.
    @ViewBuilder private var fxSheet: some View {
        NavigationStack {
            Form {
                // ── Room effects ──
                Section {
                    let cols = [GridItem(.adaptive(minimum: 104), spacing: Space.s2)]
                    LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s2) {
                        roomChip(Room.off)
                        ForEach(Room.presets) { roomChip($0) }
                    }
                    .padding(.vertical, 4)
                    .listRowBackground(Color.clear)
                    if roomActive {
                        LabeledContent("Amount", value: "\(Int((player.roomAmount * 100).rounded()))%")
                            .monospacedDigit()
                        Slider(value: $player.roomAmount, in: 0...1)
                            .accessibilityLabel("Effect amount")
                    }
                } header: {
                    Text("Room effects")
                } footer: {
                    Text("“Tube Warmth” adds analog saturation, “Old Radio” squeezes the music through a small speaker, “Through a Wall” makes it come from the next apartment. Amount sets the strength. They stack on top of the EQ.")
                }

                // ── Vinyl crackle ──
                Section {
                    Toggle("Vinyl crackle", isOn: $player.vinylCrackle)
                } footer: {
                    Text("A faint recording of a record’s surface under everything you play. It works on its own or with the effects above.")
                }

                // ── Slowed + reverb ──
                Section {
                    Toggle("Slowed + reverb engine", isOn: $player.djMode)
                } footer: {
                    Text("Pitch & reverb apply to downloaded tracks; streams get the speed drop alone.")
                }
                if player.djMode {
                    Section("Speed") {
                        LabeledContent("Speed", value: String(format: "%.2f×", player.speed))
                            .monospacedDigit()
                        Slider(value: $player.speed, in: 0.5...1.5, step: 0.01)
                            .accessibilityLabel("Playback speed")
                        HStack(spacing: Space.s2) {
                            Button("0.80×") { player.speed = 0.80 }
                            Button("0.75×") { player.speed = 0.75 }
                            Button("1.0×") { player.speed = 1.0 }
                            Button("1.25×") { player.speed = 1.25 }
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    Section {
                        LabeledContent("Extra pitch",
                                       value: player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch))
                            .monospacedDigit()
                        Slider(value: $player.pitch, in: -12...12, step: 1)
                            .accessibilityLabel("Extra pitch, semitones")
                    } footer: {
                        Text("An independent pitch shift on top of the speed drop — go lower for a deeper, more “screwed” timbre without changing the tempo.")
                    }
                    Section("Reverb") {
                        LabeledContent("Mix", value: String(format: "%.0f%%", player.reverbMix))
                            .monospacedDigit()
                        Slider(value: $player.reverbMix, in: 0...100, step: 1)
                            .accessibilityLabel("Reverb wet/dry mix")
                    }
                    Section {
                        Button("Slowed + reverb") {
                            player.speed = 0.80; player.pitch = 0; player.reverbMix = 40
                        }
                        Button("Dry reset", role: .destructive) {
                            player.speed = 1.0; player.pitch = 0; player.reverbMix = 0
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .navigationTitle("Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { fxShown = false }
                }
            }
            .tint(p.accent)
        }
    }

    /// A room-preset chip for the FX card. Tapping selects it (and enables the room DSP);
    /// tapping "Off" turns it off.
    private func roomChip(_ profile: RoomProfile) -> some View {
        let isOff = profile.name == Room.off.name
        let on = isOff ? !roomActive : (player.roomEnabled && player.roomPresetName == profile.name)
        return Button {
            if isOff { player.roomEnabled = false }
            else { player.roomPresetName = profile.name; player.roomEnabled = true }
        } label: {
            Text(profile.name).font(.system(size: 13, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(on ? p.accentInk : p.text)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9).padding(.horizontal, 8)
                .background(Capsule().fill(on ? p.accent : p.glassFill))
                .overlay(Capsule().strokeBorder(on ? .clear : p.edgeSoft, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Room preset: \(profile.name)")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    // MARK: Lyrics (inline, in place of the cover)

    private func toggleLyrics() {
        withAnimation(Motion.screen) { showLyrics.toggle() }
        if showLyrics { Task { await loadLyrics() } }
    }

    private func loadLyrics() async {
        let key = LyricsStore.key(artist: artist, title: title)
        guard key != lyricsTrackKey else { return }   // already loaded for this track
        lyricsTrackKey = key
        lyrics = nil
        lyricsLoading = true
        lyrics = await LyricsService.synced(artist: artist, title: title,
                                            album: album.title, durationSec: player.duration)
        lyricsLoading = false
    }

    @ViewBuilder
    private var lyricsHero: some View {
        if let lyrics {
            LyricsPanel(lyrics: lyrics) { t in
                if player.duration > 0 { player.seek(fraction: t / player.duration) }
            }
            .environmentObject(player).environmentObject(player.clock)
        } else if lyricsLoading {
            OrbLoadingRow(text: "Finding lyrics…", size: 56)
        } else {
            VStack(spacing: Space.s2) {
                Image(systemName: "music.mic").font(.system(size: 30)).foregroundStyle(p.muted2)
                Text("No synced lyrics for this track")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
            }
        }
    }

    /// Long-press menu on the cover: quick transport-adjacent actions plus jumps and the
    /// Slowed + Reverb control sheet.
    @ViewBuilder private var coverMenu: some View {
        if isPreview {
            // Not owned: only offer to support the artist + jump to their page. Library actions
            // (like, queue, playlist, favourite, go-to-album) don't apply to a sample.
            if let url = buyURL {
                Button { openURL(url) } label: { Label("Buy on Bandcamp", systemImage: "bag.fill") }
            }
            Button { openArtist() } label: { Label("Go to Artist", systemImage: "music.mic") }
        } else {
            if let track = player.current {
                Button { state.toggleLikedSong(track) } label: {
                    Label(state.isLiked(track) ? "Unlike Song" : "Like Song",
                          systemImage: state.isLiked(track) ? "heart.slash" : "heart")
                }
            }
            Button { state.addAlbumToQueue(album, on: player) } label: {
                Label("Add Album to Queue", systemImage: "text.append")
            }
            Button { addChooser = AppState.AddToChooser(album: album, kind: .playlist) } label: {
                Label("Add to Playlist…", systemImage: "music.note.list")
            }
            Divider()
            Button { openAlbum() } label: { Label("Go to Album", systemImage: "square.stack") }
            Button { openArtist() } label: { Label("Go to Artist", systemImage: "music.mic") }
            Divider()
            Button { fxShown = true } label: { Label("Effects…", systemImage: "slider.horizontal.3") }
        }
    }

    private var titleBlock: some View {
        VStack(spacing: 6) {
            HStack(spacing: Space.s2) {
                Text(title).font(.system(size: 24, weight: .bold)).kerning(-0.4)
                    .foregroundStyle(AlbumTheme.titleStyle(for: album) ?? AnyShapeStyle(p.text))
                    .lineLimit(1).truncationMode(.tail)
                if isPreview { previewPill }
            }
            Button { openArtist() } label: {
                Text(artist).font(.system(size: 15)).foregroundStyle(p.muted).lineLimit(1)
            }.buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
        }
    }

    /// Small badge marking the current track as a not-owned sample.
    private var previewPill: some View {
        Text("PREVIEW").font(.system(size: 10, weight: .bold)).kerning(0.5)
            .foregroundStyle(p.muted)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    /// Flat square album art (the reference look), tap to open the album.
    private var coverPage: some View {
        VStack {
            Spacer(minLength: 0)
            Button { openAlbum() } label: {
                // Square container drives layout; the image fills + clips inside it, so a
                // non-square (imported) cover is always cropped square, never letterboxed.
                Color.clear
                    .frame(maxWidth: .infinity)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay { cover.scaledToFill() }
                    .clipShape(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                        .strokeBorder(.white.opacity(0.08), lineWidth: 1))
                    .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
            }
            .buttonStyle(.soft(hover: 1.0, press: Press.surface, brighten: 0))
            .contextMenu { coverMenu }
            Spacer(minLength: 0)
        }
    }

    // MARK: Credits (current song only, via Genius)

    private func openCredits() {
        creditsShown = true
        Task { await loadSongCredits() }
    }

    private func loadSongCredits() async {
        songCredits = nil
        songCreditsLoading = true
        // Persisted cache first (instant), else fetch this one track from Genius.
        let key = title.lowercased()
        if let saved = state.album(id: player.current?.albumID)?.geniusCredits?[key],
           !saved.isEmpty {
            songCredits = saved
        } else {
            let c = await GeniusService.credits(artist: artist, title: title, album: album.title) ?? []
            if let id = player.current?.albumID { state.cacheGeniusCredits(albumID: id, key: key, credits: c) }
            songCredits = c
        }
        songCreditsLoading = false
    }

    /// The song credits in a NavigationStack, so credited names can push their credit profile.
    @ViewBuilder private var creditsSheetStack: some View {
        #if os(iOS)
        NavigationStack {
            songCreditsSheet
                .toolbarVisibility(.hidden, for: .navigationBar)
                .creditDestinations()
        }
        #else
        songCreditsSheet
        #endif
    }

    @ViewBuilder
    private var songCreditsSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(AlbumTheme.titleStyle(for: album) ?? AnyShapeStyle(p.text)).lineLimit(2)
                Text(artist).font(.system(size: 13)).foregroundStyle(p.muted).lineLimit(1)
            }
            .padding(.horizontal, Space.s5).padding(.top, Space.s5).padding(.bottom, Space.s4)

            if let songCredits, !songCredits.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.s5) {
                        ForEach(Array(songCredits.enumerated()), id: \.offset) { _, c in
                            HStack(alignment: .top, spacing: Space.s5) {
                                Text(c.role).font(.system(size: 13)).foregroundStyle(p.muted2)
                                Spacer(minLength: Space.s4)
                                VStack(alignment: .trailing, spacing: 4) {
                                    ForEach(Array(CreditNames.splitList(c.names).enumerated()), id: \.offset) { _, n in
                                        CreditName(name: n, font: .system(size: 15, weight: .medium))
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, Space.s5).padding(.bottom, Space.s6)
                }
            } else if songCreditsLoading {
                Spacer(); OrbLoadingRow(text: "Finding credits…", size: 56); Spacer()
            } else {
                Spacer()
                VStack(spacing: Space.s2) {
                    Image(systemName: "person.2").font(.system(size: 30)).foregroundStyle(p.muted2)
                    Text("No credits found for this song")
                        .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                }.frame(maxWidth: .infinity)
                Spacer()
            }
        }
    }

    // MARK: Sections

    private var header: some View {
        HStack(spacing: Space.s2) {
            circleButton("chevron.down") { collapse() }
            Spacer()
            circleButton("quote.bubble", active: showLyrics) { toggleLyrics() }   // Lyrics — matches macOS
            circleButton("person.2.fill") { openCredits() }   // Credits (current song)
        }
    }

    /// The current album's public Bandcamp link, for the Share quick action (nil if imported).
    private var shareURL: URL? { album.bandcampItemURL.flatMap { URL(string: $0) } }

    private func circleButton(_ system: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 16, weight: .semibold))
                .foregroundStyle(active ? p.accentInk : p.text)
                .frame(width: 44, height: 44)                 // HIG minimum tap target
                .background(Circle().fill(active ? p.accent : p.glassFill))
                .overlay(Circle().strokeBorder(active ? .clear : p.edgeSoft, lineWidth: 1))
        }.buttonStyle(.soft)
        .symbolButtonAccessibility(system)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var scrubber: some View {
        VStack(spacing: 6) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.15)).frame(height: 4)
                    Capsule().fill(p.text).frame(width: g.size.width * player.progress, height: 4)
                    Circle().fill(p.text).frame(width: 12, height: 12)
                        .offset(x: max(0, g.size.width * player.progress - 6))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.seek(fraction: v.location.x / g.size.width)
                })
            }
            .frame(height: 16)
            .accessibleSeekBar(player)
            HStack {
                Text(timeString(player.currentTime))
                Spacer()
                Text(timeString(player.duration))
            }
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted)
        }
    }

    /// On first launch nothing is queued, so a bare `toggle()` no-ops. Start the album this
    /// screen is showing (falling back to the first playable one), otherwise just play/pause.
    private func playOrToggle() {
        if player.current == nil {
            if album.isPlayable { state.play(album, on: player) }
            else if let first = state.albums.first(where: { $0.isPlayable }) { state.play(first, on: player) }
        } else {
            player.toggle()
        }
    }

    private var transport: some View {
        HStack(spacing: Space.s7) {
            Button { player.prev() } label: {
                Image(systemName: "backward.fill").font(.system(size: 20))
                    .foregroundStyle(player.current == nil ? p.muted2 : p.text)
                    .frame(width: 44, height: 44)
            }.buttonStyle(.soft).disabled(player.current == nil)

            Button { playOrToggle() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 22))
                    .foregroundStyle(p.accentInk)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(p.accent))
            }.buttonStyle(.soft)
            .accessibilityLabel(player.isPlaying ? "Pause" : "Play")

            Button { player.next() } label: {
                Image(systemName: "forward.fill").font(.system(size: 20))
                    .foregroundStyle(player.hasNext ? p.text : p.muted2)
                    .frame(width: 44, height: 44)
            }.buttonStyle(.soft).disabled(!player.hasNext)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: Space.s5) {
            if isPreview {
                // Not owned: a buy CTA takes the favourite's place — you can't favourite a sample.
                if let url = buyURL {
                    Button { openURL(url) } label: {
                        Image(systemName: "bag.fill").font(.system(size: 15, weight: .bold))
                            .foregroundStyle(p.accentInk).frame(width: 34, height: 34)
                            .background(Circle().fill(p.accent))
                    }.buttonStyle(.soft)
                }
            } else {
                Button { state.toggleFavourite(album.id) } label: {
                    Image(systemName: album.isFavourite ? "heart.fill" : "heart").font(.system(size: 16))
                        .foregroundStyle(album.isFavourite ? p.text : p.muted)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: album.isFavourite)
                        .frame(width: 44, height: 44)   // was the glyph's ~16 pt
                        .contentShape(Rectangle())
                }.buttonStyle(.soft)
                .symbolButtonAccessibility(album.isFavourite ? "heart.fill" : "heart")
            }

            Image(systemName: "speaker.fill").font(.system(size: 12)).foregroundStyle(p.text.opacity(0.6))
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(p.text.opacity(0.28)).frame(height: 4)
                    Capsule().fill(p.text).frame(width: g.size.width * player.volume, height: 4)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                    player.volume = min(1, max(0, v.location.x / g.size.width))
                })
            }
            .frame(height: 16)
            .accessibleVolumeBar(player)
            Image(systemName: "speaker.wave.3.fill").font(.system(size: 12)).foregroundStyle(p.text.opacity(0.6))

            // Mirrors the heart on the left — a customizable quick action (AirPlay by default).
            volumeActionButton
        }
    }

    /// The button to the right of the volume bar (see `AppState.npVolumeAction`), drawn as a plain
    /// glyph to match the heart it mirrors rather than the chromed header buttons.
    @ViewBuilder private var volumeActionButton: some View {
        switch state.npVolumeAction {
        case .none:
            EmptyView()
        case .fx:
            plainBarButton("slider.horizontal.3") { fxShown = true }
        case .slowedReverb:
            plainBarButton("dial.medium") { fxShown = true }
        case .queue:
            plainBarButton("list.bullet") { showQueue = true }
        case .addToPlaylist:
            // Can't add a not-owned sample to a playlist — offer to buy it instead.
            if isPreview {
                if let url = buyURL { plainBarButton("bag.fill") { openURL(url) } }
            } else {
                plainBarButton("music.note.list") { addChooser = AppState.AddToChooser(album: album, kind: .playlist) }
            }
        case .share:
            if let url = shareURL {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 16))
                        .foregroundStyle(p.muted).frame(width: 34, height: 34)
                }.buttonStyle(.soft)
            }
        case .airplay:
            #if os(iOS)
            AirPlayRoutePicker(tint: UIColor(p.muted))
                .frame(width: 26, height: 26)
            #else
            EmptyView()
            #endif
        }
    }

    private func plainBarButton(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system).font(.system(size: 16))
                .foregroundStyle(p.muted).frame(width: 34, height: 34)
                .contentShape(Rectangle().inset(by: -5))   // 44 pt touch target, same look
        }.buttonStyle(.soft)
        .symbolButtonAccessibility(system)
    }

    // MARK: Cover

    // MARK: Ambient player backdrop

    /// The full-bleed background behind the Now Playing screen.
    ///
    /// Apple-Music-style ambient mode layers several copies of the cover at different scales,
    /// slowly orbits/spins each, then blurs heavily and oversaturates — the fluid, morphing
    /// wash Apple gets in a Metal shader, approximated natively. Falls back to a single static
    /// blurred cover when the setting is off, Reduce Motion is on, nothing is playing, or the
    /// scene is inactive (so a backgrounded window isn't repainting at 30fps).
    @ViewBuilder private var playerBackdrop: some View {
        if AlbumTheme.hasBackground(album) {
            // Bespoke per-album skin (oil-slick chrome / ocean waves) behind the player.
            AlbumTheme.background(for: album, colors: themePalette)
                .task(id: album.id) { themePalette = await AlbumTheme.palette(for: album) }
        } else {
            // Keep drifting while paused (only stop under Reduce Motion, the setting, or when the
            // scene is inactive so a backgrounded window isn't repainting at 30fps).
            let animate = state.ambientPlayerBG && !reduceMotion && scenePhase == .active
            AmbientBackdrop(active: animate, page: p.page) { cover }
        }
    }

    @ViewBuilder private var cover: some View {
        if let img = coverImage {
            Image(platformImage: img).resizable()
        } else if let url = coverURL {
            CachedRemoteImage(url: url) { Rectangle().fill(album.cover) }
        } else {
            Rectangle().fill(album.cover)
        }
    }

    // MARK: Actions

    private func collapse() {
        // Reset the drag offset with a spring, but let the .zoom transition own the
        // shrink-back-to-pill animation (don't wrap `expanded` in withAnimation).
        withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) { dragOffset = 0 }
        player.expanded = false
    }

    private func openAlbum() {
        state.openedAlbumID = album.id
        collapse()
    }

    private func openArtist() {
        state.openedArtistSourceURL = player.current?.previewSourceURL
        state.openedArtist = artist
        collapse()
    }

    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}


/// What the customizable button right of the volume bar does on the Now Playing screen.
/// Persisted via AppState (`npVolumeAction`).
enum NPCornerAction: String, CaseIterable, Identifiable {
    case none, fx, slowedReverb, queue, airplay, share, addToPlaylist
    var id: String { rawValue }
    var label: String {
        switch self {
        case .none:          "Nothing"
        case .fx:            "Effects"
        case .slowedReverb:  "Slowed + Reverb"
        case .queue:         "Queue"
        case .airplay:       "AirPlay"
        case .share:         "Share"
        case .addToPlaylist: "Add to Playlist"
        }
    }
    var icon: String {
        switch self {
        case .none:          "circle.dashed"
        case .fx:            "slider.horizontal.3"
        case .slowedReverb:  "dial.medium"
        case .queue:         "list.bullet"
        case .airplay:       "airplayaudio"
        case .share:         "square.and.arrow.up"
        case .addToPlaylist: "music.note.list"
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

