import SwiftUI

/// "What's New" release notes. Shown once on the first launch after an update, and always
/// re-openable from Settings ▸ About. Modelled on the emulator app's card.
///
/// How the once-per-build behaviour works: `UserDefaults` remembers the last version + build whose
/// notes were seen (`lastSeenWhatsNewVersion`, e.g. "1.12.26 (11)"). On launch, if that differs
/// from the running one, the card is shown and the marker advances — so it appears exactly once per
/// build, and a version or build-number bump re-triggers it (a fix update keeps the version and
/// bumps only the build). A genuine fresh install (no marker yet) records it silently: a brand-new
/// player hasn't "updated" to anything.
///
/// To ship notes for a release: bump the build number (and the version for a new release), then
/// rewrite `items` to describe what changed. Nothing else to wire.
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
    /// A quiet line under "Cabin Yukon" naming this particular update (release notes + About).
    /// nil for none.
    static let releaseSubtitle: String? = "New Year update"

    private static let lastSeenKey = "lastSeenWhatsNewVersion"

    /// True when this launch is the first on a new build for someone who already had Cabin (not a
    /// fresh install). Set by `shouldAutoShow()`, so read it after that runs.
    @MainActor private(set) static var launchedAfterUpdate = false

    /// What the seen-marker records: version and build, so a build-only update shows its notes.
    private static var marker: String? {
        guard let version else { return nil }
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    struct Feature: Identifiable {
        let id = UUID()
        let symbol: String
        let title: String
        let detail: String
    }

    /// The highlights of the latest update. Keep it short — a few rows, a sentence or two each.
    /// The sheet scrolls if they don't fit, but Apple's What's New sheets never need to.
    static let items: [Feature] = [
        Feature(symbol: "slider.vertical.3",
                title: "A real Equalizer",
                detail: "Effects \u{203A} Equalizer shows your sound as a curve. Pick a preset by genre or a classic sound, hold a point to hear just that part, and keep a curve for one album."),
        Feature(symbol: "rectangle.stack.fill",
                title: "New Set cards",
                detail: "Your Sets look like a pile of record spines under a sky. Change the background with Edit Cover."),
        Feature(symbol: "heart.text.square",
                title: "Square covers, full wishlist pages",
                detail: "Covers are always square, and albums in your Wishlist open into a full page with the same tracklist as your own."),
        Feature(symbol: "speedometer",
                title: "Smoother all round",
                detail: "Now Playing, lyrics and effects run lighter, and covers are kept on your iPhone so they load once."),
        Feature(symbol: "textformat.size",
                title: "Text that fits you",
                detail: "Text follows your iPhone\u{2019}s text size, Settings look like iOS again, and Cabin stays dark for now."),
        Feature(symbol: "sparkles",
                title: "Little touches",
                detail: "The player shows its cover right away, Wishlist albums open out of their cover, and tabs fade as you switch."),
    ]

    /// True when these notes haven't been seen on this build yet — and advances the marker so
    /// the next call returns false. A fresh install records the version silently (returns false).
    @MainActor static func shouldAutoShow() -> Bool {
        guard let marker else { return false }   // dev build — nothing to show
        let defaults = UserDefaults.standard
        let last = defaults.string(forKey: lastSeenKey)
        defaults.set(marker, forKey: lastSeenKey)   // advance the marker either way
        launchedAfterUpdate = last != nil && last != marker
        // nil marker = fresh install (skip); same build = already seen; empty notes = nothing.
        // (Build 10 stored the bare version, "1.12.26", so it differs and build 11 shows once.)
        guard let last, last != marker, !items.isEmpty else { return false }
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
                        .scaledFont(44, weight: .bold).kerning(-0.8)
                        .foregroundStyle(p.text)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                    if let sub = WhatsNew.releaseSubtitle {
                        Text(sub).font(.uiTitle3).foregroundStyle(.secondary)
                    }
                    if let v = WhatsNew.version {
                        Text("Version \(v)").font(.uiSubheadline).foregroundStyle(p.muted2)
                    }
                }
                .padding(.bottom, Space.s7)

                VStack(alignment: .leading, spacing: Space.s5) {
                    ForEach(WhatsNew.items) { item in
                        HStack(alignment: .top, spacing: Space.s4) {
                            Image(systemName: item.symbol)
                                .scaledFont(symbolSize, weight: .regular)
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


// MARK: - New Year welcome

/// A one-time "Happy 2027" note for people who updated to the New Year build. Shown once, on the
/// first launch after updating, before the release notes; never on a fresh install (a new player
/// gets onboarding, not a thank-you for listening). Delete this block for the next release.
enum NewYearWelcome {
    static let title = "Happy 2027"
    static let message = "Thank you for listening with Cabin. I hope 2027 is a great year for you, and for Cabin: a lot is coming."

    /// Records the version + build it was first shown on, so it shows once and never again.
    private static let seenKey = "newYearWelcomeSeenVersion"

    /// True on the first launch of this build after an update — and marks it seen either way, so
    /// a fresh install never gets it later either. Call after `WhatsNew.shouldAutoShow()`.
    @MainActor static func shouldAutoShow() -> Bool {
        guard let version = WhatsNew.version else { return false }   // dev build
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: seenKey) == nil else { return false }
        defaults.set(build.map { "\(version) (\($0))" } ?? version, forKey: seenKey)
        return WhatsNew.launchedAfterUpdate
    }
}

/// A medium-detent sheet on the system's Liquid Glass: title, a short note, one Continue button.
/// No custom motion — the system sheet animation already follows Reduce Motion.
struct NewYearWelcomeView: View {
    @Environment(\.palette) private var p
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: Space.s3) {
            Spacer(minLength: 0)
            Text(NewYearWelcome.title)
                .font(.uiLargeTitle.weight(.bold))
                .foregroundStyle(p.text)
                .accessibilityAddTraits(.isHeader)
            Text(NewYearWelcome.message)
                .font(.uiBody).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            Spacer(minLength: Space.s5)
            Button(action: onClose) {
                Text("Continue").font(.uiBody.weight(.semibold))
                    .frame(maxWidth: 420)
            }
            .buttonStyle(.glassProminent).tint(p.accent).foregroundStyle(p.accentInk)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, Space.s6)
        .padding(.top, Space.s6)
        .padding(.bottom, Space.s4)
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
