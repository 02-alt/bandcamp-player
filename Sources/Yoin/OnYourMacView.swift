#if os(iOS)
import SwiftUI
import TipKit

// MARK: - Where "On your Mac" lives

/// "On your Mac" lives in the Profile sheet. The Library shows it as a card only the first time:
/// once a Mac turns up, until the person opens it once (or hides it) and comes back out.
enum OnYourMacCard {
    private static let retiredKey = "transfer.cardRetired"

    /// The card has done its job; from now on it's the Profile row only.
    static var retired: Bool { UserDefaults.standard.bool(forKey: retiredKey) }

    /// Retire the card for good, and let the tip on the Profile button say where it went.
    @MainActor static func retire() {
        guard !retired else { return }
        UserDefaults.standard.set(true, forKey: retiredKey)
        OnYourMacMovedTip.cardRetired = true
    }

    /// People who already used the Library card (before it moved) get the tip once, no card.
    @MainActor static func migrate() {
        if UserDefaults.standard.object(forKey: "transfer.onYourMac") as? Bool == true { retire() }
    }
}

/// The one-time hint on the Profile button once the Library card is gone.
struct OnYourMacMovedTip: Tip {
    @Parameter static var cardRetired: Bool = false

    var title: Text { Text("On your Mac now lives in your Profile") }
    var message: Text? { Text("Tap your photo to get albums from your Mac over Wi‑Fi.") }
    var image: Image? { Image(systemName: "laptopcomputer") }
    var rules: [Rule] { #Rule(Self.$cardRetired) { $0 == true } }
    var options: [any TipOption] { MaxDisplayCount(1) }
}

// MARK: - The row (Library card and Profile)

/// "On your Mac" as one glass row: the Mac and what it offers. The Library's first-time card and
/// the Profile row share it.
struct OnYourMacRowLabel: View {
    @ObservedObject var transfer = MacTransfer.shared
    @ObservedObject private var downloads = MacDownloads.shared
    @Environment(\.palette) private var p
    /// The Library card trades the chevron for its own close button.
    var showsChevron = true

    var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: "laptopcomputer")
                .scaledFont(17, weight: .medium)
                .foregroundStyle(p.text)
                .frame(width: 36, height: 36)
                .background(p.text.opacity(0.08), in: Circle())
            VStack(alignment: .leading, spacing: 1) {
                Text("On your Mac").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text)
                Text(subtitle).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                    .contentTransition(.opacity)
            }
            Spacer(minLength: 0)
            if transfer.discovery == .searching && transfer.mac == nil {
                ProgressView().controlSize(.small).tint(p.muted)
            }
            if showsChevron {
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            }
        }
        .animation(.easeOut(duration: 0.2), value: subtitle)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On your Mac, \(subtitle)")
    }

    var subtitle: String {
        if downloads.activeCount > 0 {
            let n = downloads.activeCount
            return "Downloading \(n == 1 ? "1 album" : "\(n) albums") · \(Int(downloads.overall.fraction * 100))%"
        }
        if let mac = transfer.mac { return mac.name }
        switch transfer.discovery {
        case .idle: return "Get albums from your Mac"
        case .searching: return "Looking for your Mac…"
        case .denied: return "Local Network access is off"
        case .failed: return "Can’t look for your Mac"
        }
    }
}

/// The Library's first-time card: shows once a Mac turns up (or while the phone's library is
/// empty, where the music is), until it's opened once or hidden.
struct OnYourMacSection: View {
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    @Binding var open: Bool
    var hide: () -> Void

    static func isVisible(_ transfer: MacTransfer, libraryEmpty: Bool, retired: Bool) -> Bool {
        !retired && (libraryEmpty || !transfer.macs.isEmpty)
    }

