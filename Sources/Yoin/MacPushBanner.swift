#if os(iOS)
import SwiftUI

/// "Receiving from Mac…": a glass banner under the Dynamic Island while albums the Mac sent come
/// in, with a Stop button. Applied once, at the root. When the batch is in it goes, and
/// "Received" blooms from the same spot.
struct MacPushBanner: ViewModifier {
    var p: Palette
    @ObservedObject private var push = MacPush.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmStop = false

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let r = push.receiving {
                    ReceivingFromMacBanner(r: r, p: p) { confirmStop = true }
                        .padding(.horizontal, Space.s4)
                        .padding(.top, Space.s1)
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .confirmationDialog("Stop receiving from your Mac?", isPresented: $confirmStop,
                                            titleVisibility: .visible) {
                            Button("Stop Receiving", role: .destructive) { push.stop() }
                            Button("Keep Receiving", role: .cancel) {}
                        } message: {
                            Text("Albums that already arrived stay in your Library.")
                        }
                }
            }
            .animation(reduceMotion ? .easeInOut(duration: 0.2) : .smooth(duration: 0.35), value: push.receiving?.offerID)
    }
}

struct ReceivingFromMacBanner: View {
    let r: MacPush.Receiving
    let p: Palette
    var stop: () -> Void

    var body: some View {
        HStack(spacing: Space.s3) {
            Image(systemName: MacSymbol.name(for: r.macName))
                .font(.title2)
                .foregroundStyle(p.text)
                .frame(width: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text("Receiving from Mac…")
                    .font(.uiBody.weight(.semibold))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                ProgressView(value: r.fraction)
                    .tint(p.text)
                    .accessibilityHidden(true)
                Text(detail)
                    .font(.uiSubheadline)
                    .foregroundStyle(p.muted)
                    .monospacedDigit()
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            Button(action: stop) {
                Image(systemName: "xmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(p.text)
                    .frame(width: 44, height: 44)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .disabled(r.stopping)
            .accessibilityLabel("Stop Receiving")
        }
        .padding(.leading, Space.s4)
        .padding(.trailing, Space.s2)
        .padding(.vertical, Space.s3)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Receiving from \(r.macName)")
        .accessibilityValue(detail)
    }

    private var detail: String {
        if r.stopping { return "Stopping…" }
        guard r.albumCount > 0 else { return r.macName }
        let bytes = "\(MacLibraryView.size(r.received)) of \(MacLibraryView.size(r.total))"
        return r.albumCount == 1 ? bytes : "Album \(r.position) of \(r.albumCount) · \(bytes)"
    }
}
#endif
