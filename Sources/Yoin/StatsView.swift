import SwiftUI

/// A compact "where your music comes from" tile that opens the collection map, headlined by the
/// top country. Sits next to the listening-stats card in Settings (the macOS `MapStatCard` port).
struct MapStatCard: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @ObservedObject private var geo = GeoStore.shared
    @ObservedObject private var artistLoc = ArtistLocationStore.shared

    private var top: (name: String, count: Int)? {
        CollectionGeo.topCountry(albums: state.albums, loc: artistLoc, geo: geo)
    }
    private var placeCount: Int {
        CollectionGeo.places(albums: state.albums, loc: artistLoc, geo: geo).count
    }

    /// Detail line under the headline (album/place counts, or the invitation when unresolved).
    private var detail: String {
        if top != nil {
            let a = top!.count, pl = placeCount
            return "\(a) album\(a == 1 ? "" : "s") · \(pl) place\(pl == 1 ? "" : "s")"
        }
        return "See where your music comes from"
    }

    var body: some View {
        Button { state.showCollectionMap = true } label: {
            HStack(spacing: Space.s4) {
                Image(systemName: "globe.europe.africa.fill")
                    .font(.title2)
                    .foregroundStyle(p.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("TOP COUNTRY").font(.caption2.weight(.bold)).kerning(1).foregroundStyle(p.muted2)
                    Text(top?.name ?? "Collection map").font(.headline)
                        .foregroundStyle(p.text).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(p.muted).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    .foregroundStyle(p.muted2).accessibilityHidden(true)
            }
            .padding(Space.s5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
            .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        }
        .buttonStyle(.plain)
        // One VoiceOver element: "Top country, United States. 25 albums, 40 places. Button."
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(top != nil ? "Top country, \(top!.name). \(detail)" : "Collection map. \(detail)")
        .accessibilityHint("Opens the collection map")
        .accessibilityAddTraits(.isButton)
        .task {
            // Best-effort geocode so the top country can appear without opening the map first.
            let strings = CollectionGeo.locationStrings(albums: state.albums, loc: artistLoc)
            await geo.resolve(strings)
        }
    }
}

/// Always-on listening stats, shown as a card in Settings: streaks, this month's
/// headline numbers, top artists & genres, and a contribution-style heatmap.
struct ListeningStatsCard: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    /// Full-screen presentation (the iOS pushed detail): drop the inner "LISTENING STATS"
    /// header and the outer card chrome so the content sits natively on the page instead
    /// of a card-in-a-card, and give the inner tiles a visible fill against the page.
    var asScreen = false

    @State private var stats: ListeningStats?

    private var tileFill: Color { asScreen ? p.glassFill : p.page.opacity(0.5) }

    var body: some View {
        Group {
            if asScreen {
                content
            } else {
                VStack(alignment: .leading, spacing: Space.s4) {
                    header
                    content
                        .padding(Space.s5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).fill(p.glassFill))
                        .overlay(RoundedRectangle(cornerRadius: Radius.sm, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
                }
            }
        }
        .onAppear { stats = StatsBuilder.build(albums: state.albums) }
    }

    private var header: some View {
        HStack(spacing: Space.s2) {
            Image(systemName: "chart.bar.fill").font(.system(size: 12, weight: .semibold))
                .foregroundStyle(p.muted2).frame(width: 16)
            Text("LISTENING STATS").font(.system(size: 11, weight: .bold)).kerning(1)
                .foregroundStyle(p.muted2)
        }
        .accessibilityElement().accessibilityLabel("Listening stats").accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            if let s = stats, !s.isEmpty {
                if s.heroArtist != nil { HeroFlipTile(stats: s, fill: tileFill) }
                tiles(s)
                if !s.topArtists.isEmpty {
                    breakdown(title: "Top artists this month", items: s.topArtists)
                }
                if !s.genres.isEmpty {
                    breakdown(title: "Genres", items: s.genres)
                }
                heatmap(s)
            } else {
                Text("Play some music and your stats will show up here.")
                    .font(.system(size: 12)).foregroundStyle(p.muted2)
            }
        }
    }

    // MARK: Headline tiles

    private func tiles(_ s: ListeningStats) -> some View {
        HStack(spacing: Space.s3) {
            if let genre = s.genres.first {
                tile(value: genre.name, unit: "top genre", caption: "\(genre.plays) plays", icon: "guitars.fill", big: false)
            }
            tile(value: "\(s.monthListens)", unit: "plays this month",
                 caption: "\(s.totalListens) all-time", icon: "play.circle.fill")
            tile(value: hours(s.monthSeconds), unit: "listened this month", caption: nil, icon: "clock.fill")
        }
    }

    private func tile(value: String, unit: String, caption: String?, icon: String, big: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: icon).font(.system(size: 12)).foregroundStyle(p.muted2)
            Text(value).font(.system(size: big ? 26 : 18, weight: .bold, design: .rounded)).kerning(-0.5)
                .foregroundStyle(p.text).lineLimit(1).minimumScaleFactor(0.6)
            // Wrap the unit (e.g. "plays this month") instead of truncating it.
            Text(unit).font(.system(size: 11, weight: .medium)).foregroundStyle(p.muted)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if let caption {
                Text(caption).font(.system(size: 10)).foregroundStyle(p.muted2).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 108, alignment: .topLeading)
        .padding(Space.s3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tileFill))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: Bars

    private func breakdown(title: String, items: [NamedCount]) -> some View {
        let peak = max(1, items.map(\.plays).max() ?? 1)
        return VStack(alignment: .leading, spacing: Space.s3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text)
            VStack(spacing: 7) {
                ForEach(items) { item in
                    HStack(spacing: Space.s3) {
                        Text(item.name).font(.system(size: 12)).foregroundStyle(p.muted)
                            .lineLimit(1).frame(width: 110, alignment: .leading)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(p.edgeSoft).frame(height: 6)
                                Capsule().fill(p.text)
                                    .frame(width: max(6, geo.size.width * CGFloat(item.plays) / CGFloat(peak)), height: 6)
                            }
                            .frame(maxHeight: .infinity)
                        }
                        .frame(height: 12)
                        Text("\(item.plays)").font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(p.muted2).frame(width: 30, alignment: .trailing)
                    }
                }
            }
        }
    }

    // MARK: Heatmap

    private func heatmap(_ s: ListeningStats) -> some View {
        // Chunk the trailing days into columns of 7 (one week each).
        let weeks = stride(from: 0, to: s.heatmap.count, by: 7).map {
            Array(s.heatmap[$0..<min($0 + 7, s.heatmap.count)])
        }
        let peak = max(1, s.heatmapPeak)
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text("Last \(StatsBuilder.heatmapWeeks) weeks").font(.system(size: 12, weight: .semibold)).foregroundStyle(p.text)
                Spacer()
                HStack(spacing: 3) {
                    Text("less").font(.system(size: 9)).foregroundStyle(p.muted2)
                    ForEach([0.0, 0.25, 0.5, 0.75, 1.0], id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2).fill(cellColor(level, isKey: true)).frame(width: 9, height: 9)
                    }
                    Text("more").font(.system(size: 9)).foregroundStyle(p.muted2)
                }
            }
            HStack(alignment: .top, spacing: 3) {
                ForEach(Array(weeks.enumerated()), id: \.offset) { _, week in
                    VStack(spacing: 3) {
                        ForEach(week) { day in
                            RoundedRectangle(cornerRadius: 2)
                                .fill(cellColor(Double(day.count) / Double(peak), isKey: day.count == 0 ? false : true))
                                .frame(width: 12, height: 12)
                                .help(day.count == 0 ? "No plays" : "\(day.count) play\(day.count == 1 ? "" : "s")")
                        }
                    }
                }
            }
        }
    }

    /// Monochrome ramp: empty cells read as a faint outline, busy days as solid text colour.
    private func cellColor(_ fraction: Double, isKey: Bool) -> Color {
        if fraction <= 0 { return isKey ? p.text.opacity(0.10) : p.text.opacity(0.06) }
        return p.text.opacity(0.20 + 0.75 * min(1, fraction))
    }

    private func hours(_ seconds: Double) -> String {
        let h = seconds / 3600
        if h >= 1 { return String(format: "%.1fh", h) }
        return "\(Int((seconds / 60).rounded()))m"
    }
}

