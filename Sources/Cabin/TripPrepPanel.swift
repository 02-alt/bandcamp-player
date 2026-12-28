import SwiftUI
import CabinCore

/// Prep for Trip, as it stood in Settings (PR #120). Not shown anywhere for now: the trip tool is
/// getting its own place in the app. Kept so it can return as is; the logic lives on `AppState`
/// (`prepForTrip`, `tripPrepCandidates`, `refreshOfflineAlbums`, `clearTrip`) and the
/// budget in the `tripBudget` default.
struct TripPrepPanel: View {
    @EnvironmentObject var state: AppState
    @AppStorage("tripBudget") private var tripBudget = 40
    @State private var tripMode: TripMode = .new
    @State private var confirmingTripDelete = false
    /// The full ordered trip-candidate list, computed once (not per slider step). `tripPrepCandidates`
    /// is prefix-stable, so the budget slider just takes `prefix(tripBudget)` — no history/sort work
    /// on drag. Refreshed on appear and when a download batch finishes.
    @State private var tripAllCandidates: [Album] = []

    /// Trip-prep mode — what the primary action does with your offline batch.
    enum TripMode: String, CaseIterable, Identifiable {
        case new, refresh, delete
        var id: String { rawValue }
        var label: String {
            switch self {
            case .new:     "Add New"
            case .refresh: "Refresh"
            case .delete:  "Delete"
            }
        }
    }

    var body: some View {
        Form { tripPrep }
            .formStyle(.grouped)
        .onAppear { tripAllCandidates = state.tripPrepCandidates(count: 200) }
        // A finished download batch (tripPrep → nil) changes what's still downloadable — refresh.
        .onChange(of: state.tripPrep == nil) { _, done in
            if done { tripAllCandidates = state.tripPrepCandidates(count: 200) }
        }
    }

    /// "Prep for trip" — pick an album budget, then bulk-download a blend of most-played,
    /// recently-played and a few never-heard records so they're available offline on a plane/train.
    /// Once a batch is saved, the mode picker lets you add more, refresh the files, or delete them.
    @ViewBuilder private var tripPrep: some View {
        let offline = state.offlineAlbums
        let hasOffline = !offline.isEmpty
        // "Add new" is the only option until something's been downloaded.
        let mode = hasOffline ? tripMode : .new
        // Slice the pre-computed candidate list — cheap, runs no history/filter/sort on drag.
        let picks = Array(tripAllCandidates.prefix(tripBudget))
        let offlineSize = ByteCountFormatter.string(
            fromByteCount: offline.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }, countStyle: .file)

        Section {
            if hasOffline {
                Picker("Action", selection: $tripMode) {
                    ForEach(TripMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Saved offline") {
                    Text("\(offline.count) album\(offline.count == 1 ? "" : "s") · ~\(offlineSize)").monospacedDigit()
                }
            }

            switch mode {
            case .new:
                let bytes = picks.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }
                let newCount = picks.filter { state.playCount(for: $0) == 0 }.count
                LabeledContent {
                    HStack {
                        Slider(value: Binding(get: { Double(tripBudget) }, set: { tripBudget = Int($0) }),
                               in: 5...200, step: 5)
                            .accessibilityLabel("Trip album budget")
                        Text("\(tripBudget)").monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 36, alignment: .trailing)
                    }
                } label: {
                    Text("Album budget")
                }
                if picks.isEmpty {
                    Text("Everything's already downloaded — you're trip-ready.")
                } else {
                    LabeledContent("Mix") {
                        Text("\(picks.count - newCount) familiar · \(newCount) new · ~\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                            .monospacedDigit()
                    }
                }
            case .refresh, .delete:
                EmptyView()
            }

            if let tp = state.tripPrep {
                LabeledContent("\(mode == .refresh ? "Refreshing" : "Downloading") \(tp.done) of \(tp.total)…") {
                    ProgressView(value: Double(tp.done), total: Double(max(tp.total, 1)))
                        .frame(width: 200)
                }
            } else {
                HStack {
                    Spacer()
                    tripAction(mode: mode, offline: offline, offlineSize: offlineSize, picks: picks)
                }
            }
        } header: {
            Text("Prep for Trip")
        } footer: {
            Text(hasOffline
                 ? "You're trip-ready. Add more, refresh them, or clear space."
                 : "Download a batch for offline listening — flights, trains, tunnels. A blend of your most-played, recently-played and a few never-heard albums.")
        }
    }

    @ViewBuilder private func tripAction(mode: TripMode, offline: [Album], offlineSize: String, picks: [Album]) -> some View {
        switch mode {
        case .new:
            Button(picks.isEmpty ? "Nothing to Download"
                                 : "Download \(picks.count) Album\(picks.count == 1 ? "" : "s")") {
                state.prepForTrip(count: tripBudget)
            }
            .disabled(picks.isEmpty)
        case .refresh:
            Button("Refresh \(offline.count) Offline Album\(offline.count == 1 ? "" : "s")") {
                state.refreshOfflineAlbums()
            }
        case .delete:
            // Only the albums Cabin picked for the trip; your own downloads stay.
            let tripAlbums = state.tripAlbumsOnDevice
            let tripSize = ByteCountFormatter.string(
                fromByteCount: tripAlbums.reduce(Int64(0)) { $0 + state.estimatedSizeBytes($1) }, countStyle: .file)
            Button("Delete \(tripAlbums.count) Trip Download\(tripAlbums.count == 1 ? "" : "s")…", role: .destructive) {
                confirmingTripDelete = true
            }
            .disabled(tripAlbums.isEmpty)
            .confirmationDialog("Delete the trip downloads?",
                                isPresented: $confirmingTripDelete, titleVisibility: .visible) {
                Button("Delete \(tripAlbums.count) Download\(tripAlbums.count == 1 ? "" : "s")", role: .destructive) {
                    state.clearTrip()
                    tripMode = .new
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Frees ~\(tripSize). Albums you downloaded yourself stay. The albums stay in your library and can be downloaded again.")
            }
        }
    }
}
