import SwiftUI
import AppKit
import CabinCore

/// The year-end "recap" screen: a phyllotaxis spiral of the covers you played most,
/// with headline stats — exportable to a PNG poster you can share.
struct RecapView: View {
    /// Re-render on live window resizes (this view reads the raw size) — see AppState.window.
    @EnvironmentObject private var windowMetrics: WindowMetrics
    @EnvironmentObject var state: AppState
    @EnvironmentObject var player: PlayerEngine
    @Environment(\.palette) private var p

    @State private var savedPlaylist = false
    /// The Send button is building the link (an iCloud save can take a moment).
    @State private var sending = false
    @StateObject private var sendAnchor = NSViewAnchor()
    @State private var loadingMix = false
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Built once on appear (and when the library / selected year changes), not on every `body`
    /// pass — the builder re-scans the whole library + play history.
    @State private var recap: Recap?
    /// Years that have listening history, newest first — for the per-year picker.
    @State private var years: [Int] = []
    @State private var selectedYear = Calendar.current.component(.year, from: Date())
    /// nil = the whole year; 1…12 = that month of `selectedYear`.
    @State private var selectedMonth: Int?
    /// Every month with listening, oldest first — what the ‹ › navigator steps through.
    @State private var allMonths: [YearMonth] = []
    /// The page has scrolled — shows the blur band under the floating top bar.
    @State private var scrolled = false
    /// Frame of the period title, for anchoring its pop-up menu.
    @State private var titleFrame: CGRect = .zero
    /// The month before `selectedMonth` — for "compared with last month". nil for years.
    @State private var previous: Recap?
    /// Set when the selected month is still in progress: compare only its first N days.
    @State private var comparedDays: Int?
    /// The album whose "how you listened" card is open, if any.
    @State private var insight: AlbumInsight?
    /// Most played: false = everything you played, true = only albums bought on Bandcamp.
    @State private var boughtOnly = false
    /// Spiral arrival: 0 = covers arranged as the year's digits, 1 = settled into the spiral.
    @State private var introProgress: CGFloat = 0
    /// User-applied sphere rotation (committed) plus the in-flight drag, in radians.
    @State private var yaw: Double = 0
    @State private var pitch: Double = 0
    @GestureState private var sphereDrag: CGSize = .zero
    /// Cached digit-shape sample points (normalised 0…1) keyed by "year|count".
    @State private var glyphCache: [String: [CGPoint]] = [:]

    /// Replay the arrival animation (covers form the year, then flow into the spiral).
    private func playIntro() {
        // Reduce Motion: no fly-in — the globe is simply there.
        guard !reduceMotion else { introProgress = 1; return }
        introProgress = 0
        withAnimation(.spring(response: 1.2, dampingFraction: 0.86).delay(0.45)) { introProgress = 1 }
    }

