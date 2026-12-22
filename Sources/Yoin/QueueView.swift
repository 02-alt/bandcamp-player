import SwiftUI

/// The playback queue. On iOS it's an Apple-Music-style "Playing Next" sheet (compact now-playing
/// header, shuffle/repeat, a reorderable up-next list, and transport at the bottom). On macOS it's
/// the "Up Next" side panel. Tap a row to jump, drag to reorder, swipe / ✕ to remove.
struct QueueView: View {
    /// Shows the playhead — re-renders on position ticks (nothing else in the tree does).
    @EnvironmentObject private var clock: PlaybackClock
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    var body: some View {
        #if os(iOS)
        iosQueue
        #else
        macPanel
        #endif
    }

    // MARK: - Shared bits

    /// The album backing the current track (for the source line + favourite).
    private var currentAlbum: Album? {
        if let id = player.current?.albumID { return state.album(id: id) }
        return state.nowPlayingAlbum
    }
    private var sourceLabel: String {
        if let a = currentAlbum, !a.title.isEmpty { return "From \(a.title)" }
        return "From your library"
    }
    /// Upcoming tracks (everything after the currently-playing one).
    private var upNext: [(offset: Int, track: Track)] {
        guard player.index + 1 <= player.queue.count else { return [] }
        return Array(player.queue.enumerated()).filter { $0.offset > player.index }
            .map { (offset: $0.offset, track: $0.element) }
    }

    private func close() {
        withAnimation(.easeInOut(duration: 0.2)) { state.queueOpen = false }
    }

    private func queueMenu(_ i: Int, _ track: Track) -> [AppMenuItem] {
        var items: [AppMenuItem] = [
            AppMenuItem(title: "Play now", systemImage: "play.fill") { player.jump(to: i) },
            AppMenuItem(title: state.isLiked(track) ? "Unlike song" : "Like song",
                        systemImage: state.isLiked(track) ? "heart.slash" : "heart") {
                state.toggleLikedSong(track)
            },
        ]
        if let id = track.albumID, state.albums.contains(where: { $0.id == id }) {
            items.append(AppMenuItem(title: "Go to album", systemImage: "square.stack") {
                state.queueOpen = false
                state.openedAlbumID = id
            })
        }
        items.append(.divider())
        items.append(AppMenuItem(title: "Remove from queue", systemImage: "minus.circle", role: .destructive) {
            player.removeFromQueue(at: i)
        })
        return items
    }

