import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    #if os(macOS)
    @EnvironmentObject var updater: UpdaterModel
    #endif
    // Derive the palette from the live system trait rather than an injected `\.palette` value: a
    // sheet's injected environment can go stale when the app toggles appearance while it's open, but
    // `\.colorScheme` follows the window trait reactively — so Settings recolours instantly.
    @Environment(\.colorScheme) private var scheme
    @Environment(\.openURL) private var openURL
    @Environment(\.colorSchemeContrast) private var contrast
    private var p: Palette { Palette(scheme: scheme, highContrast: contrast == .increased) }

    /// e.g. "1.0" from the bundle's CFBundleShortVersionString.
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    /// Cap the settings column so it stays readable (and centred) on wide windows.
    private static let contentMaxWidth: CGFloat = 860

    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var downloadedCount: Int { state.albums.filter { $0.isDownloaded }.count }

    @State private var discogsToken = MetadataPrefs.discogsToken ?? ""
    @State private var geniusToken = MetadataPrefs.geniusToken ?? ""
    @State private var autoEnrich = MetadataPrefs.autoEnrich
    @State private var creditsSource = MetadataPrefs.creditsSource

    // Profile
    @State private var cropImage: PlatformImage?
    @State private var showCrop = false
    @State private var pickingPhoto = false
    @State private var importingMusic = false
    @State private var shareCopied = false

    private var year: Int { Calendar.current.component(.year, from: Date()) }

    // iOS-only sheet toggle for the recap (macOS routes it via state.screen).
    @State private var showRecap = false
    @State private var confirmDisconnect = false
    @AppStorage("cabin.shareIncludesName") private var shareWithName = false
    @AppStorage("cabin.creditsOnCellular") private var creditsOnCellular = false
    private static var recapHookFired = false
    @State private var tripBudget = 15
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false
    @AppStorage("cabin.statsSync") private var statsSync = true

    /// Count of cloud-available imported albums not yet downloaded to this device.
    private var cloudPendingCount: Int {
        state.cloudCatalog.filter { item in !state.albums.contains { $0.id == item.id } }.count
    }

    var body: some View {
        Group {
            #if os(iOS)
            iosForm
            #else
            macBody
            #endif
        }
        #if os(macOS)
        .sheet(isPresented: $state.cloudSendOpen) {
            CloudSendView().environmentObject(state).environment(\.palette, p)
        }
        #endif
        .sheet(isPresented: $showCrop) {
            if let img = cropImage {
                ProfileCropSheet(image: img,
                                 onCancel: { showCrop = false; cropImage = nil },
                                 onCrop: { data in
                    state.profile.avatar = data
                    state.saveProfile()
                    showCrop = false
                    cropImage = nil
                })
            }
        }
        .fileImporter(isPresented: $pickingPhoto, allowedContentTypes: [.image]) { result in
            guard case let .success(url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let img = PlatformImage.load(contentsOf: url) {
                cropImage = img
                showCrop = true
            }
        }
        #if !os(macOS)
        .fileImporter(isPresented: $importingMusic,
                      allowedContentTypes: [.audio, .folder],
                      allowsMultipleSelection: true) { result in
            guard case let .success(urls) = result else { return }
            for url in urls { state.importSecurityScoped(url) }
        }
        .sheet(isPresented: $showRecap) {
            RecapView().environment(\.palette, p)
                .presentationDragIndicator(.visible)
        }
        // QA hook: YOIN_SETTINGS_RECAP opens the recap from Settings (once per launch).
        .task {
            guard ProcessInfo.processInfo.environment["YOIN_SETTINGS_RECAP"] != nil, !Self.recapHookFired else { return }
            Self.recapHookFired = true
            try? await Task.sleep(nanoseconds: 700_000_000)
            showRecap = true
        }
        #endif
    }

    private var macBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Pinned header — the title + close button stay on top while sections scroll beneath.
            header
                .padding(.horizontal, Space.s7)
                .frame(maxWidth: Self.contentMaxWidth)
                .frame(maxWidth: .infinity)          // centre the column on wide windows
                .padding(.top, Space.s7)
                .padding(.bottom, Space.s5)

            ScrollView {
                // Stack rhythm: cards are distinct sections → the large step (s6) between them.
                VStack(alignment: .leading, spacing: Space.s6) {
                    // Profile
                card("Profile", icon: "person.crop.circle") {
                    HStack(spacing: Space.s4) {
                        avatar
                        VStack(alignment: .leading, spacing: Space.s2) {
                            TextField("Your name", text: Binding(
                                get: { state.profile.name },
                                set: { state.profile.name = $0 }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(p.text)
                            .onSubmit { state.saveProfile() }
                            .frame(maxWidth: 220, alignment: .leading)
                            .accessibilityLabel("Your display name")

                            HStack(spacing: Space.s3) {
                                pillButton(state.profile.avatar == nil ? "Add photo" : "Change photo",
                                           subtle: true) { pickPhoto() }
                                if state.profile.avatar != nil {
                                    pillButton("Remove", subtle: true) {
                                        state.profile.avatar = nil; state.saveProfile()
                                    }
                                }
                            }
                        }
                        Spacer()
                    }
                    Divider().overlay(p.edgeSoft)
                    let recapButtons = HStack(spacing: Space.s3) {
                        pillButton("Open recap", subtle: true) {
                            withAnimation(.easeInOut(duration: 0.15)) { state.screen = .recap }
                        }
                        pillButton(shareCopied ? "Link copied" : "Share top 10") { shareTopTen() }
                    }
                    // Side-by-side where it fits (Mac/iPad); stacks on a narrow phone.
                    ViewThatFits(in: .horizontal) {
                        row("Your recap") { recapButtons }
                        VStack(alignment: .leading, spacing: Space.s3) {
                            Text("Your recap").font(.system(size: 14, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            recapButtons
                        }
                    }
                    note("Copies a private link — your listening data rides inside the URL, so nothing is uploaded. Each album links to Bandcamp so friends can support the artists.")
                }

                // Where your music comes from — opens the collection map.
                MapStatCard()

                // Listening stats — always-on counterpart to the year-end recap.
                ListeningStatsCard()

                // Appearance — visual theme picker.
                card("Appearance", icon: "paintbrush") {
                    HStack(spacing: Space.s3) {
                        choiceTile(title: "Light", selected: state.scheme == .light) {
                            themePreview(.light)
                        } action: { if state.scheme != .light { state.toggleScheme() } }
                        choiceTile(title: "Dark", selected: state.scheme == .dark) {
                            themePreview(.dark)
                        } action: { if state.scheme != .dark { state.toggleScheme() } }
                    }
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Ambient player background", isOn: $state.ambientPlayerBG)
                    note("Now Playing fills its background with slowly drifting, blurred copies of the cover — the Apple Music look. Off falls back to a single blurred cover. Automatically disabled under Reduce Motion.")
                }

                #if os(macOS)
                // Cover carousel — the macOS Crate coverflow style (iOS uses the cover wheel).
                card("Cover carousel", icon: "square.stack") {
                    HStack(spacing: Space.s3) {
                        ForEach(CrateStyle.allCases) { style in
                            choiceTile(title: style.label,
                                       subtitle: style.blurb,
                                       selected: state.crateStyle == style) {
                                carouselPreview(style)
                            } action: {
                                withAnimation(.easeInOut(duration: 0.2)) { state.crateStyle = style }
                            }
                        }
                    }
                }
                #endif

                // Slowed + Reverb (DJ mode)
                card("Slowed + Reverb", icon: "dial.medium") {
                    toggleRow("Slowed + reverb engine", isOn: $player.djMode)
                    note("Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch further and wrap it in reverb for that dreamy chopped-and-screwed sound. Speed also appears as a fader on Now Playing. Pitch & reverb apply to downloaded tracks.")
                    if player.djMode {
                        Divider().overlay(p.edgeSoft)
                        row("Speed") {
                            Text(String(format: "%.2f×", player.speed))
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                        }
                        Slider(value: $player.speed, in: 0.5...1.5, step: 0.01)
                            .accessibilityLabel("Playback speed")
                        // Scrolls horizontally so the preset row never clips its last pill on a
                        // narrow screen.
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: Space.s2) {
                                pillButton("0.80× slowed", subtle: true) { player.speed = 0.80 }
                                pillButton("0.75× screwed", subtle: true) { player.speed = 0.75 }
                                pillButton("1.0× reset", subtle: true) { player.speed = 1.0 }
                                pillButton("1.25× fast", subtle: true) { player.speed = 1.25 }
                            }
                        }

                        Divider().overlay(p.edgeSoft)
                        row("Extra pitch") {
                            Text(player.pitch == 0 ? "0 st"
                                 : String(format: "%+.0f st", player.pitch))
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                        }
                        Slider(value: $player.pitch, in: -12...12, step: 1)
                            .accessibilityLabel("Extra pitch, semitones")
                        note("An independent pitch shift on top of the speed drop — go lower for a deeper, more \u{201C}screwed\u{201D} timbre without changing the tempo.")

                        Divider().overlay(p.edgeSoft)
                        row("Reverb") {
                            Text(String(format: "%.0f%%", player.reverbMix))
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                        }
                        Slider(value: $player.reverbMix, in: 0...100, step: 1)
                            .accessibilityLabel("Reverb wet/dry mix")

                        Divider().overlay(p.edgeSoft)
                        HStack(spacing: Space.s2) {
                            pillButton("Slowed + reverb") {
                                player.speed = 0.80; player.pitch = 0; player.reverbMix = 40
                            }
                            pillButton("Dry reset", subtle: true) {
                                player.speed = 1.0; player.pitch = 0; player.reverbMix = 0
                            }
                        }
                    }
                }

                #if os(macOS)
                // Mini player — the macOS floating panel style (iOS has no floating panel).
                card("Mini player", icon: "pip") {
                    row("Style") {
                        HStack(spacing: 3) {
                            ForEach(MiniPlayerStyle.allCases) { s in miniStyleButton(s) }
                        }
                        .padding(3)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                    }
                    note("Cover = full-art card. Turntable = a spinning vinyl with the info beside it. Open it with the mini-player button in the player bar.")
                }
                #endif

                // Bandcamp
                card("Bandcamp", icon: "link") {
                    if state.isConnected {
                        row("Account") {
                            HStack(spacing: 7) {
                                Circle().fill(p.text).frame(width: 7, height: 7)
                                Text("Connected").font(.system(size: 13)).foregroundStyle(p.muted)
                            }
                            .accessibilityElement()
                            .accessibilityLabel("Account connected")
                        }
                        Divider().overlay(p.edgeSoft)
                        row("\(state.albums.filter { $0.source == .bandcamp }.count) albums synced") {
                            HStack(spacing: Space.s3) {
                                let syncing = state.sync == .syncing
                                Button { Task { await state.syncBandcamp(announce: true) } } label: {
                                    HStack(spacing: 6) {
                                        if syncing { OrbLoader(size: 14) }
                                        Text(syncing ? "Syncing…" : "Sync now").font(.system(size: 12, weight: .bold))
                                    }
                                    .foregroundStyle(p.accentInk)
                                    .padding(.vertical, 9).padding(.horizontal, Space.s4)
                                    .background(Capsule().fill(p.accent))
                                }
                                .buttonStyle(.soft).disabled(syncing)
                                pillButton("Disconnect", subtle: true) { state.disconnect() }
                            }
                        }
                        if !AppState.hiddenBandcamp.isEmpty {
                            Divider().overlay(p.edgeSoft)
                            row("\(AppState.hiddenBandcamp.count) removed album\(AppState.hiddenBandcamp.count == 1 ? "" : "s")") {
                                pillButton("Restore removed", subtle: true) { state.restoreRemovedBandcamp() }
                            }
                        }
                    } else {
                        row("Account") {
                            pillButton("Connect Bandcamp") { state.connect() }
                        }
                    }
                }

                // Import
                #if os(macOS)
                card("Import music", icon: "square.and.arrow.down") {
                    row("From your Mac") {
                        pillButton("Choose files or folder", subtle: true) { state.pickAndImport() }
                    }
                    Divider().overlay(p.edgeSoft)
                    row("From Apple Music") {
                        pillButton("Import purchased albums") { state.importFromAppleMusic() }
                    }
                    note("Pulls albums you own in the Apple Music app. Pick the whole library, an artist, or a single album. Track numbers in filenames are cleaned off titles automatically.")
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Send imported songs to iPhone", isOn: $cloudSyncImports)
                    if cloudSyncImports {
                        Divider().overlay(p.edgeSoft)
                        row("Albums to send") {
                            pillButton(state.cloudUploadedIDs.isEmpty ? "Choose albums"
                                       : "Choose albums (\(state.cloudUploadedIDs.count) sent)",
                                       subtle: true) { state.cloudSendOpen = true }
                        }
                    }
                    note("Pick which imported albums to put in your private iCloud so the iPhone app can download them. Uses your iCloud storage; Bandcamp albums aren't included (they re-download per device).")
                }
                #else
                card("Import music", icon: "square.and.arrow.down") {
                    row("From Files") {
                        pillButton("Choose files or folders", subtle: true) { importingMusic = true }
                    }
                    note("Import audio files, or an album folder, from the Files app or iCloud Drive. Track numbers in filenames are cleaned off titles automatically.")
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Sync imported songs from iCloud", isOn: $cloudSyncImports)
                        .onChange(of: cloudSyncImports) { _, on in if on { state.cloudSyncStartup() } }
                    if cloudSyncImports {
                        Divider().overlay(p.edgeSoft)
                        row("From your Mac") {
                            pillButton(cloudPendingCount > 0 ? "Choose songs (\(cloudPendingCount))" : "Choose songs",
                                       subtle: true) { state.cloudSyncOpen = true }
                        }
                    }
                    note("Pick which songs you imported on the Mac app to download here. Uses your iCloud storage.")
                }
                #endif

                // Metadata / credits
                card("Metadata", icon: "text.badge.checkmark") {
                    let creditsSegments = HStack(spacing: 3) {
                        ForEach(CreditsSource.allCases, id: \.self) { s in
                            sourceButton(s)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(p.glassFill))
                    .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                    #if os(macOS)
                    row("Credits source") { creditsSegments }
                    #else
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Credits source").font(.system(size: 14, weight: .medium))
                        creditsSegments.frame(maxWidth: .infinity)
                    }
                    #endif
                    note(creditsSource == .musicbrainz
                         ? "MusicBrainz — free, no account or token needed."
                         : creditsSource == .discogs
                         ? "Discogs — richest credits, but needs a token below."
                         : "Automatic — uses Discogs if you\u{2019}ve added a token, otherwise MusicBrainz.")
                    Divider().overlay(p.edgeSoft)
                    let tokenField = SecureField("paste token", text: $discogsToken)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 7).padding(.horizontal, Space.s3)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                        .accessibilityLabel("Discogs API token")
                        .onChange(of: discogsToken) { _, v in
                            MetadataPrefs.discogsToken = v.trimmingCharacters(in: .whitespaces)
                        }
                    #if os(macOS)
                    row("Discogs token") { tokenField.frame(width: 200) }
                    #else
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Discogs token").font(.system(size: 14, weight: .medium))
                        tokenField.frame(maxWidth: .infinity)
                    }
                    #endif
                    note("Free at discogs.com/settings/developers — enables full personnel credits (Tidal-style). Without it, covers & names still come from iTunes.")
                    Divider().overlay(p.edgeSoft)
                    let geniusField = SecureField("paste token", text: $geniusToken)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12, design: .monospaced))
                        .padding(.vertical, 7).padding(.horizontal, Space.s3)
                        .background(Capsule().fill(p.glassFill))
                        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                        .accessibilityLabel("Genius API token")
                        .onChange(of: geniusToken) { _, v in
                            MetadataPrefs.geniusToken = v.trimmingCharacters(in: .whitespaces)
                        }
                    #if os(macOS)
                    row("Genius token") { geniusField.frame(width: 200) }
                    #else
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Genius token").font(.system(size: 14, weight: .medium))
                        geniusField.frame(maxWidth: .infinity)
                    }
                    #endif
                    note("Free at genius.com/api-clients — create a client and paste its Client Access Token. Powers the per-song credits in an album\u{2019}s Credits.")
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Auto-enrich imports", isOn: $autoEnrich)
                        .onChange(of: autoEnrich) { _, v in MetadataPrefs.autoEnrich = v }
                    note("On import: fetch cover art, clean up the track/album name, and pull credits.")
                }

                // Downloads
                card("Downloads", icon: "arrow.down.circle") {
                    #if os(macOS)
                    row("Folder") {
                        pillButton("Reveal in Finder") {
                            try? FileManager.default.createDirectory(at: AppState.libraryFolder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(AppState.libraryFolder)
                        }
                    }
                    #else
                    // iOS: downloads are Files-app-visible; no reveal button needed.
                    row("Folder") { EmptyView() }
                    #endif
                    Text(AppState.libraryFolder.path)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted2)
                    Divider().overlay(p.edgeSoft)
                    row("\(downloadedCount) downloaded · \(downloadableCount) remaining") {
                        pillButton("Download all in FLAC") { state.downloadAll() }
                            .opacity(downloadableCount == 0 ? 0.4 : 1)
                            .disabled(downloadableCount == 0)
                    }
                    note("Highest quality available, saved offline. Streaming is 128 kbps.")
                }

                // About
                card("About", icon: "info.circle") {
                    row("Cabin") {
                        HStack(spacing: Space.s3) {
                            #if os(macOS)
                            Text("v\(appVersion) · macOS").font(.system(size: 12)).foregroundStyle(p.muted)
                            pillButton("Check for updates", subtle: true) {
                                updater.checkForUpdates()
                            }
                            .disabled(!updater.canCheckForUpdates)
                            #else
                            // iOS: the App Store handles updates.
                            Text("v\(appVersion) · iOS").font(.system(size: 12)).foregroundStyle(p.muted)
                            #endif
                        }
                    }
                    Divider().overlay(p.edgeSoft)
                    row("Release notes") {
                        pillButton("What's new", subtle: true) {
                            state.showWhatsNew = true
                        }
                    }
                    note("The highlights from the latest update — the same card Cabin shows you after it updates.")
                    Divider().overlay(p.edgeSoft)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Thanks").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                        note("Thanks to all my friends at 22 for their help and support. Everything at btbr is made with love — hope you'll like the app.")
                        note("— buildtoberemembered")
                    }
                }
                }
                .padding(.horizontal, Space.s7)
                .padding(.bottom, Space.s7)
                .frame(maxWidth: Self.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)          // centre the column on wide windows
            }
            .scrollIndicators(.hidden)
        }
    }

    // MARK: iOS — native grouped Form

    #if os(iOS)
    private var iosForm: some View {
        Form {
            // Profile — tappable card that pushes the full profile screen.
            Section {
                NavigationLink {
                    ProfileDetailView()
                } label: {
                    HStack(spacing: Space.s4) {
                        avatar.frame(width: 60, height: 60).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(state.profile.hasName ? state.profile.name : "Your name")
                                .font(.title2.bold())
                                .foregroundStyle(state.profile.hasName ? p.text : p.muted)
                            Text(state.profile.about.isEmpty
                                 ? "Add a photo, name and about"
                                 : state.profile.about)
                                .font(.subheadline)
                                .foregroundStyle(p.muted)
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, Space.s2)
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Edit your profile")
                }
            }

            // You — recap, map, stats, share (icons give affordance in the monochrome theme).
            Section {
                Button { showRecap = true } label: {
                    Label("Your recap", systemImage: "sparkles")
                }
                Button { state.showCollectionMap = true } label: {
                    Label("Collection map", systemImage: "globe.europe.africa.fill")
                }
                NavigationLink { LazyView { statsScreen } } label: {
                    Label("Listening stats", systemImage: "chart.bar.fill")
                }
                Button { shareTopTen() } label: {
                    Label(shareCopied ? "Link copied" : "Share top 10",
                          systemImage: shareCopied ? "checkmark" : "square.and.arrow.up")
                        .contentTransition(.symbolEffect(.replace))
                }
                Toggle("Include my name when sharing", isOn: $shareWithName)
            } header: { Text("You") } footer: {
                Text("Share copies a private link — your listening data rides inside the URL, so nothing is uploaded.")
            }

            // Playback
            Section {
                NavigationLink { nowPlayingScreen } label: { Label("Now Playing", systemImage: "play.circle") }
                NavigationLink { equalizerScreen } label: { Label("Equalizer", systemImage: "slider.horizontal.3") }
                NavigationLink { djScreen } label: { Label("Slowed + Reverb", systemImage: "dial.medium") }
                NavigationLink { appearanceScreen } label: { Label("Appearance", systemImage: "paintbrush") }
            } header: { Text("Playback") }

            // Library
            Section {
                NavigationLink { LazyView { bandcampScreen } } label: {
                    LabeledContent {
                        Text(state.isConnected ? "Connected" : "Not connected").foregroundStyle(p.muted)
                    } label: {
                        Label("Bandcamp", systemImage: "link")
                    }
                }
                Button { importingMusic = true } label: { Label("Import music", systemImage: "square.and.arrow.down") }
                // Pushed, not a sheet: Settings is itself a sheet, so a second sheet from the
                // root can't present until Settings closes.
                NavigationLink { CloudSyncView(standalone: false) } label: {
                    LabeledContent {
                        if cloudPendingCount > 0 { Text("\(cloudPendingCount)").foregroundStyle(p.muted) }
                    } label: {
                        Label("Songs from your Mac", systemImage: "icloud.and.arrow.down")
                    }
                }
                NavigationLink { LazyView { downloadsScreen } } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                // Lazy: a NavigationLink builds its destination with the row, and this one reads the
                // whole listening history — it ran on every Settings redraw.
                NavigationLink { LazyView { tripPrepScreen } } label: { Label("Prep for trip", systemImage: "airplane") }
                NavigationLink { LazyView { libraryHealthScreen } } label: { Label("Library health", systemImage: "stethoscope") }
                NavigationLink { metadataScreen } label: { Label("Metadata", systemImage: "text.badge.plus") }
            } header: { Text("Library") } footer: {
                if !state.isOnline { Text("You're offline — streaming is paused; downloaded music still plays.") }
            }

            Section {
                Toggle(isOn: $statsSync) { Label("Share stats & profile", systemImage: "icloud") }
                    .onChange(of: statsSync) { _, on in if on { state.syncStats() } }
            } footer: {
                Text("Your listening history, name and photo stay in step with Cabin on your Macs through your private iCloud — so recaps, play counts and stats include every device. Songs aren't included.")
            }

            // About
            Section {
                NavigationLink { aboutScreen } label: { Label("About", systemImage: "info.circle") }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(p.accent)
    }

    // MARK: iOS — pushed detail screens (keep the top level short and scannable)

    @ViewBuilder private var statsScreen: some View {
        ScrollView {
            VStack(spacing: Space.s5) {
                MapStatCard()
                ListeningStatsCard(asScreen: true)
            }
            .padding(Space.s4)
            .frame(maxWidth: .infinity)
        }
        .background(p.page.ignoresSafeArea())
        .navigationTitle("Listening stats")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var nowPlayingScreen: some View {
        Form {
            Section {
                Picker("Style", selection: $state.nowPlayingStyle) {
                    ForEach(NowPlayingStyle.allCases) { Text($0.label).tag($0) }
                }
                // The corner designer is a native menu-pill Picker in the SAME section as the
                // style picker (so they read as a matched pair), with the live phone mockup below.
                if state.nowPlayingStyle == .panels {
                    Picker("Top-right button", selection: $state.npCornerAction) {
                        ForEach(NPCornerAction.allCases) { a in
                            Label(a.label, systemImage: a == .none ? "circle.dashed" : a.icon).tag(a)
                        }
                    }
                }
                // The button to the right of the volume bar (mirrors the heart on the left) —
                // customizable in both styles. AirPlay by default.
                Picker("Volume-bar button", selection: $state.npVolumeAction) {
                    ForEach(NPCornerAction.allCases) { a in
                        Label(a.label, systemImage: a == .none ? "circle.dashed" : a.icon).tag(a)
                    }
                }
                // One live mockup reflects both the corner action and the volume-bar button.
                VStack(spacing: Space.s4) {
                    cornerPhoneMockup
                }
                .padding(.vertical, Space.s2)
                .frame(maxWidth: .infinity)
                .fixedSize(horizontal: false, vertical: true)
                .listRowBackground(Color.clear)
            } footer: {
                Text(state.nowPlayingStyle == .panels
                     ? "\(state.nowPlayingStyle.blurb) The top-right corner and the volume-bar button (right of the heart) each carry a quick action."
                     : "\(state.nowPlayingStyle.blurb) The volume-bar button (right of the heart) carries a quick action — AirPlay by default.")
            }
        }
        .navigationTitle("Now Playing")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    // MARK: Corner-action visual picker

    // Full logical iPhone-15 point size; the real screen is designed at this size then scaled
    // down, so its layout/proportions are always correct (never hand-cramped).
    private let mockDesignW: CGFloat = 393
    private let mockDesignH: CGFloat = 852
    private let mockTargetW: CGFloat = 150

    /// A real, dimmed Now-Playing screen inside an iPhone bezel, whose top-right button reflects
    /// the chosen action live.
    private var cornerPhoneMockup: some View {
        let scale = mockTargetW / mockDesignW
        let screenRadius: CGFloat = 56 * scale
        let bezel: CGFloat = 7
        // Drive the layout size from a Color.clear box (a definite 150×~325); the scaled full-size
        // screen rides in an overlay, which never contributes to layout — so `scaleEffect`'s
        // 393×852 layout footprint can't leak out and inflate the row.
        return Color.clear
            .frame(width: mockTargetW, height: mockDesignH * scale)
            .overlay {
                nowPlayingFullPreview
                    .frame(width: mockDesignW, height: mockDesignH)
                    .scaleEffect(scale)
            }
            .clipShape(RoundedRectangle(cornerRadius: screenRadius, style: .continuous))
            .padding(bezel)
            .background(RoundedRectangle(cornerRadius: screenRadius + bezel, style: .continuous).fill(.black))
            .overlay(RoundedRectangle(cornerRadius: screenRadius + bezel, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 22, y: 12)
            .animation(.spring(response: 0.32, dampingFraction: 0.7), value: state.npCornerAction)
            .animation(.spring(response: 0.32, dampingFraction: 0.7), value: state.npVolumeAction)
            .animation(.spring(response: 0.32, dampingFraction: 0.7), value: state.nowPlayingStyle)
    }

    /// The panels Now-Playing screen laid out at full phone size (dim + live corner button
    /// included), for `cornerPhoneMockup` to scale down. Static / non-interactive.
    private var nowPlayingFullPreview: some View {
        let album = previewAlbum
        let title = player.current?.title ?? album.title
        let artist = player.current?.artist ?? album.artist
        return ZStack {
            AmbientBackdrop(active: false, page: p.page) { AlbumArt(album: album, corner: 0) }
            VStack(spacing: 0) {
                Color.clear.frame(height: 40)                         // status-bar space
                HStack {
                    previewCircle("chevron.down")
                    Spacer()
                    previewCircle("chevron.down").opacity(0)          // reserve; live button sits above the dim
                }.padding(.horizontal, 22)
                Spacer(minLength: 0)
                AlbumArt(album: album, corner: 18)
                    .frame(width: mockDesignW * 0.66, height: mockDesignW * 0.66)
                    .shadow(color: .black.opacity(0.16), radius: 20, y: 8)
                HStack(spacing: 7) {
                    ForEach(0..<3, id: \.self) { i in
                        Circle().fill(i == 1 ? p.text : p.text.opacity(0.25)).frame(width: 7, height: 7)
                    }
                }.padding(.top, 18)
                Spacer(minLength: 0)
                VStack(spacing: 6) {
                    Text(title).font(.system(size: 24, weight: .bold)).kerning(-0.4).lineLimit(1)
                    Text(artist).font(.system(size: 15)).foregroundStyle(p.muted).lineLimit(1)
                }.padding(.horizontal, 24)
                VStack(spacing: 8) {
                    Capsule().fill(p.text.opacity(0.22)).frame(height: 4)
                        .overlay(alignment: .leading) { Circle().fill(p.text).frame(width: 12, height: 12) }
                    HStack { Text("0:00"); Spacer(); Text(previewDuration) }
                        .font(.system(size: 12, design: .monospaced)).foregroundStyle(p.muted2)
                }.padding(.horizontal, 26).padding(.top, 28)
                HStack(spacing: 44) {
                    Image(systemName: "backward.fill").font(.system(size: 22))
                    Image(systemName: "play.circle.fill").font(.system(size: 64))
                    Image(systemName: "forward.fill").font(.system(size: 22))
                }.foregroundStyle(p.text).padding(.top, 30)
                Spacer(minLength: 0)
                HStack(spacing: 14) {
                    Image(systemName: "heart").foregroundStyle(p.muted)
                    Image(systemName: "speaker.fill")
                    Capsule().fill(p.text.opacity(0.28)).frame(height: 4)
                        .overlay(alignment: .leading) { Capsule().fill(p.text).frame(width: 150, height: 4) }
                    Image(systemName: "speaker.wave.3.fill")
                    // The customizable volume-bar button, mirroring the heart on the left.
                    if state.npVolumeAction != .none {
                        Image(systemName: state.npVolumeAction.icon).foregroundStyle(p.muted)
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.bounce, value: state.npVolumeAction)
                    }
                }.font(.system(size: 13)).foregroundStyle(p.text.opacity(0.6))
                    .padding(.horizontal, 26).padding(.bottom, 40)
            }
            .foregroundStyle(p.text)
            // Dim the whole screen, then float the Dynamic Island + live corner button on top.
            Rectangle().fill(.black.opacity(0.3))
            VStack(spacing: 0) {
                Capsule().fill(.black).frame(width: 118, height: 34).padding(.top, 14)
                HStack(spacing: 8) {
                    Spacer()
                    // Panels frees the corner for the chosen action; disc keeps Lyrics + Credits.
                    if state.nowPlayingStyle == .panels {
                        cornerLiveButton
                    } else {
                        liveCircle("quote.bubble")
                        liveCircle("person.2.fill")
                    }
                }.padding(.horizontal, 22).padding(.top, 6)
                Spacer()
            }
        }
    }

    /// A header glyph floated above the mockup's dim so it reads as "live" (matches `cornerLiveButton`).
    private func liveCircle(_ system: String) -> some View {
        Image(systemName: system).font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(Circle().fill(.white.opacity(0.18)))
            .overlay(Circle().strokeBorder(.white.opacity(0.45), lineWidth: 1.5))
    }

    /// The album shown in the preview — resolved exactly like the real Now-Playing screen so it
    /// mirrors what's actually loaded.
    private var previewAlbum: Album {
        if let id = player.current?.albumID, let a = state.album(id: id) { return a }
        return state.nowPlayingAlbum ?? state.current
    }

    private func previewCircle(_ system: String) -> some View {
        Image(systemName: system).font(.system(size: 16, weight: .semibold)).foregroundStyle(p.text)
            .frame(width: 44, height: 44)
            .background(Circle().fill(p.glassFill))
            .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private var previewDuration: String {
        let d = player.duration
        guard d.isFinite, d > 0 else { return "0:00" }
        let s = Int(d)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// The native-looking corner button that swaps its glyph (and pulses) as the action changes.
    private var cornerLiveButton: some View {
        let none = state.npCornerAction == .none
        return Image(systemName: none ? "circle.dashed" : state.npCornerAction.icon)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(.white.opacity(none ? 0.55 : 1))
            .frame(width: 44, height: 44)
            .background(Circle().fill(.white.opacity(none ? 0.06 : 0.18)))
            .overlay(Circle().strokeBorder(.white.opacity(none ? 0.25 : 0.45), lineWidth: 1.5))
            .contentTransition(.symbolEffect(.replace))
            .symbolEffect(.bounce, value: state.npCornerAction)
    }

    @ViewBuilder private var appearanceScreen: some View {
        Form {
            Section {
                Picker("Theme", selection: Binding(
                    get: { state.scheme },
                    set: { if $0 != state.scheme { state.toggleScheme() } })) {
                    Text("Light").tag(ColorScheme.light)
                    Text("Dark").tag(ColorScheme.dark)
                }
                .pickerStyle(.segmented)
            }
            Section {
                Toggle("Ambient player background", isOn: $state.ambientPlayerBG)
            } footer: {
                Text("Now Playing fills its background with slowly drifting, blurred copies of the cover — the Apple Music look. Off falls back to a single blurred cover. Automatically disabled under Reduce Motion.")
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var equalizerScreen: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $player.eqEnabled)
                Picker("Preset", selection: $player.eqPresetName) {
                    Text("Auto").tag("Auto")
                    ForEach(EQ.presets) { Text($0.name).tag($0.name) }
                    Text("Custom").tag("Custom")
                }
                if player.eqEnabled {
                    EQEditor(gains: player.eqGains) { band, db in player.setEQBand(band, db) }
                        .environment(\.palette, p)
                        .padding(.vertical, Space.s2)
                }
            } footer: {
                Text("A 10-band graphic EQ. “Auto” picks a curve from the album’s genre; drag any band for a custom sound.")
            }
        }
        .navigationTitle("Equalizer")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var djScreen: some View {
        Form {
            Section {
                Toggle("Slowed + reverb engine", isOn: $player.djMode)
            } footer: {
                Text("Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch further and wrap it in reverb for that dreamy chopped-and-screwed sound. Pitch & reverb apply to downloaded tracks.")
            }
            if player.djMode {
                Section("Speed") {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text(String(format: "%.2f×", player.speed))
                            .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                    }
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
                    HStack {
                        Text("Extra pitch")
                        Spacer()
                        Text(player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch))
                            .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                    }
                    Slider(value: $player.pitch, in: -12...12, step: 1)
                        .accessibilityLabel("Extra pitch, semitones")
                } footer: {
                    Text("An independent pitch shift on top of the speed drop — go lower for a deeper, more “screwed” timbre without changing the tempo.")
                }
                Section("Reverb") {
                    HStack {
                        Text("Mix")
                        Spacer()
                        Text(String(format: "%.0f%%", player.reverbMix))
                            .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                    }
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
        .navigationTitle("Slowed + Reverb")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var bandcampScreen: some View {
        Form {
            Section {
                if state.isConnected {
                    LabeledContent("Account", value: "Connected")
                    let syncing = state.sync == .syncing
                    Button {
                        Task { await state.syncBandcamp(announce: true) }
                    } label: {
                        HStack {
                            Text(syncing ? "Syncing…" : "Sync now")
                            if syncing { Spacer(); OrbLoader(size: 14) }
                        }
                    }.disabled(syncing)
                    if !AppState.hiddenBandcamp.isEmpty {
                        Button("Restore \(AppState.hiddenBandcamp.count) removed album\(AppState.hiddenBandcamp.count == 1 ? "" : "s")") {
                            state.restoreRemovedBandcamp()
                        }
                    }
                    Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                        .confirmationDialog("Disconnect Bandcamp?", isPresented: $confirmDisconnect,
                                            titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) { state.disconnect() }
                        } message: {
                            Text("Your Bandcamp albums leave this library until you reconnect. Downloads, playlists and liked songs come back when you sign in again.")
                        }
                } else {
                    Button("Connect Bandcamp") { state.connect() }
                }
            } footer: {
                if state.isConnected {
                    Text("\(state.albums.filter { $0.source == .bandcamp }.count) albums synced.")
                }
            }
        }
        .navigationTitle("Bandcamp")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var metadataScreen: some View {
        Form {
            Section {
                Picker("Credits source", selection: Binding(
                    get: { creditsSource },
                    set: { creditsSource = $0; MetadataPrefs.creditsSource = $0 })) {
                    ForEach(CreditsSource.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                SecureField("Discogs token", text: $discogsToken)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onChange(of: discogsToken) { _, v in
                        MetadataPrefs.discogsToken = v.trimmingCharacters(in: .whitespaces)
                    }
                SecureField("Genius token", text: $geniusToken)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                    .onChange(of: geniusToken) { _, v in
                        MetadataPrefs.geniusToken = v.trimmingCharacters(in: .whitespaces)
                    }
                Toggle("Auto-enrich imports", isOn: $autoEnrich)
                    .onChange(of: autoEnrich) { _, v in MetadataPrefs.autoEnrich = v }
            } footer: {
                Text("Discogs/Genius tokens are free and unlock full personnel credits. On import, Cabin fetches cover art, cleans names, and pulls credits.")
            }
            Section {
                Toggle("Fetch credits on cellular", isOn: $creditsOnCellular)
            } header: { Text("Credit profiles") } footer: {
                Text("Cabin slowly gathers who played on, produced and wrote your music, so tapping a credited name shows everything they did in your library. It only works while Cabin is open and not in Low Power Mode — and on Wi-Fi unless this is on.")
            }
        }
        .navigationTitle("Metadata")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var downloadsScreen: some View {
        Form {
            Section {
                Button("Download all in FLAC") { state.downloadAll() }
                    .disabled(downloadableCount == 0)
            } footer: {
                Text("\(downloadedCount) downloaded · \(downloadableCount) remaining. Highest quality available, saved to Files. Streaming is 128 kbps.")
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var tripPrepScreen: some View {
        let candidates = state.tripPrepCandidates(count: tripBudget)
        let bytes = candidates.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }
        let sizeText = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        Form {
            Section {
                Stepper(value: $tripBudget, in: 5...60, step: 5) {
                    Text("Album budget: \(tripBudget)")
                }
                LabeledContent("Ready to download", value: "\(candidates.count) album\(candidates.count == 1 ? "" : "s")")
                LabeledContent("Estimated size", value: sizeText)
            } footer: {
                Text("A mix of your most-played, recently-played, and a few never-heard records — downloaded as FLAC for offline listening.")
            }
            Section {
                if let tp = state.tripPrep {
                    HStack { Text("Downloading… \(tp.done)/\(tp.total)"); Spacer(); ProgressView() }
                } else {
                    Button {
                        state.prepForTrip(count: tripBudget)
                    } label: { Label("Download \(candidates.count) album\(candidates.count == 1 ? "" : "s")", systemImage: "airplane.departure") }
                    .disabled(candidates.isEmpty)
                }
            } footer: {
                Text("\(state.offlineAlbums.count) album\(state.offlineAlbums.count == 1 ? "" : "s") already offline.")
            }
        }
        .navigationTitle("Prep for trip")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var libraryHealthScreen: some View {
        Form {
            switch state.health {
            case .idle:
                Section { HStack { Spacer(); ProgressView("Scanning…"); Spacer() } }
            case .done(let issues):
                if issues.isEmpty {
                    Section {
                        ContentUnavailableView("Everything looks healthy", systemImage: "checkmark.seal.fill",
                                               description: Text("Every album has a source that can play."))
                    }
                } else {
                    Section {
                        ForEach(issues) { issue in
                            HStack(spacing: Space.s3) {
                                Image(systemName: issue.kind == .missingFile ? "externaldrive.badge.xmark" : "exclamationmark.triangle")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                                    Text("\(issue.artist) · \(issue.reason)").font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                if issue.canRedownload {
                                    Button("Fix") {
                                        if let a = state.album(id: issue.id) { state.download(a) }
                                    }.buttonStyle(.borderless)
                                }
                            }
                        }
                    } header: { Text("\(issues.count) issue\(issues.count == 1 ? "" : "s")") }
                }
            }
        }
        .navigationTitle("Library health")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
        .task { state.scanLibraryHealth() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { state.scanLibraryHealth() } label: { Image(systemName: "arrow.clockwise") }
            }
        }
    }

    @ViewBuilder private var aboutScreen: some View {
        Form {
            Section {
                LabeledContent("Version", value: "v\(appVersion) · iOS")
                Button("What's new") { state.showWhatsNew = true }
            } footer: {
                Text("Everything at btbr is made with love — hope you'll like the app.\n\nA big thank you to everyone at 22, and especially Rayane, for the push in everyday life.\n— buildtoberemembered")
            }
            Section {
                Link(destination: URL(string: "https://buymeacoffee.com/builttoberemembered")!) {
                    Label("Buy me a coffee", systemImage: "cup.and.saucer.fill")
                }
            } header: {
                Text("Support")
            } footer: {
                Text("Cabin is made by one person. If it earns a spot in your rotation, a coffee keeps it going 💛")
            }
            Section {
                Button {
                    let subject = "[Cabin] — hello"
                        .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                    if let url = URL(string: "mailto:TalkToBtbr@pm.me?subject=\(subject)") {
                        openURL(url)
                    }
                } label: {
                    Label("Contact", systemImage: "envelope.fill")
                }
            } header: {
                Text("Contact")
            } footer: {
                Text("Questions, bugs, or just to say hi? Drop me a line — it opens a pre-addressed email.")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }
    #endif

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Settings").font(.system(size: 26, weight: .bold)).kerning(-0.4)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            #if os(macOS)
            // iOS reaches Settings via the tab bar, so no close button is needed.
            IconButton(system: "xmark") {
                withAnimation(.easeInOut(duration: 0.15)) { state.screen = .crate }
            }
            .accessibilityLabel("Close settings")
            #endif
        }
    }

    // MARK: Profile helpers

    private var avatar: some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill()
                    .clipShape(Circle())
            } else {
                Image(systemName: "person.fill")
                    .font(.system(size: 26)).foregroundStyle(p.muted2)
            }
            Circle().strokeBorder(p.edgeSoft, lineWidth: 1)
        }
        .frame(width: 72, height: 72)
        .accessibilityHidden(true)
    }

    private func pickPhoto() { pickingPhoto = true }

    private func shareTopTen() {
        let recap = RecapBuilder.build(year: year, albums: state.albums)
        // Your name rides in the link only if you opt in (it may be a real name, and the link is
        // copied to a clipboard that syncs across devices).
        guard let url = RecapShare.url(for: recap, name: shareWithName ? state.profile.name : "") else { return }
        PlatformPasteboard.copy(url.absoluteString)
        withAnimation(.easeOut(duration: 0.15)) { shareCopied = true }
        Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(.easeOut(duration: 0.2)) { shareCopied = false }
        }
    }

    // MARK: Building blocks

    /// A titled section card. The icon makes sections scannable at a glance.
    private func card(_ title: String, icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s2) {
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(p.muted2).frame(width: 16)
                Text(title.uppercased()).font(.system(size: 11, weight: .bold)).kerning(1)
                    .foregroundStyle(p.muted2)
            }
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)

            // Related controls inside a card → the small step (s3) between them.
            VStack(alignment: .leading, spacing: Space.s3) { content() }
                .padding(Space.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
                .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        }
    }

    private func row(_ label: String, @ViewBuilder _ trailing: () -> some View) -> some View {
        HStack {
            Text(label).font(.system(size: 14, weight: .medium))
            Spacer()
            trailing()
        }
    }

    /// A labelled toggle — the label is the control's accessible name.
    private func toggleRow(_ label: String, isOn: Binding<Bool>) -> some View {
        row(label) {
            Toggle("", isOn: isOn).labelsHidden()
                .accessibilityLabel(label)
        }
    }

    /// Small explanatory caption. Muted, but ≥ the contrast floor for secondary text.
    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(p.muted2)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A big, visual pick-one tile. Selected state is shown by BOTH an accent border and a
    /// checkmark (never colour alone), and it exposes the `.isSelected` trait to VoiceOver.
    private func choiceTile(title: String,
                            subtitle: String? = nil,
                            selected: Bool,
                            @ViewBuilder preview: () -> some View,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: Space.s3) {
                preview()
                    .frame(height: 60)
                    .frame(maxWidth: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(p.page))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15))
                        .foregroundStyle(selected ? p.accent : p.muted2)
                }
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(p.muted2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Space.s3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selected ? p.glassFill : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(selected ? p.accent : p.edgeSoft, lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.soft)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle ?? "")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    // MARK: Tile previews

    private func themePreview(_ scheme: ColorScheme) -> some View {
        let pal = Palette(scheme: scheme)
        return ZStack {
            pal.page
            VStack(alignment: .leading, spacing: 4) {
                RoundedRectangle(cornerRadius: 3).fill(pal.text).frame(width: 34, height: 6)
                RoundedRectangle(cornerRadius: 3).fill(pal.muted).frame(width: 24, height: 5)
                Capsule().fill(pal.accent).frame(width: 18, height: 8)
            }
        }
    }

    @ViewBuilder
    private func carouselPreview(_ style: CrateStyle) -> some View {
        switch style {
        case .coverflow:
            // Three covers fanned to the right.
            ZStack {
                ForEach(0..<3, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(p.text.opacity(0.9 - Double(i) * 0.28))
                        .frame(width: 30, height: 30)
                        .rotation3DEffect(.degrees(-28), axis: (x: 0, y: 1, z: 0))
                        .offset(x: CGFloat(i) * 14 - 10)
                        .zIndex(Double(3 - i))
                }
            }
        case .vinyl:
            // A disc slipped out to the left of a sleeve.
            ZStack {
                Circle().fill(Color.black)
                    .overlay(Circle().fill(p.text).frame(width: 10, height: 10))
                    .overlay(Circle().strokeBorder(p.text.opacity(0.15), lineWidth: 1).padding(4))
                    .frame(width: 34, height: 34)
                    .offset(x: -14)
                RoundedRectangle(cornerRadius: 3).fill(p.text.opacity(0.9))
                    .frame(width: 30, height: 30)
                    .offset(x: 8)
            }
        case .spread:
            // Many covers spread evenly, shrinking little.
            ZStack {
                ForEach(0..<5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(p.text.opacity(0.9 - Double(i) * 0.15))
                        .frame(width: 24, height: 24)
                        .rotation3DEffect(.degrees(-22), axis: (x: 0, y: 1, z: 0))
                        .offset(x: CGFloat(i) * 12 - 24)
                        .zIndex(Double(5 - i))
                }
            }
        }
    }

    private func miniStyleButton(_ s: MiniPlayerStyle) -> some View {
        let on = state.miniPlayerStyle == s
        return Button {
            state.miniPlayerStyle = s
        } label: {
            Text(s.label).font(.system(size: 12, weight: .semibold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(on ? p.text : p.muted)
                .padding(.vertical, 6).padding(.horizontal, 14)
                .background(Capsule().fill(on ? p.glassFill : .clear)
                    .overlay(Capsule().strokeBorder(on ? p.edge : .clear, lineWidth: 1)))
                .hoverHighlight(active: on)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityLabel(s.label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func sourceButton(_ s: CreditsSource) -> some View {
        let on = creditsSource == s
        return Button {
            creditsSource = s
            MetadataPrefs.creditsSource = s
        } label: {
            Text(s.label).font(.system(size: 12, weight: .semibold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(on ? p.text : p.muted)
                .padding(.vertical, 6).padding(.horizontal, 14)
                .background(Capsule().fill(on ? p.glassFill : .clear)
                    .overlay(Capsule().strokeBorder(on ? p.edge : .clear, lineWidth: 1)))
                .hoverHighlight(active: on)
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.small, brighten: 0))
        .accessibilityLabel(s.label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func pillButton(_ label: String, subtle: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .bold))
                .lineLimit(1).fixedSize()
                .foregroundStyle(subtle ? p.muted : p.accentInk)
                .padding(.vertical, 9).padding(.horizontal, Space.s4)
                .background(Capsule().fill(subtle ? p.glassFill : p.accent))
                .overlay(Capsule().strokeBorder(subtle ? p.edgeSoft : .clear, lineWidth: 1))
        }.buttonStyle(.soft)
    }
}
