import SwiftUI
import CabinCore

/// "What's New" release notes. Shown once on the first launch after an update, and always
/// re-openable from Settings ▸ About. Modelled on the emulator app's card.
///
/// How the once-per-build behaviour works: `UserDefaults` remembers the last version whose
/// notes were seen (`lastSeenWhatsNewVersion`). On launch, if that differs from the running
/// version, the card is shown and the marker advances — so it appears exactly once per build,
/// and any version bump re-triggers it. A genuine fresh install (no marker yet) records the
/// version silently: a brand-new player hasn't "updated" to anything.
///
/// To ship notes for a release: bump the version in `package.sh` as usual, then rewrite
/// `items` to describe what changed. Nothing else to wire.
enum WhatsNew {
    /// The build these notes describe — the running app version, so a version bump alone
    /// re-shows them. `nil` on an unbundled dev build (no `CFBundleShortVersionString`),
    /// where the card stays dormant.
    static var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }

    private static let lastSeenKey = "lastSeenWhatsNewVersion"

    struct Feature: Identifiable {
        let id = UUID()
        let symbol: String
        let title: String
        let detail: String
    }

    /// The release's name — the ONE place to change it (Yukon → Montana…). Shown big as
    /// "Cabin Yukon" above the version in the release notes, and in Settings › About. nil for none.
    static let releaseName: String? = "Yukon"
    /// "Cabin Yukon", or just "Cabin" when the release has no name.
    static var productTitle: String { "Cabin" + (releaseName.map { " \($0)" } ?? "") }
    /// A quiet line under "Cabin Yukon" naming this particular update (release notes + About).
    /// nil for none.
    static let releaseSubtitle: String? = "New Year update"
    /// A short note from me above the list of changes: an optional lead, then one paragraph.
    /// nil for none. Keep it, the subtitle and `items` in step with release-notes/ (the GitHub release
    /// notes and the Sparkle appcast item, passed to mac-publish.sh).
    static let note: (lead: String?, body: String)? = (
        lead: "Happy 2027",
        body: "Thank you for listening with Cabin. I hope 2027 will be a great year for you, and for Cabin: a lot is coming."
    )

    /// The highlights of the latest update. Keep it short — three or four rows, each detail a
    /// sentence that fits on two lines (Apple's What's New sheets never run longer).
    static let items: [Feature] = [
        Feature(symbol: "slider.vertical.3",
                title: "A Real Equalizer",
                detail: "In Effects or the right-click menu: pick a preset, or hold a band to hear just that part."),
        Feature(symbol: "square.stack.3d.up",
                title: "Sets Look Like Record Piles",
                detail: "Sets show their records\u{2019} spines under a sky, and Edit Cover takes a photo you drop in."),
        Feature(symbol: "arrow.uturn.backward",
                title: "Back Takes You Back",
                detail: "Open a page from Now Playing, search or Up Next, and Back returns you right where you were."),
        Feature(symbol: "sparkles",
                title: "A Cleaner Look",
                detail: "No big page titles, a quiet grey C in the player, and grey instead of blue in alerts."),
        Feature(symbol: "moon",
                title: "Dark, for Now",
                detail: "Cabin stays dark while its light mode is redesigned, and Art mode has been retired."),
    ]

    /// True when these notes haven't been seen on this build yet — and advances the marker so
    /// the next call returns false. A fresh install records the version silently (returns false).
    static func shouldAutoShow() -> Bool {
        guard let version else { return false }   // dev build — nothing to show
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: lastSeenKey)
        defaults.set(version, forKey: lastSeenKey)   // advance the marker either way
        // nil marker = fresh install (skip); same version = already seen; empty notes = nothing.
        guard let last, last != version, !items.isEmpty else { return false }
        return true
    }
}

/// The sheet itself, laid out like Apple's own What's New sheets: a centred title, rows of a
/// tinted symbol beside a short title and one-sentence detail, and a single Continue button.
/// No close button — Continue is the only way on, and Esc / Return both dismiss.
struct WhatsNewView: View {
    @Environment(\.palette) private var p
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // "What's New" as a quiet eyebrow, the release's name big ("Cabin Yukon"), then the version.
            VStack(spacing: Space.s1) {
                Text("What\u{2019}s New")
                    .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted)
                Text(WhatsNew.productTitle)
                    .font(.system(size: 44, weight: .heavy)).kerning(-1)
                    .foregroundStyle(p.text)
                    .multilineTextAlignment(.center)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                if let sub = WhatsNew.releaseSubtitle {
                    Text(sub).font(.uiTitle3).foregroundStyle(.secondary)
                }
                if let v = WhatsNew.version {
                    Text("Version \(v)").font(.uiSubheadline).foregroundStyle(p.muted2)
                }
            }
            .accessibilityElement(children: .combine)
            .padding(.bottom, WhatsNew.note == nil ? Space.s7 : Space.s5)

            // The note: a quiet paragraph between the title and the list.
            if let note = WhatsNew.note {
                VStack(spacing: Space.s1) {
                    if let lead = note.lead {
                        Text(lead).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
                    }
                    Text(note.body).font(.uiBody).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
                .accessibilityElement(children: .combine)
                .padding(.bottom, Space.s7)
            }

            VStack(alignment: .leading, spacing: Space.s5) {
                ForEach(WhatsNew.items) { item in
                    HStack(alignment: .top, spacing: Space.s4) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 28, weight: .regular))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(p.accent)
                            .frame(width: 44, alignment: .center)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.uiBody.weight(.semibold))
                                .foregroundStyle(p.text)
                            Text(item.detail).font(.uiBody)
                                .foregroundStyle(p.muted)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.bottom, Space.s7)

            Button(action: onClose) {
                Text("Continue").font(.uiBody.weight(.semibold))
                    .frame(width: 220)
            }
            .modifier(GlassButton(prominent: true)).controlSize(.large)
            .keyboardShortcut(.defaultAction)
            // Esc closes too (no visible close button, as in Apple's sheets).
            .background { Button("", action: onClose).keyboardShortcut(.cancelAction).hidden() }
        }
        .padding(.horizontal, Space.s7 + Space.s2)
        .padding(.top, Space.s7 + Space.s2)
        .padding(.bottom, Space.s6)
        .frame(width: 500)
        // The sheet supplies its own rounded shape and edge; just tint it with the app's page colour
        // (a second rounded card inside the sheet doubled the border).
        .presentationBackground(p.page)
    }
}
