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
                // Appearance — visual theme picker.
                card("Appearance", icon: "paintbrush") {
                    if AppState.lightModeEnabled {
                    HStack(spacing: Space.s3) {
                        choiceTile(title: "Light", selected: state.scheme == .light) {
                            themePreview(.light)
                        } action: { if state.scheme != .light { state.toggleScheme() } }
                        choiceTile(title: "Dark", selected: state.scheme == .dark) {
                            themePreview(.dark)
                        } action: { if state.scheme != .dark { state.toggleScheme() } }
                    }
                    Divider().overlay(p.edgeSoft)
                    }
                    toggleRow("Ambient player background", isOn: $state.ambientPlayerBG)
                    note("Now Playing fills its background with slowly drifting, blurred copies of the cover — the Apple Music look. Off falls back to a single blurred cover. Automatically disabled under Reduce Motion.")
                }

                // Slowed + Reverb (DJ mode)
                card("Slowed + Reverb", icon: "dial.medium") {
                    toggleRow("Slowed + reverb engine", isOn: $player.djMode)
                    note("Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch further and wrap it in reverb for that dreamy chopped-and-screwed sound. Speed also appears as a fader on Now Playing. Pitch & reverb apply to downloaded tracks.")
                    if player.djMode {
                        Divider().overlay(p.edgeSoft)
                        row("Speed") {
                            Text(String(format: "%.2f×", player.speed))
                                .scaledFont(13, design: .monospaced).foregroundStyle(p.muted)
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
                                .scaledFont(13, design: .monospaced).foregroundStyle(p.muted)
                        }
                        Slider(value: $player.pitch, in: -12...12, step: 1)
                            .accessibilityLabel("Extra pitch, semitones")
                        note("An independent pitch shift on top of the speed drop — go lower for a deeper, more \u{201C}screwed\u{201D} timbre without changing the tempo.")

                        Divider().overlay(p.edgeSoft)
                        row("Reverb") {
                            Text(String(format: "%.0f%%", player.reverbMix))
                                .scaledFont(13, design: .monospaced).foregroundStyle(p.muted)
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
                                Text("Connected").scaledFont(13).foregroundStyle(p.muted)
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
                                        Text(syncing ? "Syncing…" : "Sync now").scaledFont(12, weight: .bold)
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
                        Text("Credits source").scaledFont(14, weight: .medium)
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
                        .scaledFont(12, design: .monospaced)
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
                        Text("Discogs token").scaledFont(14, weight: .medium)
                        tokenField.frame(maxWidth: .infinity)
                    }
                    #endif
                    note("Free at discogs.com/settings/developers — enables full personnel credits (Tidal-style). Without it, covers & names still come from iTunes.")
                    Divider().overlay(p.edgeSoft)
                    let geniusField = SecureField("paste token", text: $geniusToken)
                        .textFieldStyle(.plain)
                        .scaledFont(12, design: .monospaced)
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
                        Text("Genius token").scaledFont(14, weight: .medium)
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
                        .scaledFont(11, design: .monospaced).foregroundStyle(p.muted2)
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
                            Text("v\(appVersion) · macOS").scaledFont(12).foregroundStyle(p.muted)
                            pillButton("Check for updates", subtle: true) {
                                updater.checkForUpdates()
                            }
                            .disabled(!updater.canCheckForUpdates)
                            #else
                            // iOS: the App Store handles updates.
                            Text("v\(appVersion) · iOS").scaledFont(12).foregroundStyle(p.muted)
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
                        Text("Thanks").scaledFont(13, weight: .semibold).foregroundStyle(p.text)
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
            // You — recap, map, share (icons give affordance in the monochrome theme).
            Section {
                Button { showRecap = true } label: {
                    Label("Your recap", systemImage: "sparkles")
                }
                Button { state.showCollectionMap = true } label: {
                    Label("Collection map", systemImage: "globe.europe.africa.fill")
                }
                Button { shareTopFive() } label: {
                    Label(shareCopied ? "Link copied" : "Share top 5",
                          systemImage: shareCopied ? "checkmark" : "square.and.arrow.up")
                        .contentTransition(.symbolEffect(.replace))
                }
                Toggle(isOn: $shareWithName) {
                    Label("Include my name when sharing", systemImage: "person.text.rectangle").settingsIcon()
                }
            } header: { SettingsHeader("You") } footer: {
                Text("Share copies a private link — your listening data rides inside the URL, so nothing is uploaded.")
            }

            // Playback
            Section {
                NavigationLink { FXObserving { equalizerScreen } } label: { Label("Equalizer", systemImage: "slider.horizontal.3") }
                NavigationLink { FXObserving { djScreen } } label: { Label("Slowed + Reverb", systemImage: "dial.medium") }
                // Light mode is off pending its redesign: Dark is the only theme, so no screen.
                if AppState.lightModeEnabled {
                    NavigationLink { appearanceScreen } label: { Label("Appearance", systemImage: "paintbrush") }
                }
            } header: { SettingsHeader("Playback") }

            // Library
            Section {
                NavigationLink { LazyView { bandcampScreen } } label: {
                    LabeledContent {
                        Text(state.isConnected ? "Connected" : "Not connected").foregroundStyle(p.muted)
                    } label: {
                        Label("Bandcamp", systemImage: "link").settingsIcon()
                    }
                }
                Button { importingMusic = true } label: { Label("Import music", systemImage: "square.and.arrow.down") }
                // Pushed, not a sheet: Settings is itself a sheet, so a second sheet from the
                // root can't present until Settings closes.
                NavigationLink { CloudSyncView(standalone: false) } label: {
                    LabeledContent {
                        if cloudPendingCount > 0 { Text("\(cloudPendingCount)").foregroundStyle(p.muted) }
                    } label: {
                        Label("Songs from your Mac", systemImage: "icloud.and.arrow.down").settingsIcon()
                    }
                }
                NavigationLink { LazyView { downloadsScreen } } label: { Label("Downloads", systemImage: "arrow.down.circle") }
                // Lazy: a NavigationLink builds its destination with the row, and this one reads the
                // whole listening history — it ran on every Settings redraw.
                if AppState.tripPrepEnabled {
                    NavigationLink { LazyView { tripPrepScreen } } label: { Label("Prep for trip", systemImage: "airplane") }
                }
                NavigationLink { LazyView { libraryHealthScreen } } label: { Label("Library health", systemImage: "stethoscope") }
                NavigationLink { metadataScreen } label: { Label("Metadata", systemImage: "text.badge.plus") }
            } header: { SettingsHeader("Library") } footer: {
                if !state.isOnline { Text("You're offline — streaming is paused; downloaded music still plays.") }
            }

            Section {
                Toggle(isOn: $statsSync) { Label("Share stats & profile", systemImage: "icloud").settingsIcon() }
                    .onChange(of: statsSync) { _, on in if on { state.syncStats() } }
            } footer: {
                Text("Your listening history, name and photo stay in step with Cabin on your Macs through your private iCloud — so recaps, play counts and stats include every device. Songs aren't included.")
            }

            // About
            Section {
                NavigationLink { aboutScreen } label: { Label("About", systemImage: "info.circle") }
            }
        }
        .settingsForm()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(p.accent)
        .navigationDestination(isPresented: $qaAbout) { aboutScreen }
    }

    /// QA hook (YOIN_TAB=settings-about): push About as Settings opens.
    @State private var qaAbout = ProcessInfo.processInfo.environment["YOIN_TAB"] == "settings-about"

    // MARK: iOS — pushed detail screens (keep the top level short and scannable)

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
        }
        .settingsForm()
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var equalizerScreen: some View {
        Form {
            Section {
                Toggle("Equalizer", isOn: $player.eqEnabled)
                // Same state as the Equalizer page (Now Playing › Effects › Equalizer): while the playing
                // album keeps its own EQ, the picker edits that album's choice.
                Picker("Preset", selection: Binding(get: { player.eqActivePreset },
                                                    set: { player.selectEQPreset($0) })) {
                    Text("Auto").tag("Auto")
                    Text("Flat").tag("Flat")
                    Section("By genre") { ForEach(EQ.styles) { Text($0.name).tag($0.name) } }
                    Section("Classic sounds") {
                        ForEach(EQ.classics + EQ.presets.dropFirst()) { Text($0.name).tag($0.name) }
                    }
                    if player.albumEQ != nil { Text("Album").tag("Album") } else { Text("Custom").tag("Custom") }
                }
                if player.albumEQ != nil {
                    Toggle("Keep for this album", isOn: Binding(get: { player.albumEQ != nil },
                                                                set: { player.keepEQForAlbum($0) }))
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
        .settingsForm()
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
                Section {
                    HStack {
                        Text("Speed")
                        Spacer()
                        Text(String(format: "%.2f×", player.speed))
                            .monospacedDigit().foregroundStyle(p.muted)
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
                } header: { SettingsHeader("Speed") }
                Section {
                    HStack {
                        Text("Extra pitch")
                        Spacer()
                        Text(player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch))
                            .monospacedDigit().foregroundStyle(p.muted)
                    }
                    Slider(value: $player.pitch, in: -12...12, step: 1)
                        .accessibilityLabel("Extra pitch, semitones")
                } footer: {
                    Text("An independent pitch shift on top of the speed drop — go lower for a deeper, more “screwed” timbre without changing the tempo.")
                }
                Section {
                    HStack {
                        Text("Mix")
                        Spacer()
                        Text(String(format: "%.0f%%", player.reverbMix))
                            .monospacedDigit().foregroundStyle(p.muted)
                    }
                    Slider(value: $player.reverbMix, in: 0...100, step: 1)
                        .accessibilityLabel("Reverb wet/dry mix")
                } header: { SettingsHeader("Reverb") }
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
        .settingsForm()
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
        .settingsForm()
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
            } header: { SettingsHeader("Credit profiles") } footer: {
                Text("Cabin slowly gathers who played on, produced and wrote your music, so tapping a credited name shows everything they did in your library. It only works while Cabin is open and not in Low Power Mode — and on Wi-Fi unless this is on.")
            }
        }
        .settingsForm()
        .navigationTitle("Metadata")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }

    @ViewBuilder private var downloadsScreen: some View {
        DownloadsSettingsScreen()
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
        .settingsForm()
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
                                    Text(issue.title).font(.body.weight(.semibold)).lineLimit(1)
                                    Text("\(issue.artist) · \(issue.reason)").font(.subheadline).foregroundStyle(p.muted).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                if issue.canRedownload {
                                    Button("Fix") {
                                        if let a = state.album(id: issue.id) { state.download(a) }
                                    }.buttonStyle(.borderless)
                                }
                            }
                        }
                    } header: { SettingsHeader("\(issues.count) issue\(issues.count == 1 ? "" : "s")") }
                }
            }
        }
        .settingsForm()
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
                // The release, big, above the version number (same name as the release notes).
                VStack(spacing: 2) {
                    Text(WhatsNew.releaseTitle)
                        .scaledFont(34, weight: .bold).kerning(-0.6)
                        .foregroundStyle(p.text)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    if let sub = WhatsNew.releaseSubtitle {
                        Text(sub).font(.uiSubheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }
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
                SettingsHeader("Support")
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
                SettingsHeader("Contact")
            } footer: {
                Text("Questions, bugs, or just to say hi? Drop me a line — it opens a pre-addressed email.")
            }
        }
        .settingsForm()
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
    }
    #endif

    // MARK: Header

    private var header: some View {
        HStack {
            Text("Settings").scaledFont(26, weight: .bold).kerning(-0.4)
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

    // MARK: Sharing

    private func shareTopFive() {
        let recap = RecapBuilder.build(year: year, albums: state.albums)
        // Your name rides in the link only if you opt in (it may be a real name, and the link is
        // copied to a clipboard that syncs across devices).
        // The self-contained link (data in the URL, nothing uploaded — as the footer promises),
        // on the same web page the recap's Share button and the Mac link to.
        guard let url = RecapShare.offlineLink(for: recap, name: shareWithName ? state.profile.name : "") else { return }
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
                Image(systemName: icon).scaledFont(12, weight: .semibold)
                    .foregroundStyle(p.muted2).frame(width: 16)
                Text(title.uppercased()).scaledFont(11, weight: .bold).kerning(1)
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
            Text(label).scaledFont(14, weight: .medium)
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
        Text(text).scaledFont(11).foregroundStyle(p.muted2)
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
                    Text(title).scaledFont(13, weight: .semibold).foregroundStyle(p.text)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .scaledFont(15)
                        .foregroundStyle(selected ? p.accent : p.muted2)
                }
                if let subtitle {
                    Text(subtitle).scaledFont(11).foregroundStyle(p.muted2)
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
    private func miniStyleButton(_ s: MiniPlayerStyle) -> some View {
        let on = state.miniPlayerStyle == s
        return Button {
            state.miniPlayerStyle = s
        } label: {
            Text(s.label).scaledFont(12, weight: .semibold)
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
            Text(s.label).scaledFont(12, weight: .semibold)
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
            Text(label).scaledFont(12, weight: .bold)
                .lineLimit(1).fixedSize()
                .foregroundStyle(subtle ? p.muted : p.accentInk)
                .padding(.vertical, 9).padding(.horizontal, Space.s4)
                .background(Capsule().fill(subtle ? p.glassFill : p.accent))
                .overlay(Capsule().strokeBorder(subtle ? p.edgeSoft : .clear, lineWidth: 1))
        }.buttonStyle(.soft)
    }
}

#if os(iOS)
// MARK: - iOS Settings look

extension View {
    /// Settings and its pages: the system grouped Form on Cabin's background, each row's symbol in
    /// a fixed column, and switches that read when on.
    func settingsForm() -> some View {
        labelStyle(SettingsIconLabelStyle())
            .toggleStyle(SettingsSwitchStyle())
            .cabinPage()
    }

    /// For a Label inside a Toggle or LabeledContent, which restyle their labels themselves.
    func settingsIcon() -> some View { labelStyle(SettingsIconLabelStyle()) }
}

/// A row's SF Symbol on its own (no tile), one step above the body text, centred in a fixed
/// column so every title lines up. Both scale with Dynamic Type; the row separator starts at the
/// title, as in Settings.
struct SettingsIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { SettingsIconLabel(configuration: configuration) }
}

private struct SettingsIconLabel: View {
    let configuration: LabelStyleConfiguration
    @Environment(\.palette) private var p
    @ScaledMetric(relativeTo: .title3) private var column: CGFloat = 30

    var body: some View {
        HStack(spacing: 14) {
            configuration.icon
                .font(.title3)
                .foregroundStyle(p.text)
                .frame(width: column)
                .accessibilityHidden(true)
            configuration.title
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
    }
}

/// The system switch with a mid-grey "on" track: Cabin's white accent made the white knob vanish
/// into it. Still monochrome, and on reads at a glance.
struct SettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View { SettingsSwitch(configuration: configuration) }
}

private struct SettingsSwitch: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.palette) private var p
    var body: some View {
        Toggle(configuration).toggleStyle(.switch).tint(p.text.opacity(0.55))
    }
}

