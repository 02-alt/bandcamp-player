import SwiftUI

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

    /// The release's name, shown big above the version ("Cabin Yukon") on the release notes and
    /// Settings › About. The one place to rename a release (Montana next). `nil` for an unnamed
    /// release, which shows just "Cabin".
    static let releaseName: String? = "Yukon"
    /// "Cabin Yukon" — the app and its release name.
    static var releaseTitle: String { "Cabin" + (releaseName.map { " \($0)" } ?? "") }

    private static let lastSeenKey = "lastSeenWhatsNewVersion"

    struct Feature: Identifiable {
        let id = UUID()
        let symbol: String
        let title: String
        let detail: String
    }

    /// The highlights of the latest update. Keep it short — a few rows, a sentence or two each.
    /// The sheet scrolls if they don't fit, but Apple's What's New sheets never need to.
    static let items: [Feature] = [
        Feature(symbol: "sparkles",
                title: "A fresh new look",
                detail: "Cabin on iPhone now matches the Mac: a true white mode, one clean page layout, three tabs plus Search, and Profile and Friends together in one sheet."),
        Feature(symbol: "square.stack.fill",
                title: "Your library is a crate",
                detail: "Flip through your records in Stack or Ring style, with titles that follow your finger. Pull down to sync with Bandcamp."),
        Feature(symbol: "magnifyingglass",
                title: "Search your whole shelf",
                detail: "Search opens on a grid of every album you own."),
        Feature(symbol: "slider.horizontal.3",
                title: "The swipe player is back",
                detail: "Tap the icon at the corner of the cover for Slowed + Reverb, Tube Warmth, Old Radio, Through a Wall and Vinyl Crackle. Fine-tune speed, pitch, reverb, room and crackle, or tap Bypass to hear the original."),
        Feature(symbol: "rectangle.stack.fill",
                title: "Better album pages",
                detail: "A cleaner album page with song lengths. We also removed a few features to keep Cabin simple."),
        Feature(symbol: "arrow.up.left.and.arrow.down.right",
                title: "Covers that open up",
                detail: "Tap a cover and it grows into the album page. Swipe right to put it back."),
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

/// The sheet itself, laid out like the Mac's (and Apple's own) What's New sheets: a centred title,
/// rows of a tinted symbol beside a short title and detail, and a single Continue button.
/// On iPhone the rows scroll when they don't fit (long notes, large Dynamic Type, landscape) while
/// Continue stays pinned above the home indicator. No close button — Continue is the way on, and a
/// swipe down dismisses too, like any sheet.
struct WhatsNewView: View {
    @Environment(\.palette) private var p
    let onClose: () -> Void

    /// The Mac's 28 pt symbol in a 44 pt column, scaled with the body text so rows stay balanced
    /// at every Dynamic Type size.
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 28
    @ScaledMetric(relativeTo: .body) private var symbolColumn: CGFloat = 44

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                VStack(spacing: Space.s1) {
                    Text("What\u{2019}s New").font(.uiTitle3.weight(.semibold)).foregroundStyle(p.muted)
                    // The release, big, before the version number.
                    Text(WhatsNew.releaseTitle)
                        .font(.system(size: 44, weight: .bold)).kerning(-0.8)
                        .foregroundStyle(p.text)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    if let v = WhatsNew.version {
                        Text("Version \(v)").font(.uiSubheadline).foregroundStyle(p.muted2)
                    }
                }
                .padding(.bottom, Space.s7)

                VStack(alignment: .leading, spacing: Space.s5) {
                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: Space.s4) {
                            Image(systemName: item.symbol)
                                .font(.system(size: symbolSize, weight: .regular))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(p.accent)
                                .frame(width: symbolColumn, alignment: .center)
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
            }
            .frame(maxWidth: 500)   // the Mac sheet's width: a comfortable measure in landscape / iPad
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Space.s6)
            .padding(.top, Space.s7)
            .padding(.bottom, Space.s5)
        }
        .scrollBounceBehavior(.basedOnSize)   // only scrolls when the rows don't fit
        .scrollIndicators(.hidden)
        .safeAreaBar(edge: .bottom) {
            Button(action: onClose) {
                Text("Continue").font(.uiBody.weight(.semibold))
                    .frame(maxWidth: 500)
            }
            .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.horizontal, Space.s6)
            .padding(.top, Space.s3)
            .padding(.bottom, Space.s4)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .presentationBackground(p.page)
    }
}
