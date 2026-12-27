import AppKit
import CabinCore
import UniformTypeIdentifiers

extension UTType {
    /// One album with its files in a single `.cabinalbum` file (CabinCore `CabinAlbumArchive`),
    /// declared by both apps; the iPhone owns it, so an AirDropped album opens in Cabin.
    static let cabinAlbum = UTType(exportedAs: CabinAlbumArchive.typeIdentifier, conformingTo: .data)
}

/// "Share › AirDrop" and "Export as Cabin Album…": imported albums with their files, one
/// `.cabinalbum` per album, in the format the iPhone imports. Originals are only read.
@MainActor
final class AlbumExport: NSObject, NSSharingServiceDelegate {
    static let shared = AlbumExport()

    /// Archives built for an AirDrop, deleted once the share ends.
    private var sharing: [URL] = []

    static func canExport(_ album: Album) -> Bool { TransferHost.isPushable(album) }

    // MARK: AirDrop

    func airDrop(_ albums: [Album], state: AppState) {
        let albums = albums.filter(Self.canExport)
        guard !albums.isEmpty, let service = NSSharingService(named: .sendViaAirDrop) else { return }
        if let big = albums.first(where: { CabinAlbumArchive.estimatedSize(of: $0) >= CabinAlbumArchive.maxSize }) {
            state.showNotice("\u{201C}\(big.title)\u{201D} is too big for AirDrop. Send it over Wi-Fi instead.")
            return
        }
        state.showNotice(albums.count == 1 ? "Preparing \u{201C}\(albums[0].title)\u{201D} for AirDrop\u{2026}"
                                           : "Preparing \(albums.count) albums for AirDrop\u{2026}")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("CabinAirDrop-\(UUID().uuidString)", isDirectory: true)
        Task {
            do {
                let urls = try await Self.write(albums, into: folder)
                guard service.canPerform(withItems: urls) else {
                    try? FileManager.default.removeItem(at: folder)
                    state.showNotice("AirDrop isn't available. Turn on Wi-Fi and Bluetooth.")
                    return
                }
                sharing = [folder]
                service.delegate = self
                service.perform(withItems: urls)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                state.showNotice(Self.message(for: error))
            }
        }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        Task { @MainActor in self.cleanUp() }
    }

    nonisolated func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        Task { @MainActor in self.cleanUp() }
    }

    private func cleanUp() {
        for url in sharing { try? FileManager.default.removeItem(at: url) }
        sharing = []
    }

    // MARK: Export

    /// One album: a save panel. Several: pick a folder, one file each.
    func export(_ albums: [Album], state: AppState) {
        let albums = albums.filter(Self.canExport)
        guard !albums.isEmpty else { return }
        if albums.count == 1 {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.cabinAlbum]
            panel.nameFieldStringValue = CabinAlbumArchive.suggestedName(for: albums[0])
            panel.message = "A Cabin Album holds the album and its files. Open it on iPhone to add it to Cabin."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            let album = Unchecked(value: AppTransferLibrary.slim(albums[0]))
            run(albums, state: state) { _ in try CabinAlbumArchive.write(album.value, to: url); return [url] }
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Export"
            panel.message = "Choose where to save \(albums.count) Cabin Albums."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let boxed = Unchecked(value: albums)
            run(albums, state: state) { _ in try Self.writeSync(boxed.value, into: folder) }
        }
    }

    private func run(_ albums: [Album], state: AppState, _ work: @escaping @Sendable (Void) throws -> [URL]) {
        state.showNotice(albums.count == 1 ? "Exporting \u{201C}\(albums[0].title)\u{201D}\u{2026}" : "Exporting \(albums.count) albums\u{2026}")
        Task {
            do {
                let urls = try await Task.detached(priority: .userInitiated) { try work(()) }.value
                state.showNotice(urls.count == 1 ? "Exported \u{201C}\(albums[0].title)\u{201D}" : "Exported \(urls.count) albums",
                                 albums: albums.map(\.id))
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            } catch {
                state.showNotice(Self.message(for: error))
            }
        }
    }

    // MARK: Writing

    nonisolated static func write(_ albums: [Album], into folder: URL) async throws -> [URL] {
        let boxed = Unchecked(value: albums)
        return try await Task.detached(priority: .userInitiated) { try writeSync(boxed.value, into: folder) }.value
    }

    /// One `.cabinalbum` per album in `folder`, never overwriting a file already there.
    nonisolated static func writeSync(_ albums: [Album], into folder: URL) throws -> [URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try albums.map { album in
            let url = uniqueURL(folder.appendingPathComponent(CabinAlbumArchive.suggestedName(for: AppTransferLibrary.slim(album))))
            try CabinAlbumArchive.write(AppTransferLibrary.slim(album), to: url)
            return url
        }
    }

    nonisolated static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 2... {
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(base) \(n).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }

    static func message(for error: Error) -> String {
        switch error as? CabinAlbumArchive.ArchiveError {
        case .tooLarge: "This album is too big for one file (over 4 GB). Send it over Wi-Fi instead."
        case .noAudio: "This album's files aren't on this Mac."
        default: "Couldn't make the Cabin Album: \(error.localizedDescription)"
        }
    }
}

/// The album menu's Share flyout: AirDrop and Export as Cabin Album.
@MainActor
func shareMenuItem(for albums: [Album], state: AppState) -> AppMenuItem? {
    let exportable = albums.filter(AlbumExport.canExport)
    guard !exportable.isEmpty else { return nil }
    let n = exportable.count
    var item = AppMenuItem(title: "Share", systemImage: "square.and.arrow.up") {}
    item.submenu = [
        AppMenuItem(title: n == 1 ? "AirDrop\u{2026}" : "AirDrop \(n) Albums\u{2026}", systemImage: "antenna.radiowaves.left.and.right") {
            AlbumExport.shared.airDrop(exportable, state: state)
        },
        AppMenuItem(title: n == 1 ? "Export as Cabin Album\u{2026}" : "Export \(n) as Cabin Albums\u{2026}", systemImage: "shippingbox") {
            AlbumExport.shared.export(exportable, state: state)
        },
    ]
    return item
}
