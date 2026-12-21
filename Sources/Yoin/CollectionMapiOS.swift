import SwiftUI
import MapKit

/// A place on the collection map: one artist location, its coordinate, and the albums from there.
/// For the Friends source, `friends` are the followed fans who bought music from that place.
struct MapPlace: Identifiable {
    let id: String            // normalised location string
    let name: String          // display string ("Berlin, Germany")
    let coordinate: CLLocationCoordinate2D
    let country: String?
    let albums: [Album]
    var friends: [Friend] = []
}

enum MapSource: String, CaseIterable, Identifiable { case owned = "Yours", wishlist = "Wishlist", friends = "Friends"; var id: String { rawValue } }

/// A group of nearby `MapPlace`s merged into one circle. The merge radius scales with the map's
/// zoom, so zooming out regroups places (fewer, bigger circles) and zooming in splits them apart.
struct MapCluster: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let places: [MapPlace]
    var isSingle: Bool { places.count == 1 }
    var albumCount: Int { places.reduce(0) { $0 + $1.albums.count } }
    var friends: [Friend] {
        var seen = Set<Int>(); var out: [Friend] = []
        for p in places { for f in p.friends where seen.insert(f.id).inserted { out.append(f) } }
        return out
    }

    /// Greedy proximity clustering. `span` is the map's current latitude span in degrees;
    /// the merge threshold grows with it, so a world view clusters hard and a city view barely.
    static func cluster(_ places: [MapPlace], span: CLLocationDegrees) -> [MapCluster] {
        let threshold = min(40, max(0.15, span * 0.12))
        var remaining = places.sorted { $0.albums.count > $1.albums.count }
        var out: [MapCluster] = []
        while !remaining.isEmpty {
            let seed = remaining.removeFirst()
            var members = [seed]
            remaining.removeAll { p in
                let near = abs(p.coordinate.latitude - seed.coordinate.latitude) < threshold
                    && abs(p.coordinate.longitude - seed.coordinate.longitude) < threshold
                if near { members.append(p) }
                return near
            }
            let total = max(1, members.reduce(0) { $0 + $1.albums.count })
            let lat = members.reduce(0.0) { $0 + $1.coordinate.latitude * Double($1.albums.count) } / Double(total)
            let lon = members.reduce(0.0) { $0 + $1.coordinate.longitude * Double($1.albums.count) } / Double(total)
            out.append(MapCluster(id: members.map(\.id).sorted().joined(separator: "|"),
                                  coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                                  places: members))
        }
        return out
    }
}

@MainActor
enum CollectionGeo {
    /// The distinct artist-origin strings across the collection (from the cache), for geocoding.
    static func locationStrings(albums: [Album], loc: ArtistLocationStore) -> [String] {
        Array(Set(albums.compactMap { loc.location(forArtist: $0.artist) }))
    }

    /// Group the collection's located albums into map places, largest first. Only places already
    /// geocoded appear; the location is read from the artist cache (survives re-syncs).
    static func places(albums: [Album], loc: ArtistLocationStore, geo: GeoStore) -> [MapPlace] {
        var byKey: [String: (name: String, albums: [Album])] = [:]
        for a in albums {
            guard let place = loc.location(forArtist: a.artist), geo.point(for: place) != nil else { continue }
            byKey[GeoStore.key(place), default: (place, [])].albums.append(a)
        }
        return byKey.compactMap { key, v in
            guard let pt = geo.point(for: v.name) else { return nil }
            return MapPlace(id: key, name: v.name, coordinate: pt.coordinate,
                            country: pt.country, albums: v.albums)
        }
        .sorted { $0.albums.count > $1.albums.count }
    }

    /// Group friends' bought albums into map places, recording which friends contribute to each.
    static func friendPlaces(_ perFriend: [(friend: Friend, albums: [Album])],
                             loc: ArtistLocationStore, geo: GeoStore) -> [MapPlace] {
        var byKey: [String: (name: String, albums: [Album], friends: [Int: Friend])] = [:]
        for (friend, albums) in perFriend {
            for a in albums {
                guard let place = loc.location(forArtist: a.artist), geo.point(for: place) != nil else { continue }
                let k = GeoStore.key(place)
                byKey[k, default: (place, [], [:])].albums.append(a)
                byKey[k, default: (place, [], [:])].friends[friend.id] = friend
            }
        }
        return byKey.compactMap { key, v in
            guard let pt = geo.point(for: v.name) else { return nil }
            return MapPlace(id: key, name: v.name, coordinate: pt.coordinate, country: pt.country,
                            albums: v.albums, friends: Array(v.friends.values))
        }
        .sorted { $0.albums.count > $1.albums.count }
    }

