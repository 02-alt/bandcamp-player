import SwiftUI
import AppKit
import CabinCore

// Settings — a full page in the main window (⌘, · Cabin › Settings… · the header gear · the
// palette), laid out like the iPhone app's Settings: your Bandcamp account card on top, a row of
// glass action tiles, then one rounded card per concept whose rows (symbol, title, one-line
// subtitle, chevron) open a detail page. Back (the glass chevron, ⌘[ or Esc) pops a page, or
// closes Settings from the top. Wording and grouping follow iOS wherever a setting exists on
// both; Mac-only settings sit in their matching card or in "This Mac" / "Devices".
// Native controls only (Toggle, Picker, Slider, `.glass` buttons) inside card containers, in
// Cabin's monochrome — never the system blue. Every setting keeps its storage key.

/// A Settings detail page.
enum SettingsPage: String, Hashable, CaseIterable {
    case bandcamp, equalizer, slowedReverb, room, playback, songsToPhone, downloads, health, metadata
    case appearance, crate, menuBar, wifi, sharing, about

    var title: String {
        switch self {
        case .bandcamp:     "Bandcamp"
        case .equalizer:    "Equalizer"
        case .slowedReverb: "Slowed + Reverb"
        case .room:         "Room Effects"
        case .playback:     "Playback"
        case .songsToPhone: "Songs to your iPhone"
        case .downloads:    "Downloads"
        case .health:       "Library Health"
        case .metadata:     "Metadata & Credits"
        case .appearance:   "Appearance"
        case .crate:        "Crate"
        case .menuBar:      "Menu Bar & Login"
        case .wifi:         "iPhone over Wi-Fi"
        case .sharing:      "Sharing & iCloud"
        case .about:        "About Cabin"
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var path: [SettingsPage] = []

    var body: some View {
        ZStack {
            if let page = path.last {
                SettingsChrome(title: page.title, back: back) { pageContent(page) }
                    .id(page)
                    .transition(pageTransition)
            } else {
                SettingsChrome(title: "Settings", back: back) { SettingsRoot(push: push) }
                    .transition(pageTransition)
            }
        }
        .tint(p.muted)
        // ⌘[ and Esc go back — hidden in-page buttons (as RootView does for detail pages), live
        // only while nothing that owns its own Esc (palette, search, drawers, Now Playing) is up.
        .background {
            if ownsBack {
                Button("") { back() }.keyboardShortcut("[", modifiers: .command).hidden()
                Button("") { back() }.keyboardShortcut(.escape, modifiers: []).hidden()
            }
        }
        .sheet(isPresented: $state.cloudSendOpen) {
            CloudSendView().environmentObject(state).environment(\.palette, p)
        }
        .onAppear {
            // QA: CABIN_SETTINGS_PAGE=<page> opens on that detail page.
            if let s = ProcessInfo.processInfo.environment["CABIN_SETTINGS_PAGE"], let page = SettingsPage(rawValue: s) {
                path = [page]
            }
        }
    }

    private var ownsBack: Bool {
        !state.paletteOpen && !state.searchOpen && !state.friendsOpen && !state.queueOpen
            && !player.expanded && state.firstListenAlbum == nil && !state.anyDetailOpen
    }

    private var pageTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                              removal: .opacity)
    }

    private func push(_ page: SettingsPage) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)) { path.append(page) }
    }

    private func back() {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : .smooth(duration: 0.3)) {
            if path.isEmpty { state.screen = state.lastLibraryScreen } else { path.removeLast() }
        }
    }

    @ViewBuilder private func pageContent(_ page: SettingsPage) -> some View {
        switch page {
        case .bandcamp:     SettingsBandcampPage()
        case .equalizer:    SettingsEqualizerPage()
        case .slowedReverb: SettingsSlowedReverbPage()
        case .room:         SettingsRoomPage()
        case .playback:     SettingsPlaybackPage()
        case .songsToPhone: SettingsSongsToPhonePage()
        case .downloads:    SettingsDownloadsPage()
        case .health:       SettingsHealthPage()
        case .metadata:     SettingsMetadataPage()
        case .appearance:   SettingsAppearancePage()
        case .crate:        SettingsCratePage()
        case .menuBar:      SettingsMenuBarPage()
        case .wifi:         SettingsWiFiPage()
        case .sharing:      SettingsSharingPage()
        case .about:        SettingsAboutPage()
        }
    }
}

// MARK: - Page chrome and building blocks

/// One Settings page: the glass Back chevron, a large title, then the page's cards in a centred,
/// readable column that scrolls on under the floating player.
private struct SettingsChrome<Content: View>: View {
    let title: String
    let back: () -> Void
    @ViewBuilder var content: Content
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    /// Close to the iPhone sheet's proportions, so cards read as cards on a wide window.
    private static var column: CGFloat { 640 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.s6) {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Button(action: back) { Image(systemName: "chevron.left").font(.title3.weight(.semibold)) }
                        .glassIconButton(side: 44)
                        .help("Back (⌘[)")
                        .accessibilityLabel("Back")
                    Text(title).font(.uiPageTitle.weight(.bold)).kerning(-0.6).foregroundStyle(p.text)
                        .lineLimit(1).accessibilityAddTraits(.isHeader)
                }
                content
            }
            .padding(.horizontal, Space.page)
            .padding(.top, Space.s7)
            .padding(.bottom, Space.s7 + state.playerBarHeight)
            .frame(maxWidth: Self.column + 2 * Space.page, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .runsUnderPlayer()
    }
}

