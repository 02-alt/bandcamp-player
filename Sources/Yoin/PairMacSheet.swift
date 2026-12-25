#if os(iOS)
import CabinCore
import SwiftUI

/// Pairing with a Mac that isn't on this Apple Account: the Mac shows six digits, you type them
/// here. Six boxes over one number-pad field (the system's one-time-code field, so a code from
/// another device's clipboard can be pasted), pairing as soon as the sixth digit lands.
struct PairMacSheet: View {
    let mac: NearbyMac
    @ObservedObject var transfer = MacTransfer.shared
    @Environment(\.palette) private var p
    @Environment(\.dismiss) private var dismiss
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: Space.s5) {
                VStack(spacing: Space.s2) {
                    Image(systemName: "lock.laptopcomputer")
                        .scaledFont(40, weight: .regular)
                        .foregroundStyle(p.text)
                        .padding(.bottom, Space.s1)
                    Text("Enter the Code on Your Mac")
                        .font(.uiTitle2.weight(.semibold)).foregroundStyle(p.text)
                        .multilineTextAlignment(.center)
                    Text("On \(mac.name), open Cabin Settings › iPhone and choose Pair iPhone.")
                        .font(.uiSubheadline).foregroundStyle(p.muted)
                        .multilineTextAlignment(.center)
                }
                codeBoxes
                Group {
                    if working {
                        HStack(spacing: Space.s2) {
                            ProgressView().controlSize(.small).tint(p.muted)
                            Text("Pairing…")
                        }
                    } else if let error {
                        Text(error)
                    } else {
                        Text("You only do this once. Macs on your Apple Account don’t need a code.")
                    }
                }
                .font(.uiSubheadline).foregroundStyle(p.muted)
                .multilineTextAlignment(.center)
                .frame(minHeight: 40, alignment: .top)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.2), value: error)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.s5)
            .padding(.top, Space.s4)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Pair") { submit() }
                        .disabled(PairingCode.normalize(code) == nil || working)
                }
            }
        }
        .tint(p.text)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onAppear { focused = true }
        .onChange(of: transfer.session) { _, s in if s == .connected { dismiss() } }
    }

    /// Six boxes showing the digits typed so far; the real field sits invisibly on top.
    private var codeBoxes: some View {
        let digits = Array(code)
        return HStack(spacing: Space.s2) {
            ForEach(0..<PairingCode.length, id: \.self) { i in
                let filled = i < digits.count
                let current = i == digits.count && focused && !working
                Text(filled ? String(digits[i]) : " ")
                    .font(.system(.title, design: .rounded).weight(.semibold).monospacedDigit())
                    .foregroundStyle(p.text)
                    .frame(maxWidth: 52, minHeight: 60)
                    .frame(maxWidth: .infinity)
                    .background(p.text.opacity(0.07), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                            .stroke(p.text.opacity(current ? 0.7 : (error != nil ? 0.35 : 0)), lineWidth: 1.5)
                    }
                if i == 2 { Text("–").font(.uiTitle2).foregroundStyle(p.muted2) }
            }
        }
        .overlay {
            TextField("", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .disabled(working)
                .onChange(of: code) { _, new in
                    let digits = String(new.filter(\.isNumber).prefix(PairingCode.length))
                    if digits != new { code = digits; return }
                    if !digits.isEmpty { error = nil }
                    if digits.count == PairingCode.length { submit() }
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pairing code")
        .accessibilityValue(code.isEmpty ? "Empty" : code.map(String.init).joined(separator: " "))
    }

    private func submit() {
        guard !working, PairingCode.normalize(code) != nil else { return }
        working = true
        error = nil
        Task {
            do {
                try await transfer.pair(code: code)
                Haptics.success()
                dismiss()
            } catch {
                self.error = error.localizedDescription
                code = ""
                focused = true
            }
            working = false
        }
    }
}
#endif