/// A standard grouped-list section header: footnote, secondary, all caps.
struct SettingsHeader: View {
    let title: String
    init(_ title: String) { self.title = title }
    @Environment(\.palette) private var p
    var body: some View {
        Text(title).font(.footnote).foregroundStyle(p.muted).textCase(.uppercase)
    }
}
#endif

#if os(iOS)
/// Redraws `content` when an effect amount changes (`FXLevels`), so the Equalizer and Slowed +
/// Reverb pages follow their sliders without the whole Settings form observing every drag tick.
private struct FXObserving<Content: View>: View {
    @EnvironmentObject private var fx: FXLevels
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}
#endif

#if os(iOS)
/// Settings ▸ Downloads: download everything, and free space Apple-Music-style — the downloaded
/// albums with their size (swipe one to remove its download) and Remove All Downloads. Removing
/// deletes only the files; the albums stay in the library and stream.
private struct DownloadsSettingsScreen: View {
    private struct MeasureKey: Equatable { var ids: [UUID]; var pass: Int }
    @EnvironmentObject private var state: AppState
    @Environment(\.palette) private var p
    /// Bytes each downloaded album takes on disk, measured off the main thread.
    @State private var sizes: [UUID: Int64] = [:]
    @State private var pendingRemove: Album?
    @State private var confirmRemoveAll = false
    /// Leftover downloads of albums no longer in the library, and the bytes they take.
    @State private var orphans: [URL] = []
    @State private var orphanBytes: Int64 = 0
    @State private var confirmOrphans = false
    /// Bumped after leftovers are deleted, to measure again.
    @State private var remeasure = 0