/// A rounded card holding rows — the iPhone's inset-grouped section, built from native pieces.
private struct SettingsCard<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content
    @Environment(\.palette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            if let header {
                Text(header).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted)
                    .padding(.horizontal, Space.s4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .cardSurface(22)
            if let footer {
                Text(footer).font(.uiSubheadline).foregroundStyle(p.muted2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Space.s4)
            }
        }
    }
}

/// The hairline between two rows, inset past the symbol column like iOS.
private struct RowDivider: View {
    var inset: CGFloat = 56
    @Environment(\.palette) private var p
    var body: some View { Rectangle().fill(p.edgeSoft).frame(height: 1).padding(.leading, inset) }
}

/// A row's label: monochrome symbol in a fixed column, title and a one-line subtitle.
private struct RowText: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @Environment(\.palette) private var p
    var body: some View {
        HStack(spacing: Space.s3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(p.muted)
                    .frame(width: 28).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.uiBody).foregroundStyle(p.text).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                }
            }
        }
    }
}

/// Row padding: roomy, like the iPhone's subtitle cells.
private extension View {
    func rowPadding() -> some View { padding(.horizontal, Space.s4).padding(.vertical, 11) }
}

/// A row that opens a page: the whole row is the button, with a hover wash and a system chevron.
private struct NavRow: View {
    let title: String
    let symbol: String
    let subtitle: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack {
                RowText(title: title, subtitle: subtitle, symbol: symbol)
                Spacer(minLength: Space.s3)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .rowPadding()
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowStyle())
        .accessibilityHint("Opens \(title)")
    }
}

/// Hover wash + press dim for a whole-row button; the focus ring stays the system's.
private struct SettingsRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { RowStyleBody(configuration: configuration) }
}

private struct RowStyleBody: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.palette) private var p
    @State private var hovering = false
    var body: some View {
        configuration.label
            .background(p.glassFill.opacity(configuration.isPressed ? 1 : hovering ? 0.7 : 0))
            .onHover { hovering = $0 }
            .animation(Motion.hover, value: hovering)
    }
}

/// A row with a control on the right.
private struct ControlRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack {
            RowText(title: title, subtitle: subtitle, symbol: symbol)
            Spacer(minLength: Space.s3)
            trailing
        }
        .rowPadding()
    }
}

/// A switch row.
private struct ToggleRow: View {
    let title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            RowText(title: title, subtitle: subtitle, symbol: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
        .rowPadding()
    }
}

/// A slider row with its live value.
private struct SliderRow: View {
    let title: String
    var symbol: String? = nil
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double? = nil
    let label: String
    var body: some View {
        ControlRow(title: title, symbol: symbol) {
            HStack(spacing: Space.s3) {
                Group {
                    if let step { Slider(value: $value, in: range, step: step) } else { Slider(value: $value, in: range) }
                }
                .frame(width: 220)
                .accessibilityLabel(title)
                Text(label).font(.uiSubheadline.monospacedDigit()).foregroundStyle(.secondary)
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }
}

/// A page's main action: a full-width Liquid Glass button.
private struct WideButton: View {
    let title: String
    let symbol: String
    var prominent = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.uiBody.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        }
        .modifier(GlassButton(prominent: prominent))
        .controlSize(.large)
    }
}

/// A small Liquid Glass button inside a row.
private struct RowButton: View {
    let title: String
    var prominent = false
    let action: () -> Void
    var body: some View {
        Button(title, action: action).modifier(GlassButton(prominent: prominent))
    }
}

/// One glass action tile's face: symbol over a short label (the iPhone's Sync / Import / Share).
private struct TileLabel: View {
    let title: String
    let symbol: String
    var busy = false
    @Environment(\.palette) private var p
    var body: some View {
        VStack(spacing: 6) {
            Group {
                if busy { ProgressView().controlSize(.small) } else { Image(systemName: symbol).font(.title2) }
            }
            .frame(height: 28)
            .contentTransition(.symbolEffect(.replace))
            Text(title).font(.uiSubheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(p.text)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .contentShape(.rect(cornerRadius: 22))
        .modifier(TileGlass())
    }
}

private struct SettingsTile: View {
    let title: String
    let symbol: String
    var busy = false
    let action: () -> Void
    var body: some View {
        Button(action: action) { TileLabel(title: title, symbol: symbol, busy: busy) }
            .buttonStyle(TileStyle())
    }
}

/// Press feedback for a tile (the glass itself is `TileGlass`).
private struct TileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Interactive Liquid Glass on macOS 26 (hover and press light it up); the card surface before.
private struct TileGlass: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))
        } else {
            content.cardSurface(22)
        }
    }
}

private struct Footnote: View {
    let text: String
    @Environment(\.palette) private var p
    var body: some View {
        Text(text).font(.uiSubheadline).foregroundStyle(p.muted2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Space.s4)
    }
}

// MARK: - Top level

