import SwiftUI

/// Shared motion vocabulary so every interaction across the app feels like one system.
enum Motion {
    /// Press-in: immediate and critically damped — feedback lands on touch-down, never bounces.
    static let pressIn = Animation.spring(response: 0.16, dampingFraction: 1)
    /// Release: a gentle settle back to rest (a hair of give, no visible wobble).
    static let pressOut = Animation.spring(response: 0.32, dampingFraction: 0.82)
    /// State flips on small controls (toggles, pills, badges) — quick, no overshoot.
    static let press = Animation.spring(response: 0.26, dampingFraction: 0.9)
    /// Calm hover fade — no bounce, just a gentle settle.
    static let hover = Animation.easeOut(duration: 0.16)
    /// Springy travel for sliding selections (segmented controls, chips).
    static let glide = Animation.spring(response: 0.34, dampingFraction: 0.78)
    /// Soft lift for cards raising toward the cursor.
    static let lift = Animation.spring(response: 0.34, dampingFraction: 0.72)
    /// Medium settle for content that eases into place (drag-cancel, crossfades, list swaps).
    static let settle = Animation.spring(response: 0.35, dampingFraction: 0.82)
    /// Hero grow/shrink for zoom lightboxes and cover transitions.
    static let zoom = Animation.spring(response: 0.42, dampingFraction: 0.84)
    /// Screen / overlay / panel toggles — a low-bounce spring replacing fixed easeInOut swaps.
    static let screen = Animation.spring(response: 0.4, dampingFraction: 0.9)
}

/// How far a pressed control sinks — bigger surfaces move less, so the feel stays even.
enum Press {
    /// Small icon buttons, bubbles and pills.
    static let small: CGFloat = 0.94
    /// The default: pills and medium buttons.
    static let medium: CGFloat = 0.96
    /// Full-width buttons, rows and cards.
    static let large: CGFloat = 0.98
    /// Whole surfaces (hero artwork, a tracklist) — barely moves, just acknowledges the touch.
    static let surface: CGFloat = 0.99
}

/// Haptics for commits only — a like, a finished download, a saved station, a toggle flipping.
/// Fired on the causal event, never on every tap (over-feedback trains people to ignore it).
/// No-ops on macOS.
@MainActor
enum Haptics {
    /// Something was added to your library (a like). Not fired on un-like.
    static func like() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
    /// A longer task finished well (download done, station saved).
    static func success() {
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
    }
    /// A pull crossed its threshold (pull to sync): the moment it's armed, while the finger is
    /// still down, so the hand feels the commit as it happens.
    static func threshold() {
        #if os(iOS)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
    /// A mode or selection changed (shuffle/repeat).
    static func selection() {
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }
}

// MARK: - Universal button feel

/// One button style for the whole app: subtle grow on hover, firm scale-in on press,
/// a hint of brightness, and a link cursor. Replaces bare `.buttonStyle(.plain)`.
struct SoftButtonStyle: ButtonStyle {
    var hoverScale: CGFloat = 1.04
    var pressScale: CGFloat = Press.medium
    var brighten: Double = 0.06

    func makeBody(configuration: Configuration) -> some View {
        SoftButton(configuration: configuration,
                   hoverScale: hoverScale, pressScale: pressScale, brighten: brighten)
    }

    private struct SoftButton: View {
        let configuration: Configuration
        let hoverScale: CGFloat
        let pressScale: CGFloat
        let brighten: Double
        @State private var hovering = false

