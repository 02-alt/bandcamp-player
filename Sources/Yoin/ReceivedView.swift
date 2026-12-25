#if os(iOS)
import SwiftUI
import UIKit

/// One "Received" moment: every album that finished in a batch from the Mac.
struct ReceivedBatch: Identifiable, Equatable {
    let id = UUID()
    /// The phone's albums, in the order they arrived.
    let albumIDs: [UUID]
    let macName: String
}

/// Presents the "Received" screen once a batch from the Mac is done. Applied once, at the root.
struct ReceivedPresenter: ViewModifier {
    var p: Palette
    @ObservedObject private var downloads = MacDownloads.shared
    @State private var shown: ReceivedBatch?

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $shown) { batch in
                ReceivedView(batch: batch).environment(\.palette, p)
            }
            .onChange(of: downloads.received) { _, batch in
                guard let batch else { return }
                downloads.received = nil
                // No slide-up: the bloom is the entrance.
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { shown = batch }
            }
    }
}

/// "Received": the albums that just came over from the Mac, blooming in from the Dynamic Island in
/// Cabin's Dusk sky. Tap an album to open it; Done closes.
///
/// A layer effect can't draw UIKit-backed views (scroll views, glass), so the 1.2 s bloom plays
/// over a static copy of the screen, then the live one takes its place (they look the same).
struct ReceivedView: View {
    let batch: ReceivedBatch
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start: Date?
    @State private var settled = false
    @State private var bloomFired = 0

    private var albums: [Album] {
        batch.albumIDs.compactMap { id in state.albums.first { $0.id == id } }
    }

    var body: some View {
        GeometryReader { g in
            let insets = g.safeAreaInsets
            Group {
                if settled {
                    card(insets: insets, live: true)
                } else {
                    TimelineView(.animation(paused: start == nil || Self.freeze != nil)) { ctx in
                        let t = Self.freeze ?? start.map { ctx.date.timeIntervalSince($0) } ?? 0
                        let v = (reduceMotion ? BloomValues.reducedTimeline : BloomValues.timeline).value(time: t)
                        stage(v, insets: insets, width: g.size.width)
                    }
                }
            }
            .ignoresSafeArea()
        }
        .presentationBackground(.clear)
        .sensoryFeedback(.impact(weight: .heavy, intensity: 1), trigger: bloomFired)
        .task { await play() }
    }

    // MARK: The bloom

    private func stage(_ v: BloomValues, insets: EdgeInsets, width: CGFloat) -> some View {
        // The light comes out of the Dynamic Island (y ≈ 30), or the top edge without one.
        let origin = CGPoint(x: width / 2, y: insets.top > 51 ? 30 : 0)
        return ZStack {
            // What was on screen: the app, dimmed (the light needs something to land on).
            Color.black.opacity(0.55 * (reduceMotion ? min(1, v.cardOpacity * 3) : min(1, v.time / 0.3)))
            card(insets: insets, live: false)
                // Rounded while inset, square once it fills the screen.
                .clipShape(.rect(cornerRadius: max(0, 48 * (1 - v.cardScale) / 0.4)))
                .scaleEffect(v.cardScale, anchor: .top)
                .blur(radius: v.cardBlur)
                .opacity(v.cardOpacity)
            if reduceMotion {
                ProximityBloomReducedGlow(sky: .dusk, opacity: v.glowOverlay)
            }
        }
        .clipped()
        .proximityBloom(time: v.time, origin: origin, sky: .dusk, isEnabled: !reduceMotion)
        .allowsHitTesting(false)
    }

    /// QA: CABIN_BLOOM_AT=<seconds> holds the bloom at that moment (screenshots).
    private static let freeze = ProcessInfo.processInfo.environment["CABIN_BLOOM_AT"].flatMap(Double.init)

    private func play() async {
        if Self.freeze != nil { start = .now; return }
        let size = UIScreen.main.bounds.size
        if !reduceMotion { await ProximityBloom.precompile(size: size) }
        start = .now
        let n = albums.count
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(reduceMotion ? 0.05 : 0.6))
            bloomFired += 1   // the haptic lands on the bloom frame
            AccessibilityNotification.Announcement(
                "Received \(n == 1 ? "1 album" : "\(n) albums") from \(batch.macName)").post()
        }
        try? await Task.sleep(for: .seconds(reduceMotion ? BloomValues.reducedDuration : BloomValues.duration))
        settled = true
    }

    // MARK: The card

    @ViewBuilder
    private func card(insets: EdgeInsets, live: Bool) -> some View {
        VStack(spacing: 0) {
            if live {
                ScrollView { content }.scrollIndicators(.hidden)
            } else {
                content.frame(maxHeight: .infinity, alignment: .top)
            }
            doneBar(live: live)
        }
        .padding(.top, insets.top)
        .padding(.bottom, max(insets.bottom, Space.s3))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { background }
    }

    private var background: some View {
        ZStack(alignment: .top) {
            p.page
            // The Dusk sky the bloom brought, fading into the page.
            LinearGradient(stops: SetBackdrop.dusk.sky.reversed().map {
                .init(color: $0.color.swiftUI, location: 1 - $0.at)
            }, startPoint: .top, endPoint: .bottom)
            .frame(height: 340)
            .mask(LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .bottom))
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            VStack(alignment: .leading, spacing: Space.s1) {
                Label("From \(batch.macName)", systemImage: "laptopcomputer")
                    .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted)
                Text("Received").font(.uiLargeTitle.weight(.bold)).kerning(-0.4).foregroundStyle(p.text)
                Text(albums.count == 1 ? "1 album is in your library." : "\(albums.count) albums are in your library.")
                    .font(.uiCallout).foregroundStyle(p.muted)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            if albums.count == 1, let album = albums.first {
                single(album)
            } else {
                VStack(spacing: Space.s1) {
                    ForEach(albums) { row($0) }
                }
            }
        }
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s6)
        .padding(.bottom, Space.s4)
        .frame(maxWidth: 560, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private func single(_ album: Album) -> some View {
        Button { open(album) } label: {
            VStack(spacing: Space.s3) {
                AlbumArt(album: album, corner: Radius.sm)
                    .frame(width: 240, height: 240)
                    .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
                VStack(spacing: 2) {
                    Text(album.title).font(.uiTitle3.weight(.bold)).foregroundStyle(p.text).lineLimit(2)
                    Text(album.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, Space.s4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(album.title), \(album.artist)")
        .accessibilityHint("Opens the album")
    }

    private func row(_ album: Album) -> some View {
        Button { open(album) } label: {
            HStack(spacing: Space.s3) {
                AlbumArt(album: album, corner: Radius.thumb).frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 1) {
                    Text(album.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                    Text(album.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: Space.s2)
                Image(systemName: "chevron.right").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
            }
            .padding(.vertical, Space.s1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the album")
    }

    /// Done, the system way. Glass can't be drawn inside the bloom, so it comes in as it settles
    /// (its room is kept, so nothing moves).
    private func doneBar(live: Bool) -> some View {
        Button { dismiss() } label: {
            Text("Done").font(.uiBody.weight(.semibold)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .tint(p.text)
        .foregroundStyle(p.accentInk)
        .padding(.horizontal, Space.s5)
        .padding(.top, Space.s2)
        .opacity(live ? 1 : 0)
        .transition(.opacity)
    }

    private func open(_ album: Album) {
        dismiss()
        // After the cover is gone, so the album opens in the tab underneath.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { state.openedAlbumID = album.id }
    }
}
#endif