private struct SettingsRoot: View {
    let push: (SettingsPage) -> Void
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false
    @AppStorage("cabin.statsSync") private var statsSync = true
    @AppStorage("ambientTheming") private var ambientTheming = true
    @AppStorage("menuBarPlayer") private var menuBarPlayer = true
    @AppStorage("crateArrows") private var crateArrows = false
    @AppStorage("lyricsEnabled") private var lyricsEnabled = true
    @AppStorage(TransferHost.enabledKey) private var transferSharing = false
    @ObservedObject private var transferHost = TransferHost.shared
    @State private var shareCopied = false

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }
    private var bandcampCount: Int { state.albums.filter { $0.source == .bandcamp }.count }
    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var downloadedCount: Int { state.albums.filter { $0.isDownloaded }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            accountCard
            tiles

            SettingsCard(header: "Sound") {
                NavRow(title: "Equalizer", symbol: "slider.horizontal.3",
                       subtitle: "10-band EQ · \(player.eqEnabled ? "On" : "Off")") { push(.equalizer) }
                RowDivider()
                NavRow(title: "Slowed + Reverb", symbol: "dial.medium",
                       subtitle: "Speed, pitch and reverb · \(player.djMode ? "On" : "Off")") { push(.slowedReverb) }
                RowDivider()
                NavRow(title: "Room Effects", symbol: "speaker.wave.2",
                       subtitle: player.roomEnabled && player.roomPresetName != Room.off.name
                           ? "\(player.roomPresetName) · On" : "Warmth, radio, through a wall · Off") { push(.room) }
                RowDivider()
                NavRow(title: "Playback", symbol: "shuffle",
                       subtitle: "\(player.transitionMode == .crossfade ? "Crossfade" : "No crossfade") · synced lyrics \(lyricsEnabled ? "on" : "off")") { push(.playback) }
            }

            SettingsCard(header: "Library", footer: state.isOnline ? nil : "You're offline — streaming is paused; downloaded music still plays.") {
                NavRow(title: "Songs to your iPhone", symbol: "icloud.and.arrow.up",
                       subtitle: !cloudSyncImports ? "Off · send Mac imports via iCloud"
                           : state.cloudUploadedIDs.isEmpty ? "On · no albums sent yet"
                           : "\(state.cloudUploadedIDs.count) album\(state.cloudUploadedIDs.count == 1 ? "" : "s") sent") { push(.songsToPhone) }
                RowDivider()
                NavRow(title: "Downloads", symbol: "arrow.down.circle",
                       subtitle: "\(downloadedCount) saved offline · \(downloadableCount) remaining") { push(.downloads) }
                RowDivider()
                NavRow(title: "Library Health", symbol: "stethoscope",
                       subtitle: "Find albums that can't play") { push(.health) }
                RowDivider()
                NavRow(title: "Metadata & Credits", symbol: "text.badge.plus",
                       subtitle: "Credits from \(MetadataPrefs.creditsSource.label)") { push(.metadata) }
            }

            SettingsCard(header: "This Mac") {
                NavRow(title: "Appearance", symbol: "circle.lefthalf.filled",
                       subtitle: "Ambient cover theming \(ambientTheming ? "on" : "off")") { push(.appearance) }
                RowDivider()
                NavRow(title: "Crate", symbol: "square.stack",
                       subtitle: "\(state.crateStyle.label) · arrows \(crateArrows ? "on" : "off")") { push(.crate) }
                RowDivider()
                NavRow(title: "Menu Bar & Login", symbol: "menubar.rectangle",
                       subtitle: "Menu bar player \(menuBarPlayer ? "on" : "off") · \(LoginItem.isEnabled ? "opens at login" : "not at login")") { push(.menuBar) }
            }

            SettingsCard(header: "Devices") {
                NavRow(title: "iPhone over Wi-Fi", symbol: "wifi",
                       subtitle: "\(transferSharing ? "Sharing" : "Off") · \(transferHost.trustedDevices.count) paired with a code") { push(.wifi) }
            }

            SettingsCard(header: "Privacy") {
                NavRow(title: "Sharing & iCloud", symbol: "lock",
                       subtitle: "Stats sync \(statsSync ? "on" : "off")") { push(.sharing) }
            }

            SettingsCard(header: "About") {
                NavRow(title: "About Cabin", symbol: "info.circle",
                       subtitle: "\(WhatsNew.productTitle) · v\(appVersion)") { push(.about) }
            }
        }
    }

    /// You and your Bandcamp account: photo, name, and what the account holds.
    private var accountCard: some View {
        Button { push(.bandcamp) } label: {
            HStack(spacing: 14) {
                AccountAvatar()
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.profile.hasName ? state.profile.name : "Bandcamp")
                        .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(state.isConnected
                         ? (state.bandcampSessionExpired ? "Session expired · reconnect"
                            : "Bandcamp account · \(bandcampCount.formatted()) album\(bandcampCount == 1 ? "" : "s")")
                         : "Connect your Bandcamp account")
                        .font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: Space.s3)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Space.s4).padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowStyle())
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .cardSurface(22)
        .accessibilityHint("Bandcamp account")
    }

    /// Sync (or Connect), Import and Share — the three things you *do* from Settings.
    private var tiles: some View {
        GlassGroup(blend: 2) {
            HStack(spacing: Space.s3) {
                if state.isConnected {
                    let syncing = state.sync == .syncing
                    SettingsTile(title: syncing ? "Syncing…" : "Sync", symbol: "arrow.triangle.2.circlepath", busy: syncing) {
                        Task { await state.syncBandcamp(announce: true) }
                    }
                    .disabled(syncing)
                } else {
                    SettingsTile(title: "Connect", symbol: "person.crop.circle.badge.plus") { state.connect() }
                }
                Menu {
                    Button("Files or Folder…") { state.pickAndImport() }
                    Button("Purchased Albums from Apple Music…") { state.importFromAppleMusic() }
                } label: {
                    TileLabel(title: "Import", symbol: "square.and.arrow.down")
                }
                .menuStyle(.button)
                .buttonStyle(TileStyle())
                .menuIndicator(.hidden)
                .accessibilityHint("Add audio files, album folders or your Apple Music purchases")
                SettingsTile(title: shareCopied ? "Copied" : "Share Top 10",
                     symbol: shareCopied ? "checkmark" : "square.and.arrow.up") { shareTopTen() }
                    .accessibilityHint("Copies a link to your top 10")
            }
        }
    }

    /// Same link as Profile › Share: this year's recap, copied to the clipboard.
    private func shareTopTen() {
        let recap = RecapBuilder.build(year: Calendar.current.component(.year, from: Date()), albums: state.albums)
        Task {
            guard let url = await RecapShare.link(for: recap, name: state.profile.name) else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            withAnimation(.easeOut(duration: 0.15)) { shareCopied = true }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            withAnimation(.easeOut(duration: 0.2)) { shareCopied = false }
        }
    }
}