    // MARK: - iOS: Apple-Music-style "Playing Next"
    #if os(iOS)
    private var iosQueue: some View {
        GeometryReader { geo in
            // Landscape disabled for now
            if LandscapeLayouts.enabled && geo.size.width > geo.size.height {
                // Landscape: big cover on the left; controls + up-next + transport on the right.
                HStack(spacing: Space.s6) {
                    trackCover(player.current, side: min(geo.size.height - Space.s6 * 2, geo.size.width * 0.42),
                               corner: 16)
                        .frame(maxHeight: .infinity, alignment: .center)
                    VStack(spacing: Space.s3) {
                        headerInfo
                        modePills
                        playingNextList
                        transport
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.horizontal, Space.s6).padding(.vertical, Space.s5)
            } else {
                VStack(spacing: Space.s4) {
                    nowPlayingHeader
                    modePills
                    playingNextList
                    transport
                }
                .padding(.horizontal, Space.s5).padding(.top, Space.s4).padding(.bottom, Space.s5)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(.ultraThinMaterial)
    }

    /// Portrait header: a small cover thumbnail beside the title/artist and the star + menu.
    private var nowPlayingHeader: some View {
        HStack(spacing: Space.s3) {
            trackCover(player.current, side: 52, corner: 10)
            headerInfo
        }
    }

    /// Title/artist + favourite + menu (no cover — the landscape layout shows the cover separately).
    private var headerInfo: some View {
        HStack(spacing: Space.s3) {
            VStack(alignment: .leading, spacing: 2) {
                Text(player.current?.title ?? "Not playing")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(player.current?.artist ?? "")
                    .font(.system(size: 14)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let track = player.current {
                Button { state.toggleLikedSong(track) } label: {
                    Image(systemName: state.isLiked(track) ? "heart.fill" : "heart")
                        .font(.system(size: 18)).foregroundStyle(state.isLiked(track) ? p.text : p.muted)
                        .contentTransition(.symbolEffect(.replace))   // same heart as everywhere else
                        .symbolEffect(.bounce, value: state.isLiked(track))
                }.buttonStyle(.soft(press: Press.small))
                Menu {
                    ForEach(queueMenu(player.index, track)) { item in
                        if item.isDivider { Divider() }
                        else { Button(role: item.role == .destructive ? .destructive : nil, action: item.action) {
                            Label(item.title, systemImage: item.systemImage) } }
                    }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 18, weight: .semibold)).foregroundStyle(p.text)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle().inset(by: -6))   // 44 pt touch target
                }
            }
        }
    }

    private var modePills: some View {
        HStack(spacing: Space.s3) {
            pill("shuffle", on: player.shuffle) { player.shuffle.toggle() }
            pill("repeat", on: player.repeatOne) { player.repeatOne.toggle() }
            Spacer(minLength: 0)
        }
    }

    private func pill(_ icon: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button { action(); Haptics.selection() } label: {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold))
                .foregroundStyle(on ? p.accentInk : p.text)
                .frame(width: 64, height: 34)
                .background(Capsule().fill(on ? p.accent : p.glassFill))
                .overlay(Capsule().strokeBorder(on ? .clear : p.edgeSoft, lineWidth: 1))
                // The mode flipping is the feedback: fill and ink settle together.
                .animation(Motion.press, value: on)
        }.buttonStyle(.soft(press: Press.small))
        .symbolButtonAccessibility(icon)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var playingNextList: some View {
        VStack(alignment: .leading, spacing: Space.s2) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Playing Next").font(.system(size: 15, weight: .bold)).foregroundStyle(p.text)
                Text(sourceLabel).font(.system(size: 12)).foregroundStyle(p.muted)
            }
            if upNext.isEmpty {
                Text("Nothing queued").font(.system(size: 13)).foregroundStyle(p.muted2)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .center)
            } else {
                List {
                    ForEach(upNext, id: \.track.id) { entry in
                        // Tap to jump; long-press-drag to reorder; swipe to remove. (Active edit
                        // mode would show handles but kill the tap, so we keep a decorative one.)
                        QueueRow(track: entry.track, showHandle: true, onTap: { player.jump(to: entry.offset) })
                            .nativeContextMenu { queueMenu(entry.offset, entry.track) }
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    .onMove { from, to in
                        // Offsets are relative to `upNext`; shift into full-queue indices.
                        let base = player.index + 1
                        player.moveInQueue(from: IndexSet(from.map { $0 + base }), to: to + base)
                    }
                    .onDelete { offsets in
                        let base = player.index + 1
                        offsets.map { $0 + base }.sorted(by: >).forEach { player.removeFromQueue(at: $0) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    // Compact transport pinned to the bottom.
    private var transport: some View {
        VStack(spacing: Space.s3) {
            VStack(spacing: 4) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.text.opacity(0.22)).frame(height: 4)
                        Capsule().fill(p.text).frame(width: g.size.width * player.progress, height: 4)
                    }
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        player.seek(fraction: min(1, max(0, v.location.x / g.size.width)))
                    })
                }.frame(height: 16)
                .accessibleSeekBar(player)
                HStack {
                    Text(timeString(player.currentTime))
                    Spacer()
                    Text("-" + timeString(max(0, player.duration - player.currentTime)))
                }.font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted2)
            }
            HStack(spacing: Space.s7) {
                Button { player.prev() } label: { Image(systemName: "backward.fill").font(.system(size: 22)) }
                Button { player.toggle() } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 30))
                        .contentTransition(.symbolEffect(.replace))
                }
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 22)) }
            }.foregroundStyle(p.text).buttonStyle(.plain)
            HStack(spacing: Space.s3) {
                Image(systemName: "speaker.fill").font(.system(size: 11)).foregroundStyle(p.text.opacity(0.6))
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(p.text.opacity(0.22)).frame(height: 4)
                        Capsule().fill(p.text).frame(width: g.size.width * player.volume, height: 4)
                    }
                    .frame(maxHeight: .infinity).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                        player.volume = min(1, max(0, v.location.x / g.size.width))
                    })
                }.frame(height: 16)
                .accessibleVolumeBar(player)
                Image(systemName: "speaker.wave.3.fill").font(.system(size: 11)).foregroundStyle(p.text.opacity(0.6))
            }
        }
    }

    private func timeString(_ t: Double) -> String {
        guard t.isFinite, t > 0 else { return "0:00" }
        let s = Int(t)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
    #endif

    // MARK: - macOS: side panel (unchanged)
    #if os(macOS)
    private var macPanel: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.001).contentShape(Rectangle()).onTapGesture { close() }
            panel
                .frame(width: 360).frame(maxHeight: .infinity).padding(Space.s4)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
        .ignoresSafeArea()
        .background(Button("") { close() }.keyboardShortcut(.escape, modifiers: []).hidden())
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: Space.s4) {
            HStack {
                Text("Up Next").font(.system(size: 17, weight: .bold)).kerning(-0.3)
                Spacer()
                if player.queue.count > 1 {
                    Button { player.clearQueue() } label: {
                        Text("Clear").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.muted)
                    }.buttonStyle(.soft)
                }
                IconButton(system: "xmark") { close() }
            }
            if player.queue.isEmpty {
                Text("Nothing queued").font(.system(size: 13)).foregroundStyle(p.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(Array(player.queue.enumerated()), id: \.element.id) { i, track in
                        QueueRow(track: track, playing: i == player.index && player.isPlaying,
                                 isCurrent: i == player.index,
                                 onTap: { player.jump(to: i) },
                                 onRemove: { player.removeFromQueue(at: i) })
                            .nativeContextMenu { queueMenu(i, track) }
                            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    .onMove { from, to in player.moveInQueue(from: from, to: to) }
                    .onDelete { offsets in offsets.sorted(by: >).forEach { player.removeFromQueue(at: $0) } }
                }
                .listStyle(.plain).scrollContentBackground(.hidden).scrollIndicators(.hidden)
            }
        }
        .padding(Space.s5).frame(maxHeight: .infinity, alignment: .top).glass(glow: true)
    }
    #endif
}

