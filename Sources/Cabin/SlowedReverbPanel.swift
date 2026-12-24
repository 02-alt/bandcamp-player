import AppKit
import SwiftUI
import CabinCore

/// Which page the Effects panel shows.
enum FXPanelPage: Hashable { case slowed, equalizer }

/// The Effects panel: a standard sheet with two pages picked by a segmented control — Slowed +
/// Reverb (speed, extra pitch, reverb, plus the two one-click presets) and the Equalizer (see
/// `EqualizerPage`). Both are grouped forms, like System Settings, with Done at the bottom right.
/// Hosted by RootView so it can be opened from any Now Playing surface (player bar, Now Playing,
/// First Listen) via the right-click menu's "Customise…" and "Edit Equalizer…" rows.
struct SlowedReverbPanel: View {
    @EnvironmentObject var player: PlayerEngine
    @Binding var page: FXPanelPage
    let onClose: () -> Void
    /// The sheet's height, set from the window's on appear so it always fits.
    @State private var height: CGFloat = 600

    var body: some View {
        VStack(spacing: 0) {
            Picker("Effect", selection: $page) {
                Text("Slowed + Reverb").tag(FXPanelPage.slowed)
                Text("Equalizer").tag(FXPanelPage.equalizer)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 20)
            .padding(.bottom, 4)

            switch page {
            case .slowed: slowedPage
            case .equalizer: EqualizerPage()
            }

            Divider()
            HStack {
                if page == .equalizer {
                    Button("Back to Flat") {
                        withAnimation(.spring(duration: 0.45, bounce: 0.2)) { player.selectEQPreset("Flat") }
                    }
                    .disabled(player.eqActivePreset == "Flat")
                }
                Spacer()
                Button("Done") { onClose() }
                    .keyboardShortcut(.defaultAction)
            }
            .controlSize(.regular)
            .padding(20)
        }
        .frame(width: 480, height: height)
        // System controls in system colours: the app's monochrome tint stops at this sheet.
        .tint(nil)
        .onAppear {
            let window = NSApp.mainWindow?.frame.height ?? 800
            height = min(660, max(480, window - 100))
        }
    }

    /// Speed, extra pitch and reverb. Showing it turns the varispeed engine on, as opening the
    /// panel always did.
    private var slowedPage: some View {
        Form {
            Section {
                slider("Speed", value: String(format: "%.2f×", player.speed)) {
                    Slider(value: $player.speed, in: 0.5...1.5, step: 0.01)
                }
                slider("Extra pitch", value: player.pitch == 0 ? "0 st" : String(format: "%+.0f st", player.pitch)) {
                    Slider(value: Binding(get: { player.pitch }, set: { player.pitch = abs($0) < 0.5 ? 0 : $0.rounded() }),
                           in: -12...12, step: 1)
                }
                slider("Reverb", value: String(format: "%.0f%%", player.reverbMix)) {
                    Slider(value: $player.reverbMix, in: 0...100, step: 1)
                }
            } footer: {
                Text("Pitch & reverb apply to downloaded tracks; speed also works on streams.")
                    .foregroundStyle(.secondary)
            }
            Section("Presets") {
                LabeledContent("Slowed + Reverb") {
                    Button("Apply") { player.speed = 0.80; player.pitch = 0; player.reverbMix = 40 }
                }
                LabeledContent("Normal") {
                    Button("Apply") { player.speed = 1.0; player.pitch = 0; player.reverbMix = 0 }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { if !player.djMode { player.djMode = true } }
    }

    private func slider(_ label: String, value: String, @ViewBuilder _ control: () -> some View) -> some View {
        LabeledContent {
            HStack(spacing: 12) {
                control().labelsHidden().accessibilityLabel(label)
                Text(value).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 48, alignment: .trailing)
            }
        } label: {
            Text(label)
        }
    }
}