private struct AccountAvatar: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    var body: some View {
        ZStack {
            Circle().fill(p.glassFill)
            if let img = state.profile.avatarImage {
                Image(nsImage: img).resizable().scaledToFill().clipShape(Circle())
            } else {
                Image(systemName: "person.fill").font(.title2).foregroundStyle(p.muted2)
            }
        }
        .frame(width: 56, height: 56)
        .accessibilityHidden(true)
    }
}

// MARK: - Bandcamp

private struct SettingsBandcampPage: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var confirmDisconnect = false
    @State private var showRestoreSheet = false
    private var bandcampCount: Int { state.albums.filter { $0.source == .bandcamp }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard {
                HStack(spacing: 14) {
                    AccountAvatar()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(state.profile.hasName ? state.profile.name : "Bandcamp")
                            .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
                        Text(state.isConnected
                             ? (state.bandcampSessionExpired ? "Session expired" : "Connected · \(bandcampCount.formatted()) albums")
                             : "Not connected")
                            .font(.uiSubheadline).foregroundStyle(p.muted)
                    }
                    Spacer()
                }
                .padding(.horizontal, Space.s4).padding(.vertical, 14)
            }

            if state.isConnected {
                VStack(alignment: .leading, spacing: Space.s2) {
                    if state.bandcampSessionExpired {
                        WideButton(title: "Reconnect Bandcamp", symbol: "person.crop.circle.badge.exclamationmark") { state.connect() }
                    } else {
                        let syncing = state.sync == .syncing
                        WideButton(title: syncing ? "Syncing…" : "Sync Now", symbol: "arrow.triangle.2.circlepath") {
                            Task { await state.syncBandcamp(announce: true) }
                        }
                        .disabled(syncing)
                    }
                    Footnote(text: "\(bandcampCount.formatted()) album\(bandcampCount == 1 ? "" : "s") synced. Cabin also syncs on launch; sync now after buying something new.")
                }
                if !AppState.hiddenBandcamp.isEmpty {
                    SettingsCard(footer: "Albums you removed from your library stay hidden on every sync until you restore them.") {
                        ControlRow(title: "\(AppState.hiddenBandcamp.count) removed album\(AppState.hiddenBandcamp.count == 1 ? "" : "s")",
                                   symbol: "arrow.uturn.backward") {
                            RowButton(title: "Restore…") { showRestoreSheet = true }
                        }
                    }
                }
                SettingsCard {
                    ControlRow(title: "Disconnect Bandcamp", subtitle: "Sign out on this Mac",
                               symbol: "rectangle.portrait.and.arrow.right") {
                        Button { confirmDisconnect = true } label: { Text("Disconnect…").foregroundStyle(.red) }
                            .modifier(GlassButton())
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: Space.s2) {
                    WideButton(title: "Connect Bandcamp", symbol: "person.crop.circle.badge.plus") { state.connect() }
                    Footnote(text: "Sign in to bring in every album you own on Bandcamp, ready to stream or download.")
                }
            }
        }
        .confirmationDialog("Disconnect Bandcamp?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) { state.disconnect() }
        } message: {
            Text("Your Bandcamp albums leave this library until you reconnect. Downloaded files stay on this Mac.")
        }
        .sheet(isPresented: $showRestoreSheet) {
            RestoreRemovedSheet(onDone: { showRestoreSheet = false }).environmentObject(state)
        }
    }
}

// MARK: - Sound

private struct SettingsEqualizerPage: View {
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(footer: "“Auto” picks a curve from the album’s genre. “Keep for this album” remembers the curve for the album that's playing.") {
                ToggleRow(title: "Equalizer", symbol: "slider.horizontal.3", isOn: $player.eqEnabled)
                RowDivider()
                // Same state as the Effects panel's Equalizer page and the right-click Equalizer menu.
                ControlRow(title: "Preset", symbol: "dial.medium") {
                    Picker("Preset", selection: Binding(get: { player.eqActivePreset },
                                                        set: { name in withAnimation(.easeInOut(duration: 0.2)) { player.selectEQPreset(name) } })) {
                        Text("Auto").tag("Auto")
                        Text("Flat").tag("Flat")
                        Section("By genre") { ForEach(EQ.styles) { Text($0.name).tag($0.name) } }
                        Section("Classic sounds") { ForEach(EQ.classicList) { Text($0.name).tag($0.name) } }
                        if player.albumEQ != nil { Text("Album").tag("Album") } else { Text("Custom").tag("Custom") }
                    }
                    .labelsHidden().fixedSize()
                }
                if player.albumEQ != nil {
                    RowDivider()
                    ToggleRow(title: "Keep for this album", symbol: "pin",
                              isOn: Binding(get: { player.albumEQ != nil }, set: { player.keepEQForAlbum($0) }))
                }
            }

