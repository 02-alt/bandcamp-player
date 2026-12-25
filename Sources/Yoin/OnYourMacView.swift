#if os(iOS)
import SwiftUI

// MARK: - The section at the top of Library

/// "On your Mac", the section at the top of the Library crate: one glass row naming the Mac and
/// what it offers, opening the Mac's library. It shows once "On your Mac" is on (tapped once, or
/// this account already shares with a Mac), while the phone's library is empty (that's where the
/// music is), or whenever a Mac is found.
struct OnYourMacSection: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var transfer = MacTransfer.shared
    @ObservedObject private var downloads = MacDownloads.shared
    @Environment(\.palette) private var p
    @Environment(\.pageMargin) private var pageMargin
    @Binding var open: Bool

    static func isVisible(_ transfer: MacTransfer, libraryEmpty: Bool) -> Bool {
        transfer.enabled || libraryEmpty || !transfer.macs.isEmpty || MacDownloads.shared.activeCount > 0
    }

    var body: some View {
        Button {
            transfer.enabled = true   // the first tap is what asks for Local Network access
            open = true
        } label: {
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
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            }
            .padding(.leading, Space.s2).padding(.trailing, Space.s4)
            .padding(.vertical, Space.s2)
            .contentShape(Capsule())
            .glass(in: Capsule(), interactive: true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, pageMargin)
        .padding(.top, Space.s1)
        .padding(.bottom, Space.s2)
        .animation(.easeOut(duration: 0.2), value: subtitle)
        .contextMenu {
            if transfer.enabled {
                Button { transfer.enabled = false } label: { Label("Stop Looking for Your Mac", systemImage: "eye.slash") }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("On your Mac, \(subtitle)")
        .accessibilityHint("Opens your Mac’s library")
    }

    private var subtitle: String {
        let downloads = MacDownloads.shared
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