/// One track row: cover, title, artist. `playing`/`isCurrent`/`onRemove` are used by the macOS
/// panel; the iOS list drives play via `onTap` and remove/reorder via List swipe + edit mode.
private struct QueueRow: View {
    let track: Track
    var playing: Bool = false
    var isCurrent: Bool = false
    var showHandle: Bool = false
    let onTap: () -> Void
    var onRemove: (() -> Void)? = nil
    @Environment(\.palette) private var p
    @State private var hovering = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: Space.s3) {
                cover
                VStack(alignment: .leading, spacing: 1) {
                    Text(track.title).font(.system(size: 15, weight: isCurrent ? .bold : .medium))
                        .foregroundStyle(isCurrent ? p.text : p.text).lineLimit(1)
                    Text(track.artist).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if playing {
                    Image(systemName: "speaker.wave.2.fill").font(.system(size: 11)).foregroundStyle(p.muted)
                } else if hovering, let onRemove {
                    Button(action: onRemove) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(p.muted)
                            .frame(width: 22, height: 22).background(Circle().fill(p.glassFill))
                    }.buttonStyle(.soft)
                } else if showHandle {
                    Image(systemName: "line.3.horizontal").font(.system(size: 15)).foregroundStyle(p.muted2)
                }
            }
            .padding(.vertical, 5).padding(.horizontal, Space.s2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(p.glassFill).opacity(isCurrent ? 1 : (hovering ? 0.6 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.soft(hover: 1.0, press: Press.large, brighten: 0))
        .onHover { hovering = $0 }
    }

    private var cover: some View { trackCoverView(track, side: 40, corner: 8, p: p) }
}

/// Shared cover for a `Track` (embedded data, remote URL, or gradient fallback).
@ViewBuilder
func trackCoverView(_ track: Track?, side: CGFloat, corner: CGFloat, p: Palette) -> some View {
    let g0 = track?.g0 ?? 0.28, g1 = track?.g1 ?? 0.08
    RoundedRectangle(cornerRadius: corner, style: .continuous)
        .fill(LinearGradient(colors: [Color(white: g0), Color(white: g1)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .frame(width: side, height: side)
        .overlay {
            if let data = track?.artworkData, let img = ArtworkCache.image(data: data, maxPixel: 200) {
                Image(platformImage: img).resizable().scaledToFill()
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            } else if let url = track?.artworkURL {
                CachedRemoteImage(url: url) { Color.clear }
                    .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            }
        }
}

extension QueueView {
    func trackCover(_ track: Track?, side: CGFloat, corner: CGFloat) -> some View {
        trackCoverView(track, side: side, corner: corner, p: p)
    }
}