            SettingsCard(header: "Bands", footer: "A 10-band graphic EQ — drag any band for a custom sound. The full Equalizer, with presets you can hear first, is in the player’s right-click menu.") {
                let gains = player.eqGains
                ForEach(Array(EQ.bands.enumerated()), id: \.offset) { i, hz in
                    if i > 0 { RowDivider(inset: Space.s4) }
                    SliderRow(title: hz >= 1000 ? "\(Int(hz / 1000)) kHz" : "\(Int(hz)) Hz",
                              value: Binding(get: { Double(gains.indices.contains(i) ? gains[i] : 0) },
                                             set: { player.setEQBand(i, Float($0)) }),
                              range: -12...12, step: 0.5,
                              label: String(format: "%+.1f dB", gains.indices.contains(i) ? gains[i] : 0))
                }
            }
            .disabled(!player.eqEnabled)
            .opacity(player.eqEnabled ? 1 : 0.5)
        }
    }
}

private struct SettingsSlowedReverbPage: View {
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(footer: "Slow tracks down (or speed them up) with the pitch bending like a turntable, then deepen the pitch and wrap it in reverb. Speed also appears as a fader on Now Playing. Pitch & reverb apply to downloaded tracks.") {
                ToggleRow(title: "Slowed + Reverb", symbol: "dial.medium", isOn: $player.djMode)
            }
            if player.djMode {
                SettingsCard(header: "Speed") {
                    SliderRow(title: "Speed", symbol: "speedometer", value: $player.speed, range: 0.5...1.5, step: 0.01,
                              label: String(format: "%.2f×", player.speed))
                    RowDivider()
                    HStack(spacing: Space.s2) {
                        RowButton(title: "0.75× screwed") { player.speed = 0.75 }
                        RowButton(title: "0.80× slowed") { player.speed = 0.80 }
                        RowButton(title: "1.0×") { player.speed = 1.0 }
                        RowButton(title: "1.25× fast") { player.speed = 1.25 }
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, 56).padding(.trailing, Space.s4).padding(.vertical, 10)
                }
                SettingsCard(header: "Pitch", footer: "A pitch shift on top of the speed drop — go lower for a deeper, more “screwed” sound without changing the tempo.") {
                    SliderRow(title: "Extra pitch", symbol: "tuningfork", value: $player.pitch, range: -12...12, step: 1,
                              label: player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch))
                }
                SettingsCard(header: "Reverb") {
                    SliderRow(title: "Reverb", symbol: "water.waves", value: $player.reverbMix, range: 0...100, step: 1,
                              label: String(format: "%.0f%%", player.reverbMix))
                }
                VStack(alignment: .leading, spacing: Space.s2) {
                    HStack(spacing: Space.s3) {
                        WideButton(title: "Slowed + Reverb", symbol: "dial.medium") {
                            player.speed = 0.80; player.pitch = 0; player.reverbMix = 40
                        }
                        WideButton(title: "Reset", symbol: "arrow.counterclockwise", prominent: false) {
                            player.speed = 1.0; player.pitch = 0; player.reverbMix = 0
                        }
                    }
                    Footnote(text: "Slowed + Reverb sets 0.80× with 40% reverb. Reset goes back to the dry original.")
                }
            }
        }
    }
}

private struct SettingsRoomPage: View {
    @EnvironmentObject var player: PlayerEngine

    var body: some View {
        let roomOn = player.roomEnabled && player.roomPresetName != Room.off.name
        SettingsCard(footer: "Tube Warmth adds analog saturation, Old Radio squeezes the music through a small speaker, Through a Wall makes it come from the next apartment. They stack on top of the EQ.") {
            ToggleRow(title: "Room effects", symbol: "speaker.wave.2", isOn: $player.roomEnabled)
            RowDivider()
            ControlRow(title: "Effect", symbol: "house") {
                Picker("Effect", selection: Binding(get: { player.roomPresetName },
                                                    set: { name in withAnimation(.easeInOut(duration: 0.2)) {
                                                        player.roomPresetName = name
                                                        if name != Room.off.name { player.roomEnabled = true }
                                                    } })) {
                    Text("None").tag(Room.off.name)
                    ForEach(Room.presets) { Text($0.name).tag($0.name) }
                }
                .labelsHidden().fixedSize()
            }
            RowDivider()
            SliderRow(title: "Amount", symbol: "circle.lefthalf.filled", value: $player.roomAmount, range: 0...1,
                      label: "\(Int((player.roomAmount * 100).rounded()))%")
                .disabled(!roomOn)
                .opacity(roomOn ? 1 : 0.5)
        }
    }
}

private struct SettingsPlaybackPage: View {
    @EnvironmentObject var player: PlayerEngine
    @AppStorage("lyricsEnabled") private var lyricsEnabled = true

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(header: "Transitions",
                 footer: player.djMode
                    ? "Unavailable while Slowed + Reverb is on: its engine plays one track at a time, so tracks can’t overlap."
                    : "\(player.transitionMode.blurb). Manual skips still cut instantly.") {
                ControlRow(title: "Between tracks", symbol: "shuffle") {
                    Picker("Between tracks", selection: Binding(get: { player.transitionMode },
                                                                set: { m in withAnimation(.easeInOut(duration: 0.2)) { player.transitionMode = m } })) {
                        ForEach(TransitionMode.allCases) { Text($0.label).tag($0) }
                    }
                    // .large: macOS 26 draws a segmented control as the Liquid Glass capsule only at
                    // large / extra large; at regular size it stays the flat rounded-rect control.
                    .labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
                    .disabled(player.djMode)
                }
            }
            SettingsCard(header: "Lyrics", footer: "Fetches time-synced lyrics from LRCLIB for a scrolling, tap-to-seek panel on Now Playing. Plain lyrics you import yourself show unsynced.") {
                ToggleRow(title: "Time-synced lyrics", symbol: "quote.bubble", isOn: $lyricsEnabled)
            }
        }
    }
}

