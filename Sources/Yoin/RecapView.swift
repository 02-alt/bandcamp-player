import SwiftUI
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// The listening "recap" screen: a globe of the covers you played most, with headline stats —
/// for a whole year or one month (Year | Month), exportable to a PNG poster you can share.
struct RecapView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.palette) private var p

    @EnvironmentObject private var player: PlayerEngine
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var savedPlaylist = false
    /// Building the share link / poster (Share shows a spinner meanwhile).
    @State private var sharing = false
    /// Settings' "Include my name when sharing" — off by default; the name rides in the link.
    @AppStorage("cabin.shareIncludesName") private var shareWithName = false
    @State private var loadingMix = false
    /// Built on appear (and when the library / selected period changes), not every `body` pass.
    @State private var recap: Recap?
    /// Years that have listening history, newest first.
    @State private var years: [Int] = []
    @State private var selectedYear = Calendar.current.component(.year, from: Date())
    /// nil = the whole year; 1…12 = that month of `selectedYear`.
    @State private var selectedMonth: Int?
    /// Every month with listening, oldest first — what the ‹ › navigator steps through.
    @State private var allMonths: [YearMonth] = []
    /// Calendar day tapped (nil → the busiest day), shown in the day-detail strip.
    @State private var pinnedDay: Int?
    /// The month before `selectedMonth` — for "compared with last month". nil for years.
    @State private var previous: Recap?
    /// Set when the selected month is still in progress: compare only its first N days.
    @State private var comparedDays: Int?
    /// The album whose "how you listened" card is open, if any.
    @State private var insight: AlbumInsight?
    /// Sphere arrival: 0 = covers arranged as the period's glyphs, 1 = settled onto the globe.
    @State private var introProgress: CGFloat = 0
    /// Committed sphere rotation (radians) plus the in-flight drag.
    @State private var yaw: Double = 0
    @State private var pitch: Double = 0
    @GestureState private var sphereDrag: CGSize = .zero
    /// Cached glyph sample points (normalised 0…1) keyed by "text|count".
    @State private var glyphCache: [String: [CGPoint]] = [:]
    /// The play log, read once (off-main) per visit and reused for every period.
    @State private var history: [PlayEvent] = []
    @State private var historyLoaded = false
    /// The period the latest build was started for — skips duplicate builds of the same period.
    @State private var requestedKey: Int?
    #if os(iOS)
    /// The album centred in the top-albums carousel (nil → the first).
    @State private var carouselID: String?
    #endif

    private var year: Int { selectedYear }
    /// One key for the whole period, so stepping across a year boundary (Jan → Dec) rebuilds once.
    private var periodKey: Int { selectedYear * 100 + (selectedMonth ?? 0) }

    /// Replay the arrival animation (covers form the year, then flow into the globe).
    private func playIntro() {
        // Reduce Motion: skip the covers-fly-into-a-globe arrival and land settled.
        if reduceMotion { introProgress = 1; return }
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
        #if os(iOS)
        let glyphFont = UIFont.systemFont(ofSize: 74, weight: .heavy)
        let glyphColor = UIColor.white
        #else
        let glyphFont = NSFont.systemFont(ofSize: 74, weight: .heavy)
        let glyphColor = NSColor.white
        #endif
        let attr = NSAttributedString(string: text, attributes: [
            .font: glyphFont, .foregroundColor: glyphColor])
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
        #if os(iOS)
        // Native chrome: Close · Year | Month · Share in a standard navigation bar, which also
        // gives the soft scroll-edge blur as cards pass under it.
        NavigationStack {
            screen
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { toolbar }
                // The recap covers the tab bar's mini-player, so pin one here; Now Playing then
                // opens over the recap (the root can't stack a cover on top of it).
                .safeAreaInset(edge: .bottom) { PinnedMiniPlayer() }
        }
        .fullScreenCover(isPresented: $player.expanded) {
            NowPlayingView().environment(\.palette, p)
        }
        .previewWallHost(state, active: !player.expanded)
        .onAppear { state.recapOpen = true }
        .onDisappear { state.recapOpen = false }
        #else
        screen.overlay { if let recap { topBar(recap: recap) } }
        #endif
    }

    private var screen: some View {
        ZStack {
            p.page.ignoresSafeArea()
            if let recap {
                if recap.isEmpty { empty } else { interactive(recap) }
            } else {
                OrbLoader(size: 64)
            }
        }
        .task { await prepare() }
        .onChange(of: state.albums.count) { _, _ in Task { await rebuild(force: true) } }
        .onChange(of: state.recapFocusMonth) { _, focus in
            guard let focus else { return }
            state.recapFocusMonth = nil
            selectedYear = focus.year; selectedMonth = focus.month
        }
        .onChange(of: periodKey) { _, _ in periodChanged() }
        .sheet(item: $insight) { ins in
            #if os(iOS)
            AlbumInsightSheet(insight: ins,
                              onPlay: playableAlbum(ins.albumID).map { album in { playAlbum(album) } },
                              onOpen: { openAlbum(ins.albumID) },
                              onClose: { insight = nil })
                .environment(\.palette, p)
                // Tall enough that every fact shows without scrolling.
                .presentationDetents([.fraction(0.72), .large])
                .presentationDragIndicator(.visible)
            #else
            AlbumInsightCard(insight: ins, palette: p,
                             onOpen: { openAlbum(ins.albumID) },
                             onClose: { insight = nil })
                .environment(\.palette, p)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            #endif
        }
    }

    #if os(iOS)
    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button(role: .close) { closeRecap() }
        }
        ToolbarItem(placement: .principal) { scopePicker }
        ToolbarItem(placement: .topBarTrailing) {
            if let recap, !recap.isEmpty {
                // Tap shares the recap link (the same web page the Mac sends), with the poster as
                // its preview; hold for the poster image on its own.
                Menu {
                    Button("Share Link", systemImage: "link") { shareLink(recap) }
                    Button("Share Image", systemImage: "photo") { sharePoster(recap) }
                } label: {
                    if sharing { ProgressView() } else { Image(systemName: "square.and.arrow.up") }
                } primaryAction: {
                    shareLink(recap)
                }
                .disabled(sharing)
                .accessibilityLabel("Share recap")
                .accessibilityHint("Shares a link to your recap page. Hold for more options.")
            }
        }
    }
    #endif

    /// First appearance: read the play log once (off-main), work out which periods exist, honour a
    /// requested month (receipt / QA hook), then build.
    private func prepare() async {
        guard !historyLoaded else { return }
        let (log, ys, ms) = await Task.detached(priority: .userInitiated) {
            let log = HistoryStore.load()
            return (log, RecapBuilder.years(history: log), RecapBuilder.allMonths(history: log))
        }.value
        history = log; years = ys; allMonths = ms
        historyLoaded = true
        if !years.isEmpty, !years.contains(selectedYear) { selectedYear = years.first! }
        // QA hook: YOIN_RECAP=month opens on the latest month.
        if state.recapFocusMonth == nil, ProcessInfo.processInfo.environment["YOIN_RECAP"] == "month",
           let last = allMonths.last {
            state.recapFocusMonth = ReceiptMonth(year: last.year, month: last.month)
        }
        if let focus = state.recapFocusMonth {
            state.recapFocusMonth = nil
            selectedYear = focus.year; selectedMonth = focus.month
        }
        await rebuild()
        playIntro()
        // QA hook: YOIN_RECAP_INSIGHT opens the top album's listening card; =open then taps Open.
        if let hook = ProcessInfo.processInfo.environment["YOIN_RECAP_INSIGHT"], let top = recap?.items.first {
            try? await Task.sleep(nanoseconds: 600_000_000)
            openInsight(top)
            if hook == "open" {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                openAlbum(top.albumID)
            }
        }
    }

    /// Build the recap (and, for a month, the month before it) for the selected period OFF the
    /// main thread — it scans the whole play log and library, which hitches on big collections.
    private func rebuild(force: Bool = false) async {
        guard historyLoaded else { return }
        let key = periodKey
        if !force, requestedKey == key { return }
        requestedKey = key
        let year = selectedYear, month = selectedMonth
        let albums = state.albums, log = history
        let (built, prev, compared) = await Task.detached(priority: .userInitiated) { () -> (Recap, Recap?, Int?) in
            let built = RecapBuilder.build(year: year, month: month, albums: albums, history: log)
            guard let m = month else { return (built, nil, nil) }
            let (py, pm) = m == 1 ? (year - 1, 12) : (year, m - 1)
            // A month still in progress is compared with the SAME days of last month (Oct 1–5
            // vs Sep 1–5), not all of it — otherwise every new month looks like a slump.
            let cal = Calendar.current
            let now = Date()
            var before = log
            var compared: Int?
            if cal.component(.year, from: now) == year, cal.component(.month, from: now) == m {
                let today = cal.component(.day, from: now)
                compared = today
                before = log.filter { cal.component(.day, from: $0.date) <= today }
            }
            return (built, RecapBuilder.build(year: py, month: pm, albums: albums, history: before), compared)
        }.value
        guard key == periodKey else { return }   // a newer period was picked meanwhile
        // Crossfade to the new period's cards instead of a hard cut.
        withAnimation(.easeOut(duration: 0.22)) { recap = built; previous = prev; comparedDays = compared }
    }

    private func periodChanged() {
        pinnedDay = nil
        savedPlaylist = false
        #if os(iOS)
        carouselID = nil
        #endif
        Task {
            await rebuild()
            playIntro()
        }
    }

    /// Open the "how you listened" card for a tapped cover/row.
    private func openInsight(_ item: RecapItem) {
        insight = RecapBuilder.insight(for: item, year: selectedYear, month: selectedMonth)
    }

    /// Leave the recap and show the album's detail page. Dismisses the sheet (phone) and resets
    /// the screen router (regular layout), then opens the album.
    private func openAlbum(_ id: UUID?) {
        insight = nil
        guard let id else { return }
        state.recapOpen = false
        state.openedAlbumID = id
        state.screen = .crate
        dismiss()
    }

    /// The library album behind an insight, when it can be played.
    private func playableAlbum(_ id: UUID?) -> Album? {
        guard let id, let album = state.album(id: id), album.isPlayable else { return nil }
        return album
    }

    /// Play the album from its listening card; the card closes, the recap stays.
    private func playAlbum(_ album: Album) {
        insight = nil
        state.play(album, on: player)
    }

    /// Close the recap from either presentation (sheet on phone, screen router elsewhere).
    private func closeRecap() {
        state.recapOpen = false
        state.screen = .crate
        dismiss()
    }

    // MARK: Interactive, on-screen recap (the poster stays for PNG export)

    private func interactive(_ recap: Recap) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: Space.s5) {
                    liveHeader(recap).id("top")
                    #if os(iOS)
                    topCarousel(recap)
                    #else
                    spiralBlock(recap)
                    #endif
                    savePlaylistCard(recap)
                    statRow(recap)
                    if recap.month != nil {
                        if let previous { comparisonCard(recap, previous).id("compare") }
                        calendarCard(recap).id("calendar")
                    }
                    supportCard(recap)
                    if !recap.topSupportedArtists.isEmpty { supportedArtistsCard(recap) }
                    personaCard(recap)
                    topFiveCard(recap)
                    if !recap.topGenres.isEmpty { genreCard(recap) }
                    if recap.month == nil, !recap.months.isEmpty { monthsCard(recap) }
                    if let geo = countryStat(recap) { mapCard(geo) }
                    wishlistNudge
                }
                .frame(maxWidth: 640)
                .frame(maxWidth: .infinity)
                #if os(iOS)
                .padding(.top, Space.s2)
                #else
                .padding(.top, 72)                 // clear the floating top bar
                #endif
                .padding(.horizontal, Space.s5)
                .padding(.bottom, Space.s6)
            }
            // A new period starts from the top (e.g. after tapping a month tile far down).
            .onChange(of: periodKey) { _, _ in
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo("top", anchor: .top) }
            }
            // QA hook: YOIN_RECAP_SCROLL=calendar scrolls to the month calendar.
            .onAppear {
                if let target = ProcessInfo.processInfo.environment["YOIN_RECAP_SCROLL"] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { proxy.scrollTo(target, anchor: .top) }
                }
            }
        }
    }

    // MARK: Period — Year | Month (segmented, in the bar) + ‹ period › title (Calendar-style)

    private static let shortMonths = ["", "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    private var scopePicker: some View {
        Picker("Recap period", selection: Binding(
            get: { selectedMonth == nil ? 0 : 1 },
            set: { mode in
                if mode == 0 { select(YearMonth(year: selectedYear, month: 0)); return }
                // Into Month mode: the latest listened month of the year on screen.
                let inYear = allMonths.filter { $0.year == selectedYear }
                if let ym = inYear.last ?? allMonths.last { select(ym) }
            })) {
            Text("Year").tag(0)
            Text("Month").tag(1)
        }
        .pickerStyle(.segmented)
        .fixedSize()
        .disabled(allMonths.isEmpty)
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

    /// ‹ October 2026 › — the chevrons step through periods; the title is a menu of every one.
    private var periodNavigator: some View {
        let i = periodIndex
        let unit = selectedMonth == nil ? "year" : "month"
        return HStack(spacing: Space.s3) {
            stepButton("chevron.left", "Previous \(unit)", enabled: i.map { $0 > 0 } ?? false) { step(-1) }
            Menu {
                Picker("Choose a \(unit)", selection: Binding(get: { currentPeriod }, set: { select($0) })) {
                    ForEach(periods.reversed(), id: \.self) { ym in Text(periodLabel(ym)).tag(ym) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(periodLabel(currentPeriod))
                        .scaledFont(26, weight: .heavy).foregroundStyle(p.text)
                        .contentTransition(.numericText())
                        .minimumScaleFactor(0.6)
                    Image(systemName: "chevron.up.chevron.down")
                        .scaledFont(12, weight: .bold).foregroundStyle(p.muted2)
                }
                .lineLimit(1)
            }
            .accessibilityLabel("\(periodLabel(currentPeriod)), choose a \(unit)")
            stepButton("chevron.right", "Next \(unit)", enabled: i.map { $0 < periods.count - 1 } ?? false) { step(1) }
        }
        .sensoryFeedback(.selection, trigger: periodKey)
    }

    private func stepButton(_ symbol: String, _ label: String, enabled: Bool,
                            _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).scaledFont(15, weight: .semibold)
                .foregroundStyle(p.text)
                .frame(width: 30, height: 30)
        }
        #if os(iOS)
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        #else
        .buttonStyle(.soft)
        #endif
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(label)
    }

    #if os(iOS)
    // MARK: Top albums — Cover Flow carousel (iOS)
    //
    // Replaces the cover globe on iPhone: a native paging scroll of the period's top albums, the
    // centred one big with its rank and numbers, neighbours tilting away. Lazy, so only the covers
    // on screen exist — it stays smooth however big the library is.

    private static let carouselCount = 25

    private func topCarousel(_ recap: Recap) -> some View {
        let items = Array(recap.items.prefix(Self.carouselCount))
        let current = items.first { $0.id == carouselID } ?? items.first
        let rank = (current.flatMap { c in items.firstIndex { $0.id == c.id } } ?? 0) + 1
        return VStack(spacing: Space.s4) {
            GeometryReader { geo in
                // Sized against the full screen width; the covers still reach the edges because
                // the carousel doesn't clip (a negative-padding bleed made the whole page wider
                // than the screen, so it could be dragged sideways).
                let side = min(geo.size.height, (geo.size.width + Space.s5 * 2) * 0.66)
                // Wait for a real width: laid out at zero, the scroll lands on an arbitrary cover.
                if geo.size.width > 0 {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: Space.s2) {
                        ForEach(items) { it in
                            Button {
                                if it.id == current?.id { openInsight(it) }
                                else { withAnimation(.snappy) { carouselID = it.id } }
                            } label: {
                                RecapCover(item: it, size: side, palette: p)
                                    .frame(width: side, height: side)
                            }
                            .buttonStyle(.plain)
                            .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                // Reduce Motion: no 3D tilt or zoom — neighbours just dim.
                                content
                                    .rotation3DEffect(.degrees(reduceMotion ? 0 : phase.value * -42), axis: (x: 0, y: 1, z: 0),
                                                      anchor: phase.value < 0 ? .trailing : .leading,
                                                      perspective: 0.55)
                                    .scaleEffect(reduceMotion ? 1 : 1 - abs(phase.value) * 0.16)
                                    .opacity(1 - abs(phase.value) * 0.3)
                            }
                            .accessibilityLabel("\(it.title) by \(it.artist), \(it.plays) play\(it.plays == 1 ? "" : "s")")
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollPosition(id: $carouselID, anchor: .center)
                .safeAreaPadding(.horizontal, (geo.size.width - side) / 2)
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .sensoryFeedback(.selection, trigger: carouselID)
                .onAppear { if carouselID == nil { carouselID = items.first?.id } }
                }
            }
            .frame(height: 260)

            if let current {
                VStack(spacing: 4) {
                    Text("#\(rank) MOST PLAYED · \(rank) OF \(items.count)")
                        .scaledFont(10, weight: .bold).kerning(1.4).foregroundStyle(p.muted2)
                    Text(current.title).scaledFont(19, weight: .heavy).foregroundStyle(p.text)
                        .lineLimit(1)
                    Text(current.artist).scaledFont(14).foregroundStyle(p.muted).lineLimit(1)
                    Text("\(current.plays) play\(current.plays == 1 ? "" : "s") · \(max(1, Int((current.seconds / 60).rounded()))) min")
                        .scaledFont(12, weight: .semibold).foregroundStyle(p.muted2)
                        .padding(.top, 2)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .id(current.id)
                .transition(.opacity)
                .accessibilityElement(children: .combine)
            }
        }
        // On the container (not the swapped view), so the caption crossfades however the
        // centred album changed — a swipe as well as a tap.
        .animation(.easeOut(duration: 0.18), value: carouselID)
        .padding(.vertical, Space.s3)
        .id(recap.periodName)   // a new period starts back at #1
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }
    #endif

    // MARK: Spiral globe, sized for the scroll column

    private func spiralBlock(_ recap: Recap) -> some View {
        GeometryReader { geo in spiral(recap, area: geo.size) }
            .frame(height: 460)
            .padding(.vertical, Space.s5)
    }

    private func liveHeader(_ recap: Recap) -> some View {
        VStack(spacing: Space.s3) {
            if let img = state.profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill()
                    .frame(width: 56, height: 56).clipShape(Circle())
                    .overlay(Circle().strokeBorder(p.edge, lineWidth: 1))
            }
            Text(state.profile.hasName ? "\(state.profile.name.uppercased())'S RECAP" : "YOUR RECAP")
                .scaledFont(12, weight: .bold).kerning(3).foregroundStyle(p.muted)
            periodNavigator
        }
    }

    // MARK: Stat cards

    private func statRow(_ r: Recap) -> some View {
        let cols = [GridItem(.flexible(), spacing: Space.s3), GridItem(.flexible(), spacing: Space.s3)]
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
            Image(systemName: symbol).scaledFont(14, weight: .semibold).foregroundStyle(p.accent)
            value().scaledFont(26, weight: .heavy).foregroundStyle(p.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            // Every tile reserves two label lines, so a wrapped label doesn't make its tile taller.
            Text(label).scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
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
                Image(systemName: "heart.fill").scaledFont(13, weight: .bold).foregroundStyle(p.accent)
                Text("YOU SUPPORTED ARTISTS").scaledFont(11, weight: .bold).kerning(1.5).foregroundStyle(p.accent)
            }
            HStack(alignment: .firstTextBaseline, spacing: Space.s5) {
                bigNumber("\(r.ownedArtists)", "artists")
                bigNumber("\(r.ownedAlbums)", "records you own")
                if r.totalPlays > 0 { bigNumber("\(r.percentOwned)%", "of your listening") }
            }
            Text(r.collectionSize > 0
                 ? "The music you played in \(r.shortPeriod) is yours — bought on Bandcamp, straight to the artists. Your collection now holds \(r.collectionSize) album\(r.collectionSize == 1 ? "" : "s")."
                 : "The music you played in \(r.shortPeriod) is yours — bought on Bandcamp, straight to the artists.")
                .scaledFont(12).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
            if let facts = supportFacts(r) {
                Text(facts).scaledFont(12, weight: .semibold).foregroundStyle(p.accent)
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
            Text(value).scaledFont(34, weight: .heavy).foregroundStyle(p.text)
            Text(label).scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
        }
    }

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

    // MARK: Who you backed

    private func supportedArtistsCard(_ r: Recap) -> some View {
        card("Who you backed") {
            VStack(spacing: Space.s3) {
                ForEach(r.topSupportedArtists) { a in
                    HStack(spacing: Space.s3) {
                        RecapCover(item: RecapItem(albumID: nil, title: "", artist: "", plays: 0, seconds: 0,
                                                   artworkURL: a.artworkURL, artworkData: a.artworkData),
                                   size: 40, palette: p)
                            .frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(a.name).scaledFont(13, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                            Text("\(a.albumsOwned) album\(a.albumsOwned == 1 ? "" : "s") owned · \(a.plays) play\(a.plays == 1 ? "" : "s")")
                                .scaledFont(11).foregroundStyle(p.muted)
                        }
                        Spacer(minLength: 0)
                        if let s = a.bandcampURL, let url = URL(string: s) {
                            Button { openURL(url) } label: {
                                Image(systemName: "safari").scaledFont(13, weight: .semibold)
                                    .foregroundStyle(p.muted).frame(width: 30, height: 30)
                                    .background(Circle().fill(p.glassFill))
                            }.buttonStyle(.soft)
                        }
                    }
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
                    Text("\(items.count) album\(items.count == 1 ? "" : "s") waiting in your wishlist — a couple of taps from the artists who made them.")
                        .scaledFont(12).foregroundStyle(p.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: Space.s3) {
                            ForEach(items.prefix(8)) { w in
                                VStack(spacing: 5) {
                                    RecapCover(item: RecapItem(albumID: nil, title: w.title, artist: w.artist, plays: 0,
                                                               seconds: 0, artworkURL: w.artworkURL, artworkData: w.artworkData),
                                               size: 64, palette: p)
                                        .frame(width: 64, height: 64)
                                        .onTapGesture {
                                            if let s = w.bandcampItemURL, let url = URL(string: s) { openURL(url) }
                                        }
                                    Text(w.title).scaledFont(10).foregroundStyle(p.muted).lineLimit(1).frame(width: 64)
                                }
                            }
                        }.padding(.horizontal, 2)
                    }
                }
            }
        }
    }

    // MARK: Persona

    private func personaCard(_ r: Recap) -> some View {
        let persona = r.persona
        return HStack(spacing: Space.s4) {
            Image(systemName: persona.symbol)
                .scaledFont(24, weight: .semibold).foregroundStyle(p.accent)
                .frame(width: 52, height: 52)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text("IN \(r.shortPeriod.uppercased()) YOU WERE").scaledFont(10, weight: .bold).kerning(1.4).foregroundStyle(p.muted2)
                Text(persona.title).scaledFont(20, weight: .heavy).foregroundStyle(p.text)
                Text(persona.blurb).scaledFont(12).foregroundStyle(p.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: Top 5

    private func topFiveCard(_ r: Recap) -> some View {
        card("Most played") {
            VStack(spacing: Space.s3) {
                ForEach(Array(r.top(5).enumerated()), id: \.element.id) { i, it in
                    HStack(spacing: Space.s3) {
                        Text("\(i + 1)").scaledFont(15, weight: .heavy).foregroundStyle(p.muted2)
                            .frame(width: 18, alignment: .trailing)
                        RecapCover(item: it, size: 40, palette: p).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(it.title).scaledFont(13, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                            Text(it.artist).scaledFont(11).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text("\(it.plays) play\(it.plays == 1 ? "" : "s")")
                            .scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
                    }
                    .contentShape(Rectangle())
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
                            Text(g.name).scaledFont(12, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                            Spacer()
                            Text("\(g.plays)").scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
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
        return card("Your top album each month · tap one to open it") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: Space.s3) {
                    ForEach(r.months) { mt in
                        VStack(spacing: 6) {
                            Button { select(YearMonth(year: r.year, month: mt.month)) } label: {
                                RecapCover(item: mt.item, size: 72, palette: p).frame(width: 72, height: 72)
                            }
                            .buttonStyle(.soft)
                            .accessibilityLabel("See your \(SmartRule.monthName(mt.month)) recap")
                            Text(names[mt.month]).scaledFont(11, weight: .bold).foregroundStyle(p.muted2)
                            Text(mt.item.title).scaledFont(10).foregroundStyle(p.muted)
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
                    .scaledFont(12).foregroundStyle(p.muted)
            } else {
                let cols = Array(repeating: GridItem(.flexible(), spacing: Space.s3), count: 3)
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
                Text("\(now)").scaledFont(22, weight: .heavy).foregroundStyle(p.text)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if diff != 0 {
                    Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                        .scaledFont(11, weight: .bold)
                        .foregroundStyle(up ? p.accent : p.muted2)
                }
            }
            Text("\(label) · \(text)").scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Month only — day by day

    private func calendarCard(_ r: Recap) -> some View {
        let cal = Calendar.current
        let first = cal.date(from: DateComponents(year: r.year, month: r.month, day: 1)) ?? Date()
        let dayCount = cal.range(of: .day, in: .month, for: first)?.count ?? 30
        // Leading blanks so day 1 sits under its weekday (respecting the locale's first weekday).
        let lead = (cal.component(.weekday, from: first) - cal.firstWeekday + 7) % 7
        let symbols = cal.veryShortStandaloneWeekdaySymbols
        let headers = (0..<7).map { symbols[(cal.firstWeekday - 1 + $0) % 7] }
        let maxMin = max(1, r.dailyMinutes.values.max() ?? 1)
        let busiest = r.dailyMinutes.max { $0.value < $1.value }?.key
        let cols = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

        return card("Day by day") {
            VStack(alignment: .leading, spacing: Space.s3) {
                // One ForEach with distinct ids: separate ForEach(Int) groups collide in a grid
                // (weekday 0…6 vs day 1…6) and drop cells.
                LazyVGrid(columns: cols, spacing: 6) {
                    ForEach(0..<7, id: \.self) { i in
                        Text(headers[i]).scaledFont(10, weight: .bold).foregroundStyle(p.muted2)
                            .id("h\(i)")
                    }
                    ForEach(0..<(lead + dayCount), id: \.self) { slot in
                        let day = slot - lead + 1
                        if day < 1 { Color.clear.frame(height: 36) } else { dayCell(r, day: day, maxMin: maxMin, busiest: busiest) }
                    }
                    .id("days")
                }
                .sensoryFeedback(.selection, trigger: pinnedDay)
                Text("Listened \(r.dailyMinutes.count) of \(dayCount) days · tap a day")
                    .scaledFont(12, weight: .semibold).foregroundStyle(p.muted)
                if let day = pinnedDay ?? busiest {
                    Divider().overlay(p.edgeSoft)
                    dayDetail(r, day: day, isBusiest: day == busiest)
                }
            }
        }
    }

    private func dayCell(_ r: Recap, day: Int, maxMin: Double, busiest: Int?) -> some View {
        let mins = r.dailyMinutes[day] ?? 0
        let level = mins > 0 ? 0.18 + 0.82 * (mins / maxMin) : 0
        let shown = (pinnedDay ?? busiest) == day
        return Button { withAnimation(.easeOut(duration: 0.15)) { pinnedDay = day } } label: {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(mins > 0 ? p.accent.opacity(level) : p.glassFill)
                .overlay(
                    Text("\(day)").scaledFont(11, weight: .semibold)
                        .foregroundStyle(level > 0.6 ? p.page : p.muted)
                )
                // The day shown in the detail strip gets a ring.
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(p.text, lineWidth: shown && mins > 0 ? 2 : 0)
                    .padding(-3))
                .frame(height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(mins == 0)
        .accessibilityLabel(mins > 0 ? "\(SmartRule.monthName(r.month ?? 1)) \(day), \(Self.duration(mins))"
                                     : "\(SmartRule.monthName(r.month ?? 1)) \(day), no listening")
        .accessibilityAddTraits(shown ? .isSelected : [])
    }

    /// "Saturday, October 4 · 4 h 6 min" and the day's top 3 albums.
    private func dayDetail(_ r: Recap, day: Int, isBusiest: Bool) -> some View {
        let date = Calendar.current.date(from: DateComponents(year: r.year, month: r.month, day: day))
        let title = date.map { $0.formatted(.dateTime.weekday(.wide).month(.wide).day()) } ?? "\(day)"
        let albums = r.dailyTop[day] ?? []
        return VStack(alignment: .leading, spacing: Space.s3) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s2) {
                Text(title).scaledFont(14, weight: .bold).foregroundStyle(p.text)
                Text("· \(Self.duration(r.dailyMinutes[day] ?? 0))").scaledFont(13, weight: .semibold).foregroundStyle(p.muted)
                Spacer(minLength: 0)
                if isBusiest {
                    Text("BUSIEST DAY").scaledFont(9, weight: .bold).kerning(1)
                        .foregroundStyle(p.accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().strokeBorder(p.accent.opacity(0.6), lineWidth: 1))
                }
            }
            ForEach(albums) { d in
                Button { openInsight(d.item) } label: {
                    HStack(spacing: Space.s3) {
                        RecapCover(item: d.item, size: 40, palette: p).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.item.title).scaledFont(13, weight: .semibold).foregroundStyle(p.text).lineLimit(1)
                            Text(d.item.artist).scaledFont(11).foregroundStyle(p.muted).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        Text(Self.duration(d.minutes)).scaledFont(11, weight: .semibold).foregroundStyle(p.muted2)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// "48 min" / "2 h 10 min".
    private static func duration(_ minutes: Double) -> String {
        let m = Int(minutes.rounded())
        return m < 60 ? "\(m) min" : (m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min")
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
                .scaledFont(24, weight: .semibold).foregroundStyle(p.accent)
                .frame(width: 52, height: 52)
                .background(Circle().fill(p.glassFill))
                .overlay(Circle().strokeBorder(p.edgeSoft, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text("AROUND THE WORLD").scaledFont(10, weight: .bold).kerning(1.4).foregroundStyle(p.muted2)
                Text(geo.count == 1 ? "1 country" : "\(geo.count) countries")
                    .scaledFont(20, weight: .heavy).foregroundStyle(p.text)
                Text("Most from \(geo.top).").scaledFont(12).foregroundStyle(p.muted)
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
            Text(r.month == nil ? "KEEP THE YEAR" : "KEEP THE MONTH").scaledFont(11, weight: .bold).kerning(1.5).foregroundStyle(p.accent)
            Text("Save your \(r.shortPeriod) in a playlist")
                .scaledFont(18, weight: .heavy).foregroundStyle(p.text)
            Text("The tracks you played most \(r.thisPeriod), in one place — ready to play anytime.")
                .scaledFont(12).foregroundStyle(p.muted)
                .fixedSize(horizontal: false, vertical: true)
            // Side by side when they fit, stacked on a narrow phone ("Save September playlist").
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Space.s3) { saveButton(r); mixButton(r) }
                VStack(alignment: .leading, spacing: Space.s3) { saveButton(r); mixButton(r) }
            }
            #if os(macOS)
            if savedPlaylist {
                Button { withAnimation(.easeInOut(duration: 0.15)) { state.screen = .playlists } } label: {
                    Text("Open playlists →").scaledFont(12, weight: .semibold).foregroundStyle(p.accent)
                }
                .buttonStyle(.plain)
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.accent.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
    }

    private func saveButton(_ r: Recap) -> some View {
        Button {
            state.saveRecapPlaylist(r)
            withAnimation(.easeOut(duration: 0.15)) { savedPlaylist = true }
        } label: {
            Label(savedPlaylist ? "Saved to playlists" : "Save \(r.shortPeriod) playlist",
                  systemImage: savedPlaylist ? "checkmark" : "square.and.arrow.down")
                .scaledFont(13, weight: .bold).foregroundStyle(p.accentInk)
                #if os(macOS)
                .padding(.vertical, 11).padding(.horizontal, Space.s5)
                .background(Capsule().fill(p.accent))
                #endif
        }
        #if os(iOS)
        .buttonStyle(.glassProminent).tint(p.accent).controlSize(.large)
        #else
        .buttonStyle(.soft)
        #endif
        .disabled(savedPlaylist)
    }

    private func mixButton(_ r: Recap) -> some View {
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
                    Text("Building your mix…").scaledFont(13, weight: .bold)
                } else {
                    Label("Play the mix", systemImage: "play.fill").scaledFont(13, weight: .bold)
                }
            }
            .foregroundStyle(p.text)
            #if os(macOS)
            .padding(.vertical, 11).padding(.horizontal, Space.s5)
            .background(Capsule().fill(p.glassFill))
            .overlay(Capsule().strokeBorder(p.edgeSoft, lineWidth: 1))
            #endif
        }
        #if os(iOS)
        .buttonStyle(.glass).controlSize(.large)
        #else
        .buttonStyle(.soft)
        #endif
        .disabled(loadingMix)
    }

    // MARK: Card shell

    private func card<V: View>(_ title: String, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: Space.s3) {
            Text(title.uppercased()).scaledFont(11, weight: .bold).kerning(1.5).foregroundStyle(p.muted2)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Space.s5)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(p.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(p.edgeSoft, lineWidth: 1))
    }

    // MARK: The rotating cover globe

    private func spiral(_ recap: Recap, area: CGSize) -> some View {
        let items = Array(recap.items.prefix(150))
        let count = max(1, items.count)
        let maxPlays = Double(items.first?.plays ?? 1)
        let side = min(area.width, area.height)
        let center = CGPoint(x: area.width / 2, y: area.height / 2)

        let placements: [Placement] = items.enumerated().map { i, item in
            Placement(item: item, rank: i + 1, position: .zero, size: 0)
        }

        // Arrival: covers start arranged as the year's digits, then flow onto the sphere.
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

        // Fibonacci sphere → a slowly rotating globe of covers.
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
            let phi = t * 0.03 + extraYaw
            (x, z) = (x * cos(phi) + z * sin(phi), -x * sin(phi) + z * cos(phi))
            var y = yy
            let pt = max(-1.3, min(0.9, tilt + extraPitch))
            (y, z) = (y * cos(pt) - z * sin(pt), y * sin(pt) + z * cos(pt))
            let scale = persp / (persp - z)
            return (CGPoint(x: center.x + CGFloat(x) * sphereR * CGFloat(scale),
                            y: center.y + CGFloat(y) * sphereR * CGFloat(scale)),
                    CGFloat(scale), z)
        }
        func slotY(_ j: Int) -> Double { 1 - Double(j) / Double(max(1, count - 1)) * 2 }
        let equatorSlot = (0..<count).sorted { abs(slotY($0)) < abs(slotY($1)) }

        let liveYaw = yaw + Double(sphereDrag.width) * 0.008
        let livePitch = pitch + Double(sphereDrag.height) * 0.008

        return TimelineView(.animation) { tl in
            let t = tl.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(placements) { pl in
                    let i = pl.rank - 1
                    let frac = maxPlays > 0 ? Double(pl.item.plays) / maxPlays : 0
                    let proj = project(equatorSlot[i], t, liveYaw, livePitch)
                    let sz = proj.scale * baseCover * CGFloat(0.85 + 0.3 * frac) * (0.34 + 0.66 * e)
                    let start = startPoint(i)
                    let pos = CGPoint(x: start.x + (proj.pt.x - start.x) * e,
                                      y: start.y + (proj.pt.y - start.y) * e)
                    let backDim = 0.5 + 0.5 * ((proj.z + 1) / 2)
                    RecapCover(item: pl.item, size: sz, palette: p)
                        .frame(width: sz, height: sz)
                        .opacity(backDim * Double(0.35 + 0.65 * e))
                        .position(pos)
                        .zIndex(proj.z * 100)
                        .onTapGesture { openInsight(pl.item) }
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
        }
    }

    private struct Placement: Identifiable {
        let item: RecapItem
        let rank: Int
        let position: CGPoint
        let size: CGFloat
        var id: String { item.id }
    }

    private func topBar(recap: Recap) -> some View {
        VStack {
            ZStack {
                HStack(spacing: Space.s3) {
                    IconButton(system: "xmark") { closeRecap() }
                    Spacer()
                    if !recap.isEmpty {
                        IconButton(system: "square.and.arrow.up") { sharePoster(recap) }
                            .accessibilityLabel("Share recap poster")
                    }
                }
                scopePicker
            }
            .padding(Space.s5)
            Spacer()
        }
    }

    /// Render the recap as a PNG poster and hand it to the system share sheet.
    @MainActor private func sharePoster(_ recap: Recap) {
        Task { @MainActor in
            guard let data = await posterPNG(recap) else { return }
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("cabin-recap-\(recap.periodName.replacingOccurrences(of: " ", with: "-")).png")
            do { try data.write(to: url, options: .atomic) } catch { return }
            PlatformShare.present([url])
        }
    }

    /// Share the recap *link* — the same web page the Mac's Share sends (short iCloud link, or the
    /// self-contained one offline) — with the rendered poster as the share sheet's preview.
    @MainActor private func shareLink(_ recap: Recap) {
        guard !sharing else { return }
        sharing = true
        let name = shareWithName ? state.profile.name : ""
        Task { @MainActor in
            async let link = RecapShare.link(for: recap, name: name)
            let png = await posterPNG(recap)
            let url = await link
            sharing = false
            guard let url else { return }
            #if canImport(UIKit)
            let title = "My \(recap.periodName) on Cabin"
            PlatformShare.present([RecapLinkItem(url: url, title: title, poster: png.flatMap { UIImage(data: $0) })])
            #else
            PlatformShare.present([url])
            #endif
        }
    }

    /// The recap poster as PNG. Covers load asynchronously, but `ImageRenderer` draws in one pass —
    /// so fetch the poster's artwork first and hand it in.
    @MainActor private func posterPNG(_ recap: Recap) async -> Data? {
        var images: [String: PlatformImage] = [:]
        await withTaskGroup(of: (String, PlatformImage?).self) { group in
            for it in recap.items.prefix(RecapPoster.maxCovers) {
                group.addTask { (it.id, await RecapCover.loadImage(it, maxPixel: 480)) }
            }
            for await (id, img) in group { if let img { images[id] = img } }
        }
        let poster = RecapPoster(recap: recap, palette: p, profile: state.profile, images: images)
            .frame(width: RecapPoster.size.width, height: RecapPoster.size.height)
        let renderer = ImageRenderer(content: poster)
        renderer.scale = 2
        return renderer.pngData()
    }

    private var empty: some View {
        VStack(spacing: Space.s4) {
            // Keep the navigator so an empty period isn't a dead end.
            if !periods.isEmpty { periodNavigator.padding(.bottom, Space.s5) }
            Image(systemName: "sparkles")
                .scaledFont(40, weight: .light)
                .foregroundStyle(p.muted)
            Text("Your \(selectedMonth.map { "\(SmartRule.monthName($0)) \(selectedYear)" } ?? String(selectedYear)) recap is still empty")
                .scaledFont(18, weight: .bold)
                .foregroundStyle(p.text)
            Text("Play some music and your most-listened covers\nwill bloom into a poster here.")
                .multilineTextAlignment(.center)
                .scaledFont(13)
                .foregroundStyle(p.muted)
        }
    }

}

/// A number that counts up from zero on appear — the celebratory flourish on the headline minutes.
private struct CountingNumber: View {
    let target: Int
    @State private var shown = 0

    var body: some View {
        Text(shown.formatted())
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

/// "How you listened to this album" — the sheet shown when you tap a cover/row in the recap.
#if os(iOS)
/// iOS: an album's "how you listened" card as a native sheet — standard title, Close and Open
/// Album in the bar, and an inset-grouped list with Dynamic Type.
private struct AlbumInsightSheet: View {
    let insight: AlbumInsight
    /// nil when the album isn't in the library or can't play — the Play button is hidden.
    var onPlay: (() -> Void)?
    var onOpen: () -> Void
    var onClose: () -> Void
    @Environment(\.palette) private var p

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: Space.s4) {
                        RecapCover(item: insight.asRecapItem, size: 72, palette: p)
                            .frame(width: 72, height: 72)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(insight.title).font(.headline).lineLimit(2)
                            Text(insight.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if let onPlay {
                            Button(action: onPlay) {
                                Image(systemName: "play.fill").font(.title3)
                                    .foregroundStyle(p.accentInk)
                                    .frame(width: 32, height: 32)
                            }
                            .buttonStyle(.glassProminent)
                            .buttonBorderShape(.circle)
                            .accessibilityLabel("Play \(insight.title)")
                        }
                    }
                    .padding(.vertical, 4)

                    HStack(spacing: 0) {
                        stat("\(insight.plays)", insight.plays == 1 ? "Play" : "Plays")
                        Divider()
                        stat("\(insight.minutes)", "Minutes")
                        Divider()
                        stat("\(insight.longestStreak)", "Day Streak")
                    }
                    .padding(.vertical, 6)
                }

                Section {
                    if let t = insight.topTrack {
                        LabeledContent("Favourite Track") {
                            Text(insight.topTrackPlays > 0 ? "\(t) · \(insight.topTrackPlays)×" : t).lineLimit(1)
                        }
                    }
                    if let m = insight.peakMonth, (1...12).contains(m) {
                        LabeledContent("Played Most In", value: SmartRule.monthName(m))
                    }
                    if let d = insight.firstListen {
                        LabeledContent("First Heard", value: d.formatted(date: .abbreviated, time: .omitted))
                    }
                    if let d = insight.lastListen, insight.plays > 1 {
                        LabeledContent("Last Heard", value: d.formatted(date: .abbreviated, time: .omitted))
                    }
                }

            }
            .listStyle(.insetGrouped)
            .navigationTitle("How You Listened")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(role: .close, action: onClose) }
                if insight.albumID != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open", action: onOpen).accessibilityLabel("Open album")
                    }
                }
            }
        }
        .tint(p.accent)
        .preferredColorScheme(p.scheme)   // sheets don't inherit the app's appearance
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).font(.title2.weight(.bold)).monospacedDigit()
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
#endif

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
                    Text("HOW YOU LISTENED").scaledFont(10, weight: .bold).kerning(1.4).foregroundStyle(p.muted2)
                    Text(insight.title).scaledFont(17, weight: .bold).foregroundStyle(p.text)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Text(insight.artist).scaledFont(12).foregroundStyle(p.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                IconButton(system: "xmark", action: onClose)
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
                    Text("Open album").scaledFont(13, weight: .bold)
                        .foregroundStyle(p.accentInk)
                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                        .background(Capsule().fill(p.accent))
                }
                .buttonStyle(.soft(press: Press.large))
            }
            Spacer(minLength: 0)
        }
        .padding(Space.s6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.page.ignoresSafeArea())
    }

    private func numTile(_ value: String, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value).scaledFont(22, weight: .heavy).foregroundStyle(p.text)
            Text(label).scaledFont(10, weight: .semibold).foregroundStyle(p.muted2)
        }
        .frame(maxWidth: .infinity).padding(.vertical, Space.s3)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(p.glassFill))
    }

    private func factRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: Space.s3) {
            Text(label).scaledFont(12).foregroundStyle(p.muted2)
            Spacer(minLength: Space.s3)
            Text(value).scaledFont(12, weight: .semibold).foregroundStyle(p.text)
                .lineLimit(1).truncationMode(.tail)
        }
        .padding(.horizontal, Space.s4).padding(.vertical, 10)
    }
}

