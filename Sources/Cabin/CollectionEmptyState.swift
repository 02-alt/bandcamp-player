import SwiftUI
import CabinCore

/// Full-panel state for the collection screens when the library is empty. A brand-new user (not
/// connected) gets a warm welcome; a connected user with an empty library gets a lighter nudge.
struct CollectionEmptyState: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p
    @State private var appear = false

    var body: some View {
        Group {
            if state.isConnected { emptyLibrary } else { welcome }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { withAnimation(.spring(response: 0.7, dampingFraction: 0.85)) { appear = true } }
        .accessibilityElement(children: .contain)
    }

    // MARK: First run — a welcome, not an error

    private var welcome: some View {
        VStack(spacing: Space.s6) {
            // The crate your records will drop into (LaunchIntro.swift).
            EmptyCrateDrawing().frame(width: 250, height: 180)

            VStack(spacing: Space.s3) {
                Text("Welcome to Cabin")
                    .font(.uiLargeTitle.weight(.bold)).kerning(-0.5)
                    .foregroundStyle(p.text)
                Text("Your Bandcamp collection, as a record crate you can actually flip through. Connect your account to pull it all in — or drop in music you already have.")
                    .font(.system(size: 14))
                    .foregroundStyle(p.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 400)
            }

            HStack(spacing: Space.s3) {
                connectButton
                importButton
            }
            .padding(.top, Space.s2)

            Text("Private by design — your library stays on your Mac.")
                .font(.uiSubheadline).foregroundStyle(p.muted2)
        }
        .padding(Space.s7)
        .opacity(appear ? 1 : 0)
    }

    // MARK: Connected but empty — a lighter nudge

    private var emptyLibrary: some View {
        VStack(spacing: Space.s5) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 44, weight: .thin))
                .foregroundStyle(p.muted2)
                .accessibilityHidden(true)
            VStack(spacing: Space.s2) {
                Text("Your crate is waiting")
                    .font(.system(size: 20, weight: .bold)).kerning(-0.3).foregroundStyle(p.text)
                Text("Sync pulls in your Bandcamp albums, or import files from your Mac.")
                    .font(.uiBody).foregroundStyle(p.muted)
                    .multilineTextAlignment(.center).frame(maxWidth: 340)
            }
            HStack(spacing: Space.s3) {
                Button { Task { await state.syncBandcamp(announce: true) } } label: {
                    Text("Sync now").font(.uiBody.weight(.bold))
                }
                .modifier(GlassButton(prominent: true)).controlSize(.extraLarge)
                importButton
            }
            .padding(.top, Space.s2)
        }
    }

    // MARK: Pieces

    private var connectButton: some View {
        Button { state.connect() } label: {
            Text("Connect Bandcamp").font(.system(size: 14, weight: .bold))
        }
        .modifier(GlassButton(prominent: true)).controlSize(.extraLarge)
    }

    private var importButton: some View {
        Button { state.pickAndImport() } label: {
            Text("Import files…").font(.system(size: 14, weight: .semibold))
        }
        .modifier(GlassButton()).controlSize(.extraLarge)
    }
}