// MARK: - Hero flip tile (top artist → most-played track)

/// The top-artist card. Tap it and it spins around to reveal that artist's
/// single most-played track.
private struct HeroFlipTile: View {
    let stats: ListeningStats
    var fill: Color? = nil
    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var angle: Double = 0

    private var flipped: Bool { angle >= 90 }
    private var canFlip: Bool { stats.heroTopTrack != nil }

    var body: some View {
        ZStack {
            front.opacity(flipped ? 0 : 1)
            back.opacity(flipped ? 1 : 0)
                .rotation3DEffect(.degrees(180), axis: (x: 1, y: 0, z: 0))
        }
        .padding(Space.s4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(fill ?? p.page.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if canFlip {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11)).foregroundStyle(p.muted2)
                    .padding(Space.s3)
                    .opacity(flipped ? 0 : 0.9)
            }
        }
        .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0))
        .contentShape(Rectangle())
        .onTapGesture {
            guard canFlip else { return }
            // Reduce Motion: swap faces instantly instead of spinning the card.
            withAnimation(reduceMotion ? nil : .spring(response: 0.55, dampingFraction: 0.82)) {
                angle = flipped ? 0 : 180
            }
        }
        .help(canFlip ? "Tap to see the most-played track" : "")
    }

    // Front — the artist.
    private var front: some View {
        HStack(spacing: Space.s4) {
            cover
            VStack(alignment: .leading, spacing: 3) {
                Text("YOUR TOP ARTIST").font(.system(size: 10, weight: .bold)).kerning(1.2)
                    .foregroundStyle(p.muted2)
                Text(stats.heroArtist?.name ?? "—").font(.system(size: 22, weight: .bold, design: .rounded)).kerning(-0.4)
                    .foregroundStyle(p.text).lineLimit(1).minimumScaleFactor(0.7)
                Text("\(stats.heroArtist?.plays ?? 0) play\((stats.heroArtist?.plays ?? 0) == 1 ? "" : "s") all-time")
                    .font(.system(size: 12)).foregroundStyle(p.muted)
            }
            Spacer(minLength: 0)
        }
    }

    // Back — their most-played track.
    private var back: some View {
        HStack(spacing: Space.s4) {
            cover.overlay {
                Image(systemName: "waveform").font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white).shadow(radius: 3)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("MOST PLAYED TRACK").font(.system(size: 10, weight: .bold)).kerning(1.2)
                    .foregroundStyle(p.muted2)
                Text(stats.heroTopTrack ?? "—").font(.system(size: 19, weight: .bold, design: .rounded)).kerning(-0.3)
                    .foregroundStyle(p.text).lineLimit(2).minimumScaleFactor(0.7)
                Text("\(stats.heroTopTrackPlays) play\(stats.heroTopTrackPlays == 1 ? "" : "s") · \(stats.heroArtist?.name ?? "")")
                    .font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }

    private var cover: some View {
        let gradient = LinearGradient(colors: [Color(white: stats.heroG0), Color(white: stats.heroG1)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing)
        return RoundedRectangle(cornerRadius: 10, style: .continuous).fill(gradient)
            .frame(width: 56, height: 56)
            .overlay {
                if let data = stats.heroArtworkData, let img = ArtworkCache.image(data: data, maxPixel: 900) {
                    Image(platformImage: img).resizable().scaledToFill()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else if let url = stats.heroArtworkURL {
                    CachedRemoteImage(url: url) { Color.clear }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    Image(systemName: "music.mic").font(.system(size: 20)).foregroundStyle(p.muted2)
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
            .shadow(color: .black.opacity(0.3), radius: 8, y: 4)
    }
}