    /// Points tracing the year's digits, normalised to 0…1 (x right, y down). Rasterises the
    /// number once and samples its filled pixels, then caches per (year, cover-count).
    private func glyphPoints(_ text: String, count: Int) -> [CGPoint] {
        let key = "\(text)|\(count)"
        if let c = glyphCache[key] { return c }
        let W = 240, H = 88
        let cs = CGColorSpaceCreateDeviceGray()
        guard count > 0, let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
                                             bytesPerRow: W, space: cs,
                                             bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
        ctx.setFillColor(gray: 0, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 74, weight: .heavy), .foregroundColor: NSColor.white])
        let line = CTLineCreateWithAttributedString(attr)
        let b = CTLineGetBoundsWithOptions(line, [])
        ctx.textPosition = CGPoint(x: (CGFloat(W) - b.width) / 2 - b.minX,
                                   y: (CGFloat(H) - b.height) / 2 - b.minY)
        CTLineDraw(line, ctx)
        guard let data = ctx.data else { return [] }
        let ptr = data.bindMemory(to: UInt8.self, capacity: W * H)
        var pts: [CGPoint] = []
        for y in stride(from: 0, to: H, by: 2) {
            for x in stride(from: 0, to: W, by: 2) where ptr[y * W + x] > 128 {
                pts.append(CGPoint(x: CGFloat(x) / CGFloat(W), y: 1 - CGFloat(y) / CGFloat(H)))
            }
        }
        guard !pts.isEmpty else { return [] }
        pts.shuffle()
        let out = (0..<count).map { pts[$0 % pts.count] }
        glyphCache[key] = out
        return out
    }

    var body: some View {
        ZStack {
            p.page.ignoresSafeArea()

            if let recap {
                if recap.isEmpty {
                    empty
                } else {
                    interactive(recap)
                }
                topBar(recap: recap)
            }
        }
        .onAppear {
            if years.isEmpty { years = RecapBuilder.years() }
            if allMonths.isEmpty { allMonths = RecapBuilder.allMonths() }
            if !years.isEmpty, !years.contains(selectedYear) { selectedYear = years.first! }
            // Screenshot/QA hook: CABIN_RECAP=month opens on the latest month.
            if state.recapFocusMonth == nil, ProcessInfo.processInfo.environment["CABIN_RECAP"] == "month",
               let last = RecapBuilder.allMonths().last {
                state.recapFocusMonth = ReceiptMonth(year: last.year, month: last.month)
            }
            if let focus = state.recapFocusMonth {
                state.recapFocusMonth = nil
                selectedYear = focus.year; selectedMonth = focus.month
                rebuild()
            } else if recap == nil {
                rebuild()
            }
            playIntro()
        }
        .onChange(of: state.albums.count) { rebuild() }
        .onChange(of: state.recapFocusMonth) { _, focus in
            guard let focus else { return }
            state.recapFocusMonth = nil
            selectedYear = focus.year; selectedMonth = focus.month
        }
        // One key for the whole period, so stepping across a year boundary (Jan → Dec) rebuilds once.
        .onChange(of: selectedYear * 100 + (selectedMonth ?? 0)) { periodChanged() }
        .sheet(item: $insight) { ins in
            AlbumInsightCard(insight: ins, palette: p,
                             onOpen: { openAlbum(ins.albumID) },
                             onClose: { insight = nil })
        }
    }

    /// Rebuild the recap (and, for a month, the month before it) for the selected period.
    private func rebuild() {
        recap = RecapBuilder.build(year: selectedYear, month: selectedMonth, albums: state.albums)
        if let m = selectedMonth {
            let (py, pm) = m == 1 ? (selectedYear - 1, 12) : (selectedYear, m - 1)
            // A month still in progress is compared with the SAME days of last month (Oct 1–5
            // vs Sep 1–5), not all of it — otherwise every new month looks like a slump.
            var history = HistoryStore.load()
            let cal = Calendar.current
            let now = Date()
            if cal.component(.year, from: now) == selectedYear, cal.component(.month, from: now) == m {
                let today = cal.component(.day, from: now)
                comparedDays = today
                history = history.filter { cal.component(.day, from: $0.date) <= today }
            } else {
                comparedDays = nil
            }
            previous = RecapBuilder.build(year: py, month: pm, albums: state.albums, history: history)
        } else {
            previous = nil
        }
    }

    private func periodChanged() {
        hovered = nil
        savedPlaylist = false
        // Stepping months is a frequent action — swap the covers, don't restage the 1.6 s arrival
        // (that plays once, on entry).
        withAnimation(.easeOut(duration: 0.2)) { rebuild() }
    }

    /// Open the "how you listened" card for a tapped cover/row.
    private func openInsight(_ item: RecapItem) {
        insight = RecapBuilder.insight(for: item, year: selectedYear, month: selectedMonth)
    }

    /// Leave the recap and show the album's detail page (the recap is a full screen, so we must
    /// switch `screen` too — setting `openedAlbumID` alone wouldn't navigate).
    private func openAlbum(_ id: UUID?) {
        insight = nil
        guard let id else { return }
        state.openedAlbumID = id
        state.screen = .crate
    }

    // MARK: Interactive, on-screen recap (the poster stays for PNG export)

    /// Short window: shrink the fixed header + top padding so the greedy spiral below keeps a
    /// usable size instead of collapsing (its side is min(width, height) of the leftover area).
    private var compactRecap: Bool { state.windowHeight < 720 }

    private func interactive(_ recap: Recap) -> some View {
        ScrollViewReader { proxy in
        ScrollView {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(spacing: compactRecap ? Space.s4 : Space.s5) {
                    liveHeader(recap)
                    savePlaylistCard(recap)
                    spiralBlock(recap)
                    statRow(recap)
                    if recap.month != nil {
                        if let previous { comparisonCard(recap, previous) }
                        // Own view + state: hovering days must not re-render the whole recap.
                        card("Day by day") { RecapCalendar(recap: recap, onOpen: openInsight) }
                            .id(recap.periodName)   // fresh hover/pin state per month
                            .id("calendar")
                    }
                    supportCard(recap)
                    if !recap.bought.isEmpty { boughtCard(recap) }
                    personaCard(recap)
                    topFiveCard(recap)
                    if !recap.topGenres.isEmpty { genreCard(recap) }
                    if recap.month == nil, !recap.months.isEmpty { monthsCard(recap) }
                    if let geo = countryStat(recap) { mapCard(geo) }
                    wishlistNudge
                }
                .frame(maxWidth: 640)
                Spacer(minLength: 0)
            }
            .padding(.top, compactRecap ? 64 : 92)                 // clear the top bar (close + scope switch)
            .padding(.horizontal, Space.s6)
            .padding(.bottom, Space.s6)
        }
        .scrollIndicators(.never)
        .modifier(ScrolledFlag(scrolled: $scrolled))
        // Screenshot/QA hook: CABIN_RECAP_SCROLL=calendar scrolls to the month calendar.
        .onAppear {
            if let target = ProcessInfo.processInfo.environment["CABIN_RECAP_SCROLL"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { proxy.scrollTo(target, anchor: .top) }
            }
        }
        }
    }

    // MARK: Period — Year | Month switch (top bar) + ‹ period › navigator (header)
    //
    // Calendar/Health pattern: ONE segmented control picks the scope, and the period itself is
    // the title, stepped with ‹ › and jumpable from a pop-up of every period you listened in.

    private static let shortMonths = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private var scopeSwitch: some View {
        GlassSegmented(
            options: [0, 1],
            selection: Binding(
                get: { selectedMonth == nil ? 0 : 1 },
                set: { mode in
                    if mode == 0 { selectedMonth = nil; return }
                    // Into Month mode: the latest listened month of the year on screen.
                    let inYear = allMonths.filter { $0.year == selectedYear }
                    if let ym = inYear.last ?? allMonths.last { select(ym) }
                }),
            label: { $0 == 0 ? "Year" : "Month" },
            isEnabled: { $0 == 0 || !allMonths.isEmpty })
    }

    /// The periods the navigator steps through, oldest first.
    private var periods: [YearMonth] {
        selectedMonth == nil ? years.sorted().map { YearMonth(year: $0, month: 0) } : allMonths
    }
    private var currentPeriod: YearMonth { YearMonth(year: selectedYear, month: selectedMonth ?? 0) }
    private var periodIndex: Int? { periods.firstIndex(of: currentPeriod) }

    private func select(_ ym: YearMonth) {
        withAnimation(.easeInOut(duration: 0.2)) {
            selectedYear = ym.year
            selectedMonth = ym.month == 0 ? nil : ym.month
        }
    }

    private func step(_ delta: Int) {
        guard let i = periodIndex, periods.indices.contains(i + delta) else { return }
        select(periods[i + delta])
    }

    private func periodLabel(_ ym: YearMonth) -> String {
        ym.month == 0 ? String(ym.year) : "\(SmartRule.monthName(ym.month)) \(ym.year)"
    }

    private var periodNavigator: some View {
        let i = periodIndex
        let canBack = i.map { $0 > 0 } ?? false
        let canForward = i.map { $0 < periods.count - 1 } ?? false
        return HStack(spacing: Space.s3) {
            IconButton(system: "chevron.left", label: "Previous", tip: selectedMonth == nil ? "Previous year" : "Previous month") { step(-1) }
                .disabled(!canBack).opacity(canBack ? 1 : 0.35)
            Button { openPeriodMenu() } label: {
                HStack(spacing: 6) {
                    Text(periodLabel(currentPeriod))
                        .font(.system(size: 28, weight: .heavy)).foregroundStyle(p.text)
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.uiCallout.weight(.bold)).foregroundStyle(p.muted2)
                }
                .lineLimit(1).fixedSize()
                .contentShape(Rectangle())
            }
            .buttonStyle(.soft(hover: 1.02, press: Press.medium, brighten: 0))
            .modifier(LinkCursor())
            .tip(selectedMonth == nil ? "Choose a year" : "Choose a month")
            // Tracks scrolling too (a GeometryReader + onChange goes stale inside the ScrollView).
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { titleFrame = $0 }
            IconButton(system: "chevron.right", label: "Next", tip: selectedMonth == nil ? "Next year" : "Next month") { step(1) }
                .disabled(!canForward).opacity(canForward ? 1 : 0.35)
        }
    }

    /// Pop-up of every period with listening, newest first, the current one checked.
    private func openPeriodMenu() {
        let items = periods.reversed().map { ym in
            AppMenuItem(title: periodLabel(ym), systemImage: ym == currentPeriod ? "checkmark" : "calendar") { select(ym) }
        }
        state.showMenu(Array(items), at: CGPoint(x: titleFrame.minX, y: titleFrame.maxY + 6))
    }

    // MARK: Spiral, sized for the scroll column

    private func spiralBlock(_ recap: Recap) -> some View {
        GeometryReader { geo in spiral(recap, area: geo.size) }
            .frame(height: min(max(360, state.windowHeight * 0.5), 560))
            .padding(.vertical, Space.s5)   // breathing room so the globe never touches the cards
    }

    // MARK: Stat cards

    private func statRow(_ r: Recap) -> some View {
        // Adaptive: two tiles wide when there's room, one column when the window is narrow.
        let cols = [GridItem(.adaptive(minimum: 150), spacing: Space.s3)]
        return LazyVGrid(columns: cols, spacing: Space.s3) {
            statTile("clock", "minutes played in \(r.shortPeriod)") { CountingNumber(target: r.totalMinutes).id(r.periodName) }   // recount per period
            statTile("sparkles", "albums new to you in \(r.shortPeriod)") { Text("\(r.discoveryCount)") }
            statTile("flame", "longest daily streak") { Text("\(r.longestStreak) day\(r.longestStreak == 1 ? "" : "s")") }
            statTile("clock.badge", "you listened most around") { Text(r.peakHourLabel ?? "—") }
        }
    }

    private func statTile<V: View>(_ symbol: String, _ label: String,
                                   @ViewBuilder value: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(p.accent)
            value().font(.uiLargeTitle.weight(.heavy)).foregroundStyle(p.text)
            // Always two lines tall, so one- and two-line labels give tiles of equal height.
            Text(label).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                .lineLimit(2, reservesSpace: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s4)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: Support — the heart of the recap (owned music, not streams)

    private func supportCard(_ r: Recap) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack(spacing: 8) {
                Image(systemName: "heart.fill").font(.uiBody.weight(.bold)).foregroundStyle(p.accent)
                Text("YOU SUPPORTED ARTISTS").font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.accent)
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s5) {
                bigNumber("\(r.ownedArtists)", "artists")
                bigNumber("\(r.ownedAlbums)", "records you own")
                if r.totalPlays > 0 { bigNumber("\(r.percentOwned)%", "of your listening") }
            }
            Text(r.collectionSize > 0
                 ? "The music you played in \(r.shortPeriod) is yours — bought on Bandcamp, straight to the artists. Your collection now holds \(r.collectionSize) album\(r.collectionSize == 1 ? "" : "s")."
                 : "The music you played in \(r.shortPeriod) is yours — bought on Bandcamp, straight to the artists.")
                .font(.uiCallout).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let facts = supportFacts(r) {
                Text(facts).font(.uiCallout.weight(.semibold)).foregroundStyle(p.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.accent.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
    }

    private func bigNumber(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(size: 34, weight: .heavy)).foregroundStyle(p.text)
            Text(label).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
        }
    }

    /// The labels / collection-growth line under the support headline (nil when nothing to say).
    private func supportFacts(_ r: Recap) -> String? {
        var parts: [String] = []
        if r.labelCount > 0, let l = r.topLabel {
            parts.append(r.labelCount == 1 ? "All from the label \(l)." : "Across \(r.labelCount) labels — most from \(l).")
        }
        if r.albumsAddedThisYear > 0 {
            var s = "You added \(r.albumsAddedThisYear) album\(r.albumsAddedThisYear == 1 ? "" : "s") to your collection \(r.thisPeriod)"
            if r.newlySupportedArtists > 0 {
                s += ", backing \(r.newlySupportedArtists) new artist\(r.newlySupportedArtists == 1 ? "" : "s")"
            }
            parts.append(s + ".")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    // MARK: Bought this period

    private func boughtCard(_ r: Recap) -> some View {
        let n = r.bought.count
        return card("Bought in \(r.shortPeriod)") {
            VStack(alignment: .leading, spacing: Space.s4) {
                Text("\(n) album\(n == 1 ? "" : "s") you bought on Bandcamp \(r.thisPeriod) — and how much you've played \(n == 1 ? "it" : "them").")
                    .font(.uiCallout).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: Space.s3) {
                        ForEach(r.bought) { b in
                            VStack(alignment: .leading, spacing: 3) {
                                RecapCover(item: b.item, size: 96, palette: p)
                                    .frame(width: 96, height: 96)
                                    .modifier(LinkCursor())
                                    .onTapGesture { openAlbum(b.item.albumID) }
                                    .tip("Open album")
                                    .padding(.bottom, 3)
                                Text(b.item.title).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.text)
                                    .lineLimit(1)
                                Text(b.item.artist).font(.uiCaption).foregroundStyle(p.muted).lineLimit(1)
                                Text(b.item.plays == 0 ? "Not played yet" : "Played \(b.item.plays)×")
                                    .font(.uiCaption.weight(.semibold))
                                    .foregroundStyle(b.item.plays == 0 ? p.accent : p.muted2)
                            }
                            .frame(width: 96, alignment: .leading)
                        }
                    }.padding(.horizontal, 2)
                }
            }
        }
    }

    // MARK: Wishlist — support continues

    @ViewBuilder private var wishlistNudge: some View {
        let items = state.wishlist
        if !items.isEmpty {
            card("Keep supporting") {
                VStack(alignment: .leading, spacing: Space.s4) {
                    Text("\(items.count) album\(items.count == 1 ? "" : "s") waiting in your wishlist — a couple of clicks from the artists who made them.")
                        .font(.uiCallout).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: Space.s3) {
                            ForEach(items.prefix(8)) { w in
                                VStack(spacing: 5) {
                                    RecapCover(item: RecapItem(albumID: nil, title: w.title, artist: w.artist, plays: 0,
                                                               seconds: 0, artworkURL: w.artworkURL, artworkData: w.artworkData),
                                               size: 64, palette: p)
                                        .frame(width: 64, height: 64)
                                        .modifier(LinkCursor())
                                        .onTapGesture {
                                            if let s = w.bandcampItemURL, let url = URL(string: s) { NSWorkspace.shared.open(url) }
                                        }
                                    Text(w.title).font(.uiCaption).foregroundStyle(p.muted).lineLimit(1).frame(width: 64)
                                }
                            }
                        }.padding(.horizontal, 2)
                    }
                    Button { withAnimation(.easeInOut(duration: 0.15)) { state.screen = .wishlist } } label: {
                        Text("Open wishlist").font(.uiBody.weight(.bold))
                            .frame(maxWidth: .infinity)
                    }
                    .modifier(GlassButton(prominent: true)).controlSize(.large)
                }
            }
        }
    }

    // MARK: Persona

    private func personaCard(_ r: Recap) -> some View {
        let persona = r.persona
        return HStack(spacing: Space.s4) {
            Image(systemName: persona.symbol)
                .font(.system(size: 24, weight: .semibold)).foregroundStyle(p.accent)
                .frame(width: 52, height: 52)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text("IN \(r.shortPeriod.uppercased()) YOU WERE").font(.uiCaption.weight(.bold)).kerning(1.4).foregroundStyle(p.muted2)
                Text(persona.title).font(.system(size: 20, weight: .heavy)).foregroundStyle(p.text)
                Text(persona.blurb).font(.uiCallout).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: Most played — everything, or only what you bought

    private func topFiveCard(_ r: Recap) -> some View {
        let list = Array((boughtOnly ? r.items.filter(\.owned) : r.items).prefix(5))
        return card("Most played", accessory: {
            GlassSegmented(options: [false, true], selection: $boughtOnly.animation(Motion.glide)) {
                $0 ? "Bandcamp" : "Everything"
            }
            .controlSize(.small)
        }) {
            VStack(alignment: .leading, spacing: Space.s3) {
                Text(boughtOnly
                     ? "Only albums you bought on Bandcamp — your money went straight to these artists."
                     : "Everything you played in \(r.shortPeriod), including imported files.")
                    .font(.uiCallout).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if list.isEmpty {
                    Text("Nothing you bought on Bandcamp was played in \(r.shortPeriod).")
                        .font(.uiCallout.weight(.semibold)).foregroundStyle(p.muted2)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, it in
                    HStack(spacing: Space.s3) {
                        Text("\(i + 1)").font(.uiTitle3.weight(.heavy)).foregroundStyle(p.muted2)
                            .frame(width: 18, alignment: .trailing)
                        RecapCover(item: it, size: 40, palette: p).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(it.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            Text(it.artist).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text("\(it.plays) play\(it.plays == 1 ? "" : "s")")
                            .font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                    }
                    .contentShape(Rectangle())
                    .modifier(LinkCursor())
                    .onTapGesture { openInsight(it) }
                }
            }
        }
    }

    // MARK: Genres

    private func genreCard(_ r: Recap) -> some View {
        let maxPlays = max(1, r.topGenres.first?.plays ?? 1)
        return card("Your sound") {
            VStack(spacing: Space.s3) {
                ForEach(r.topGenres) { g in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(g.name).font(.uiCallout.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            Spacer()
                            Text("\(g.plays)").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                        }
                        GeometryReader { geo in
                            Capsule().fill(p.accent)
                                .frame(width: max(6, geo.size.width * CGFloat(g.plays) / CGFloat(maxPlays)))
                        }
                        .frame(height: 6)
                        .background(Capsule().fill(p.glassFill))
                    }
                }
            }
        }
    }

    // MARK: Month by month

    private func monthsCard(_ r: Recap) -> some View {
        let names = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return card("Your top album each month") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.s3) {
                    ForEach(r.months) { mt in
                        VStack(spacing: 6) {
                            RecapCover(item: mt.item, size: 72, palette: p).frame(width: 72, height: 72)
                                .modifier(LinkCursor())
                                .onTapGesture { withAnimation(.easeInOut(duration: 0.2)) { selectedMonth = mt.month } }
                                .tip("See your \(SmartRule.monthName(mt.month)) recap")
                            Text(names[mt.month]).font(.uiSubheadline.weight(.bold)).foregroundStyle(p.muted2)
                            Text(mt.item.title).font(.uiCaption).foregroundStyle(p.muted)
                                .lineLimit(1).frame(width: 72)
                        }
                    }
                }.padding(.horizontal, 2)
            }
        }
    }

    // MARK: Month only — compared with last month

    private func comparisonCard(_ r: Recap, _ prev: Recap) -> some View {
        let prevName = prev.month.map { SmartRule.monthName($0) } ?? ""
        let title = comparedDays.map { "\(prevName) 1–\($0)" } ?? prevName
        return card("Compared with \(title)") {
            if prev.isEmpty {
                Text("No listening in \(title) — this is a fresh start.")
                    .font(.uiCallout).foregroundStyle(p.muted)
            } else {
                let cols = [GridItem(.adaptive(minimum: 150), spacing: Space.s3)]
                LazyVGrid(columns: cols, alignment: .leading, spacing: Space.s3) {
                    deltaTile("minutes", r.totalMinutes, prev.totalMinutes, percent: true)
                    deltaTile("albums", r.albumCount, prev.albumCount, percent: false)
                    deltaTile("artists", r.distinctArtists, prev.distinctArtists, percent: false)
                }
            }
        }
    }

    private func deltaTile(_ label: String, _ now: Int, _ before: Int, percent: Bool) -> some View {
        let diff = now - before
        let up = diff >= 0
        let text: String = {
            if diff == 0 { return "same" }
            // Big jumps read better as a multiple ("×34") than as "+3353%".
            if percent, before > 0, Double(now) / Double(before) >= 3 { return "×\(Int((Double(now) / Double(before)).rounded()))" }
            if percent, before > 0 { return "\(up ? "+" : "−")\(Int((abs(Double(diff)) / Double(before) * 100).rounded()))%" }
            return "\(up ? "+" : "−")\(abs(diff))"
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("\(now)").font(.uiTitle.weight(.heavy)).foregroundStyle(p.text)
                if diff != 0 {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                        .font(.uiSubheadline.weight(.bold))
                        .foregroundStyle(up ? p.accent : p.muted2)
                }
            }
            Text("\(label) · \(text)").font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
        }
    }

    // MARK: Map of the year

    private func countryStat(_ r: Recap) -> (count: Int, top: String, topPlays: Int)? {
        let store = ArtistLocationStore.shared
        var counts: [String: Int] = [:]
        for it in r.items where !it.artist.isEmpty {
            guard let loc = store.location(forArtist: it.artist), !loc.isEmpty else { continue }
            let country = loc.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? loc
            if !country.isEmpty { counts[country, default: 0] += it.plays }
        }
        guard let top = counts.max(by: { $0.value < $1.value }) else { return nil }
        return (counts.count, top.key, top.value)
    }

    private func mapCard(_ geo: (count: Int, top: String, topPlays: Int)) -> some View {
        HStack(spacing: Space.s4) {
            Image(systemName: "globe")
                .font(.system(size: 24, weight: .semibold)).foregroundStyle(p.accent)
                .frame(width: 52, height: 52)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text("AROUND THE WORLD").font(.uiCaption.weight(.bold)).kerning(1.4).foregroundStyle(p.muted2)
                Text(geo.count == 1 ? "1 country" : "\(geo.count) countries")
                    .font(.system(size: 20, weight: .heavy)).foregroundStyle(p.text)
                Text("Most from \(geo.top).").font(.uiCallout).foregroundStyle(p.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: Finale — save the year as a playlist

    private func savePlaylistCard(_ r: Recap) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(r.month == nil ? "KEEP THE YEAR" : "KEEP THE MONTH").font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.accent)
            Text("Save your \(r.shortPeriod) in a playlist")
                .font(.system(size: 18, weight: .heavy)).foregroundStyle(p.text)
            Text("The tracks you played most \(r.thisPeriod), in one place — ready to play anytime.")
                .font(.uiCallout).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s3) {
                Button {
                    state.saveRecapPlaylist(r)
                    withAnimation(.easeOut(duration: 0.15)) { savedPlaylist = true }
                } label: {
                    Label(savedPlaylist ? "Saved to playlists" : "Save \(r.shortPeriod) playlist",
                          systemImage: savedPlaylist ? "checkmark" : "square.and.arrow.down")
                        .font(.uiBody.weight(.bold))
                }
                .modifier(GlassButton(prominent: true)).controlSize(.large).disabled(savedPlaylist).modifier(LinkCursor())

                Button {
                    guard !loadingMix else { return }
                    withAnimation(.easeOut(duration: 0.15)) { loadingMix = true }
                    state.playRecapMix(r, on: player) {
                        withAnimation(.easeOut(duration: 0.15)) { loadingMix = false }
                    }
                } label: {
                    HStack(spacing: 6) {
                        if loadingMix {
                            ProgressView().controlSize(.small)
                            Text("Building your mix…").font(.uiBody.weight(.bold))
                        } else {
                            Label("Play the mix", systemImage: "play.fill").font(.uiBody.weight(.bold))
                        }
                    }
                }
                .modifier(GlassButton()).controlSize(.large).disabled(loadingMix).modifier(LinkCursor())
            }
            if savedPlaylist {
                Button { withAnimation(.easeInOut(duration: 0.15)) { state.screen = .playlists } } label: {
                    Text("Open playlists →").font(.uiCallout.weight(.semibold)).foregroundStyle(p.accent)
                }
                .buttonStyle(.plain).modifier(LinkCursor())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.accent.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
    }

    // MARK: Card shell

    private func card<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        card(title, accessory: { EmptyView() }, content: content)
    }

    /// A card with a control (e.g. a filter) trailing its title.
    private func card<A: View, V: View>(_ title: String, @ViewBuilder accessory: () -> A,
                                        @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            HStack {
                Text(title.uppercased()).font(.uiSubheadline.weight(.bold)).kerning(1.5).foregroundStyle(p.muted2)
                Spacer(minLength: Space.s3)
                accessory()
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private func liveHeader(_ recap: Recap) -> some View {
        VStack(spacing: Space.s3) {
            // The avatar is the first thing to go on a short window — it costs the most height and
            // the name/year line already identifies the recap.
            if let img = state.profile.avatarImage, !compactRecap {
                Image(nsImage: img).resizable().scaledToFill()
                    .frame(width: 56, height: 56).clipShape(Circle())
                    .overlay(Circle().strokeBorder(p.edge, lineWidth: 1))
            }
            Text(state.profile.hasName ? "\(state.profile.name.uppercased())'S RECAP" : "YOUR RECAP")
                .font(.uiCallout.weight(.bold)).kerning(3).foregroundStyle(p.muted)
            periodNavigator
        }
    }

    private func spiral(_ recap: Recap, area: CGSize) -> some View {
        let items = Array(recap.items.prefix(150))
        let count = max(1, items.count)
        let maxPlays = Double(items.first?.plays ?? 1)
        let side = min(area.width, area.height)
        let center = CGPoint(x: area.width / 2, y: area.height / 2)

        // Item metadata per cover (position/size come from the live sphere projection below).
        let placements: [Placement] = items.enumerated().map { i, item in
            Placement(item: item, rank: i + 1, position: .zero, size: 0)
        }

        // Arrival: covers start arranged as the year's digits (or the month: "OCT"), then flow
        // onto the sphere.
        let glyph = glyphPoints(recap.month.map { Self.shortMonths[$0].uppercased() } ?? String(recap.year), count: count)
        let boxW = area.width * 0.72
        let boxH = boxW * (88.0 / 240.0)
        let boxX = center.x - boxW / 2
        let boxY = center.y - boxH / 2
        func startPoint(_ i: Int) -> CGPoint {
            guard i < glyph.count else { return center }
            return CGPoint(x: boxX + glyph[i].x * boxW, y: boxY + glyph[i].y * boxH)
        }
        let e = introProgress * introProgress * (3 - 2 * introProgress)   // smoothstep

        // Fibonacci sphere → a slowly rotating globe of covers (the laurent.fyi look). Covers
        // toward the viewer are larger and drawn on top; the back hemisphere is smaller and dim.
        let golden = Double.pi * (3 - 5.0.squareRoot())
        let sphereR = side * 0.43
        let baseCover = side * 0.16
        let persp = 2.4
        let tilt = -0.32
        func project(_ i: Int, _ t: Double, _ extraYaw: Double, _ extraPitch: Double) -> (pt: CGPoint, scale: CGFloat, z: Double) {
            let yy = 1 - (Double(i) / Double(max(1, count - 1))) * 2
            let rad = (1 - yy * yy).squareRoot()
            let th = golden * Double(i)
            var x = cos(th) * rad, z = sin(th) * rad
            let phi = t * 0.03 + extraYaw                        // very slow spin + drag around Y
            (x, z) = (x * cos(phi) + z * sin(phi), -x * sin(phi) + z * cos(phi))
            var y = yy
            let pt = max(-1.3, min(0.9, tilt + extraPitch))      // fixed tilt + drag, clamped
            (y, z) = (y * cos(pt) - z * sin(pt), y * sin(pt) + z * cos(pt))
            let scale = persp / (persp - z)
            return (CGPoint(x: center.x + CGFloat(x) * sphereR * CGFloat(scale),
                            y: center.y + CGFloat(y) * sphereR * CGFloat(scale)),
                    CGFloat(scale), z)
        }
        // Put the most-played albums around the equator (the prominent, front-facing band) rather
        // than the poles, so the top covers stay big and easy to reach as the globe turns.
        func slotY(_ j: Int) -> Double { 1 - Double(j) / Double(max(1, count - 1)) * 2 }
        let equatorSlot = (0..<count).sorted { abs(slotY($0)) < abs(slotY($1)) }

        // Committed rotation plus the live drag (horizontal → spin, vertical → tilt).
        let liveYaw = yaw + Double(sphereDrag.width) * 0.008
        let livePitch = pitch + Double(sphereDrag.height) * 0.008

        // The spin is ~1.7°/s — 30 fps is indistinguishable from display rate for 150 covers.
        // Reduce Motion: a still globe (drag still turns it).
        return TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { tl in
            let t = reduceMotion ? 0 : tl.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(placements) { pl in
                    let i = pl.rank - 1
                    let isHot = hovered == pl.id
                    let frac = maxPlays > 0 ? Double(pl.item.plays) / maxPlays : 0
                    let proj = project(equatorSlot[i], t, liveYaw, livePitch)
                    let sz = proj.scale * baseCover * CGFloat(0.85 + 0.3 * frac) * (0.34 + 0.66 * e)
                    let start = startPoint(i)
                    let pos = CGPoint(x: start.x + (proj.pt.x - start.x) * e,
                                      y: start.y + (proj.pt.y - start.y) * e)
                    let backDim = 0.5 + 0.5 * ((proj.z + 1) / 2)
                    RecapCover(item: pl.item, size: sz, palette: p)
                        .frame(width: sz, height: sz)
                        .scaleEffect(isHot ? 1.16 : 1)
                        .opacity(isHot ? 1 : backDim * Double(0.35 + 0.65 * e))
                        .shadow(color: .black.opacity(isHot ? 0.5 : 0), radius: isHot ? 18 : 0, y: isHot ? 10 : 0)
                        .position(pos)
                        .zIndex(isHot ? 1000 : proj.z * 100)
                        .modifier(LinkCursor())
                        .onTapGesture { openInsight(pl.item) }
                }

                if let hid = hovered, let pl = placements.first(where: { $0.id == hid }) {
                    let proj = project(equatorSlot[pl.rank - 1], t, liveYaw, livePitch)
                    infoCard(pl)
                        .position(x: min(max(120, proj.pt.x), area.width - 120),
                                  y: max(64, proj.pt.y - proj.scale * baseCover / 2 - 64))
                        .zIndex(2000).transition(.opacity).allowsHitTesting(false)
                }
            }
            .frame(width: area.width, height: area.height)
            .contentShape(Rectangle())
            // Drag to look around the globe: horizontal spins, vertical tilts.
            .gesture(
                DragGesture(minimumDistance: 3)
                    .updating($sphereDrag) { v, s, _ in s = v.translation }
                    .onEnded { v in
                        yaw += Double(v.translation.width) * 0.008
                        pitch += Double(v.translation.height) * 0.008
                    }
            )
            // Hover picks the frontmost (largest-z) cover under the pointer, recomputed at the
            // current time so it tracks the spin. Disabled until the arrival settles.
            .onContinuousHover { phase in
                guard introProgress > 0.98 else { return }
                let now = Date().timeIntervalSinceReferenceDate
                var target: String?
                if case .active(let pt) = phase {
                    target = placements
                        .map { ($0, project(equatorSlot[$0.rank - 1], now, liveYaw, livePitch)) }
                        .filter { let s = $0.1.scale * baseCover
                                  return abs(pt.x - $0.1.pt.x) <= s / 2 && abs(pt.y - $0.1.pt.y) <= s / 2 }
                        .max { $0.1.z < $1.1.z }?.0.id
                }
                if target != hovered {
                    withAnimation(reduceMotion ? nil : Motion.fluid) { hovered = target }
                }
            }
        }
    }

    private func infoCard(_ pl: Placement) -> some View {
        let minutes = max(1, Int((pl.item.seconds / 60).rounded()))
        return VStack(alignment: .leading, spacing: 6) {
            Text("#\(pl.rank) MOST PLAYED").font(.uiCaption.weight(.bold)).kerning(1.2).foregroundStyle(p.muted2)
            Text(pl.item.title).font(.system(size: 14, weight: .bold)).foregroundStyle(p.text)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text(pl.item.artist).font(.uiCallout).foregroundStyle(p.muted)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s2) {
                miniStat("\(pl.item.plays)", "play\(pl.item.plays == 1 ? "" : "s")")
                miniStat("\(minutes)", "min")
            }.padding(.top, 2)
        }
        .padding(Space.s4)
        // Cap the width and let the title/artist wrap to two lines so the whole thing is
        // readable instead of truncating in a fixed 200pt box.
        .frame(maxWidth: 260, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(p.page))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(p.edge, lineWidth: 1))
        .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
    }

    private func miniStat(_ value: String, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value).font(.uiTitle3.weight(.heavy)).foregroundStyle(p.text)
            Text(unit).font(.uiCaption.weight(.semibold)).foregroundStyle(p.muted2)
        }
        .padding(.vertical, 5).padding(.horizontal, 10)
        .background(Capsule().fill(p.glassFill))
    }

    private struct Placement: Identifiable {
        let item: RecapItem
        let rank: Int
        let position: CGPoint
        let size: CGFloat
        var id: String { item.id }
    }

    /// Build the share link (short iCloud id when available, else self-contained) and hand it
    /// to the system share picker, anchored on the Send button.
    private func send(_ recap: Recap) {
        guard !sending else { return }
        sending = true
        Task {
            let url = await RecapShare.link(for: recap, name: state.profile.name)
            sending = false
            guard let url, let anchor = sendAnchor.view, anchor.window != nil else { return }
            NSSharingServicePicker(items: [url]).show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    private func topBar(recap: Recap) -> some View {
        VStack {
            ZStack {
                HStack(spacing: Space.s3) {
                    IconButton(system: "xmark", label: "Close recap", tip: "Close recap") {
                        withAnimation(.easeInOut(duration: 0.15)) { state.screen = state.lastLibraryScreen }
                    }
                    Spacer()
                    if !recap.isEmpty {
                        IconButton(system: "square.and.arrow.up",
                                   tip: "Share your \(recap.shortPeriod) recap") { send(recap) }
                            .background(NSViewAnchorRep(anchor: sendAnchor))
                            .disabled(sending)
                    }
                }
                // The scope switch sits in the bar, like a toolbar segmented control.
                scopeSwitch
            }
            .padding(Space.s5)
            // Soft blur band so content scrolling under the floating controls doesn't collide
            // with them: material fading out downward, plus a little page tint.
            .background(alignment: .top) {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    LinearGradient(colors: [p.page.opacity(0.85), p.page.opacity(0)], startPoint: .top, endPoint: .bottom)
                }
                .mask(LinearGradient(stops: [.init(color: .black, location: 0),
                                             .init(color: .black, location: 0.55),
                                             .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .padding(.bottom, -Space.s5)
                .ignoresSafeArea(edges: .top)
                .opacity(scrolled ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: scrolled)
                .allowsHitTesting(false)
            }
            Spacer()
        }
    }

    private var empty: some View {
        VStack(spacing: Space.s4) {
            Image(systemName: "sparkles")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(p.muted)
            Text("Your \(selectedMonth.map { "\(SmartRule.monthName($0)) \(selectedYear)" } ?? String(selectedYear)) recap is still empty")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(p.text)
            Text("Play some music and your most-listened covers\nwill bloom into a poster here.")
                .multilineTextAlignment(.center)
                .font(.uiBody)
                .foregroundStyle(p.muted)
        }
    }
}


/// A number that counts up from zero on appear — the little celebratory flourish on the
/// headline minutes. Eases out over ~1.1s; the digit roll comes from `.numericText()`.
private struct CountingNumber: View {
    let target: Int
    @State private var shown = 0

    var body: some View {
        Text(shown.formatted())
            .monospacedDigit()   // fixed-width digits so the number doesn't jitter as it counts
            .contentTransition(.numericText())
            .onAppear(perform: run)
    }

    private func run() {
        guard target > 0 else { return }
        let steps = 28
        let total = 1.1
        for i in 0...steps {
            let t = Double(i) / Double(steps)
            let eased = 1 - pow(1 - t, 3)                 // ease-out cubic
            DispatchQueue.main.asyncAfter(deadline: .now() + total * t) {
                withAnimation(.linear(duration: total / Double(steps))) {
                    shown = Int((Double(target) * eased).rounded())
                }
            }
        }
    }
}

/// "How you listened to this album" — the card shown when you tap a cover/row in the recap.
private struct AlbumInsightCard: View {
    let insight: AlbumInsight
    let palette: Palette
    var onOpen: () -> Void
    var onClose: () -> Void

    private var p: Palette { palette }
    private let monthNames = ["", "January", "February", "March", "April", "May", "June",
                              "July", "August", "September", "October", "November", "December"]

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s5) {
            HStack(alignment: .top, spacing: Space.s4) {
                RecapCover(item: insight.asRecapItem, size: 64, palette: p).frame(width: 64, height: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text("HOW YOU LISTENED").font(.uiCaption.weight(.bold)).kerning(1.4).foregroundStyle(p.muted2)
                    Text(insight.title).font(.uiTitle2.weight(.bold)).foregroundStyle(p.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(insight.artist).font(.uiCallout).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                IconButton(system: "xmark", tip: "Close", action: onClose)
            }

            HStack(spacing: Space.s3) {
                numTile("\(insight.plays)", "play\(insight.plays == 1 ? "" : "s")")
                numTile("\(insight.minutes)", "min")
                numTile("\(insight.longestStreak)", "day streak")
            }

            VStack(spacing: 0) {
                if let t = insight.topTrack {
                    factRow("Favourite track", t + (insight.topTrackPlays > 0 ? "  ·  \(insight.topTrackPlays)×" : ""))
                }
                if let m = insight.peakMonth, m >= 1, m <= 12 {
                    factRow("Played most in", monthNames[m])
                }
                if let d = insight.firstListen {
                    factRow("First heard", Self.dateFmt.string(from: d))
                }
                if let d = insight.lastListen, insight.plays > 1 {
                    factRow("Last heard", Self.dateFmt.string(from: d))
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.glassFill))

            if insight.albumID != nil {
                Button(action: onOpen) {
                    Text("Open album").font(.uiBody.weight(.bold))
                        .frame(maxWidth: .infinity)
                }
                .modifier(GlassButton(prominent: true)).controlSize(.large)
            }
        }
        .padding(Space.s6)
        .frame(width: 380)
        .background(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).fill(p.page))
        .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    private func numTile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.uiTitle.weight(.heavy)).foregroundStyle(p.text)
            Text(label).font(.uiCaption.weight(.semibold)).foregroundStyle(p.muted2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, Space.s3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.glassFill))
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: Space.s3) {
            Text(label).font(.uiCallout).foregroundStyle(p.muted2)
            Spacer(minLength: Space.s3)
            Text(value).font(.uiCallout.weight(.semibold)).foregroundStyle(p.text)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, Space.s4).padding(.vertical, 10)
    }
}