    private var downloaded: [Album] {
        state.offlineAlbums.sorted { l, r in
            let byArtist = l.artist.localizedStandardCompare(r.artist)
            return byArtist == .orderedSame
                ? l.title.localizedStandardCompare(r.title) == .orderedAscending
                : byArtist == .orderedAscending
        }
    }
    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var totalBytes: Int64 { state.offlineAlbums.reduce(0) { $0 + (sizes[$1.id] ?? 0) } + orphanBytes }
    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }

    var body: some View {
        let albums = downloaded
        Form {
            Section {
                Button("Download all in FLAC") { state.downloadAll() }
                    .disabled(downloadableCount == 0)
            } footer: {
                Text("\(albums.count) downloaded · \(downloadableCount) remaining. Highest quality available, saved to Files. Streaming is 128 kbps.")
            }
            if !albums.isEmpty {
                Section {
                    ForEach(albums) { album in
                        row(album)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                // No `.destructive` role: that animates the row away before the
                                // confirmation has been answered.
                                Button { pendingRemove = album } label: {
                                    Label("Remove Download", systemImage: "arrow.down.circle.badge.xmark")
                                }
                                .tint(.red)
                            }
                    }
                } header: { SettingsHeader("Downloaded") }
            }
            if !orphans.isEmpty {
                Section {
                    Button(role: .destructive) { confirmOrphans = true } label: {
                        LabeledContent("Removed albums still on iPhone") {
                            if orphanBytes > 0 { Text(size(orphanBytes)).monospacedDigit() }
                        }
                    }
                } footer: {
                    Text("Downloads of albums you removed from your library. Cabin can't play them anymore.")
                }
            }
            if !albums.isEmpty || !orphans.isEmpty {
                Section {
                    Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                } footer: {
                    if totalBytes > 0 { Text("Downloads use \(size(totalBytes)) on this iPhone.") }
                }
            }
        }
        .settingsForm()
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .tint(p.accent)
        .task(id: MeasureKey(ids: albums.map(\.id), pass: remeasure)) { await measure(albums) }
        .alert("Remove Download?", isPresented: Binding(get: { pendingRemove != nil },
                                                       set: { if !$0 { pendingRemove = nil } }),
               presenting: pendingRemove) { album in
            Button("Remove Download", role: .destructive) { state.removeDownloads([album.id]) }
            Button("Cancel", role: .cancel) {}
        } message: { album in
            let bytes = sizes[album.id] ?? 0
            Text(bytes > 0
                 ? "Frees \(size(bytes)). “\(album.title)” stays in your library and streams."
                 : "“\(album.title)” stays in your library and streams.")
        }
        .confirmationDialog("Remove All Downloads?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { state.removeAllDownloads(); remeasure += 1 }
            Button("Cancel", role: .cancel) {}
        } message: {
            let n = albums.count
            let freed = totalBytes > 0 ? "Frees \(size(totalBytes)). " : ""
            Text(n == 0 ? "\(freed)Deletes the downloads of albums you removed."
                        : "\(freed)The \(n) album\(n == 1 ? "" : "s") stay in your library and stream.")
        }
        .confirmationDialog("Delete Removed Albums' Downloads?", isPresented: $confirmOrphans, titleVisibility: .visible) {
            Button("Delete \(orphanBytes > 0 ? size(orphanBytes) : "Downloads")", role: .destructive) {
                state.removeOrphanedDownloads(); remeasure += 1
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let n = orphans.count
            Text("\(n) album\(n == 1 ? "" : "s") you removed from your library \(n == 1 ? "is" : "are") still on this iPhone. Your library doesn't change.")
        }
    }

    private func row(_ album: Album) -> some View {
        HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: 6)
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).lineLimit(1)
                Text(album.artist).font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: Space.s2)
            if let bytes = sizes[album.id], bytes > 0 {
                Text(size(bytes)).font(.subheadline).foregroundStyle(p.muted).monospacedDigit()
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Remove Download") { pendingRemove = album }
    }

    /// Sizes from the files on disk, read off the main thread.
    private func measure(_ albums: [Album]) async {
        let footprints = state.downloadFootprints(albums)
        let leftovers = state.orphanedDownloadFolders()
        let (measured, extra) = await Task.detached(priority: .utility) {
            (footprints.mapValues { AppState.bytesOnDisk($0) }, AppState.bytesOnDisk(leftovers))
        }.value
        sizes = measured
        orphans = leftovers
        orphanBytes = extra
    }
}
#endif
