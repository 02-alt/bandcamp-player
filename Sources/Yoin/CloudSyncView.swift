#if os(iOS)
import SwiftUI

/// "Songs from your Mac" — turn on iCloud sync, then see the imported albums available in
/// iCloud (metadata only) and download the ones you want. Feedback: per-row spinner while
/// downloading, a checkmark once it's in the library, and AppState notices on completion.
struct CloudSyncView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @AppStorage("cloudSyncImports") private var cloudSyncImports = false

    private static let sizeFmt: ByteCountFormatter = {
        let f = ByteCountFormatter(); f.countStyle = .file; return f
    }()

    private var pending: [CloudSync.CatalogItem] {
        state.cloudCatalog.filter { !state.cloudAlreadyHave($0.id) }
    }

    /// Presented as its own sheet (from a notice) it needs a NavigationStack + Done; pushed
    /// inside Settings (already a sheet with a stack) it's just the form.
    var standalone = true

    var body: some View {
        if standalone {
            NavigationStack {
                content.toolbar {
                    ToolbarItem(placement: .topBarLeading) { Button("Done") { dismiss() } }
                }
            }
        } else {
            content
        }
    }

    private var content: some View {
            Form {
                Section {
                    Toggle("Sync songs from your Mac", isOn: $cloudSyncImports)
                        .onChange(of: cloudSyncImports) { _, on in
                            if on { state.cloudSyncStartup() } else { state.cloudCatalog = [] }
                        }
                } footer: {
                    Text("Songs you import in the Mac app are uploaded to your private iCloud. Turn this on to download the ones you want here. Uses your iCloud storage.")
                }

                if cloudSyncImports {
                    if state.cloudCatalog.isEmpty {
                        Section { emptyRow }
                    } else {
                        Section {
                            ForEach(state.cloudCatalog) { row($0) }
                        } header: {
                            HStack {
                                Text("Available")
                                Spacer()
                                if !pending.isEmpty {
                                    Button("Get all (\(pending.count))") { state.downloadAllCloud() }
                                        .font(.caption.bold()).textCase(nil)
                                }
                            }
                        }
                    }
                }
            }
            .cabinPage()
            .navigationTitle("From your Mac")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { if cloudSyncImports { state.refreshCloudCatalog(announce: false) } }
            // Always show what's in iCloud right now — pushes don't reach debug builds.
            .task { if cloudSyncImports { state.refreshCloudCatalog(announce: false) } }
    }

    private func row(_ item: CloudSync.CatalogItem) -> some View {
        HStack(spacing: 12) {
            cover(item)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(p.text).lineLimit(1)
                Text(item.artist).font(.system(size: 13)).foregroundStyle(p.muted).lineLimit(1)
                Text(subtitle(item)).font(.system(size: 11)).foregroundStyle(p.muted2)
            }
            Spacer(minLength: 8)
            trailing(item)
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func trailing(_ item: CloudSync.CatalogItem) -> some View {
        if state.cloudAlreadyHave(item.id) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 20))
                .foregroundStyle(.green).accessibilityLabel("Downloaded")
        } else if state.cloudDownloading.contains(item.id) {
            ProgressView().controlSize(.small)
        } else {
            Button { state.downloadCloudAlbum(item) } label: {
                Image(systemName: "icloud.and.arrow.down.fill").font(.system(size: 20)).foregroundStyle(p.accent)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Download \(item.title)")
        }
    }

    private func cover(_ item: CloudSync.CatalogItem) -> some View {
        Group {
            if let data = item.coverData, let img = UIImage(data: data) {
                Image(uiImage: img).resizable().aspectRatio(contentMode: .fill)
            } else {
                RoundedRectangle(cornerRadius: 6).fill(p.glassFill)
                    .overlay(Image(systemName: "music.note").foregroundStyle(p.muted2))
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private func subtitle(_ item: CloudSync.CatalogItem) -> String {
        let tracks = "\(item.trackCount) track\(item.trackCount == 1 ? "" : "s")"
        guard item.sizeBytes > 0 else { return tracks }
        return "\(tracks) · \(Self.sizeFmt.string(fromByteCount: item.sizeBytes))"
    }

    private var emptyRow: some View {
        HStack {
            Spacer()
            VStack(spacing: 6) {
                Image(systemName: "icloud").font(.system(size: 30)).foregroundStyle(p.muted2)
                Text(state.cloudCatalogLoading ? "Checking iCloud…" : "Nothing here yet")
                    .font(.system(size: 14, weight: .medium)).foregroundStyle(p.muted)
                if !state.cloudCatalogLoading {
                    Text("Import songs in the Mac app and they'll appear here.")
                        .font(.system(size: 12)).foregroundStyle(p.muted2).multilineTextAlignment(.center)
                    if let status = state.cloudStatus {
                        Text(status)
                            .font(.system(size: 11)).foregroundStyle(p.muted2).multilineTextAlignment(.center)
                            .textSelection(.enabled)
                    }
                }
            }
            Spacer()
        }
        .padding(.vertical, 12)
    }
}
#endif