/// The self-contained poster that gets rendered to PNG. Takes an explicit palette so
/// it renders correctly through ImageRenderer (which is outside the view environment).
struct RecapPoster: View {
    let recap: Recap
    let palette: Palette
    var profile: Profile = Profile()
    /// Pre-loaded artwork by item id (the renderer can't wait for async loads).
    var images: [String: PlatformImage] = [:]

    static let size = CGSize(width: 1000, height: 1220)
    /// How many covers to place — enough to feel abundant, few enough to stay legible.
    static let maxCovers = 150

    private var placements: [Placement] {
        let items = Array(recap.items.prefix(Self.maxCovers))
        let maxPlays = Double(items.first?.plays ?? 1)
        let golden = 137.50776 * Double.pi / 180
        let spacing: CGFloat = 30
        let center = CGPoint(x: Self.size.width / 2, y: 470)

        return items.enumerated().map { i, item in
            let r = spacing * CGFloat((Double(i)).squareRoot())
            let a = Double(i) * golden
            let pos = CGPoint(x: center.x + r * CGFloat(cos(a)),
                              y: center.y + r * CGFloat(sin(a)))
            let frac = maxPlays > 0 ? Double(item.plays) / maxPlays : 0
            let s = 26 + CGFloat(pow(frac, 0.6)) * 66   // 26…92 pt, biggest = most played
            return Placement(item: item, position: pos, size: s)
        }
    }

