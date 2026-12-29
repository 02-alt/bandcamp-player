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
    @Environment(\.palette) private var p
    @Binding var page: FXPanelPage
    let onClose: () -> Void
    /// The sheet's height, set from the window's on appear so it always fits.
    @State private var height: CGFloat = 600

    var body: some View {
        // macOS 26 sheet: the view switch on top, the form, the actions as large glass capsules at
        // the bottom right. The bars sit outside the scrolling form, so nothing scrolls under them.
        VStack(spacing: 0) {
            Picker("View", selection: $page) {
                Text("Slowed + Reverb").tag(FXPanelPage.slowed)
                Text("Equalizer").tag(FXPanelPage.equalizer)
            }
            .pickerStyle(.segmented)
            .controlSize(.large)   // the macOS 26 Liquid Glass capsule (regular size is the flat control)
            .labelsHidden()
            .fixedSize()
                .padding(.top, 16)
                .padding(.bottom, 2)
                .frame(maxWidth: .infinity)

            Group {
                switch page {
                case .slowed: slowedPage
                case .equalizer: EqualizerPage()
                }
            }
            .frame(maxHeight: .infinity)

            HStack(spacing: 10) {
                if page == .equalizer {
                    Button("Back to Flat") {
                        withAnimation(.spring(duration: 0.45, bounce: 0.2)) { player.selectEQPreset("Flat") }
                    }
                    .modifier(SheetButton(prominent: false))
                    .disabled(player.eqActivePreset == "Flat")
                }
                Spacer()
                Button("Done") { onClose() }
                    .modifier(SheetButton(prominent: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .frame(width: 480, height: height)
        // Native control shapes and materials, in Cabin's monochrome (the app's tint, never system blue).
        .tint(p.text)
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
                        .modifier(GlassButton())   // native .glass, monochrome
                }
                LabeledContent("Normal") {
                    Button("Apply") { player.speed = 1.0; player.pitch = 0; player.reverbMix = 0 }
                        .modifier(GlassButton())   // native .glass, monochrome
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

/// A sheet's action button the macOS 26 way: a large Liquid Glass capsule, the primary one
/// prominent — filled with Cabin's monochrome tint, the other clear glass. Bordered
/// capsules on older systems.
struct SheetButton: ViewModifier {
    let prominent: Bool
    @Environment(\.palette) private var p
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                // Dark: a white capsule needs black ink (the system would put white on it).
                // Light: black capsule, the system's own label colour (also right when inactive).
                if p.scheme == .dark {
                    content.buttonStyle(.glassProminent).controlSize(.large).tint(p.text).foregroundStyle(.black)
                } else {
                    content.buttonStyle(.glassProminent).controlSize(.large).tint(p.text)
                }
            } else {
                // Clear glass, not tinted by the sheet's monochrome tint.
                content.buttonStyle(.glass).controlSize(.large).tint(nil)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule).controlSize(.large)
                .tint(p.text).foregroundStyle(p.scheme == .dark ? Color.black : Color.white)
        } else {
            content.buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        }
    }
}
