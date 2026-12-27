import SwiftUI
import AppKit
import CabinCore

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @EnvironmentObject var updater: UpdaterModel
    @Environment(\.palette) private var p

    /// e.g. "1.0" from the bundle's CFBundleShortVersionString.
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    /// Cap the settings column so it stays readable (and centred) on wide windows.
    private static let contentMaxWidth: CGFloat = 860

    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var downloadedCount: Int { state.albums.filter { $0.isDownloaded }.count }

    @State private var discogsToken = MetadataPrefs.discogsToken ?? ""
    @State private var lastfmKey = RadioPrefs.lastfmKey ?? ""
    @State private var autoEnrich = MetadataPrefs.autoEnrich
    @State private var creditsSource = MetadataPrefs.creditsSource
    @AppStorage("ambientTheming") private var ambientTheming = true
    @AppStorage("offlineMode") private var offlineMode = false
    @AppStorage("menuBarPlayer") private var menuBarPlayer = true
    @AppStorage("listeningMarks") private var listeningMarks = true
    @AppStorage("lyricsEnabled") private var lyricsEnabled = true
    @AppStorage("crateArrows") private var crateArrows = false
    @AppStorage("tripBudget") private var tripBudget = 40
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false
    @AppStorage("cabin.statsSync") private var statsSync = true
    @AppStorage(TransferHost.enabledKey) private var transferSharing = false
    @AppStorage(TransferHost.keepInMenuBarKey) private var keepInMenuBar = true
    @AppStorage(TransferHost.saveSpaceKey) private var transferSaveSpace = false
    @ObservedObject private var transferHost = TransferHost.shared
    @State private var showPairSheet = false
    @State private var deviceToRemove: TrustedDevice?
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    // Restore-removed picker
    @State private var showRestoreSheet = false

    // Which settings tab is showing — splits a very long screen into scannable groups.
    @State private var tab: SettingsTab = .general
    @State private var tripMode: TripMode = .new
    @State private var confirmingTripDelete = false
    @Namespace private var tripSeg
    /// The full ordered trip-candidate list, computed once (not per slider step). `tripPrepCandidates`
    /// is prefix-stable, so the budget slider just takes `prefix(tripBudget)` — no history/sort work
    /// on drag. Refreshed on appear and when a download batch finishes.
    @State private var tripAllCandidates: [Album] = []

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general, playback, library, iphone, accessibility, about
        var id: String { rawValue }
        var label: String {
            switch self {
            case .general:       "General"
            case .playback:      "Playback"
            case .library:       "Library"
            case .iphone:        "iPhone"
            case .accessibility: "Accessibility"
            case .about:         "About"
            }
        }
        var icon: String {
            switch self {
            case .general:       "slider.horizontal.3"
            case .playback:      "play.circle"
            case .library:       "music.note.list"
            case .iphone:        "iphone"
            case .accessibility: "accessibility"
            case .about:         "info.circle"
            }
        }
    }


    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Pinned header — the title + close button stay on top while sections scroll beneath.
            header
                .padding(.horizontal, Space.page)
                .frame(maxWidth: Self.contentMaxWidth)
                .frame(maxWidth: .infinity)          // centre the column on wide windows
                .padding(.top, Space.s7)
                .padding(.bottom, Space.s5)

            // Tab bar — turns one long scroll into four scannable groups.
            tabBar
                .padding(.horizontal, Space.page)
                .frame(maxWidth: Self.contentMaxWidth)
                .frame(maxWidth: .infinity)
                .padding(.bottom, Space.s2)

            ScrollView {
                // Stack rhythm: cards are distinct sections → the large step (s6) between them.
                VStack(alignment: .leading, spacing: Space.s6) {
                    if tab == .general {
                    // Profile, recap link and Listening Stats live in the header's profile drawer now.
                // Appearance — visual theme picker.
                card("Appearance", icon: "paintbrush") {
                    // Light / Auto are off pending the light-mode redesign (AppState.lightModeEnabled).
                    if AppState.lightModeEnabled {
                    HStack(spacing: Space.s3) {
                        choiceTile(title: "Light", subtitle: "Always light", selected: state.appearanceMode == .light) {
                            themePreview(.light)
                        } action: { state.appearanceMode = .light }
                        choiceTile(title: "Dark", subtitle: "Always dark", selected: state.appearanceMode == .dark) {
                            themePreview(.dark)
                        } action: { state.appearanceMode = .dark }
                        choiceTile(title: "Auto", subtitle: "Matches macOS", selected: state.appearanceMode == .system) {
                            HStack(spacing: 0) { themePreview(.light); themePreview(.dark) }
                        } action: { state.appearanceMode = .system }
                    }
                    Divider().overlay(p.edgeSoft)
                    }
                    toggleRow("Ambient cover theming", isOn: $ambientTheming)
                    note("Tints the background glow with a colour pulled from the now-playing cover, in the app and on share cards.")
                }

                // Offline & travel — keep music playable with no connection.
                card("Offline & travel", icon: "airplane") {
                    toggleRow("Offline mode", isOn: $offlineMode)
                    note("Auto-downloads albums in FLAC as you play them, so recently-played music keeps working without a connection.")
                    Divider().overlay(p.edgeSoft)
                    tripPrepSection
                }

                // Cover carousel — the new switch, shown as two visual choices.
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
                    if state.crateStyle == .ring {
                        Divider().overlay(p.edgeSoft)
                        toggleRow("Listening marks", isOn: $listeningMarks)
                        note("Sleeves you play a lot slowly wear a ring where the record presses against them: a few scuffs along the bottom at first, a full worn ring after many plays.")
                    }
                }

                    }   // end General

                    if tab == .playback {
                // Slowed + Reverb (DJ mode)
                card("Slowed + Reverb", icon: "dial.medium") {
                    toggleRow("Slowed + reverb engine", isOn: $player.djMode)
                    note("Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch further and wrap it in reverb for that dreamy slowed-and-reverb sound. Speed also appears as a fader on Now Playing. Pitch & reverb apply to downloaded tracks.")
                    if player.djMode {
                        Divider().overlay(p.edgeSoft)
                        row("Speed") {
                            Text(String(format: "%.2f×", player.speed))
                                .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                        }
                        Slider(value: $player.speed, in: 0.5...1.5, step: 0.01)
                            .accessibilityLabel("Playback speed")
                        // Scrolls horizontally so the preset row never clips its last pill on a
                        // narrow window (matches the EQ preset row below).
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

                // Transitions between tracks
                card("Transitions", icon: "shuffle") {
                    row("Between tracks") {
                        HStack(spacing: 6) {
                            ForEach(TransitionMode.allCases) { m in transitionButton(m) }
                        }
                        .opacity(player.djMode ? 0.4 : 1)
                    }
                    if player.djMode {
                        note("Unavailable while DJ mode is on — the turntable engine plays one track at a time, so tracks can’t overlap. Turn DJ mode off to crossfade.")
                    } else {
                        note(player.transitionMode.blurb + ". Crossfade overlaps the end of each track with the start of the next. Manual skips still cut instantly.")
                    }
                }

                // Mini player
                card("Mini player", icon: "pip") {
                    row("Style") {
                        HStack(spacing: 6) {
                            ForEach(MiniPlayerStyle.allCases) { s in miniStyleButton(s) }
                        }
                    }
                    note("Cover = full-art card. Turntable = a spinning vinyl with the info beside it. Open it with the mini-player button in the player bar.")
                }

                // Equalizer
                card("Equalizer", icon: "slider.vertical.3") {
                    toggleRow("Equalizer", isOn: $player.eqEnabled)
                    EQEditor(gains: player.eqGains) { band, db in player.setEQBand(band, db) }
                        .padding(.top, Space.s3)
                        .opacity(player.eqEnabled ? 1 : 0.45)
                    // Same state as the Effects panel's Equalizer page and the right-click Equalizer
                    // menu: while the playing album keeps its own EQ, the picker edits that album's choice.
                    row("Preset") {
                        Picker("Preset", selection: Binding(get: { player.eqActivePreset },
                                                            set: { name in withAnimation(.easeInOut(duration: 0.2)) { player.selectEQPreset(name) } })) {
                            Text("Auto").tag("Auto")
                            Text("Flat").tag("Flat")
                            Section("By genre") { ForEach(EQ.styles) { Text($0.name).tag($0.name) } }
                            Section("Classic sounds") { ForEach(EQ.classicList) { Text($0.name).tag($0.name) } }
                            if player.albumEQ != nil { Text("This album’s curve").tag("Album") } else { Text("Custom").tag("Custom") }
                        }
                        .labelsHidden().fixedSize()
                        .accessibilityLabel("EQ preset")
                    }
                    .padding(.top, Space.s2)
                    if player.albumEQ != nil {
                        toggleRow("Keep for this album", isOn: Binding(get: { player.albumEQ != nil },
                                                                      set: { player.keepEQForAlbum($0) }))
                    }
                    note("Drag a band to fine-tune (saved as Custom). Auto follows each album's genre; off leaves the audio untouched. The full Equalizer, with presets you can hear first, is in the player's right-click menu › Equalizer.")
                }

                // Room & vinyl DSP
                card("Room & vinyl", icon: "speaker.wave.2.bubble") {
                    toggleRow("Room & vinyl effects", isOn: $player.roomEnabled)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Room.presets) { roomPresetButton($0.name) }
                        }
                        .padding(.vertical, 2)
                    }
                    .opacity(player.roomEnabled ? 1 : 0.45)
                    let roomOn = player.roomEnabled && player.roomPresetName != Room.off.name
                    Divider().overlay(p.edgeSoft)
                    row("Amount") {
                        Text("\(Int((player.roomAmount * 100).rounded()))%")
                            .font(.system(size: 13, design: .monospaced)).foregroundStyle(p.muted)
                    }
                    Slider(value: $player.roomAmount, in: 0...1)
                        .accessibilityLabel("Room effect amount")
                        .opacity(roomOn ? 1 : 0.45).disabled(!roomOn)
                    note("“Tube Warmth” adds analog saturation, “Old Radio” squeezes the music through a small speaker, “Through a Wall” makes it come from the next apartment. Amount sets the strength. They stack on top of the EQ.")
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Vinyl crackle", isOn: $player.vinylCrackle)
                    note("A faint recording of a record’s surface under everything you play. It works on its own or with the effects above.")
                }

                // Menu bar
                card("Menu bar", icon: "menubar.rectangle") {
                    toggleRow("Show menu-bar player", isOn: $menuBarPlayer)
                    note("A now-playing item in the macOS menu bar with transport controls and volume. Press ⌘K anywhere for the command palette.")
                }

                // Lyrics
                card("Lyrics", icon: "quote.bubble") {
                    toggleRow("Time-synced lyrics", isOn: $lyricsEnabled)
                    note("Fetches synced lyrics from LRCLIB and shows a scrolling, tap-to-seek panel on Now Playing (tap the quote icon). Only time-synced lyrics are fetched; plain lyrics you import yourself are shown unsynced. Tracks without lyrics keep the disc.")
                }

                    }   // end Playback

                    if tab == .iphone { iPhoneTab }

                    if tab == .library {
                // Bandcamp
                card("Bandcamp", icon: "link") {
                    if state.isConnected {
                        row("Account") {
                            if state.bandcampSessionExpired {
                                HStack(spacing: Space.s3) {
                                    HStack(spacing: 7) {
                                        Circle().fill(Color.orange).frame(width: 7, height: 7)
                                        Text("Session expired").font(.uiBody).foregroundStyle(p.muted)
                                    }
                                    .accessibilityElement()
                                    .accessibilityLabel("Bandcamp session expired")
                                    pillButton("Reconnect…") { state.connect() }
                                }
                            } else {
                                HStack(spacing: 7) {
                                    Circle().fill(p.text).frame(width: 7, height: 7)
                                    Text("Connected").font(.uiBody).foregroundStyle(p.muted)
                                }
                                .accessibilityElement()
                                .accessibilityLabel("Account connected")
                            }
                        }
                        Divider().overlay(p.edgeSoft)
                        row("\(state.albums.filter { $0.source == .bandcamp }.count) albums synced") {
                            HStack(spacing: Space.s3) {
                                let syncing = state.sync == .syncing
                                Button { Task { await state.syncBandcamp(announce: true) } } label: {
                                    HStack(spacing: 6) {
                                        if syncing { OrbLoader(size: 14) }
                                        Text(syncing ? "Syncing…" : "Sync now").font(.uiCallout.weight(.bold))
                                    }
                                }
                                .modifier(GlassButton(prominent: true)).controlSize(.large).disabled(syncing)
                                pillButton("Disconnect", subtle: true) { state.disconnect() }
                            }
                        }
                        if !AppState.hiddenBandcamp.isEmpty {
                            Divider().overlay(p.edgeSoft)
                            row("\(AppState.hiddenBandcamp.count) removed album\(AppState.hiddenBandcamp.count == 1 ? "" : "s")") {
                                pillButton("Restore removed", subtle: true) { showRestoreSheet = true }
                            }
                        }
                    } else {
                        row("Account") {
                            pillButton("Connect Bandcamp") { state.connect() }
                        }
                    }
                }

                // Import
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
                    toggleRow("Share stats & profile with your devices", isOn: $statsSync)
                    note("Your listening history, name and photo stay in step across your Macs and iPhone through your private iCloud — so recaps, play counts and stats include every device. Songs aren't included.")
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

                // Metadata / credits
                card("Metadata", icon: "text.badge.checkmark") {
                    row("Credits source") {
                        HStack(spacing: 6) {
                            ForEach(CreditsSource.allCases, id: \.self) { s in
                                sourceButton(s)
                            }
                        }
                    }
                    note(creditsSource == .musicbrainz
                         ? "MusicBrainz — free, no account or token needed."
                         : creditsSource == .discogs
                         ? "Discogs — richest credits, but needs a token below."
                         : "Automatic — uses Discogs if you\u{2019}ve added a token, otherwise MusicBrainz.")
                    Divider().overlay(p.edgeSoft)
                    row("Discogs token") {
                        SecureField("paste token", text: $discogsToken)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 200)
                            .padding(.vertical, 7).padding(.horizontal, Space.s3)
                            .background(Capsule().fill(p.glassFill))
                            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                            .accessibilityLabel("Discogs API token")
                            .onChange(of: discogsToken) { _, v in
                                MetadataPrefs.discogsToken = v.trimmingCharacters(in: .whitespaces)
                            }
                    }
                    note("Free at discogs.com/settings/developers — enables full personnel credits (Tidal-style). Without it, covers & names still come from iTunes.")
                    Divider().overlay(p.edgeSoft)
                    toggleRow("Auto-enrich imports", isOn: $autoEnrich)
                        .onChange(of: autoEnrich) { _, v in MetadataPrefs.autoEnrich = v }
                    note("On import: fetch cover art, clean up the track/album name, and pull credits.")
                }

                // Radio
                card("Radio", icon: "dot.radiowaves.left.and.right") {
                    row("Last.fm API key") {
                        HStack(spacing: Space.s2) {
                            pillButton("Get a free key", subtle: true) {
                                if let url = URL(string: "https://www.last.fm/api/account/create") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            SecureField("paste key", text: $lastfmKey)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(width: 200)
                                .padding(.vertical, 7).padding(.horizontal, Space.s3)
                                .background(Capsule().fill(p.glassFill))
                                .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
                                .accessibilityLabel("Last.fm API key")
                                .onChange(of: lastfmKey) { _, v in
                                    RadioPrefs.lastfmKey = v.trimmingCharacters(in: .whitespaces)
                                }
                        }
                    }
                    note("Optional. Radio works fully without it — this makes artist radio smarter (similar artists). Tap “Get a free key”, sign in, and paste the API key it shows.")
                }

                // Downloads
                card("Downloads", icon: "arrow.down.circle") {
                    row("Folder") {
                        pillButton("Reveal in Finder") {
                            try? FileManager.default.createDirectory(at: AppState.libraryFolder, withIntermediateDirectories: true)
                            NSWorkspace.shared.open(AppState.libraryFolder)
                        }
                    }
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

                // Library health — find broken / unstreamable albums.
                card("Library health", icon: "stethoscope") {
                    switch state.health {
                    case .idle:
                        row("Check for broken, missing, or removed albums") {
                            pillButton("Scan library") { state.scanLibraryHealth() }
                        }
                        note("Verifies each album still plays — local files on disk, and that your Bandcamp albums haven't been removed by the artist. Removed albums you never downloaded are flagged as lost.")
                    case .scanning(let done, let total):
                        row("Checking \(done) of \(total)…") {
                            ProgressView().controlSize(.small)
                        }
                    case .done(let issues):
                        if issues.isEmpty {
                            row("Everything checks out") {
                                pillButton("Re-scan", subtle: true) { state.scanLibraryHealth() }
                            }
                            note("No broken or unstreamable albums found.")
                        } else {
                            row("\(issues.count) issue\(issues.count == 1 ? "" : "s") found") {
                                pillButton("Re-scan", subtle: true) { state.scanLibraryHealth() }
                            }
                            ForEach(issues) { issue in
                                Divider().overlay(p.edgeSoft)
                                HStack(spacing: Space.s3) {
                                    Circle().fill(healthDot(issue.kind)).frame(width: 7, height: 7)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(issue.title).font(.uiBody.weight(.semibold))
                                            .foregroundStyle(p.text).lineLimit(1)
                                        Text("\(issue.artist) · \(issue.reason)").font(.uiSubheadline)
                                            .foregroundStyle(p.muted).lineLimit(1)
                                    }
                                    Spacer()
                                    pillButton("Open", subtle: true) {
                                        state.screen = .grid
                                        state.openedAlbumID = issue.id
                                    }
                                    if issue.canRedownload {
                                        pillButton(issue.kind == .lost ? "Rescue" : "Re-download") {
                                            state.redownloadIssue(issue.id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                    }   // end Library

                    if tab == .accessibility {
                // Navigation — explicit on-screen targets for people who can't (or prefer not to)
                // rely on swipe/scroll gestures.
                card("Navigation", icon: "hand.point.up.left") {
                    toggleRow("Album navigation arrows", isOn: $crateArrows)
                    note("Shows ◀ ▶ buttons next to Play in the crate for stepping through albums. Off by default — the cover deck is also swipeable, scrollable, clickable, and the ← / → keys always flip it.")
                }
                    }   // end Accessibility

                    if tab == .about {
                // About
                card("About", icon: "info.circle") {
                    row(WhatsNew.productTitle) {
                        HStack(spacing: Space.s3) {
                            Text("v\(appVersion) · macOS").font(.uiCallout).foregroundStyle(p.muted)
                            #if !APPSTORE
                            pillButton("Check for Updates…", subtle: true) {
                                updater.checkForUpdates()
                            }
                            .disabled(!updater.canCheckForUpdates)
                            #endif
                        }
                    }
                    Divider().overlay(p.edgeSoft)
                    row("Release notes") {
                        pillButton("What’s New", subtle: true) {
                            state.showWhatsNew = true
                        }
                    }
                    note("The highlights from the latest update — the same card Cabin shows you after it updates.")
                    Divider().overlay(p.edgeSoft)
                    row("Contact") {
                        pillButton("Contact", subtle: true, icon: "envelope") {
                            let subject = "[Cabin] — hello"
                                .addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                            if let url = URL(string: "mailto:TalkToBtbr@pm.me?subject=\(subject)") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                    note("If you ever feel like talking to us, we're right here.")
                    Divider().overlay(p.edgeSoft)
                    VStack(alignment: .leading, spacing: Space.s2) {
                        Text("Thanks").font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                        note("Thanks to all my friends at 22 for their help and support. Everything at btbr is made with love — hope you'll like the app.")
                        note("— buildtoberemembered")
                    }
                }
                    }   // end About
                }
                .padding(.horizontal, Space.page)
                .padding(.top, Space.s4)
                .padding(.bottom, Space.s7 + state.playerBarHeight)
                .frame(maxWidth: Self.contentMaxWidth, alignment: .leading)
                .frame(maxWidth: .infinity)          // centre the column on wide windows
            }
            .scrollIndicators(.never)
            .dissolveTop()   // under the tabs
            .runsUnderPlayer()
        }
        .onChange(of: transferSharing) { _, _ in transferHost.apply() }
        .onChange(of: keepInMenuBar) { _, _ in MenuBarController.shared.refreshInstalled() }
        .onChange(of: openAtLogin) { _, on in
            guard on != LoginItem.isEnabled else { return }
            do { try LoginItem.set(on); loginError = nil }
            catch { loginError = "Couldn't change the login item: \(error.localizedDescription)" }
            openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
        }
        .sheet(isPresented: $showPairSheet) {
            TransferPairSheet(host: transferHost).environment(\.palette, p)
        }
        .confirmationDialog("Remove \u{201C}\(deviceToRemove?.name ?? "")\u{201D}?",
                            isPresented: Binding(get: { deviceToRemove != nil }, set: { if !$0 { deviceToRemove = nil } }),
                            presenting: deviceToRemove) { d in
            Button("Remove", role: .destructive) { transferHost.removeDevice(d.id) }
        } message: { _ in
            Text("It won't be able to browse this Mac until you pair it again.")
        }
        .onAppear {
            // QA: CABIN_SETTINGS_TAB=iphone opens a tab; CABIN_PAIR=1 also opens the pair sheet.
            let env = ProcessInfo.processInfo.environment
            if let t = env["CABIN_SETTINGS_TAB"].flatMap(SettingsTab.init(rawValue:)) { tab = t }
            if env["CABIN_PAIR"] == "1" { showPairSheet = true }
        }
        .sheet(isPresented: $showRestoreSheet) {
            RestoreRemovedSheet(onDone: { showRestoreSheet = false })
                .environmentObject(state)
        }
        .sheet(isPresented: $state.cloudSendOpen) {
            CloudSendView().environmentObject(state).environment(\.palette, p)
        }
    }

    // MARK: iPhone (Wi-Fi transfer)

    @ViewBuilder private var iPhoneTab: some View {
        card("Wi-Fi", icon: "wifi") {
            toggleRow("Share library with iPhone", isOn: $transferSharing)
            note(transferStatusNote)
            if !transferHost.connected.isEmpty || !transferHost.batches.isEmpty {
                Divider().overlay(p.edgeSoft)
                ForEach(transferHost.connected) { d in
                    row(d.name) {
                        Label("Connected", systemImage: "iphone.radiowaves.left.and.right")
                            .font(.uiSubheadline).foregroundStyle(p.muted2)
                    }
                }
                ForEach(transferHost.batches) { batch in
                    TransferBatchRows(batch: batch, album: transferHost.album, fileCount: transferHost.fileCount(of:))
                }
            }
        }

        card("Format", icon: "waveform") {
            toggleRow("Save space on iPhone", isOn: $transferSaveSpace)
            note(transferSaveSpace
                 ? "Lossless albums go as AAC 256 kbps, about a fifth of the size. MP3 and AAC files go as they are."
                 : "Albums go as they are. WAV and AIFF go as Apple Lossless: the same sound, about half the size.")
            note("Your files on this Mac aren't changed. Converted copies are kept in a cache, so sending again is quick.")
        }

        card("Trusted devices", icon: "checkmark.shield") {
            row("Same Apple Account") {
                Text(transferHost.sameAccountAvailable ? (transferHost.sameAccountReady ? "Trusted automatically" : "Waiting for iCloud Keychain")
                                                       : "Not in this build")
                    .font(.uiSubheadline).foregroundStyle(p.muted2)
            }
            note("iPhones signed in to the same Apple Account connect with no code, through iCloud Keychain.")
            Divider().overlay(p.edgeSoft)
            if transferHost.trustedDevices.isEmpty {
                note("No iPhones paired with a code.")
            } else {
                ForEach(transferHost.trustedDevices) { d in
                    HStack(spacing: Space.s3) {
                        Image(systemName: "iphone").font(.uiCallout).foregroundStyle(p.muted2).frame(width: 16)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.name).font(.system(size: 14, weight: .medium)).foregroundStyle(p.text)
                            Text("Paired \(d.pairedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.uiSubheadline).foregroundStyle(p.muted2)
                        }
                        Spacer()
                        Button("Remove") { deviceToRemove = d }
                            .modifier(GlassButton()).controlSize(.regular)
                            .accessibilityLabel("Remove \(d.name)")
                    }
                    .accessibilityElement(children: .contain)
                }
            }
            Divider().overlay(p.edgeSoft)
            row("Another iPhone") {
                pillButton("Pair with Code\u{2026}", subtle: true, icon: "number") { showPairSheet = true }
                .disabled(!transferSharing)
            }
            note(transferSharing ? "For an iPhone on another Apple Account, or with iCloud Keychain off. Cabin shows a 6-digit code to enter on the iPhone."
                                 : "Turn on Share library with iPhone to pair.")
        }

        card("On this Mac", icon: "menubar.rectangle") {
            toggleRow("Keep sharing from the menu bar", isOn: $keepInMenuBar)
                .disabled(!transferSharing)
                .opacity(transferSharing ? 1 : 0.45)
            note("Closing the window leaves Cabin running in the menu bar, so your iPhone can still reach the library. Quit with \u{2318}Q or from the Dock.")
            Divider().overlay(p.edgeSoft)
            toggleRow("Open at login", isOn: $openAtLogin)
            if let loginError {
                note(loginError)
            } else if LoginItem.needsApproval {
                row("Needs approval in System Settings") {
                    pillButton("Open Login Items", subtle: true) { LoginItem.openSystemSettings() }
                }
            } else {
                note("Starts Cabin when you log in, so sharing is ready without opening it.")
            }
        }
    }

    private var transferStatusNote: String {
        switch transferHost.status {
        case .off: "Lets Cabin on your iPhone browse this Mac's library and download albums over Wi-Fi. Cabin needs to be open on this Mac."
        case .starting: "Starting\u{2026}"
        case .sharing: transferHost.connected.isEmpty ? "Sharing over Wi-Fi. Open Cabin on your iPhone to see this Mac." : "Sharing over Wi-Fi."
        case .failed(let why): "Couldn't start sharing: \(why)"
        }
    }

    // MARK: Tabs

    /// Segmented tab switcher. Each tab exposes the `.isSelected` trait so VoiceOver announces
    /// the current group, and the icon+label pair keeps targets comfortably clickable.
    private var tabBar: some View {
        HStack(spacing: Space.s2) {
            ForEach(SettingsTab.allCases) { t in
                let on = tab == t
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { tab = t }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: t.icon).font(.uiCallout.weight(.semibold))
                        Text(t.label).font(.uiBody.weight(.semibold))
                    }
                }
                .modifier(GlassButton(prominent: on)).controlSize(.large)
                .accessibilityLabel(t.label)
                .accessibilityAddTraits(on ? [.isSelected] : [])
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings sections")
    }

    // MARK: Header

    private var header: some View {
        PageTitle(text: "Settings") { } trailing: {
            IconButton(system: "xmark", tip: "Close settings") {
                withAnimation(.easeInOut(duration: 0.15)) { state.screen = state.lastLibraryScreen }
            }
        }
    }

    // MARK: Building blocks

    /// A titled section card. The icon makes sections scannable at a glance.
    /// Trip-prep mode — what the primary action does with your offline batch.
    private enum TripMode: String, CaseIterable, Identifiable {
        case new, refresh, delete
        var id: String { rawValue }
        var label: String {
            switch self {
            case .new:     "Add new"
            case .refresh: "Refresh"
            case .delete:  "Delete"
            }
        }
    }

    /// "Prep for trip" — pick an album budget, then bulk-download a blend of most-played,
    /// recently-played and a few never-heard records so they're available offline on a plane/train.
    /// Once a batch is saved, a "you're trip-ready" banner + a gliding pill let you add more,
    /// refresh the files, or delete them to reclaim space.
    @ViewBuilder private var tripPrepSection: some View {
        let offline = state.offlineAlbums
        let hasOffline = !offline.isEmpty
        // "Add new" is the only option until something's been downloaded.
        let mode = hasOffline ? tripMode : .new
        // Slice the pre-computed candidate list — cheap, runs no history/filter/sort on drag.
        let picks = Array(tripAllCandidates.prefix(tripBudget))
        let offlineSize = ByteCountFormatter.string(
            fromByteCount: offline.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }, countStyle: .file)

        VStack(alignment: .leading, spacing: Space.s3) {
            // Heading + the budget (Add-new) or the size of what's already saved.
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Prep for trip").font(.system(size: 14, weight: .semibold)).foregroundStyle(p.text)
                    Text(hasOffline
                         ? "You're trip-ready. Add more, refresh them, or clear space."
                         : "Download a batch for offline listening — flights, trains, tunnels.")
                        .font(.uiSubheadline).foregroundStyle(p.muted2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text(mode == .new ? "\(tripBudget)" : "\(offline.count)")
                        .font(.system(size: 30, weight: .bold).monospacedDigit()).foregroundStyle(p.text)
                    Text(mode == .new ? "album budget" : "offline")
                        .font(.system(size: 9, weight: .semibold)).kerning(0.5).textCase(.uppercase)
                        .foregroundStyle(p.muted2)
                }
            }

            // Ready banner + mode pill — the acknowledgement that a batch is saved.
            if hasOffline {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill").font(.uiCallout).foregroundStyle(p.accent)
                    Text("\(offline.count) album\(offline.count == 1 ? "" : "s") saved offline · ~\(offlineSize)")
                        .font(.uiCallout.weight(.medium)).foregroundStyle(p.muted)
                }
                tripModePicker
            }

            // Mode-specific body.
            switch mode {
            case .new:              tripNewBody(picks)
            case .refresh, .delete: coverPeek(offline)
            }

            // Action, or live progress while a prep is running.
            if let tp = state.tripPrep {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(tp.done), total: Double(max(tp.total, 1))).tint(p.accent)
                    Text("\(mode == .refresh ? "Refreshing" : "Downloading") \(tp.done) of \(tp.total)…")
                        .font(.uiSubheadline.monospacedDigit()).foregroundStyle(p.muted2)
                }
            } else {
                tripActionButton(mode: mode, offline: offline, offlineSize: offlineSize, picks: picks)
            }
        }
        .onAppear { tripAllCandidates = state.tripPrepCandidates(count: 200) }
        // A finished download batch (tripPrep → nil) changes what's still downloadable — refresh.
        .onChange(of: state.tripPrep == nil) { _, done in
            if done { tripAllCandidates = state.tripPrepCandidates(count: 200) }
        }
    }

    /// A two-level gliding pill (modelled on the Free · Premium/Monthly·Annual reference):
    /// a plain "Add new" segment, plus a "Manage" segment that collapses to a summary and
    /// expands — when selected — into a filled container holding Refresh | Delete sub-pills.
    ///
    /// One *persistent* accent highlight follows the selected zone (single-source matched
    /// geometry, like the app's nav bars) so it slides **and** grows in one continuous morph
    /// instead of two capsules cross-fading; a second `page` highlight slides between the
    /// sub-pills. The filled state maps the reference's black-pill/white-text to our dark theme,
    /// where `accent` is near-white and `accentInk` near-black.
    private var tripModePicker: some View {
        let managing = tripMode != .new
        return HStack(spacing: 4) {
            // Left — Add new. Its clear background is the highlight's source when selected.
            Text("Add new")
                .font(.uiCallout.weight(.semibold)).lineLimit(1)
                .foregroundStyle(managing ? p.muted : p.accentInk)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Color.clear.matchedGeometryEffect(id: "tripHL", in: tripSeg, isSource: !managing))
                .contentShape(Capsule())
                .hoverHighlight(active: !managing)
                .modifier(LinkCursor())
                .onTapGesture { withAnimation(Motion.fluid) { tripMode = .new } }
                .accessibilityLabel("Add new albums")
                .accessibilityAddTraits(managing ? [] : [.isSelected])

            // Right — Manage. Sub-pills stay laid out and cross-fade with the collapsed summary.
            ZStack {
                HStack(spacing: 3) {
                    tripSubPill(.refresh)
                    tripSubPill(.delete)
                }
                .padding(3)
                .opacity(managing ? 1 : 0)
                .allowsHitTesting(managing)
                .background {
                    if managing {   // the sliding sub-pill highlight (dark, sits on the accent fill)
                        Capsule().fill(p.page).matchedGeometryEffect(id: "tripSubHL", in: tripSeg, isSource: false)
                    }
                }

                VStack(spacing: 1) {
                    Text("Manage").font(.uiCallout.weight(.semibold))
                    Text("Refresh · Delete").font(.uiCaption.weight(.medium)).foregroundStyle(p.muted2)
                }
                .foregroundStyle(p.muted)
                .opacity(managing ? 0 : 1)
                .allowsHitTesting(false)
            }
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(Color.clear.matchedGeometryEffect(id: "tripHL", in: tripSeg, isSource: managing))
            .contentShape(Capsule())
            .hoverHighlight(active: managing)
            .modifier(LinkCursor())
            .onTapGesture { if !managing { withAnimation(Motion.fluid) { tripMode = .refresh } } }
            .accessibilityLabel("Manage offline downloads")
        }
        .padding(4)
        // The one accent highlight morphs to whichever zone is the source (add-new / manage).
        .background(Capsule().fill(p.accent).matchedGeometryEffect(id: "tripHL", in: tripSeg, isSource: false))
        .background(Capsule().fill(p.glassFill.opacity(0.5)))
        .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    /// A sub-pill inside the expanded "Manage" container. Active = a raised dark `page` pill (via
    /// the sliding `tripSubHL` highlight) with light (or red, for delete) text; inactive = muted
    /// dark ink on the light accent container, with a hover fill so it reads as clickable.
    private func tripSubPill(_ m: TripMode) -> some View {
        let active = tripMode == m
        return Text(m.label)
            .font(.uiCallout.weight(.semibold)).lineLimit(1)
            .foregroundStyle(active ? (m == .delete ? Color.red : p.text) : p.accentInk.opacity(0.55))
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(Color.clear.matchedGeometryEffect(id: "tripSubHL", in: tripSeg, isSource: active))
            .contentShape(Capsule())
            .hoverHighlight(active: active)
            .modifier(LinkCursor())
            .onTapGesture { withAnimation(Motion.fluid) { tripMode = m } }
            .accessibilityAddTraits(active ? [.isSelected] : [])
    }

    /// The "Add new" flow: budget slider, a cover peek of the mix, and the familiar/new legend.
    /// `picks` is passed in (sliced from the cached candidate list) so nothing recomputes on drag.
    @ViewBuilder private func tripNewBody(_ picks: [Album]) -> some View {
        let bytes = picks.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        let newCount = picks.filter { state.playCount(for: $0) == 0 }.count
        let familiar = picks.count - newCount

        Slider(value: Binding(get: { Double(tripBudget) }, set: { tripBudget = Int($0) }),
               in: 5...200, step: 5)
            .accessibilityLabel("Trip album budget")

        if picks.isEmpty {
            Text("Everything's already downloaded — you're trip-ready.")
                .font(.uiCallout).foregroundStyle(p.muted)
        } else {
            coverPeek(picks)
            HStack(spacing: Space.s4) {
                legendDot(count: familiar, label: "familiar", filled: true)
                legendDot(count: newCount, label: "new", filled: false)
                Spacer()
                Text("~\(size)")
                    .font(.uiCallout.weight(.semibold).monospacedDigit()).foregroundStyle(p.muted)
            }
        }
    }

    /// A row of overlapping album covers, capped at nine with a "+N" tail.
    private func coverPeek(_ albums: [Album]) -> some View {
        HStack(spacing: -14) {
            ForEach(albums.prefix(9)) { a in
                AlbumArt(album: a, corner: Radius.thumb)
                    .frame(width: 46, height: 46)
                    .overlay(RoundedRectangle(cornerRadius: Radius.thumb, style: .continuous)
                        .strokeBorder(p.page, lineWidth: 2))
            }
            if albums.count > 9 {
                Text("+\(albums.count - 9)")
                    .font(.uiCallout.weight(.bold).monospacedDigit()).foregroundStyle(p.muted)
                    .frame(width: 46, height: 46)
                    .background(Circle().fill(p.glassFill))
                    .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
                    .padding(.leading, 4)
            }
        }
    }

    /// The primary button, whose action and styling follow the selected mode.
    @ViewBuilder private func tripActionButton(mode: TripMode, offline: [Album],
                                               offlineSize: String, picks: [Album]) -> some View {
        switch mode {
        case .new:
            Button { state.prepForTrip(count: tripBudget) } label: {
                tripButtonLabel(icon: "arrow.down.circle.fill",
                                text: picks.isEmpty ? "Nothing to download"
                                                    : "Download \(picks.count) album\(picks.count == 1 ? "" : "s")",
                                destructive: false)
            }
            .modifier(GlassButton(prominent: true)).controlSize(.large)
            .opacity(picks.isEmpty ? 0.4 : 1).disabled(picks.isEmpty)

        case .refresh:
            Button { state.refreshOfflineAlbums() } label: {
                tripButtonLabel(icon: "arrow.clockwise.circle.fill",
                                text: "Refresh \(offline.count) offline album\(offline.count == 1 ? "" : "s")",
                                destructive: false)
            }
            .modifier(GlassButton(prominent: true)).controlSize(.large)

        case .delete:
            let size = offlineSize
            Button(role: .destructive) { confirmingTripDelete = true } label: {
                tripButtonLabel(icon: "trash.fill",
                                text: "Delete \(offline.count) download\(offline.count == 1 ? "" : "s") · ~\(size)",
                                destructive: true)
            }
            .modifier(GlassButton()).controlSize(.large)
            .confirmationDialog("Delete all offline downloads?",
                                isPresented: $confirmingTripDelete, titleVisibility: .visible) {
                Button("Delete \(offline.count) download\(offline.count == 1 ? "" : "s")", role: .destructive) {
                    state.deleteOfflineAlbums()
                    tripMode = .new
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Frees ~\(size). The albums stay in your library and can be downloaded again.")
            }
        }
    }

    /// Label for the trip action button; destructive (delete) paints its content red on the
    /// neutral glass button instead of a filled red pill.
    @ViewBuilder
    private func tripButtonLabel(icon: String, text: String, destructive: Bool) -> some View {
        let label = HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
        }
        .font(.uiBody.weight(.bold))
        .frame(maxWidth: .infinity)
        if destructive { label.foregroundStyle(.red) } else { label }
    }

    /// A small coloured-dot + count label for the trip-prep mix legend.
    private func legendDot(count: Int, label: String, filled: Bool) -> some View {
        HStack(spacing: 5) {
            Circle().fill(filled ? p.accent : p.glassFill)
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: filled ? 0 : 1))
                .frame(width: 9, height: 9)
            Text("\(count) \(label)").font(.uiSubheadline.weight(.medium)).foregroundStyle(p.muted)
        }
    }

    /// Status dot colour for a library-health row: red = lost (gone, no copy), green = archived
    /// (gone but saved offline), orange = a disk problem we might fix.
    private func healthDot(_ kind: LibraryIssue.Kind) -> Color {
        switch kind {
        case .lost: return Color(red: 0.90, green: 0.28, blue: 0.24)
        case .archived: return Color(red: 0.30, green: 0.72, blue: 0.45)
        case .missingFile, .noSource: return Color(red: 0.95, green: 0.62, blue: 0.20)
        }
    }

    private func card(_ title: String, icon: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack(spacing: Space.s2) {
                Image(systemName: icon).font(.uiCallout.weight(.semibold))
                    .foregroundStyle(p.muted2).frame(width: 16)
                Text(title).font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
            }
            .accessibilityElement()
            .accessibilityLabel(title)
            .accessibilityAddTraits(.isHeader)

            // Related controls inside a card → the small step (s3) between them.
            VStack(alignment: .leading, spacing: Space.s3) { content() }
                .padding(Space.s5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardSurface()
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
        Text(text).font(.uiSubheadline).foregroundStyle(p.muted2)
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
                    .background(RoundedRectangle(cornerRadius: Radius.row, style: .continuous).fill(p.page))
                    .clipShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .accessibilityHidden(true)
                HStack(spacing: 6) {
                    Text(title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.uiTitle3)
                        .foregroundStyle(selected ? p.accent : p.muted2)
                }
                if let subtitle {
                    Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Space.s3)
            // Tiles in a row are as tall as the tallest, subtitle or not.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .fill(selected ? p.glassFill : Color.clear))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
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
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(pal.text).frame(width: 34, height: 6)
                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(pal.muted).frame(width: 24, height: 5)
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
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(p.text.opacity(0.9 - Double(i) * 0.28))
                        .frame(width: 30, height: 30)
                        .rotation3DEffect(.degrees(-28), axis: (x: 0, y: 1, z: 0))
                        .offset(x: CGFloat(i) * 14 - 10)
                        .zIndex(Double(3 - i))
                }
            }
        case .ring:
            // Five covers on a concave arc: the middle one furthest away, the ends turned in.
            ZStack {
                ForEach(-2...2, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(p.text.opacity(i == 0 ? 0.9 : 0.6))
                        .frame(width: 16, height: 16)
                        .scaleEffect(1 + 0.12 * CGFloat(abs(i)))
                        .rotation3DEffect(.degrees(Double(-i) * 24), axis: (x: 0, y: 1, z: 0), perspective: 0.5)
                        .offset(x: CGFloat(i) * 15)
                }
            }
        case .stack:
            // Sleeves standing one behind the other, each further one higher and smaller.
            ZStack {
                ForEach(0..<4, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(p.text.opacity(0.9 - Double(i) * 0.18))
                        .frame(width: 30, height: 30)
                        .scaleEffect(1 - CGFloat(i) * 0.12, anchor: .bottom)
                        .offset(y: 10 - CGFloat(i) * 7)
                        .zIndex(Double(4 - i))
                }
            }
        }
    }

    private func roomPresetButton(_ name: String) -> some View {
        let on = player.roomEnabled && player.roomPresetName == name
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                player.roomPresetName = name
                if name != Room.off.name { player.roomEnabled = true }
            }
        } label: {
            Text(name).font(.uiCallout.weight(.semibold))
        }
        .modifier(GlassButton(prominent: on))
        .accessibilityLabel("Room preset: \(name)")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func transitionButton(_ m: TransitionMode) -> some View {
        let on = player.transitionMode == m
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) { player.transitionMode = m }
        } label: {
            Text(m.label).font(.uiCallout.weight(.semibold))
        }
        .modifier(GlassButton(prominent: on))
        .disabled(player.djMode)
        .help(player.djMode ? "Turn DJ mode off to use transitions" : "")
        .accessibilityLabel("Transitions: \(m.label)")
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func miniStyleButton(_ s: MiniPlayerStyle) -> some View {
        let on = state.miniPlayerStyle == s
        return Button {
            state.miniPlayerStyle = s
        } label: {
            Text(s.label).font(.uiCallout.weight(.semibold))
        }
        .modifier(GlassButton(prominent: on))
        .accessibilityLabel(s.label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func sourceButton(_ s: CreditsSource) -> some View {
        let on = creditsSource == s
        return Button {
            creditsSource = s
            MetadataPrefs.creditsSource = s
        } label: {
            Text(s.label).font(.uiCallout.weight(.semibold))
        }
        .modifier(GlassButton(prominent: on))
        .accessibilityLabel(s.label)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    private func pillButton(_ label: String, subtle: Bool = false, icon: String? = nil, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Space.s2) {
                if let icon { Image(systemName: icon).font(.uiSubheadline.weight(.bold)) }
                Text(label).font(.uiCallout.weight(.bold))
            }
        }
        .modifier(GlassButton(prominent: !subtle)).controlSize(.large)
    }
}
