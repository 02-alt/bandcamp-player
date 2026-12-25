import Foundation
import CabinCore

// The app's models in CabinCore's portable terms, so the Wi-Fi transfer can receive them
// (CabinCore/Transfer). Same as the Mac's Sources/Cabin/TransferConformance.swift.

extension Album: PortableAlbum {
    var portableSource: PortableAlbumSource { source == .bandcamp ? .bandcamp : .imported }
}

extension Playlist: PortablePlaylist {
    var portableKind: PortablePlaylistKind { kind == .set ? .set : .playlist }

    var referencedAlbumIDs: [UUID] { kind == .set ? albumRefs.map(\.id) : tracks.map(\.albumID) }

    mutating func remapAlbumIDs(_ map: (UUID) -> UUID?) {
        for i in tracks.indices { if let new = map(tracks[i].albumID) { tracks[i].albumID = new } }
        for i in albumRefs.indices { if let new = map(albumRefs[i].id) { albumRefs[i].id = new } }
    }
}