// MARK: - Library

private struct SettingsSongsToPhonePage: View {
    @EnvironmentObject var state: AppState
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false

    var body: some View {
        SettingsCard(footer: "Pick which imported albums to put in your private iCloud so the iPhone app can download them. Uses your iCloud storage; Bandcamp albums aren't included (they download on each device).") {
            ToggleRow(title: "Send imported songs to iPhone", symbol: "icloud.and.arrow.up", isOn: $cloudSyncImports)
            if cloudSyncImports {
                RowDivider()
                ControlRow(title: state.cloudUploadedIDs.isEmpty ? "No albums sent yet" : "\(state.cloudUploadedIDs.count) albums sent",
                           symbol: "square.stack") {
                    RowButton(title: "Choose Albums…") { state.cloudSendOpen = true }
                }
            }
        }
    }
}

private struct SettingsDownloadsPage: View {
    @EnvironmentObject var state: AppState
    @AppStorage("offlineMode") private var offlineMode = false
    private var downloadableCount: Int { state.albums.filter { $0.canDownload }.count }
    private var downloadedCount: Int { state.albums.filter { $0.isDownloaded }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(footer: "Downloads are saved in the highest quality available. Streaming is 128 kbps.") {
                ControlRow(title: "Download folder",
                           subtitle: (AppState.libraryFolder.path as NSString).abbreviatingWithTildeInPath,
                           symbol: "folder") {
                    RowButton(title: "Show in Finder") {
                        try? FileManager.default.createDirectory(at: AppState.libraryFolder, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(AppState.libraryFolder)
                    }
                }
                RowDivider()
                ControlRow(title: "\(downloadedCount) saved offline", subtitle: "\(downloadableCount) remaining",
                           symbol: "arrow.down.circle") { EmptyView() }
            }
            WideButton(title: "Download All in FLAC", symbol: "arrow.down.circle") { state.downloadAll() }
                .disabled(downloadableCount == 0)
            SettingsCard(footer: "Auto-downloads albums in FLAC as you play them, so recently played music keeps working without a connection.") {
                ToggleRow(title: "Offline mode", symbol: "airplane", isOn: $offlineMode)
            }
        }
    }
}

private struct SettingsHealthPage: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            switch state.health {
            case .idle:
                VStack(alignment: .leading, spacing: Space.s2) {
                    WideButton(title: "Scan Library", symbol: "stethoscope") { state.scanLibraryHealth() }
                    Footnote(text: "Checks each album still plays — local files on disk, and that your Bandcamp albums haven't been removed by the artist.")
                }
            case .scanning(let done, let total):
                SettingsCard {
                    ControlRow(title: "Checking \(done) of \(total)…", symbol: "stethoscope") { ProgressView().controlSize(.small) }
                }
            case .done(let issues):
                if issues.isEmpty {
                    SettingsCard(footer: "Every album has a source that can play.") {
                        ControlRow(title: "No issues", symbol: "checkmark.seal") {
                            RowButton(title: "Scan Again") { state.scanLibraryHealth() }
                        }
                    }
                } else {
                    SettingsCard(header: "\(issues.count) issue\(issues.count == 1 ? "" : "s")",
                         footer: "Rescue and Re-download fetch the album again from Bandcamp.") {
                        ForEach(Array(issues.enumerated()), id: \.element.id) { i, issue in
                            if i > 0 { RowDivider() }
                            ControlRow(title: issue.title, subtitle: "\(issue.artist) · \(issue.reason)", symbol: symbol(issue.kind)) {
                                HStack(spacing: Space.s2) {
                                    RowButton(title: "Open") {
                                        state.screen = .grid
                                        state.openedAlbumID = issue.id
                                    }
                                    if issue.canRedownload {
                                        RowButton(title: issue.kind == .lost ? "Rescue" : "Re-download") { state.redownloadIssue(issue.id) }
                                    }
                                }
                            }
                        }
                    }
                    RowButton(title: "Scan Again") { state.scanLibraryHealth() }
                }
            }
        }
    }

    /// By shape, never colour alone: lost (gone, no copy), archived (gone but saved), disk problem.
    private func symbol(_ kind: LibraryIssue.Kind) -> String {
        switch kind {
        case .lost: "xmark.circle"
        case .archived: "archivebox"
        case .missingFile, .noSource: "exclamationmark.triangle"
        }
    }
}

