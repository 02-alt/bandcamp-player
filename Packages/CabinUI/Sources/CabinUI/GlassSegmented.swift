import SwiftUI

/// Cabin's segmented switch: a Liquid Glass bar with a glass selection pill that slides between
/// the options (the Mac's `GlassSegmented`, shared here for iOS). Cabin never uses the stock
/// `Picker(.segmented)`. Monochrome: the pill is glass in dark, a raised white key in light.
///
/// No segment selected is allowed: pass optional values (`options: [Int?]`, `selection: Binding<Int?>`)
/// and set the selection to `nil` (e.g. a speed between presets) — no pill shows then.
/// `fill` stretches the segments across the row (sheets, Settings rows); otherwise it hugs its labels.
public struct GlassSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var fill: Bool
    var isEnabled: (Value) -> Bool

    @Environment(\.palette) private var p
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var enabled
    @Namespace private var ns

    public init(options: [Value], selection: Binding<Value>, fill: Bool = false,
                isEnabled: @escaping (Value) -> Bool = { _ in true },
                label: @escaping (Value) -> String) {
        self.options = options
        self._selection = selection
        self.fill = fill
        self.isEnabled = isEnabled
        self.label = label
    }

    #if os(iOS)
    private let segmentHeight: CGFloat = 34
    private let font = Font.subheadline.weight(.semibold)
    #else
    private let segmentHeight: CGFloat = 28
    private let font = Font.uiBody.weight(.semibold)
    #endif

    public var body: some View {
        container {
            HStack(spacing: 2) {
                ForEach(options, id: \.self) { segment($0) }
            }
            .padding(3)
            .modifier(Bar(fill: p.glassFill, edge: p.edgeSoft, reduceTransparency: reduceTransparency))
        }
        .fixedSize(horizontal: !fill, vertical: true)
        .opacity(enabled ? 1 : 0.45)
        .sensoryFeedback(.selection, trigger: selection)
        .accessibilityElement(children: .contain)
    }

    private func segment(_ value: Value) -> some View {
        let on = value == selection
        return Button {
            withAnimation(.smooth(duration: 0.3)) { selection = value }
        } label: {
            Text(label(value))
                .font(font)
                .lineLimit(1).minimumScaleFactor(0.75)
                .foregroundStyle(on ? p.text : p.muted)
                .padding(.horizontal, fill ? 8 : 14)
                .frame(maxWidth: fill ? .infinity : nil)
                .frame(height: segmentHeight)
                .background { if on { pill.matchedGeometryEffect(id: "pill", in: ns) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled(value))
        .opacity(isEnabled(value) ? 1 : 0.4)
        .accessibilityAddTraits(on ? [.isSelected] : [])
    }

    /// The track: real Liquid Glass on iOS 26 / macOS 26, an opaque fill with Reduce Transparency.
    /// Applied to the row itself (not a background view) so the labels and the pill draw on top of
    /// the glass inside the container — as a `.background`, the container drew the glass over them.
    private struct Bar: ViewModifier {
        let fill: Color, edge: Color, reduceTransparency: Bool
        func body(content: Content) -> some View {
            if reduceTransparency {
                content.background(Capsule().fill(fill).overlay(Capsule().strokeBorder(edge, lineWidth: 1)))
            } else if #available(iOS 26.0, macOS 26.0, *) {
                content.glassEffect(.regular, in: Capsule())
            } else {
                content.background(Capsule().fill(fill).background(.ultraThinMaterial, in: Capsule()))
            }
        }
    }

    /// The selection: interactive glass that lenses with the bar in dark, a white key in light.
    @ViewBuilder private var pill: some View {
        if p.scheme == .light { LightPill() } else if reduceTransparency {
            Capsule().fill(p.text.opacity(0.18))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            Color.clear.glassEffect(.regular.interactive(), in: Capsule())
                .overlay(Capsule().strokeBorder(p.edge, lineWidth: 1))
        } else {
            Capsule().fill(p.glassFill).background(.ultraThinMaterial, in: Capsule())
        }
    }

    @ViewBuilder private func container<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) { content() }
        } else {
            content()
        }
    }
}