    /// The country with the most albums, and how many, across geocoded albums.
    static func topCountry(albums: [Album], loc: ArtistLocationStore, geo: GeoStore) -> (name: String, count: Int)? {
        var counts: [String: Int] = [:]
        for a in albums {
            guard let place = loc.location(forArtist: a.artist), let c = geo.point(for: place)?.country else { continue }
            counts[c, default: 0] += 1
        }
        return counts.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }
}

#if os(iOS)
/// Full-screen iOS collection map: where the artists you own come from. Apple Maps tiles tinted to
/// the app, accent pins sized by album count, a floating Liquid-Glass header, and a bottom sheet
/// listing a tapped place's albums.
struct CollectionMapView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ObservedObject private var geo = GeoStore.shared
    @ObservedObject private var artistLoc = ArtistLocationStore.shared

    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: MapPlace?
    @State private var resolving = true
    @State private var source: MapSource = .owned
    @State private var browseShown = false        // the "show all albums" deployable list
    /// Current map latitude span (degrees); drives how aggressively places cluster.
    @State private var span: CLLocationDegrees = 120

    private var friendAlbums: [Album] {
        state.friends.flatMap { state.friendColl[$0.id]?.albums ?? [] }
    }
    /// Source albums for geocoding + the top-country stat, per the selected layer.
    private var sourceAlbums: [Album] {
        switch source {
        case .owned: return state.albums
        case .wishlist: return state.wishlist
        case .friends: return friendAlbums
        }
    }
    private var places: [MapPlace] {
        switch source {
        case .owned:
            return CollectionGeo.places(albums: state.albums, loc: artistLoc, geo: geo)
        case .wishlist:
            return CollectionGeo.places(albums: state.wishlist, loc: artistLoc, geo: geo)
        case .friends:
            let perFriend = state.friends.map { (friend: $0, albums: state.friendColl[$0.id]?.albums ?? []) }
            return CollectionGeo.friendPlaces(perFriend, loc: artistLoc, geo: geo)
        }
    }
    private var locatedCount: Int { places.reduce(0) { $0 + $1.albums.count } }
    private var clusters: [MapCluster] { MapCluster.cluster(places, span: span) }

    /// Which followed friends own each located album (by Bandcamp key) — for per-album attribution
    /// on the Friends layer. Built from the loaded friend collections.
    private var friendsByAlbumKey: [String: [Friend]] {
        guard source == .friends else { return [:] }
        var out: [String: [Friend]] = [:]
        for f in state.friends {
            for a in state.friendColl[f.id]?.albums ?? [] {
                guard let key = a.bandcampItemURL.map(AppState.normalizeBCURL) else { continue }
                out[key, default: []].append(f)
            }
        }
        return out
    }
    private func owners(of album: Album) -> [Friend] {
        guard let key = album.bandcampItemURL.map(AppState.normalizeBCURL) else { return [] }
        return friendsByAlbumKey[key] ?? []
    }

    var body: some View {
        Map(position: $camera) {
            // Never hand MapKit an invalid coordinate (NaN/out-of-range) — it hard-crashes.
            ForEach(clusters.filter { CLLocationCoordinate2DIsValid($0.coordinate) }) { cluster in
                Annotation(cluster.isSingle ? cluster.places[0].name : "\(cluster.places.count) places",
                           coordinate: cluster.coordinate) {
                    Button { tap(cluster) } label: { pin(cluster) }
                        .buttonStyle(.plain)
                }
            }
        }
        // Update the clustering span only when the camera SETTLES — not per-frame (per-frame
        // re-clusters + re-diffs every annotation, hitching on pan/zoom). Guard non-finite regions.
        .onMapCameraChange(frequency: .onEnd) { ctx in
            let d = ctx.region.span.latitudeDelta
            if d.isFinite, d > 0 { span = d }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .preferredColorScheme(.dark)
        .tint(p.accent)
        .overlay(p.page.opacity(0.16).ignoresSafeArea().allowsHitTesting(false))
        .ignoresSafeArea()
        .safeAreaInset(edge: .top) { header }
        .sheet(item: $selected) { place in
            placeSheet(place)
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $browseShown) {
            browseSheet
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationBackground(.ultraThinMaterial)
                .presentationDragIndicator(.visible)
        }
        .task {
            await resolveData()
            // QA hook: YOIN_MAP_PLACE opens the busiest place's sheet.
            if let hook = ProcessInfo.processInfo.environment["YOIN_MAP_PLACE"] {
                if hook == "friends" {   // the Friends layer, on a place where a friend left a note
                    source = .friends
                    await resolveData()
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    selected = places.first { $0.albums.contains { !($0.friendReview ?? "").isEmpty } } ?? places.first
                } else {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    selected = places.first
                }
            }
        }
        .onChange(of: source) { _, _ in
            selected = nil
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) { camera = .automatic }
            Task { await resolveData() }
        }
        .onAppear {
            // Opened from an album's location row: fly straight there.
            if let loc = state.mapFocusLocation,
               let place = places.first(where: { GeoStore.key($0.name) == GeoStore.key(loc) }) {
                fly(to: place)
            }
            state.mapFocusLocation = nil
        }
    }

    private func resolveData() async {
        resolving = true
        switch source {
        case .wishlist:
            await state.syncWishlist()
        case .friends:
            await state.syncFriends()
            for f in state.friends {
                if Task.isCancelled { break }
                await state.loadMoreFriend(f, wishlist: false)
            }
        case .owned:
            break
        }
        let src = sourceAlbums
        await geo.resolve(CollectionGeo.locationStrings(albums: src, loc: artistLoc))
        await state.resolveArtistLocations(for: src) { area in await geo.resolve([area]) }
        resolving = false
    }

    // MARK: Pins

    @ViewBuilder private func pin(_ cluster: MapCluster) -> some View {
        if cluster.isSingle, cluster.places[0].friends.isEmpty {
            countCircle(cluster.albumCount, on: selected?.id == cluster.places[0].id, places: 1)
        } else if cluster.isSingle {
            friendPin(cluster.places[0])
        } else {
            countCircle(cluster.albumCount, on: false, places: cluster.places.count)
        }
    }

    private func countCircle(_ count: Int, on: Bool, places: Int) -> some View {
        let d = min(66, 30 + CGFloat(count) * 3)
        return Text("\(count)")
            .font(.system(size: 13, weight: .bold)).foregroundStyle(p.accentInk)
            .frame(width: d, height: d)
            .background(Circle().fill(p.accent))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: on ? 3 : 1.5))
            // A faint outer halo signals "several places merged here — tap to split".
            .overlay { if places > 1 { Circle().strokeBorder(p.accent.opacity(0.45), lineWidth: 2).padding(-5) } }
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
            .scaleEffect(on ? 1.2 : 1)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: on)
    }

    private func friendPin(_ place: MapPlace) -> some View {
        let on = selected?.id == place.id
        return OwnersMacaron(friends: place.friends, size: 30)
            .padding(4)
            .background(Capsule().fill(p.accent.opacity(0.001)))  // keep hit area comfortable
            .scaleEffect(on ? 1.15 : 1)
            .shadow(color: .black.opacity(0.4), radius: 6, y: 3)
            .animation(.spring(response: 0.35, dampingFraction: 0.7), value: on)
    }

    /// Tap a single place → open its sheet; tap a merged cluster → open its combined album card.
    private func tap(_ cluster: MapCluster) {
        if cluster.isSingle { fly(to: cluster.places[0]) } else { openCluster(cluster) }
    }

    /// Merge a cluster's places into one synthetic place and open its card (all albums + all owners),
    /// nudging the camera to frame the group behind the sheet.
    private func openCluster(_ cluster: MapCluster) {
        let combined = MapPlace(id: cluster.id, name: "\(cluster.places.count) places nearby",
                                coordinate: cluster.coordinate, country: cluster.places.first?.country,
                                albums: cluster.places.flatMap { $0.albums }, friends: cluster.friends)
        zoomInto(cluster)
        selected = combined
    }

    private func zoomInto(_ cluster: MapCluster) {
        let lats = cluster.places.map(\.coordinate.latitude)
        let lons = cluster.places.map(\.coordinate.longitude)
        let spanLat = max(1.2, ((lats.max() ?? 0) - (lats.min() ?? 0)) * 1.7)
        let spanLon = max(1.2, ((lons.max() ?? 0) - (lons.min() ?? 0)) * 1.7)
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.5)) {
            camera = .region(MKCoordinateRegion(center: cluster.coordinate,
                                                span: MKCoordinateSpan(latitudeDelta: spanLat, longitudeDelta: spanLon)))
        }
    }

    private func fly(to place: MapPlace) {
        selected = place
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.6)) {
            camera = .region(MKCoordinateRegion(center: place.coordinate,
                                                span: MKCoordinateSpan(latitudeDelta: 6, longitudeDelta: 6)))
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: Space.s2) {
            HStack(spacing: Space.s3) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(p.text).frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text("Collection map").font(.system(size: 16, weight: .bold)).foregroundStyle(p.text)
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                if resolving { ProgressView().controlSize(.small).tint(p.muted) }
                // Deploy the full album list (tap a row to fly there).
                Button { browseShown = true } label: {
                    Image(systemName: "list.bullet").font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(p.text).frame(width: 36, height: 36)
                }
                .disabled(places.isEmpty)
                .opacity(places.isEmpty ? 0.4 : 1)
            }
            Picker("Source", selection: $source) {
                ForEach(MapSource.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, Space.s3).padding(.vertical, Space.s2)
        .glass(in: RoundedRectangle(cornerRadius: 22, style: .continuous), glow: true)
        .padding(.horizontal, Space.s4)
    }

    private var subtitle: String {
        if let top = CollectionGeo.topCountry(albums: sourceAlbums, loc: artistLoc, geo: geo) {
            return "\(places.count) places · top: \(top.name) (\(top.count))"
        }
        if resolving { return "Locating artists…" }
        return "\(places.count) places · \(locatedCount) albums located"
    }

    // MARK: Place sheet

    private func placeSheet(_ place: MapPlace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header: Dynamic Type styles and a native glass button (≥44 pt, system press + focus).
            HStack(alignment: .center, spacing: Space.s3) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).font(.title2.bold()).foregroundStyle(p.text)
                        .accessibilityAddTraits(.isHeader)
                    HStack(spacing: Space.s2) {
                        if !place.friends.isEmpty {
                            OwnersMacaron(friends: place.friends, size: 20).accessibilityHidden(true)
                            Text(friendsSummary(place.friends))
                        } else {
                            Text("\(place.albums.count) album\(place.albums.count == 1 ? "" : "s")")
                        }
                    }
                    .font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                // Start a station from this place's playable music.
                Button { state.startRadioForPlace(place.name, albums: place.albums, on: player); selected = nil } label: {
                    Label("Radio", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .tint(p.text)
                .accessibilityHint("Starts a radio station from \(place.name)")
            }
            .padding(.horizontal, Space.s5).padding(.top, Space.s5).padding(.bottom, Space.s2)

            List {
                ForEach(place.albums) { album in
                    MapAlbumRow(album: album, owners: owners(of: album),
                                showOwnership: source != .owned) { dismiss() }
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 0, leading: Space.s5, bottom: 0, trailing: Space.s3))
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func friendsSummary(_ friends: [Friend]) -> String {
        let names = friends.prefix(2).map(\.name)
        let extra = friends.count - names.count
        if extra > 0 { return names.joined(separator: ", ") + " & \(extra) other\(extra == 1 ? "" : "s")" }
        return names.joined(separator: " & ")
    }

    // MARK: Browse sheet — the deployable "all albums" list, tap a row to fly there

    @ViewBuilder private var browseSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(source == .friends ? "Friends’ places" : "All albums")
                .font(.system(size: 20, weight: .bold)).foregroundStyle(p.text)
                .padding(.horizontal, Space.s5).padding(.top, Space.s5).padding(.bottom, Space.s3)
            List {
                if source == .friends { friendGroupedBrowse } else { flatBrowse }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    /// Every located album, flat, newest places first — tap flies the camera there.
    @ViewBuilder private var flatBrowse: some View {
        ForEach(places) { place in
            ForEach(place.albums) { album in
                Button {
                    browseShown = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { fly(to: place) }
                } label: { browseRow(album, place: place) }
                .buttonStyle(.plain).listRowBackground(Color.clear)
            }
        }
    }

    /// Friends layer: albums grouped under each friend, with a "Load more" per friend.
    @ViewBuilder private var friendGroupedBrowse: some View {
        ForEach(state.friends) { friend in
            let items = state.friendItems(friend, wishlist: false)
            if !items.albums.isEmpty {
                Section {
                    ForEach(items.albums) { album in
                        Button {
                            if let owned = state.libraryAlbum(forBandcampURL: album.bandcampItemURL) {
                                state.openedAlbumID = owned.id; browseShown = false; dismiss()
                            } else { state.play(album, on: player) }
                        } label: { browseRow(album, place: nil) }
                        .buttonStyle(.plain).listRowBackground(Color.clear)
                    }
                    if !items.reachedEnd {
                        Button { Task { await state.loadMoreFriend(friend, wishlist: false) } } label: {
                            HStack { Spacer()
                                if items.loading { ProgressView() } else { Text("Load more").font(.system(size: 14, weight: .semibold)) }
                                Spacer() }
                        }.disabled(items.loading).listRowBackground(Color.clear)
                    }
                } header: {
                    HStack(spacing: Space.s2) {
                        Avatar(friend: friend, size: 22)
                        Text(friend.name).font(.system(size: 13, weight: .bold)).foregroundStyle(p.text)
                        Text("\(items.albums.count)").font(.system(size: 12)).foregroundStyle(p.muted2)
                    }
                }
            }
        }
    }

    private func browseRow(_ album: Album, place: MapPlace?) -> some View {
        HStack(spacing: Space.s3) {
            AlbumArt(album: album, corner: 8).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(album.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(place?.name ?? album.artist).font(.system(size: 12)).foregroundStyle(p.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if place != nil {
                Image(systemName: "location.fill").font(.system(size: 11)).foregroundStyle(p.muted2)
            }
        }
        .padding(.vertical, 2).contentShape(Rectangle())
    }
}

/// One album row in a place card: cover, title (+ OWNED), artist, an expander revealing year/format/
/// lossless/genre and an ownership-aware action (Go to album / Buy on Bandcamp), a Play button,
/// per-album friend owners, and a context menu.
struct MapAlbumRow: View {
    let album: Album
    let owners: [Friend]
    /// Say "In your library" only where it's news (Wishlist / Friends layers) — on "Yours" every
    /// album is owned, so a badge on each row was noise that truncated the titles.
    var showOwnership = true
    let onNavigate: () -> Void

    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.openURL) private var openURL

    private var owned: Album? {
        state.libraryAlbum(forBandcampURL: album.bandcampItemURL) ?? state.album(id: album.id)
    }
    private var bandcampURL: URL? { album.bandcampItemURL.flatMap(URL.init(string:)) }

    @State private var expanded = false

    /// One row = two targets, no overlap: the whole row (≥64 pt tall) expands the details, and a
    /// single 44 pt play button sits beside it. (It used to be a 34 pt play glyph, a 28 pt chevron
    /// button and a tap-to-expand row all competing for the same strip.) The chevron is now just
    /// an indicator inside the row's target.
    var body: some View {
        let owned = owned
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: Space.s2) {
                Button { withAnimation(Motion.settle) { expanded.toggle() } } label: {
                    HStack(spacing: Space.s3) {
                        AlbumArt(album: album, corner: 8).frame(width: 52, height: 52)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(album.title).font(.body.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            Text(subtitle(owned: owned)).font(.subheadline).foregroundStyle(p.muted).lineLimit(1)
                            // A friend's note on this album ("why I bought it") — the first one,
                            // two lines; expanding shows all of them in full, signed.
                            if !expanded, let first = notes.first {
                                Text("“\(first.text)”").font(.subheadline).italic()
                                    .foregroundStyle(p.muted2).lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                    .padding(.top, 1)
                            }
                        }
                        Spacer(minLength: 0)
                        if !owners.isEmpty && !expanded {
                            OwnersMacaron(friends: owners, size: 22).accessibilityHidden(true)
                        }
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold)).foregroundStyle(p.muted2)
                            .rotationEffect(.degrees(expanded ? 180 : 0))
                            .accessibilityHidden(true)
                    }
                    .padding(.vertical, Space.s2)
                    .frame(minHeight: 64)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowPressStyle())
                .accessibilityElement(children: .combine)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                .accessibilityHint(expanded ? "Hides details" : "Shows details")

                Button { state.play(album, on: player) } label: {
                    Image(systemName: "play.fill").font(.body).foregroundStyle(p.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.soft(press: Press.small))
                .accessibilityLabel("Play \(album.title)")
            }

            if expanded {
                details(owned: owned)
                    .padding(.leading, 52 + Space.s3)   // align under the title, past the cover
                    .padding(.trailing, Space.s2)
                    .padding(.bottom, Space.s3)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        // QA hook: YOIN_MAP_PLACE=expand opens the sheet with its rows expanded.
        .onAppear { if ProcessInfo.processInfo.environment["YOIN_MAP_PLACE"] == "expand" { expanded = true } }
        .contextMenu {
            Button { state.play(album, on: player) } label: { Label("Play", systemImage: "play.fill") }
            if let owned { Button { state.openedAlbumID = owned.id; onNavigate() } label: { Label("Go to Album", systemImage: "square.stack") } }
            if let u = bandcampURL {
                Button { openURL(u) } label: { Label(owned == nil ? "Buy on Bandcamp" : "Open on Bandcamp",
                                                    systemImage: owned == nil ? "bag" : "safari") }
            }
        }
    }

    /// Friends' notes on this album, signed: each owning friend's own copy carries their note.
    private var notes: [(name: String, text: String)] {
        var out: [(name: String, text: String)] = []
        if let key = album.bandcampItemURL.map(AppState.normalizeBCURL) {
            for f in owners {
                if let copy = state.friendColl[f.id]?.albums.first(where: { $0.bandcampItemURL.map(AppState.normalizeBCURL) == key }),
                   let r = copy.friendReview?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
                    out.append((f.name, r))
                }
            }
        }
        if out.isEmpty, let r = album.friendReview?.trimmingCharacters(in: .whitespacesAndNewlines), !r.isEmpty {
            out.append((owners.count == 1 ? owners[0].name : "", r))
        }
        return out
    }

    /// Everything the old expanded row showed: who else owns it, the album facts, and the next step.
    @ViewBuilder private func details(owned: Album?) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                VStack(alignment: .leading, spacing: 4) {
                    Text("“\(note.text)”").font(.subheadline).italic().foregroundStyle(p.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if !note.name.isEmpty {
                        Text("— \(note.name)").font(.footnote).foregroundStyle(p.muted)
                    }
                }
                .padding(Space.s3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.glassFill))
                .accessibilityElement(children: .combine)
                .contextMenu {
                    Button { UIPasteboard.general.string = note.text } label: { Label("Copy Note", systemImage: "doc.on.doc") }
                }
            }
            if !owners.isEmpty {
                HStack(spacing: Space.s2) {
                    OwnersMacaron(friends: owners, size: 22).accessibilityHidden(true)
                    Text("Also owned by \(owners.map(\.name).joined(separator: ", "))")
                        .font(.subheadline).foregroundStyle(p.muted).lineLimit(2)
                }
                .accessibilityElement(children: .combine)
            }
            let meta = [album.year, album.format, album.lossless ? "Lossless" : nil, album.genre]
                .compactMap { ($0?.isEmpty == false) ? $0 : nil }
            if !meta.isEmpty {
                // Wraps instead of overflowing on long genres / large text sizes.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) { ForEach(meta, id: \.self) { chip($0) } }
                    VStack(alignment: .leading, spacing: 6) { ForEach(meta, id: \.self) { chip($0) } }
                }
                .accessibilityElement(children: .combine)
            }
            if let owned {
                Button { state.openedAlbumID = owned.id; onNavigate() } label: {
                    Label("Go to Album", systemImage: "square.stack").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
                .controlSize(.large)
            } else if let u = bandcampURL {
                Button { openURL(u) } label: {
                    Label("Buy on Bandcamp", systemImage: "bag").frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
                .controlSize(.large)
            }
        }
    }

    private func chip(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.medium)).foregroundStyle(p.muted)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(p.glassFill))
    }

    private func subtitle(owned: Album?) -> String {
        var parts = [album.artist]
        if showOwnership, owned != nil { parts.append("In your library") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

}
#endif