    /// Too few albums for a spiral (it just looks like one lonely tile) — show a
    /// clean lineup with a "keep listening" nudge instead.
    private var isSparse: Bool { recap.items.count <= 5 }

    var body: some View {
        ZStack {
            palette.page

            if isSparse {
                sparseCovers
            } else {
                // Covers: draw outer (small) first so the biggest, most-played sits on top.
                ForEach(placements.reversed()) { pl in
                    RecapCover(item: pl.item, size: pl.size, palette: palette, preloaded: images[pl.item.id])
                        .frame(width: pl.size, height: pl.size)
                        .position(pl.position)
                }
            }

            VStack {
                header
                Spacer()
                footer
            }
            .padding(Space.s7)
        }
        .frame(width: Self.size.width, height: Self.size.height)
    }

    private var sparseCovers: some View {
        VStack(spacing: Space.s6) {
            HStack(alignment: .top, spacing: Space.s4) {
                ForEach(Array(recap.items.prefix(5))) { item in
                    VStack(spacing: 10) {
                        RecapCover(item: item, size: 150, palette: palette, preloaded: images[item.id])
                            .frame(width: 150, height: 150)
                        Text(item.title)
                            .scaledFont(12, weight: .semibold)
                            .foregroundStyle(palette.text)
                            .lineLimit(1).truncationMode(.tail)
                        Text("\(item.plays) play\(item.plays == 1 ? "" : "s")")
                            .scaledFont(11, weight: .semibold)
                            .foregroundStyle(palette.muted2)
                    }
                    .frame(width: 150)
                }
            }
            Text("Just getting started — keep listening and your \(recap.shortPeriod) poster fills in.")
                .scaledFont(14, weight: .medium)
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
    }

    private var header: some View {
        VStack(spacing: Space.s3) {
            if let img = profile.avatarImage {
                Image(platformImage: img).resizable().scaledToFill()
                    .frame(width: 64, height: 64).clipShape(Circle())
                    .overlay(Circle().strokeBorder(palette.edge, lineWidth: 1))
            }
            Text(profile.hasName
                 ? "\(profile.name.uppercased()) · \(recap.periodName.uppercased())"
                 : "YOUR \(recap.periodName.uppercased())")
                .scaledFont(13, weight: .bold).kerning(3)
                .foregroundStyle(palette.muted)
            Text("in covers")
                .scaledFont(40, weight: .heavy)
                .foregroundStyle(palette.text)
            HStack(spacing: Space.s2) {
                statPill("\(recap.albumCount) album\(recap.albumCount == 1 ? "" : "s")")
                statPill(timeText)
                if let top = recap.topArtist { statPill("Top · \(top)") }
            }
        }
    }

    /// Hours once there's at least one; minutes below that so short years don't read "0 h".
    private var timeText: String {
        if recap.totalSeconds >= 3600 { return "\(Int(recap.totalHours.rounded())) h" }
        return "\(max(1, Int((recap.totalSeconds / 60).rounded()))) min"
    }

    private var footer: some View {
        VStack(spacing: 4) {
            if let top = recap.items.first {
                Text("Most played — \(top.title) · \(top.artist)")
                    .scaledFont(12, weight: .semibold)
                    .foregroundStyle(palette.muted)
            }
            Text("cabin.fm")
                .scaledFont(11, weight: .bold).kerning(1.5)
                .foregroundStyle(palette.muted2)
        }
    }

    private func statPill(_ text: String) -> some View {
        Text(text)
            .scaledFont(12, weight: .bold).kerning(0.3)
            .padding(.vertical, 6).padding(.horizontal, 14)
            .foregroundStyle(palette.text)
            .background(Capsule().fill(palette.glassFill))
            .overlay(Capsule().strokeBorder(palette.edgeSoft, lineWidth: 1))
    }

    private struct Placement: Identifiable {
        let item: RecapItem
        let position: CGPoint
        let size: CGFloat
        var id: String { item.id }
    }
}

/// One cover in the spiral: remote artwork with a monochrome fallback.
private struct RecapCover: View {
    let item: RecapItem
    let size: CGFloat
    let palette: Palette
    /// Already-decoded art (the share poster) — shown as-is, no async load.
    var preloaded: PlatformImage? = nil
    /// Decoded off-main and cached — never in `body`, which the cover globe re-runs every frame.
    @State private var image: PlatformImage?