private struct SettingsMetadataPage: View {
    @State private var discogsToken = MetadataPrefs.discogsToken ?? ""
    @State private var lastfmKey = RadioPrefs.lastfmKey ?? ""
    @State private var autoEnrich = MetadataPrefs.autoEnrich
    @State private var creditsSource = MetadataPrefs.creditsSource

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(header: "Credits",
                 footer: creditsSource == .musicbrainz ? "MusicBrainz — free, no account or token needed."
                    : creditsSource == .discogs ? "Discogs — richest credits, but needs a token below."
                    : "Automatic — uses Discogs if you’ve added a token, otherwise MusicBrainz.") {
                ControlRow(title: "Credits source", symbol: "person.2") {
                    Picker("Credits source", selection: $creditsSource) {
                        ForEach(CreditsSource.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .onChange(of: creditsSource) { _, s in MetadataPrefs.creditsSource = s }
                }
            }
            SettingsCard(header: "Tokens",
                 footer: "Both are free and optional. Discogs (discogs.com/settings/developers) unlocks full personnel credits; Last.fm makes artist radio smarter with similar artists.") {
                ControlRow(title: "Discogs", symbol: "key") {
                    tokenField("Paste token", text: $discogsToken)
                        .onChange(of: discogsToken) { _, v in MetadataPrefs.discogsToken = v.trimmingCharacters(in: .whitespaces) }
                }
                RowDivider()
                ControlRow(title: "Last.fm", symbol: "dot.radiowaves.left.and.right") {
                    HStack(spacing: Space.s2) {
                        tokenField("Paste key", text: $lastfmKey)
                            .onChange(of: lastfmKey) { _, v in RadioPrefs.lastfmKey = v.trimmingCharacters(in: .whitespaces) }
                        RowButton(title: "Get a Key…") {
                            if let url = URL(string: "https://www.last.fm/api/account/create") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
            }
            SettingsCard(header: "Imports", footer: "On import, Cabin fetches cover art, cleans up track and album names, and pulls credits.") {
                ToggleRow(title: "Auto-enrich imports", symbol: "wand.and.stars", isOn: $autoEnrich)
                    .onChange(of: autoEnrich) { _, v in MetadataPrefs.autoEnrich = v }
            }
        }
    }

    private func tokenField(_ prompt: String, text: Binding<String>) -> some View {
        SecureField(prompt, text: text, prompt: Text(prompt))
            .textFieldStyle(.roundedBorder)
            .font(.system(.body, design: .monospaced))
            .frame(width: 180)
    }
}

// MARK: - This Mac

private struct SettingsAppearancePage: View {
    @EnvironmentObject var state: AppState
    @AppStorage("ambientTheming") private var ambientTheming = true

    var body: some View {
        SettingsCard(footer: "Tints the background glow with a colour pulled from the now-playing cover, in the app and on share cards.") {
            // Light / Auto are off pending the light-mode redesign (AppState.lightModeEnabled).
            if AppState.lightModeEnabled {
                ControlRow(title: "Appearance", symbol: "circle.lefthalf.filled") {
                    Picker("Appearance", selection: $state.appearanceMode) {
                        Text("Light").tag(AppState.AppearanceMode.light)
                        Text("Dark").tag(AppState.AppearanceMode.dark)
                        Text("Auto").tag(AppState.AppearanceMode.system)
                    }
                    .labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
                }
                RowDivider()
            }
            ToggleRow(title: "Ambient cover theming", symbol: "paintbrush", isOn: $ambientTheming)
        }
    }
}

private struct SettingsCratePage: View {
    @EnvironmentObject var state: AppState
    @AppStorage("crateArrows") private var crateArrows = false

    var body: some View {
        SettingsCard(footer: "The arrows add ◀ ▶ buttons next to Play for stepping through albums. The deck is also swipeable, scrollable and clickable, and ← / → always flip it.") {
            ControlRow(title: "Cover carousel", subtitle: state.crateStyle.blurb, symbol: "square.stack") {
                Picker("Cover carousel", selection: Binding(get: { state.crateStyle },
                                                            set: { s in withAnimation(.easeInOut(duration: 0.2)) { state.crateStyle = s } })) {
                    ForEach(CrateStyle.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(.large).fixedSize()
            }
            RowDivider()
            ToggleRow(title: "Album navigation arrows", symbol: "arrow.left.arrow.right", isOn: $crateArrows)
        }
    }
}

private struct SettingsMenuBarPage: View {
    @AppStorage("menuBarPlayer") private var menuBarPlayer = true
    @State private var openAtLogin = LoginItem.isEnabled
    @State private var loginError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(footer: "A now-playing item in the macOS menu bar with transport controls and volume. Press ⌘K anywhere for the command palette.") {
                ToggleRow(title: "Menu bar player", symbol: "menubar.rectangle", isOn: $menuBarPlayer)
            }
            SettingsCard(footer: loginError ?? "Starts Cabin when you log in, so sharing with your iPhone is ready without opening it.") {
                ToggleRow(title: "Open at login", symbol: "power", isOn: $openAtLogin)
                if loginError == nil, LoginItem.needsApproval {
                    RowDivider()
                    ControlRow(title: "Needs approval", subtitle: "Allow Cabin in Login Items", symbol: "exclamationmark.circle") {
                        RowButton(title: "Open Login Items…") { LoginItem.openSystemSettings() }
                    }
                }
            }
        }
        .onChange(of: openAtLogin) { _, on in
            guard on != LoginItem.isEnabled else { return }
            do { try LoginItem.set(on); loginError = nil }
            catch { loginError = "Couldn't change the login item: \(error.localizedDescription)" }
            openAtLogin = LoginItem.isEnabled || LoginItem.needsApproval
        }
    }
}

// MARK: - Devices

private struct SettingsWiFiPage: View {
    @Environment(\.palette) private var p
    @AppStorage(TransferHost.enabledKey) private var transferSharing = false
    @AppStorage(TransferHost.keepInMenuBarKey) private var keepInMenuBar = true
    @AppStorage(TransferHost.saveSpaceKey) private var transferSaveSpace = false
    @ObservedObject private var transferHost = TransferHost.shared
    @State private var showPairSheet = false
    @State private var deviceToRemove: TrustedDevice?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            SettingsCard(footer: statusNote) {
                ToggleRow(title: "Share library with iPhone", symbol: "wifi", isOn: $transferSharing)
                ForEach(transferHost.connected) { d in
                    RowDivider()
                    ControlRow(title: d.name, subtitle: "Connected", symbol: "iphone.radiowaves.left.and.right") { EmptyView() }
                }
                // Albums on their way (pulled by the iPhone or pushed from here), with per-album progress.
                ForEach(transferHost.batches) { batch in
                    RowDivider()
                    HStack(alignment: .top, spacing: Space.s3) {
                        Image(systemName: "arrow.up.circle").font(.system(size: 17)).foregroundStyle(p.muted)
                            .frame(width: 28).accessibilityHidden(true)
                        TransferBatchRows(batch: batch, album: transferHost.album, fileCount: transferHost.fileCount(of:))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .rowPadding()
                }
            }
            SettingsCard(header: "Format",
                         footer: (transferSaveSpace
                                  ? "Lossless albums go as AAC 256 kbps, about a fifth of the size. MP3 and AAC files go as they are."
                                  : "Albums go as they are. WAV and AIFF go as Apple Lossless: the same sound, about half the size.")
                                 + " Your files on this Mac aren't changed. Converted copies are kept in a cache, so sending again is quick.") {
                ToggleRow(title: "Save space on iPhone", subtitle: transferSaveSpace ? "AAC 256 kbps for lossless albums" : "Send albums as they are",
                          symbol: "arrow.down.right.and.arrow.up.left", isOn: $transferSaveSpace)
            }
            SettingsCard(footer: "Closing the window leaves Cabin running in the menu bar, so your iPhone can still reach the library. Quit with \u{2318}Q or from the Dock.") {
                ToggleRow(title: "Keep sharing from the menu bar", symbol: "menubar.rectangle", isOn: $keepInMenuBar)
                    .disabled(!transferSharing)
                    .opacity(transferSharing ? 1 : 0.5)
            }
            SettingsCard(header: "Trusted Devices",
                 footer: transferSharing ? "iPhones on your Apple Account connect with no code, through iCloud Keychain. For another Apple Account, Cabin shows a 6-digit code to enter on the iPhone."
                                         : "Turn on Share library with iPhone to pair.") {
                ControlRow(title: "Same Apple Account",
                           subtitle: transferHost.sameAccountAvailable ? (transferHost.sameAccountReady ? "Trusted automatically" : "Waiting for iCloud Keychain")
                                                                       : "Not in this build",
                           symbol: "person.badge.key") { EmptyView() }
                ForEach(transferHost.trustedDevices) { d in
                    RowDivider()
                    ControlRow(title: d.name, subtitle: "Paired \(d.pairedAt.formatted(date: .abbreviated, time: .omitted))", symbol: "iphone") {
                        RowButton(title: "Remove…") { deviceToRemove = d }
                            .accessibilityLabel("Remove \(d.name)")
                    }
                }
                RowDivider()
                ControlRow(title: "Another iPhone", symbol: "number") {
                    RowButton(title: "Pair with Code…") { showPairSheet = true }
                        .disabled(!transferSharing)
                }
            }
        }
        .onChange(of: transferSharing) { _, _ in transferHost.apply() }
        .onChange(of: keepInMenuBar) { _, _ in MenuBarController.shared.refreshInstalled() }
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
            // QA: CABIN_PAIR=1 opens the pair sheet.
            if ProcessInfo.processInfo.environment["CABIN_PAIR"] == "1" { showPairSheet = true }
        }
    }

    private var statusNote: String {
        switch transferHost.status {
        case .off: "Lets Cabin on your iPhone browse this Mac's library and download albums over Wi-Fi. Cabin needs to be open on this Mac."
        case .starting: "Starting\u{2026}"
        case .sharing: transferHost.connected.isEmpty ? "Sharing over Wi-Fi. Open Cabin on your iPhone to see this Mac." : "Sharing over Wi-Fi."
        case .failed(let why): "Couldn't start sharing: \(why)"
        }
    }
}

// MARK: - Privacy and About

private struct SettingsSharingPage: View {
    @AppStorage("cabin.statsSync") private var statsSync = true
    var body: some View {
        SettingsCard(header: "iCloud", footer: "Your listening history, name and photo stay in step with Cabin on your iPhone and other Macs through your private iCloud — so recaps, play counts and stats include every device. Songs aren't included.") {
            ToggleRow(title: "Sync stats & profile", symbol: "chart.bar", isOn: $statsSync)
        }
    }
}

private struct SettingsAboutPage: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var updater: UpdaterModel
    @Environment(\.palette) private var p
    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s6) {
            VStack(spacing: Space.s1) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text(WhatsNew.productTitle).font(.system(size: 30, weight: .bold)).kerning(-0.6)
                    .foregroundStyle(p.text).accessibilityAddTraits(.isHeader)
                Text("Version \(appVersion)").font(.uiSubheadline).foregroundStyle(p.muted)
            }
            .frame(maxWidth: .infinity)

            SettingsCard {
                NavRow(title: "What's New", symbol: "sparkles", subtitle: "The highlights from this update") {
                    state.showWhatsNew = true
                }
            }

            VStack(alignment: .leading, spacing: Space.s2) {
                GlassGroup(blend: 2) {
                    HStack(spacing: Space.s3) {
                        #if !APPSTORE
                        SettingsTile(title: "Check for Updates", symbol: "arrow.down.circle") { updater.checkForUpdates() }
                            .disabled(!updater.canCheckForUpdates)
                        #endif
                        SettingsTile(title: "Contact", symbol: "envelope") {
                            let subject = "[Cabin] — hello".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
                            if let url = URL(string: "mailto:TalkToBtbr@pm.me?subject=\(subject)") { NSWorkspace.shared.open(url) }
                        }
                    }
                }
                Footnote(text: "If you ever feel like talking to us, we're right here. Contact opens a pre-addressed email.")
            }

            Footnote(text: "Thanks to all my friends at 22 for their help and support. Everything at btbr is made with love — hope you'll like the app.\n— buildtoberemembered")
        }
    }
}
