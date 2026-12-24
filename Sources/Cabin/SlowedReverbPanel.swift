import SwiftUI
import CabinCore

/// Which page the Effects panel shows.
enum FXPanelPage: Hashable { case slowed, equalizer }

/// The Effects panel: a small sheet with two pages — Slowed + Reverb (speed, extra pitch, reverb,
/// plus the two one-click presets) and the Equalizer (see `EqualizerPage`). Hosted by RootView so it
/// can be opened from any Now Playing surface (player bar, Now Playing, First Listen) via the
/// right-click menu's "Customise…" and "Edit Equalizer…" rows.
struct SlowedReverbPanel: View {
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p
    @Binding var page: FXPanelPage
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            HStack {
                Picker("Effects", selection: $page.animation(.easeInOut(duration: 0.2))) {
                    Text("Slowed + Reverb").tag(FXPanelPage.slowed)
                    Text("Equalizer").tag(FXPanelPage.equalizer)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Button { onClose() } label: {
                    Image(systemName: "xmark").font(.uiSubheadline.weight(.bold)).foregroundStyle(p.muted)
                        .frame(width: 26, height: 26).background(Circle().fill(p.glassFill))
                }.buttonStyle(.soft).keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
            }

            switch page {
            case .slowed: slowedPage
            case .equalizer: EqualizerPage()
            }
        }
        .padding(Space.s6)
        .frame(width: 440)
        .background(p.page)
    }

    /// Speed, extra pitch and reverb. Showing it turns the varispeed engine on, as opening the
    /// panel always did.
    private var slowedPage: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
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

            HStack(spacing: Space.s2) {
                pill("Slowed + reverb") { player.speed = 0.80; player.pitch = 0; player.reverbMix = 40 }
                pill("Normal", subtle: true) { player.speed = 1.0; player.pitch = 0; player.reverbMix = 0 }
                Spacer()
            }
            Text("Pitch & reverb apply to downloaded tracks; speed also works on streams.")
                .font(.uiCaption).foregroundStyle(p.muted2)
        }
        .onAppear { if !player.djMode { player.djMode = true } }
    }

    private func slider(_ label: String, value: String, @ViewBuilder _ control: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.uiCallout.weight(.medium)).foregroundStyle(p.text)
                Spacer()
                Text(value).font(.system(size: 11, design: .monospaced)).foregroundStyle(p.muted)
            }
            control().tint(p.accent).accessibilityLabel(label)
        }
    }

    private func pill(_ label: String, subtle: Bool = false, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.uiCallout.weight(.bold))
                .foregroundStyle(subtle ? p.muted : p.accentInk)
                .padding(.vertical, 8).padding(.horizontal, Space.s4)
                .background(Capsule().fill(subtle ? p.glassFill : p.accent))
                .overlay(Capsule().strokeBorder(subtle ? p.edgeSoft : .clear, lineWidth: 1))
        }.buttonStyle(.soft)
    }
}