/// One cover in the spiral: remote artwork with a monochrome fallback.
private struct RecapCover: View {
    let item: RecapItem
    let size: CGFloat
    let palette: Palette

    // Decode the embedded artwork once (not on every body pass — the spiral rebuilds all its
    // covers each time the hovered cover changes).
    @State private var decoded: NSImage?

    private var corner: CGFloat { max(4, size * 0.14) }

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(palette.glassFill)
            .overlay {
                // Bound the image to the square BEFORE clipping — `scaledToFill().clipShape()`
                // without a frame lets a non-square cover (a tall import) overflow the tile.
                Group {
                    if let img = decoded {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else if item.artworkData == nil, let url = item.artworkURL {
                        CachedRemoteImage(url: url) { Color.clear }
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            }
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(palette.edgeSoft, lineWidth: 1))
            .onAppear { if decoded == nil, let d = item.artworkData { decoded = NSImage(data: d) } }
    }
}

/// The month calendar: each day shows its most-played cover with a listening-time bar, and a
/// detail strip below lists that day's top albums. Its own view so hover only redraws this.
private struct RecapCalendar: View {
    let recap: Recap
    let onOpen: (RecapItem) -> Void
    @Environment(\.palette) private var p
    @Namespace private var ring

    /// Day pinned by a click (nil → the busiest day) and the one under the pointer.
    @State private var pinnedDay: Int?
    @State private var hoveredDay: Int?