        var body: some View {
            configuration.label
                .brightness(hovering && !configuration.isPressed ? brighten : 0)
                .scaleEffect(configuration.isPressed ? pressScale : (hovering ? hoverScale : 1))
                .opacity(configuration.isPressed ? 0.9 : 1)
                // Asymmetric, Apple-style: snap down instantly, ease back up.
                .animation(configuration.isPressed ? Motion.pressIn : Motion.pressOut,
                           value: configuration.isPressed)
                .animation(Motion.hover, value: hovering)
                .onHover { hovering = $0 }
                .modifier(LinkCursor())
        }
    }
}

extension ButtonStyle where Self == SoftButtonStyle {
    /// Default app button feel.
    static var soft: SoftButtonStyle { .init() }
    /// Tune the feel per-control (e.g. large cards want a smaller grow).
    static func soft(hover: CGFloat = 1.04, press: CGFloat = Press.medium, brighten: Double = 0.06) -> SoftButtonStyle {
        .init(hoverScale: hover, pressScale: press, brighten: brighten)
    }
}

/// Now Playing transport glyphs, Apple Music-style: no resting background; while a finger is
/// down a soft circle lights up behind the glyph and it dips slightly. On instantly, off gently.
struct TransportPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { TransportPress(configuration: configuration) }

    private struct TransportPress: View {
        let configuration: Configuration
        @Environment(\.palette) private var p
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.86 : 1)
                .background(Circle().fill(p.text.opacity(0.1)).opacity(configuration.isPressed ? 1 : 0))
                .animation(configuration.isPressed ? Motion.pressIn : Motion.pressOut, value: configuration.isPressed)
        }
    }
}

extension ButtonStyle where Self == TransportPressStyle {
    static var transport: TransportPressStyle { .init() }
}

/// List rows, Apple Music-style: a soft fill appears the instant a finger lands and fades out on
/// release. Rows don't shrink — scaling a full-width row reads as the whole list wobbling.
struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { RowPress(configuration: configuration) }

    private struct RowPress: View {
        let configuration: Configuration
        @Environment(\.palette) private var p

        var body: some View {
            configuration.label
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(p.glassFill)
                        .padding(.horizontal, -Space.s2)
                        .opacity(configuration.isPressed ? 1 : 0)
                )
                // On instantly, off gently.
                .animation(configuration.isPressed ? nil : .easeOut(duration: 0.25), value: configuration.isPressed)
        }
    }
}

extension View {
    /// Buttons sitting on *interactive* Liquid Glass already get the system's glass press —
    /// adding our shrink on top makes them press twice. Use the plain style there on iOS.
    @ViewBuilder func pressStyle(onInteractiveGlass: Bool) -> some View {
        #if os(iOS)
        if onInteractiveGlass { self.buttonStyle(.plain) } else { self.buttonStyle(.soft) }
        #else
        self.buttonStyle(.soft)
        #endif
    }
}

/// Shows the pointing-hand cursor over interactive elements (macOS 15+).
/// No-op on iOS (touch has no hover cursor).
struct LinkCursor: ViewModifier {
    func body(content: Content) -> some View {
        #if os(macOS)
        if #available(macOS 15.0, *) { content.pointerStyle(.link) } else { content }
        #else
        content
        #endif
    }
}

// MARK: - Hover modifiers for non-button surfaces

/// Raises a surface toward the cursor with a soft shadow — for cards and covers.
struct HoverLift: ViewModifier {
    var lift: CGFloat = 6
    var scale: CGFloat = 1.03
    var shadow: CGFloat = 22
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .scaleEffect(hovering ? scale : 1)
            .offset(y: hovering ? -lift : 0)
            .shadow(color: .black.opacity(hovering ? 0.38 : 0),
                    radius: hovering ? shadow : 0, y: hovering ? lift * 1.6 : 0)
            .animation(Motion.lift, value: hovering)
            .onHover { hovering = $0 }
    }
}

/// Fades a soft fill in behind a row/chip on hover (used for inactive nav items).
struct HoverHighlight: ViewModifier {
    var cornerRadius: CGFloat = Radius.pill
    var active: Bool = false
    @Environment(\.palette) private var p
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(p.glassFill)
                    .opacity(!active && hovering ? 1 : 0)
            )
            .animation(Motion.hover, value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverLift(lift: CGFloat = 6, scale: CGFloat = 1.03, shadow: CGFloat = 22) -> some View {
        modifier(HoverLift(lift: lift, scale: scale, shadow: shadow))
    }
    func hoverHighlight(cornerRadius: CGFloat = Radius.pill, active: Bool = false) -> some View {
        modifier(HoverHighlight(cornerRadius: cornerRadius, active: active))
    }
}

