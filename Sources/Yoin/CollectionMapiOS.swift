#if os(iOS)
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

enum MapSource: String, CaseIterable, Identifiable { case owned = "Yours", friends = "Friends"; var id: String { rawValue } }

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

/// Full-screen iOS collection map: where the artists you own come from. Apple Maps tiles tinted to
/// the app, accent pins sized by album count, a floating Liquid-Glass header, and a bottom sheet
/// listing a tapped place's albums.
struct CollectionMapView: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss

    @ObservedObject private var geo = GeoStore.shared
    @ObservedObject private var artistLoc = ArtistLocationStore.shared

    @State private var camera: MapCameraPosition = .automatic
    @State private var selected: MapPlace?
    @State private var resolving = true
    @State private var source: MapSource = .owned

    private var friendAlbums: [Album] {
        state.friends.flatMap { state.friendColl[$0.id]?.albums ?? [] }
    }
    private var places: [MapPlace] {
        switch source {
        case .owned:
            return CollectionGeo.places(albums: state.albums, loc: artistLoc, geo: geo)
        case .friends:
            let perFriend = state.friends.map { (friend: $0, albums: state.friendColl[$0.id]?.albums ?? []) }
            return CollectionGeo.friendPlaces(perFriend, loc: artistLoc, geo: geo)
        }
    }
    private var locatedCount: Int { places.reduce(0) { $0 + $1.albums.count } }

    var body: some View {
        Map(position: $camera) {
            ForEach(places) { place in
                Annotation(place.name, coordinate: place.coordinate) {
                    Button { fly(to: place) } label: { pin(place) }
                        .buttonStyle(.plain)
                }
            }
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
        .task { await resolveData() }
        .onChange(of: source) { _, _ in
            selected = nil
            withAnimation(.easeInOut(duration: 0.4)) { camera = .automatic }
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
        if source == .friends {
            await state.syncFriends()
            for f in state.friends {
                if Task.isCancelled { break }
                await state.loadMoreFriend(f, wishlist: false)
            }
        }
        let src = source == .owned ? state.albums : friendAlbums
        await geo.resolve(CollectionGeo.locationStrings(albums: src, loc: artistLoc))
        await state.resolveArtistLocations(for: src) { area in await geo.resolve([area]) }
        resolving = false
    }

    // MARK: Pins

    @ViewBuilder private func pin(_ place: MapPlace) -> some View {
        if place.friends.isEmpty {
            countPin(place)
        } else {
            friendPin(place)
        }
    }

    private func countPin(_ place: MapPlace) -> some View {
        let on = selected?.id == place.id
        let d = min(64, 30 + CGFloat(place.albums.count) * 3)
        return Text("\(place.albums.count)")
            .font(.system(size: 13, weight: .bold)).foregroundStyle(p.accentInk)
            .frame(width: d, height: d)
            .background(Circle().fill(p.accent))
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: on ? 3 : 1.5))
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

    private func fly(to place: MapPlace) {
        selected = place
        withAnimation(.easeInOut(duration: 0.6)) {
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
        if let top = CollectionGeo.topCountry(albums: state.albums, loc: artistLoc, geo: geo) {
            return "\(places.count) places · top: \(top.name) (\(top.count))"
        }
        if resolving { return "Locating artists…" }
        return "\(places.count) places · \(locatedCount) albums located"
    }

    // MARK: Place sheet

    private func placeSheet(_ place: MapPlace) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Space.s2) {
                Text(place.name).font(.system(size: 20, weight: .bold)).foregroundStyle(p.text)
                HStack(spacing: Space.s2) {
                    if !place.friends.isEmpty { OwnersMacaron(friends: place.friends, size: 22) }
                    Text("\(place.albums.count) album\(place.albums.count == 1 ? "" : "s")")
                        .font(.system(size: 13)).foregroundStyle(p.muted)
                }
            }
            .padding(.horizontal, Space.s5).padding(.top, Space.s5).padding(.bottom, Space.s3)

            List {
                ForEach(place.albums) { album in
                    Button {
                        if let owned = state.libraryAlbum(forBandcampURL: album.bandcampItemURL) ?? state.albums.first(where: { $0.id == album.id }) {
                            state.openedAlbumID = owned.id; dismiss()
                        } else {
                            state.play(album, on: player)
                        }
                    } label: {
                        HStack(spacing: Space.s3) {
                            AlbumArt(album: album, corner: 8).frame(width: 48, height: 48)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(album.title).font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(p.text).lineLimit(1)
                                Text(album.artist).font(.system(size: 13))
                                    .foregroundStyle(p.muted).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(p.muted2)
                        }
                        .padding(.vertical, 2).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }
}
#endif