    private let tile: CGFloat = 64
    private var busiest: Int? { recap.dailyMinutes.max { $0.value < $1.value }?.key }
    private var shownDay: Int? { hoveredDay ?? pinnedDay ?? busiest }

    var body: some View {
        let r = recap
        let cal = Calendar.current
        let first = cal.date(from: DateComponents(year: r.year, month: r.month, day: 1)) ?? Date()
        let dayCount = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        // Leading blanks so day 1 sits under its weekday (respecting the locale's first weekday).
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.shortStandaloneWeekdaySymbols
        let headers = (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
        let maxMin = max(1, r.dailyMinutes.values.max() ?? 1)
        let cols = Array(repeating: GridItem(.fixed(tile), spacing: 8), count: 7)
        let shown = shownDay

        VStack(alignment: .leading, spacing: Space.s3) {
            // A month of covers: each day shows its most-played album; a bar along the
            // bottom shows how long you listened. One ForEach with distinct ids: separate
            // ForEach(Int) groups collide in a grid (weekday 0…6 vs day 1…6) and drop cells.
            LazyVGrid(columns: cols, spacing: 8) {
                ForEach(0..<7, id: \.self) { i in
                    Text(headers[i]).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                        .id("h\(i)")
                }
                ForEach(0..<(lead + dayCount), id: \.self) { slot in
                    let day = slot - lead + 1
                    if day < 1 { Color.clear.frame(width: tile, height: tile) }
                    else { dayCell(day: day, maxMin: maxMin, shown: shown == day) }
                }
                .id("days")
            }
            .frame(maxWidth: .infinity)
            // Clear the hover only when the pointer leaves the whole grid — not in the gaps
            // between days, which made the ring snap back to the busiest day on every move.
            .onHover { inside in
                if !inside { withAnimation(Motion.glide) { hoveredDay = nil } }
            }
            factLine("Days listening", "\(r.dailyMinutes.count) of \(dayCount)")
            if let day = shown {
                Divider().overlay(p.edgeSoft)
                dayDetail(day: day)
            }
        }
    }

    private func dayCell(day: Int, maxMin: Double, shown: Bool) -> some View {
        let r = recap
        let mins = r.dailyMinutes[day] ?? 0
        let cover = mins > 0 ? r.dailyTop[day]?.first?.item : nil
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button { if mins > 0 { withAnimation(Motion.glide) { pinnedDay = day } } } label: {
            ZStack(alignment: .topLeading) {
                if let cover {
                    RecapCover(item: cover, size: tile, palette: p).frame(width: tile, height: tile)
                } else {
                    shape.fill(p.glassFill)
                    if mins > 0 {
                        // Listened, but the album isn't in the library any more (no cover to show).
                        Image(systemName: "music.note").font(.system(size: 16)).foregroundStyle(p.muted2)
                            .frame(width: tile, height: tile)
                    }
                }
                // The date, readable on any cover.
                Text("\(day)")
                    .font(.uiCaption.weight(.bold)).monospacedDigit()
                    .foregroundStyle(cover == nil ? p.muted2 : .white)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(cover == nil ? Color.clear : Color.black.opacity(0.55)))
                    .padding(5)
                // How long you listened: a bar along the bottom.
                if mins > 0 {
                    VStack {
                        Spacer()
                        // White fill on a dark track, so it reads on light covers too.
                        Capsule().fill(.black.opacity(0.5))
                            .frame(height: 4)
                            .overlay(alignment: .leading) {
                                Capsule().fill(.white)
                                    .frame(width: max(4, (tile - 12) * CGFloat(mins / maxMin)))
                            }
                            .padding(.horizontal, 6).padding(.bottom, 6)
                    }
                }
            }
            .frame(width: tile, height: tile)
            .clipShape(shape)
            .overlay(shape.strokeBorder(cover == nil ? p.edgeSoft : .clear, lineWidth: 1))
            // The day shown in the detail strip gets a ring — one ring that glides between days.
            .overlay {
                if shown && mins > 0 {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(p.text, lineWidth: 2).padding(-3)
                        .matchedGeometryEffect(id: "ring", in: ring)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            guard inside, mins > 0, hoveredDay != day else { return }
            withAnimation(Motion.glide) { hoveredDay = day }
        }
        .modifier(LinkCursor())
        .accessibilityLabel(mins > 0 ? "\(SmartRule.monthName(r.month ?? 1)) \(day), \(Self.duration(mins))\(cover.map { ", mostly \($0.title)" } ?? "")"
                                     : "\(SmartRule.monthName(r.month ?? 1)) \(day), no listening")
    }

    /// "Saturday, October 4 · 4 h 6 min" and the day's top 3 albums. Always three rows tall,
    /// so moving between days never makes the cards below jump.
    private func dayDetail(day: Int) -> some View {
        let r = recap
        let date = Calendar.current.date(from: DateComponents(year: r.year, month: r.month, day: day))
        let title = date.map { $0.formatted(.dateTime.weekday(.wide).month(.wide).day()) } ?? "\(day)"
        let albums = r.dailyTop[day] ?? []
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(title).font(.system(size: 14, weight: .bold)).foregroundStyle(p.text)
                    .contentTransition(.numericText())
                Text("· \(Self.duration(r.dailyMinutes[day] ?? 0))").font(.uiBody.weight(.semibold)).foregroundStyle(p.muted)
                    .contentTransition(.numericText())
                if day == busiest {
                    Text("BUSIEST DAY").font(.uiCaption.weight(.bold)).kerning(1)
                        .foregroundStyle(p.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().strokeBorder(p.accent.opacity(0.6), lineWidth: 1))
                        .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            ForEach(0..<3, id: \.self) { i in
                if i < albums.count {
                    let d = albums[i]
                    HStack(spacing: Space.s3) {
                        RecapCover(item: d.item, size: 40, palette: p).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.item.title).font(.uiBody.weight(.semibold)).foregroundStyle(p.text).lineLimit(1)
                            Text(d.item.artist).font(.uiSubheadline).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(Self.duration(d.minutes)).font(.uiSubheadline.weight(.semibold)).foregroundStyle(p.muted2)
                    }
                    .id(d.id)   // crossfade row content instead of morphing one album into another
                    .transition(.opacity)
                    .contentShape(Rectangle())
                    .modifier(LinkCursor())
                    .onTapGesture { onOpen(d.item) }
                } else {
                    Color.clear.frame(height: 40)
                }
            }
        }
    }

    private func factLine(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.uiCaption.weight(.bold)).kerning(1).foregroundStyle(p.muted2)
            Text(value).font(.uiBody.weight(.semibold)).foregroundStyle(p.text)
        }
    }

    /// "48 min" / "2 h 10 min".
    private static func duration(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min")
    }
}

/// Sets `scrolled` once a ScrollView leaves its top (macOS 15+; always false before).
private struct ScrolledFlag: ViewModifier {
    @Binding var scrolled: Bool
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { _, v in
                scrolled = v
            }
        } else {
            content
        }
    }
}