    private var corner: CGFloat { max(4, size * 0.14) }
    /// Decode near the size shown (bucketed, so an animating size doesn't re-trigger loads).
    private var maxPixel: CGFloat { size <= 64 ? 192 : size <= 160 ? 480 : 900 }
    private var artKey: String { "\(item.id)|\(item.artworkData?.count ?? 0)|\(item.artworkURL?.absoluteString ?? "")|\(Int(maxPixel))" }

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(palette.glassFill)
            .overlay {
                if let image = preloaded ?? image {
                    Image(platformImage: image).resizable().scaledToFill()
                }
            }
            // Clip the square, not the image: a filled non-square cover overflows its overlay.
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(palette.edgeSoft, lineWidth: 1))
            // Shadows render offscreen per view — only worth it on the big covers.
            .shadow(color: .black.opacity(size >= 100 ? 0.18 : 0), radius: size * 0.06, y: size * 0.03)
            .task(id: artKey) {
                guard preloaded == nil else { return }
                image = await Self.loadImage(item, maxPixel: maxPixel)
            }
    }

    static func loadImage(_ item: RecapItem, maxPixel: CGFloat) async -> PlatformImage? {
        if let data = item.artworkData {
            if let id = item.albumID { return await ArtworkCache.embedded(id: id, data: data, maxPixel: maxPixel) }
            return await Task.detached(priority: .userInitiated) { downsample(data, maxPixel: maxPixel) }.value
        }
        if let url = item.artworkURL { return await ArtworkCache.remote(url, maxPixel: maxPixel) }
        return nil
    }
}