    var body: some View {
        HStack(spacing: Space.s2) {
            Button {
                transfer.enabled = true   // the first tap is what asks for Local Network access
                open = true
            } label: {
                OnYourMacRowLabel(showsChevron: false).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens your Mac’s library")

            Button(action: hide) {
                Image(systemName: "xmark")
                    .font(.uiSubheadline.weight(.semibold))
                    .foregroundStyle(p.muted)
                    .frame(width: 30, height: 30)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide")
            .accessibilityHint("On your Mac stays in your Profile")
        }
        .padding(.leading, Space.s2).padding(.trailing, Space.s2)
        .padding(.vertical, Space.s2)
        .glass(in: Capsule(), interactive: true)
        .padding(.horizontal, pageMargin)
        .padding(.top, Space.s1)
        .padding(.bottom, Space.s2)
        .contextMenu {
            Button(action: hide) { Label("Hide", systemImage: "eye.slash") }
        }
    }
}

/// "On your Mac" in the Profile list: its permanent home. A standard navigation row: the Mac's
/// symbol and "On your Mac", with the Mac (or what's happening) as the value.
struct OnYourMacProfileRow: View {
    @ObservedObject var transfer = MacTransfer.shared
    @ObservedObject private var downloads = MacDownloads.shared
    @Environment(\.palette) private var p

    var body: some View {
        NavigationLink {
            OnYourMacPage()
        } label: {
            LabeledContent {
                if let value { Text(value).foregroundStyle(p.muted).lineLimit(1).contentTransition(.opacity) }
            } label: {
                Label("On your Mac", systemImage: transfer.mac.map { MacSymbol.name(for: $0.name) } ?? "laptopcomputer")
                    .settingsIcon()
            }
            .animation(.easeOut(duration: 0.2), value: value)
        }
        .simultaneousGesture(TapGesture().onEnded {
            OnYourMacMovedTip().invalidate(reason: .actionPerformed)
        })
        .accessibilityHint("Opens your Mac’s library")
    }

    /// Short enough for a trailing value: progress, the Mac's name, or why it isn't there.
    private var value: String? {
        if downloads.activeCount > 0 { return "\(Int(downloads.overall.fraction * 100))%" }
        if let mac = transfer.mac { return mac.name }
        switch transfer.discovery {
        case .idle: return nil
        case .searching: return "Looking…"
        case .denied: return "No access"
        case .failed: return "Unavailable"
        }
    }
}

// MARK: - The Mac's library page

/// The page behind the section: the Mac's library, or why it isn't there.
struct OnYourMacPage: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            if let mac = transfer.mac {
                MacFoundView(mac: mac)
            } else {
                OnYourMacEmptyView(discovery: transfer.discovery) {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
        }
        .cabinPage()
        .navigationTitle(transfer.mac?.name ?? "On your Mac")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            transfer.enabled = true
            transfer.start()
            MacDownloads.shared.state = state
        }
        // Opened once: the Library card has done its job.
        .onDisappear { OnYourMacCard.retire() }
    }
}

/// No Mac in sight: what to do on the Mac, or how to give Cabin Local Network access back.
struct OnYourMacEmptyView: View {
    let discovery: MacTransfer.Discovery
    var openSettings: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        switch discovery {
        case .denied:
            ContentUnavailableView {
                Label("Cabin can’t see your Mac", systemImage: "network.slash")
            } description: {
                Text("Turn on Local Network for Cabin in Settings to find your Mac on this Wi-Fi.")
            } actions: {
                Button("Open Settings", action: openSettings)
                    .buttonStyle(.glassProminent)
                    .tint(p.text)
                    .foregroundStyle(p.accentInk)
            }
        default:
            ContentUnavailableView {
                Label("No Mac nearby", systemImage: "laptopcomputer")
            } description: {
                Text("Open Cabin on your Mac and turn on Settings › iPhone › Share Library with iPhone. Keep both on the same Wi-Fi.")
            } actions: {
                if discovery == .searching {
                    HStack(spacing: Space.s2) {
                        ProgressView().controlSize(.small).tint(p.muted)
                        Text("Looking for your Mac…").font(.uiSubheadline).foregroundStyle(p.muted)
                    }
                }
            }
        }
    }
}

/// A Mac was found: connect (trusted straight away on the same Apple Account), ask for the code
/// when it isn't trusted yet, then show its library.
private struct MacFoundView: View {
    let mac: NearbyMac
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @State private var pairing = false

    var body: some View {
        Group {
            switch transfer.session {
            case .idle, .connecting:
                VStack(spacing: Space.s3) {
                    ProgressView().controlSize(.large).tint(p.muted)
                    Text("Connecting to \(mac.name)…").font(.uiSubheadline).foregroundStyle(p.muted)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .needsCode:
                ContentUnavailableView {
                    Label("Pair with \(mac.name)", systemImage: "lock.laptopcomputer")
                } description: {
                    Text("On your Mac, open Cabin Settings › iPhone and choose Pair iPhone, then enter the code it shows.")
                } actions: {
                    Button("Enter Code") { pairing = true }
                        .buttonStyle(.glassProminent)
                        .tint(p.text)
                        .foregroundStyle(p.accentInk)
                }
            case .connected:
                MacLibraryView(mac: mac)
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can’t connect to \(mac.name)", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await transfer.connect() } }
                        .buttonStyle(.glass)
                        .tint(p.text)
                }
            }
        }
        .task(id: mac.id) { await transfer.connect() }
        // The first time, ask for the code straight away; after a cancel, the button is there.
        .onChange(of: transfer.session, initial: true) { old, new in
            if new == .needsCode, old != .needsCode { pairing = true }
        }
        .sheet(isPresented: $pairing) {
            PairMacSheet(mac: mac).environment(\.palette, p)
        }
    }
}

#endif
