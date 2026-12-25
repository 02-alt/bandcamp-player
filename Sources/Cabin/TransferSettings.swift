import ServiceManagement
import SwiftUI
import CabinCore

/// The pair-code sheet (Settings › iPhone › Pair with Code…): six digits for the iPhone to type.
/// The pairing listener is up only while this is open.
struct TransferPairSheet: View {
    @ObservedObject var host: TransferHost
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var token: Int?

    var body: some View {
        VStack(spacing: Space.s5) {
            header
            content
                .frame(maxWidth: .infinity)
                .frame(minHeight: 132)
            HStack {
                Spacer()
                if case .paired = host.pairing {
                    Button("Done") { dismiss() }
                        .modifier(GlassButton(prominent: true)).controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .modifier(GlassButton()).controlSize(.large)
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(Space.s6)
        .frame(width: 440)
        .background(p.page)
        .tint(p.text)
        .onAppear { if token == nil { token = host.beginPairingSheet() } }
        .onDisappear { host.cancelPairing(token) }
        .onReceive(NotificationCenter.default.publisher(for: .cabinQADismissSheet)) { _ in dismiss() }
    }

    private var header: some View {
        VStack(spacing: Space.s2) {
            Image(systemName: isPaired ? "checkmark.circle" : "iphone")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(p.text)
                .contentTransition(.symbolEffect(.replace))
            Text(isPaired ? "iPhone Paired" : "Pair an iPhone")
                .font(.uiTitle3.weight(.semibold)).foregroundStyle(p.text)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var isPaired: Bool { if case .paired = host.pairing { true } else { false } }

    @ViewBuilder private var content: some View {
        switch host.pairing {
        case .waiting(let code):
            VStack(spacing: Space.s4) {
                Text("In Cabin on your iPhone, choose this Mac, then enter this code.")
                    .font(.uiBody).foregroundStyle(p.muted).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                CodeDigits(code: code)
                HStack(spacing: Space.s2) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for your iPhone…").font(.uiSubheadline).foregroundStyle(p.muted2)
                }
            }
        case .paired(let device):
            VStack(spacing: Space.s2) {
                Text(device.name).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                Text("It can now browse this Mac's library and download albums over Wi-Fi.")
                    .font(.uiSubheadline).foregroundStyle(p.muted2).multilineTextAlignment(.center)
            }
        case .failed(let why):
            VStack(spacing: Space.s3) {
                Text("Couldn't start pairing").font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                Text(why).font(.uiSubheadline).foregroundStyle(p.muted2).multilineTextAlignment(.center)
                Button("Try Again") { host.startPairing() }.modifier(GlassButton()).controlSize(.regular)
            }
        case .idle:
            ProgressView().controlSize(.small)
        }
    }
}

/// "123 456" as two groups of glass keys, read out digit by digit.
private struct CodeDigits: View {
    let code: String
    @Environment(\.palette) private var p

    var body: some View {
        let digits = Array(code)
        HStack(spacing: Space.s4) {
            group(digits.prefix(3))
            group(digits.suffix(3))
        }
        .accessibilityElement()
        .accessibilityLabel("Pairing code")
        .accessibilityValue(digits.map(String.init).joined(separator: " "))
        .textSelection(.disabled)
    }

    private func group(_ ds: ArraySlice<Character>) -> some View {
        HStack(spacing: Space.s2) {
            ForEach(Array(ds.enumerated()), id: \.offset) { _, d in key(String(d)) }
        }
    }

    @ViewBuilder private func key(_ d: String) -> some View {
        let label = Text(d)
            .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
            .foregroundStyle(p.text)
            .frame(width: 44, height: 56)
        if #available(macOS 26.0, *) {
            label.glassEffect(.regular, in: .rect(cornerRadius: 12))
        } else {
            label.background(RoundedRectangle(cornerRadius: 12).fill(p.text.opacity(0.08)))
        }
    }
}

/// Open at login, through the system's login items (`SMAppService.mainApp`).
enum LoginItem {
    static var status: SMAppService.Status { SMAppService.mainApp.status }
    static var isEnabled: Bool { status == .enabled }
    static var needsApproval: Bool { status == .requiresApproval }

    static func set(_ on: Bool) throws {
        if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    }

    static func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