/// Defers building a view until it's actually shown — for NavigationLink destinations, which
/// SwiftUI otherwise constructs eagerly with the row.
struct LazyView<Content: View>: View {
    let build: () -> Content
    init(@ViewBuilder _ build: @escaping () -> Content) { self.build = build }
    var body: some View { build() }
}

// MARK: - Accessible custom sliders

/// "1:23" / "1:02:05" for spoken and visible playback times.
func clockString(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let s = Int(seconds)
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
                     : String(format: "%d:%02d", s / 60, s % 60)
}

extension View {
    /// A drag-only seek bar as ONE adjustable VoiceOver element: "Playback position, 1:23 of
    /// 4:05"; swipe up/down skips ±10 s. Also widens the touch band to 44 pt without moving pixels.
    func accessibleSeekBar(_ player: PlayerEngine) -> some View {
        self
            .contentShape(Rectangle().inset(by: -14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\(clockString(player.currentTime)) of \(clockString(player.duration))")
            .accessibilityAdjustableAction { direction in
                guard player.duration > 0 else { return }
                let t = player.currentTime + (direction == .increment ? 10 : -10)
                player.seek(fraction: min(1, max(0, t / player.duration)))
            }
    }

    /// A drag-only volume bar as ONE adjustable element ("Volume, 80%"); swipe up/down = ±10%.
    func accessibleVolumeBar(_ player: PlayerEngine) -> some View {
        self
            .contentShape(Rectangle().inset(by: -14))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Volume")
            .accessibilityValue("\(Int((player.volume * 100).rounded())) percent")
            .accessibilityAdjustableAction { direction in
                player.volume = min(1, max(0, player.volume + (direction == .increment ? 0.1 : -0.1)))
            }
    }
}

// MARK: - Icon-only button names

/// Spoken names for the SF Symbols used on icon-only buttons. Without a label VoiceOver reads the
/// symbol's own name ("Down", "People", "quote bubble", "dial medium", "Love"…).
func accessibilityName(forSymbol system: String) -> String? {
    switch system {
    case "chevron.left": return "Back"
    case "chevron.down", "xmark": return "Close"
    case "ellipsis", "ellipsis.circle": return "More"
    case "heart", "heart.fill": return "Like"
    case "arrow.down", "arrow.down.circle": return "Download"
    case "checkmark": return "Downloaded"
    case "person.2", "person.2.fill": return "Credits"
    case "square.and.arrow.up": return "Share"
    case "quote.bubble", "quote.bubble.fill": return "Lyrics"
    case "list.bullet", "list.bullet.indent": return "Up Next"
    case "dial.medium", "dial.medium.fill", "slider.horizontal.3": return "Effects"
    case "info.circle", "info.circle.fill": return "Song info"
    case "airplayaudio": return "AirPlay"
    case "shuffle": return "Shuffle"
    case "repeat", "repeat.1": return "Repeat"
    case "backward.fill": return "Previous"
    case "forward.fill": return "Next"
    case "play.fill": return "Play"
    case "pause.fill": return "Pause"
    case "gearshape": return "Settings"
    case "map": return "Collection map"
    case "plus": return "Add"
    case "sparkles": return "First Listen"
    default: return nil
    }
}

extension View {
    /// Name an icon-only button after its symbol, and report toggle state for hearts.
    /// Unknown symbols keep SwiftUI's default name (an empty label would make VoiceOver silent).
    @ViewBuilder func symbolButtonAccessibility(_ system: String) -> some View {
        if let name = accessibilityName(forSymbol: system) {
            self.accessibilityLabel(name)
                .accessibilityAddTraits(system == "heart.fill" ? .isSelected : [])
        } else {
            self
        }
    }
}
