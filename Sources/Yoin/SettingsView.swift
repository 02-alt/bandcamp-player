#if os(iOS)
import SwiftUI
import UniformTypeIdentifiers

/// iOS Settings, laid out like the iOS 26 Apple Account sheet: your account card on top, a row of
/// glass action tiles, then one rounded section per concept. Each top-level row is a symbol, a
/// title, a one-line subtitle and a chevron into its own page; actions are native Liquid Glass
/// buttons. Monochrome throughout (Cabin's accent, never the system blue).
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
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

    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var downloadedCount: Int { state.albums.filter { $0.isDownloaded }.count }
    private var bandcampCount: Int { state.albums.filter { $0.source == .bandcamp }.count }

    @State private var discogsToken = MetadataPrefs.discogsToken ?? ""
    @State private var geniusToken = MetadataPrefs.geniusToken ?? ""
    @State private var autoEnrich = MetadataPrefs.autoEnrich
    @State private var creditsSource = MetadataPrefs.creditsSource

    @State private var importingMusic = false
    @State private var shareCopied = false

    private var year: Int { Calendar.current.component(.year, from: Date()) }

    @State private var showRecap = false
    @State private var confirmDisconnect = false
    @AppStorage("cabin.shareIncludesName") private var shareWithName = false
    @AppStorage("cabin.creditsOnCellular") private var creditsOnCellular = false
    private static var recapHookFired = false
    /// Prep for trip is hidden from Settings until it gets its own place in the app; its page,
    /// `AppState.prepForTrip` and its storage stay so the redesign can bring it back.
    @State private var tripBudget = 15
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false
    @AppStorage("cabin.statsSync") private var statsSync = true

    /// Count of cloud-available imported albums not yet downloaded to this device.
    private var cloudPendingCount: Int {
        state.cloudCatalog.filter { item in !state.albums.contains { $0.id == item.id } }.count
    }

    /// Space between sections: every concept sits apart, as in the Apple Account sheet. Each section
    /// below the account card and tiles has a title in the system (iOS 26) header style.
    private static let sectionGap: CGFloat = 32

    var body: some View {
        root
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
    }

    // MARK: Top level

    private var root: some View {
        Form {
            // Account — the card at the top, like the Apple Account sheet.
            Section {
                NavigationLink { LazyView { bandcampScreen } } label: { accountCard }
            }

            // Actions — glass tiles (the sheet's Add Money / Redeem / Gift Card row).
            Section { actionTiles }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)

            // Sound
            Section {
                NavigationLink { FXObserving { equalizerScreen } } label: {
                    row("Equalizer", "slider.horizontal.3",
                        "10-band EQ · \(player.eqEnabled ? "On" : "Off")")
                }
                NavigationLink { FXObserving { djScreen } } label: {
                    row("Slowed + Reverb", "dial.medium",
                        "Speed, pitch and reverb · \(player.djMode ? "On" : "Off")")
                }
                // Light mode is off pending its redesign: Dark is the only theme, so no page.
                if AppState.lightModeEnabled {
                    NavigationLink { appearanceScreen } label: {
                        row("Appearance", "circle.lefthalf.filled", state.scheme == .light ? "Light" : "Dark")
                    }
                }
            } header: { Text("Sound") }

            // Library
            Section {
                // Pushed, not a sheet: Settings is itself in a sheet, so a second sheet from the
                // root can't present until it closes.
                NavigationLink { CloudSyncView(standalone: false) } label: {
                    row("Songs from your Mac", "icloud.and.arrow.down",
                        !cloudSyncImports ? "Off · download Mac imports via iCloud"
                        : cloudPendingCount > 0 ? "\(cloudPendingCount) ready to download"
                        : "Up to date")
                }
                NavigationLink { LazyView { downloadsScreen } } label: {
                    row("Downloads", "arrow.down.circle",
                        "\(downloadedCount) saved offline · \(downloadableCount) remaining")
                }
                NavigationLink { LazyView { libraryHealthScreen } } label: {
                    row("Library Health", "stethoscope", "Find albums that can't play")
                }
                NavigationLink { metadataScreen } label: {
                    row("Metadata & Credits", "text.badge.plus", "Credits from \(creditsSource.label)")
                }
            } header: { Text("Library") } footer: {
                if !state.isOnline { Text("You're offline — streaming is paused; downloaded music still plays.") }
            }

            // Privacy
            Section {
                NavigationLink { privacyScreen } label: {
                    row("Sharing & iCloud", "lock",
                        "Stats sync \(statsSync ? "on" : "off") · name \(shareWithName ? "shared" : "hidden")")
                }
            } header: { Text("Privacy") }

            // About
            Section {
                NavigationLink { aboutScreen } label: {
                    row("About Cabin", "info.circle", "\(WhatsNew.releaseTitle) · v\(appVersion)")
                }
            } header: { Text("About") }
        }
        .settingsForm()
        .listSectionSpacing(Self.sectionGap)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.large)
        .tint(p.accent)
        .navigationDestination(isPresented: $qaAbout) { aboutScreen }
    }

    /// QA hook (YOIN_TAB=settings-about): push About as Settings opens.
    @State private var qaAbout = ProcessInfo.processInfo.environment["YOIN_TAB"] == "settings-about"

    /// You and your Bandcamp account: photo, name, and what the account holds. Opens the
    /// Bandcamp page (sync, removed albums, disconnect).
    private var accountCard: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(p.glassFill)
                if let img = state.profile.avatarImage {
                    Image(platformImage: img).resizable().scaledToFill().clipShape(Circle())
                } else {
                    Image(systemName: "person.fill").font(.title2).foregroundStyle(p.muted2)
                }
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.profile.hasName ? state.profile.name : "Bandcamp")
                    .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(state.isConnected
                     ? "Bandcamp account · \(bandcampCount.formatted()) album\(bandcampCount == 1 ? "" : "s")"
                     : "Connect your Bandcamp account")
                    .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Bandcamp account")
    }

    /// Sync (or Connect), Import and Share — the three things you *do* from Settings.
    private var actionTiles: some View {
        HStack(spacing: 12) {
            if state.isConnected {
                let syncing = state.sync == .syncing
                tile(syncing ? "Syncing…" : "Sync", "arrow.triangle.2.circlepath", busy: syncing) {
                    Task { await state.syncBandcamp(announce: true) }
                }
                .disabled(syncing)
            } else {
                tile("Connect", "person.crop.circle.badge.plus") { state.connect() }
            }
            tile("Import", "square.and.arrow.down") { importingMusic = true }
                .accessibilityHint("Add audio files or album folders from Files")
            tile(shareCopied ? "Copied" : "Share top 5",
                 shareCopied ? "checkmark" : "square.and.arrow.up") { shareTopFive() }
                .accessibilityHint("Copies a private link to your top 5")
        }
    }

    /// One glass action tile: symbol over a short label, the native `.glass` button style.
    private func tile(_ title: String, _ symbol: String, busy: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Group {
                    if busy { OrbLoader(size: 20) } else { Image(systemName: symbol).font(.title3) }
                }
                .frame(height: 24)
                .contentTransition(.symbolEffect(.replace))
                Text(title).font(.uiSubheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(p.text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.roundedRectangle(radius: 24))
    }

    /// A top-level row: monochrome symbol, title, a one-line subtitle (the system subtitle cell).
    /// The NavigationLink adds the chevron.
    private func row(_ title: String, _ symbol: String, _ subtitle: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(p.text)
                Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
            }
            .padding(.vertical, 2)
        } icon: {
            Image(systemName: symbol)
        }
    }

    /// A full-width native glass button for a page's main action.
    private func wideButton(_ title: String, _ symbol: String, prominent: Bool = true,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.titleAndIcon)
                .font(.body.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .modifier(GlassStyle(prominent: prominent))
        .controlSize(.large)
    }

    // MARK: Pages

    @ViewBuilder private var appearanceScreen: some View {
        Form {
            Section {
                // A real choice between two modes → segmented.
                Picker("Theme", selection: Binding(
                    get: { state.scheme },
                    set: { if $0 != state.scheme { state.toggleScheme() } })) {
                    Text("Light").tag(ColorScheme.light)
                    Text("Dark").tag(ColorScheme.dark)
                }
                .pickerStyle(.segmented)
            }
        }
        .settingsPage("Appearance", tint: p.accent)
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
            } footer: {
                Text("“Auto” picks a curve from the album’s genre. “Keep for this album” remembers the curve for the album that's playing.")
            }
            if player.eqEnabled {
                Section {
                    EQEditor(gains: player.eqGains) { band, db in player.setEQBand(band, db) }
                        .environment(\.palette, p)
                        .padding(.vertical, Space.s2)
                } header: { Text("Bands") } footer: {
                    Text("A 10-band graphic EQ — drag any band for a custom sound.")
                }
            }
        }
        .settingsPage("Equalizer", tint: p.accent)
    }

    private static let speedPresets: [Double] = [0.75, 0.80, 1.0, 1.25]
    /// The segment matching the current speed (none while the slider sits between presets).
    private var speedPreset: Binding<Double?> {
        Binding(
            get: { Self.speedPresets.first { abs($0 - player.speed) < 0.005 } },
            set: { if let v = $0 { player.speed = v } }
        )
    }

    @ViewBuilder private var djScreen: some View {
        Form {
            Section {
                Toggle("Slowed + Reverb", isOn: $player.djMode)
            } footer: {
                Text("Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch and wrap it in reverb for that chopped-and-screwed sound. Pitch and reverb apply to downloaded tracks.")
            }
            if player.djMode {
                Section {
                    sliderRow("Speed", String(format: "%.2f×", player.speed)) {
                        Slider(value: $player.speed, in: 0.5...1.5, step: 0.01)
                            .accessibilityLabel("Playback speed")
                    }
                    Picker("Preset", selection: speedPreset) {
                        ForEach(Self.speedPresets, id: \.self) { v in
                            Text(v == 1 ? "1.0×" : String(format: "%.2f×", v)).tag(Optional(v))
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .accessibilityLabel("Speed preset")
                } header: { Text("Speed") }
                Section {
                    sliderRow("Extra pitch", player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch)) {
                        Slider(value: $player.pitch, in: -12...12, step: 1)
                            .accessibilityLabel("Extra pitch, semitones")
                    }
                } header: { Text("Pitch") } footer: {
                    Text("A pitch shift on top of the speed drop — go lower for a deeper, more “screwed” sound without changing the tempo.")
                }
                Section {
                    sliderRow("Mix", String(format: "%.0f%%", player.reverbMix)) {
                        Slider(value: $player.reverbMix, in: 0...100, step: 1)
                            .accessibilityLabel("Reverb wet/dry mix")
                    }
                } header: { Text("Reverb") }
                Section {
                    HStack(spacing: 12) {
                        Button {
                            player.speed = 0.80; player.pitch = 0; player.reverbMix = 40
                        } label: { Text("Slowed + Reverb").frame(maxWidth: .infinity) }
                            .buttonStyle(.glassProminent)
                        Button {
                            player.speed = 1.0; player.pitch = 0; player.reverbMix = 0
                        } label: { Text("Reset").frame(maxWidth: .infinity) }
                            .buttonStyle(.glass)
                    }
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    Text("Slowed + Reverb sets 0.80× with 40% reverb. Reset goes back to the dry original.")
                }
            }
        }
        .settingsPage("Slowed + Reverb", tint: p.accent)
    }

    /// A slider with its name and live value on the line above it.
    private func sliderRow(_ title: String, _ value: String, @ViewBuilder slider: () -> some View) -> some View {
        VStack(spacing: Space.s2) {
            LabeledContent(title) { Text(value).monospacedDigit().foregroundStyle(p.muted) }
            slider()
        }
    }

    @ViewBuilder private var bandcampScreen: some View {
        Form {
            Section {
                accountCard
            }
            if state.isConnected {
                Section {
                    let syncing = state.sync == .syncing
                    Button {
                        Task { await state.syncBandcamp(announce: true) }
                    } label: {
                        HStack(spacing: Space.s2) {
                            if syncing { OrbLoader(size: 16) } else { Image(systemName: "arrow.triangle.2.circlepath") }
                            Text(syncing ? "Syncing…" : "Sync Now")
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(syncing)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                } footer: {
                    Text("\(bandcampCount.formatted()) album\(bandcampCount == 1 ? "" : "s") synced. Cabin also syncs on launch; sync now after buying something new.")
                }
                if !AppState.hiddenBandcamp.isEmpty {
                    Section {
                        Button("Restore \(AppState.hiddenBandcamp.count) Removed Album\(AppState.hiddenBandcamp.count == 1 ? "" : "s")") {
                            state.restoreRemovedBandcamp()
                        }
                    } footer: {
                        Text("Albums you removed from your library stay hidden on every sync until you restore them.")
                    }
                }
                Section {
                    Button("Disconnect Bandcamp", role: .destructive) { confirmDisconnect = true }
                        .foregroundStyle(.red)
                        .confirmationDialog("Disconnect Bandcamp?", isPresented: $confirmDisconnect,
                                            titleVisibility: .visible) {
                            Button("Disconnect", role: .destructive) { state.disconnect() }
                        } message: {
                            Text("Your Bandcamp albums leave this library until you reconnect. Downloads, playlists and liked songs come back when you sign in again.")
                        }
                }
            } else {
                Section {
                    wideButton("Connect Bandcamp", "person.crop.circle.badge.plus") { state.connect() }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                } footer: {
                    Text("Sign in to bring in every album you own on Bandcamp, ready to stream or download.")
                }
            }
        }
        .settingsPage("Bandcamp", tint: p.accent)
    }

    @ViewBuilder private var metadataScreen: some View {
        Form {
            Section {
                // A menu, not segments: three sources with long names.
                Picker("Credits source", selection: Binding(
                    get: { creditsSource },
                    set: { creditsSource = $0; MetadataPrefs.creditsSource = $0 })) {
                    ForEach(CreditsSource.allCases, id: \.self) { Text($0.label).tag($0) }
                }
            } header: { Text("Credits") } footer: {
                Text(creditsSource == .musicbrainz
                     ? "MusicBrainz is free, with no account or token."
                     : creditsSource == .discogs
                     ? "Discogs has the richest credits, but needs a token below."
                     : "Automatic uses Discogs if you’ve added a token, otherwise MusicBrainz.")
            }
            Section {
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
            } header: { Text("Tokens") } footer: {
                Text("Both are free. Discogs (discogs.com/settings/developers) unlocks full personnel credits; Genius (genius.com/api-clients) powers per-song credits.")
            }
            Section {
                Toggle("Auto-enrich imports", isOn: $autoEnrich)
                    .onChange(of: autoEnrich) { _, v in MetadataPrefs.autoEnrich = v }
            } header: { Text("Imports") } footer: {
                Text("On import, Cabin fetches cover art, cleans up track and album names, and pulls credits.")
            }
            Section {
                Toggle("Fetch credits on cellular", isOn: $creditsOnCellular)
            } header: { Text("Credit profiles") } footer: {
                Text("Cabin slowly gathers who played on, produced and wrote your music, so tapping a credited name shows everything they did in your library. It only works while Cabin is open and not in Low Power Mode — and on Wi-Fi unless this is on.")
            }
        }
        .settingsPage("Metadata & Credits", tint: p.accent)
    }

    /// Settings ▸ Downloads (its own view: the downloads Live Activity opens it too).
    private var downloadsScreen: some View { DownloadsPage() }

    @ViewBuilder private var privacyScreen: some View {
        Form {
            Section {
                Toggle("Sync stats & profile", isOn: $statsSync)
                    .onChange(of: statsSync) { _, on in if on { state.syncStats() } }
            } header: { Text("iCloud") } footer: {
                Text("Your listening history, name and photo stay in step with Cabin on your Macs through your private iCloud — so recaps, play counts and stats include every device. Songs aren't included.")
            }
            Section {
                Toggle("Include my name", isOn: $shareWithName)
            } header: { Text("Sharing") } footer: {
                Text("Share top 5 copies a private link — your listening data rides inside the URL, so nothing is uploaded. Your name is only added if this is on.")
            }
        }
        .settingsPage("Sharing & iCloud", tint: p.accent)
    }

    /// Hidden from Settings (see `tripBudget`); kept for the redesign that gives it its own place.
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
            if let status = state.batchStatus, status.isTrip {
                // The trip batch's progress card (same as Settings ▸ Downloads).
                Section {
                    DownloadProgressCard(status: status, store: state.downloadProgressStore)
                        .environment(\.palette, p)
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            Section {
                if let tp = state.tripPrep {
                    HStack { Text("Downloading… \(tp.done)/\(tp.total)"); Spacer(); ProgressView() }
                        .accessibilityElement(children: .combine)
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
        .settingsPage("Prep for trip", tint: p.accent)
        .batchDownloadPrompts()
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
                                    .foregroundStyle(p.text)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(issue.title).font(.body.weight(.semibold)).lineLimit(1)
                                    Text("\(issue.artist) · \(issue.reason)").font(.subheadline).foregroundStyle(p.muted).lineLimit(2)
                                }
                                Spacer(minLength: 0)
                                if issue.canRedownload {
                                    Button("Fix") {
                                        if let a = state.album(id: issue.id) { state.download(a) }
                                    }
                                    .buttonStyle(.glass)
                                    .controlSize(.small)
                                }
                            }
                        }
                    } header: { Text("\(issues.count) issue\(issues.count == 1 ? "" : "s")") } footer: {
                        Text("Fix downloads the album again from Bandcamp.")
                    }
                }
            }
        }
        .settingsPage("Library Health", tint: p.accent)
        .task { state.scanLibraryHealth() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { state.scanLibraryHealth() } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Scan again")
            }
        }
    }

    @ViewBuilder private var aboutScreen: some View {
        Form {
            Section {
                // The release, big, above the version number (same name as the release notes).
                VStack(spacing: Space.s1) {
                    Text(WhatsNew.releaseTitle)
                        .scaledFont(34, weight: .bold).kerning(-0.6)
                        .foregroundStyle(p.text)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    Text("Version \(appVersion)").font(.uiSubheadline).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section {
                Button { state.showWhatsNew = true } label: {
                    ProfileLinkRow("What's New", systemImage: "sparkles",
                                   subtitle: "The highlights from this update")
                }
            }
            // Support and Contact — glass tiles, like the account sheet's action row.
            Section {
                HStack(spacing: 12) {
                    tile("Buy Me a Coffee", "cup.and.saucer") {
                        if let url = URL(string: "https://buymeacoffee.com/builttoberemembered") { openURL(url) }
                    }
                    tile("Contact", "envelope") {
                        let subject = "[Cabin] — hello"
                            .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                        if let url = URL(string: "mailto:TalkToBtbr@pm.me?subject=\(subject)") { openURL(url) }
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            } footer: {
                Text("Cabin is made by one person. If it earns a spot in your rotation, a coffee keeps it going 💛 Questions, bugs, or just to say hi? Contact opens a pre-addressed email.")
            }
            Section {
            } footer: {
                Text("Everything at btbr is made with love — hope you'll like the app.\n\nA big thank you to everyone at 22, and especially Rayane, for the push in everyday life.\n— buildtoberemembered")
            }
        }
        .settingsPage("About", tint: p.accent)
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
}

/// `.glassProminent` or `.glass` — the two button styles are different types.
private struct GlassStyle: ViewModifier {
    let prominent: Bool
    func body(content: Content) -> some View {
        if prominent { content.buttonStyle(.glassProminent) } else { content.buttonStyle(.glass) }
    }
}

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

    /// A pushed Settings page: the Settings look, generous section spacing, inline title.
    func settingsPage(_ title: String, tint: Color) -> some View {
        settingsForm()
            .listSectionSpacing(28)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .tint(tint)
    }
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
                } header: { Text("Downloaded") }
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
