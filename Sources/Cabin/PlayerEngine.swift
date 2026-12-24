import SwiftUI
import AVFoundation
import CabinCore

private let volumeKey = "cabin.volume"
private let djModeKey = "cabin.djMode"
private let djPitchKey = "cabin.djPitch"
private let djReverbKey = "cabin.djReverb"
private let transitionModeKey = "cabin.transitionMode"

/// How one track flows into the next.
enum TransitionMode: String, CaseIterable, Identifiable {
    case off, crossfade
    var id: String { rawValue }
    var label: String {
        switch self {
        case .off:        "Off"
        case .crossfade:  "Crossfade"
        }
    }
    var blurb: String {
        switch self {
        case .off:        "Hard cut between tracks"
        case .crossfade:  "Equal-power overlap between tracks"
        }
    }
}

/// Audio playback over a track queue. Normal playback uses AVPlayer (handles local files
/// and remote streams). In DJ mode, local tracks play through `VarispeedPlayer`
/// (AVAudioEngine) so the speed/pitch can be bent live with no dropouts.
///
/// When a transition mode is on, the end of each track overlaps the next via a second
/// AVPlayer deck (`deckB`) with an equal-power volume ramp.
/// Holds just the moving playhead (position + track length). Split out of `PlayerEngine` so the
/// ~5–10 Hz position updates only invalidate views that actually show progress — not `RootView`
/// (the top of the tree) or the whole collection subtree, which observe `PlayerEngine` for other
/// reasons and used to re-render on every tick.
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
    var progress: Double { duration > 0 ? min(1, time / duration) : 0 }
}

@MainActor
final class PlayerEngine: ObservableObject {
    @Published var queue: [Track] = []
    @Published var index = 0
    @Published var isPlaying = false
    /// The current stream is waiting on the network (AVPlayer `.waitingToPlayAtSpecifiedRate`).
    @Published private(set) var isBuffering = false
    /// An album whose tracks are still being fetched before playback can start (set by AppState).
    @Published var loadingAlbumID: UUID?
    /// Something was asked to play but no sound yet: tracks still resolving, or the stream still
    /// buffering. Play buttons show a spinner meanwhile, so a slow Bandcamp doesn't look like a
    /// dead button (and a second click doesn't restart the wait).
    var isLoading: Bool { loadingAlbumID != nil || (isPlaying && isBuffering) }
    /// The playhead lives on a separate observable (see `PlaybackClock`). `currentTime`/`duration`
    /// proxy to it so all existing call sites are unchanged, but the engine itself no longer
    /// republishes at the position-update rate.
    let clock = PlaybackClock()
    var currentTime: Double { get { clock.time } set { clock.time = newValue } }
    var duration: Double { get { clock.duration } set { clock.duration = newValue } }
    // Restored from the last session (0.8 on first launch). Audio updates apply live on every
    // change; the UserDefaults write is debounced so a slider drag doesn't fire dozens of
    // synchronous main-thread persists per second (it only needs to survive to next launch).
    @Published var volume: Double = UserDefaults.standard.object(forKey: volumeKey) as? Double ?? 0.8 {
        didSet {
            vari.volume = Float(outVolume)
            // During a crossfade the fade timer owns both decks' volumes (it ramps toward
            // `volume`); setting them here would fight the ramp.
            if !crossfading { player?.volume = Float(outVolume) }
            persistVolumeDebounced()
        }
    }
    private var volumePersistWork: DispatchWorkItem?
    private func persistVolumeDebounced() {
        volumePersistWork?.cancel()
        let v = volume
        let work = DispatchWorkItem { UserDefaults.standard.set(v, forKey: volumeKey) }
        volumePersistWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
    /// Whether the full-window Now Playing screen is showing.
    @Published var expanded = false
    /// Whether the fullscreen "art mode" (screensaver-style cover display) is showing.
    @Published var artMode = false

    // MARK: Slowed + Reverb (DJ mode — varispeed speed + separate pitch shift + reverb tail)
    /// When on, local tracks play via the varispeed engine so `speed` bends tempo *and*
    /// pitch (chopped-&-screwed when slowed), plus an optional independent `pitch` shift and
    /// a `reverbMix` tail, all live. Persisted across launches.
    @Published var djMode: Bool = UserDefaults.standard.bool(forKey: djModeKey) {
        didSet {
            UserDefaults.standard.set(djMode, forKey: djModeKey)
            if !djMode { speed = 1.0 }
            switchEngineForDJChange()
        }
    }
    /// Playback speed multiplier (1.0 = normal). Only meaningful in DJ mode.
    @Published var speed: Double = 1.0 { didSet { switchEngineForDJChange() } }
    /// Extra pitch shift in semitones on top of the speed-coupled drop (0 = none). Applies to
    /// the varispeed engine only (downloaded files); AVPlayer streams get the speed drop alone.
    @Published var pitch: Double = UserDefaults.standard.double(forKey: djPitchKey) {
        didSet { UserDefaults.standard.set(pitch, forKey: djPitchKey); switchEngineForDJChange() }
    }
    /// Reverb wet/dry mix, 0 (dry) … 100 (fully wet). Varispeed engine only.
    @Published var reverbMix: Double = UserDefaults.standard.double(forKey: djReverbKey) {
        didSet { UserDefaults.standard.set(reverbMix, forKey: djReverbKey); switchEngineForDJChange() }
    }

    /// Push pitch + reverb to the varispeed engine. With DJ mode off the engine may still be
    /// carrying the current track (we don't swap engines mid-track — that's an audible cut), so
    /// the effects are driven to neutral instead; the user's dialled-in values are kept for later.
    private func applyFX() {
        vari.pitchSemitones = djMode ? pitch : 0
        vari.reverbMix = djMode ? reverbMix : 0
    }

    // MARK: Transitions (crossfade)
    @Published var transitionMode: TransitionMode =
        // (Beat-match is gone: whoever used it keeps the crossfade it was made of.)
        UserDefaults.standard.string(forKey: transitionModeKey)
            .map { $0 == "beatmatch" ? .crossfade : TransitionMode(rawValue: $0) ?? .off } ?? .off {
        didSet { UserDefaults.standard.set(transitionMode.rawValue, forKey: transitionModeKey) }
    }
    /// Overlap length when crossfading, in seconds.
    var crossfadeSeconds: Double = 6
    /// Radio's "Auto-DJ continuous mix" — forces a crossfade while a station plays,
    /// without changing the user's saved `transitionMode`. Set by AppState on start/stop radio.
    @Published var autoDJ = false

    /// The transition mode actually applied — Auto-DJ (radio) overrides to a crossfade.
    private var effectiveTransition: TransitionMode { autoDJ ? .crossfade : transitionMode }

    // MARK: Equalizer (10-band, applied via an MTAudioProcessingTap on the AVPlayer path)
    @Published var eqEnabled: Bool = UserDefaults.standard.bool(forKey: "cabin.eqEnabled") {
        didSet { UserDefaults.standard.set(eqEnabled, forKey: "cabin.eqEnabled"); refreshDSP() }
    }
    @Published var eqPresetName: String = UserDefaults.standard.string(forKey: "cabin.eqPreset") ?? EQ.flat.name {
        didSet { UserDefaults.standard.set(eqPresetName, forKey: "cabin.eqPreset"); refreshDSP() }
    }

    // MARK: Room / vinyl DSP (muffle + tube warmth, on the same tap as the EQ)
    @Published var roomEnabled: Bool = UserDefaults.standard.bool(forKey: "cabin.roomEnabled") {
        didSet { UserDefaults.standard.set(roomEnabled, forKey: "cabin.roomEnabled"); refreshDSP() }
    }
    @Published var roomPresetName: String = Room.preset(named: UserDefaults.standard.string(forKey: "cabin.roomPreset") ?? "").name {
        didSet { UserDefaults.standard.set(roomPresetName, forKey: "cabin.roomPreset"); refreshDSP() }
    }
    /// Effect strength for the room DSP, 0 (barely there) … 1 (full). Applied as a wet/dry mix.
    @Published var roomAmount: Double = PlayerEngine.loadRoomAmount() {
        didSet {
            let v = min(1, max(0, roomAmount))
            UserDefaults.standard.set(v, forKey: "cabin.roomAmount")
            let m = roomActive ? Float(v) : 1
            activeEQs.removeAll { $0.eq == nil }
            for box in activeEQs { box.eq?.setAmount(m) }
        }
    }
    private static func loadRoomAmount() -> Double {
        UserDefaults.standard.object(forKey: "cabin.roomAmount") == nil
            ? 1 : min(1, max(0, UserDefaults.standard.double(forKey: "cabin.roomAmount")))
    }
    /// The room profile actually in effect (Off when the feature is disabled).
    var currentRoom: RoomProfile { roomEnabled ? Room.preset(named: roomPresetName) : Room.off }
    private var roomActive: Bool { !currentRoom.isNeutral }
    private var roomMix: Float { roomActive ? Float(min(1, max(0, roomAmount))) : 1 }
    /// Record surface noise under the music, whatever is playing and whichever effect is on.
    @Published var vinylCrackle: Bool = UserDefaults.standard.bool(forKey: "vinylCrackle") {
        didSet { UserDefaults.standard.set(vinylCrackle, forKey: "vinylCrackle"); applyCrackle() }
    }
    /// The recording to mix in, once it's wanted and decoded.
    private var crackle: CrackleLoop? { vinylCrackle ? CrackleLoop.loaded : nil }
    /// Decodes the recording the first time it's needed (here and at launch), then applies it.
    func applyCrackle() {
        if vinylCrackle, CrackleLoop.loaded == nil {
            Task { if await CrackleLoop.load() != nil { refreshDSP() } }
        } else { refreshDSP() }
    }
    /// Anything to process at all? If not, the track plays without our tap.
    /// An enabled EQ keeps its tap even while flat: going Flat → a boost then just pushes new
    /// coefficients (no re-cue hiccup on the first drag).
    private var dspActive: Bool { eqEnabled || eqPageOpen || eqPreviewGains != nil || roomActive || crackle != nil }

    // MARK: Hear it (Effects › Equalizer): audition a band

    /// The Equalizer page is up: keep the tap on so auditions and the on/off switch (compare with
    /// the original) are coefficient pushes, never a re-cue. Opening it with the EQ and every effect
    /// off attaches the tap once; closing it leaves the tap until the next song.
    var eqPageOpen = false {
        didSet {
            guard eqPageOpen != oldValue else { return }
            if eqPageOpen { refreshDSP() } else { eqAudition = nil }
        }
    }
    /// While set, this band is lifted (+9 dB over the curve, at least +9) so you hear what it does.
    var eqAudition: Int? { didSet { if eqAudition != oldValue { refreshDSP() } } }

    /// Hovering a preset in the right-click Equalizer menu plays it without choosing it.
    var eqPreviewGains: [Float]? { didSet { if eqPreviewGains != oldValue { refreshDSP() } } }

    /// The gains the tap actually plays: the curve (flat when off) or a hovered preset, plus an audition.
    private var liveEQGains: [Float] {
        var g = eqPreviewGains ?? (eqActive ? eqGains : EQ.flat.gains)
        if let b = eqAudition, g.indices.contains(b) { g[b] = min(12, max(g[b] + 9, 9)) }
        return g
    }

    /// The user's hand-tuned band gains (dB), used when the preset is "Custom".
    @Published var eqCustomGains: [Float] = PlayerEngine.loadCustomGains()
    /// Supplies the now-playing album's genre for the "Auto" EQ preset.
    var currentGenre: (@MainActor () -> String?)?

    /// Whether the current primary item currently carries our EQ tap.
    private var eqAttached = false
    private final class WeakEQ { weak var eq: AudioEQ?; init(_ e: AudioEQ) { eq = e } }
    private var activeEQs: [WeakEQ] = []

    private static func loadCustomGains() -> [Float] {
        let saved = (UserDefaults.standard.string(forKey: "cabin.eqCustom") ?? "")
            .split(separator: ",").compactMap { Float($0) }
        return saved.count == EQ.bands.count ? saved : EQ.flat.gains
    }

    /// The band gains actually in effect: the playing album's kept EQ if it has one, else the
    /// global preset.
    var eqGains: [Float] {
        if let a = albumEQ { return a.preset == "Album" ? a.gains : gains(forPreset: a.preset) }
        return gains(forPreset: eqPresetName)
    }

    private func gains(forPreset name: String) -> [Float] {
        switch name {
        case "Auto":   return EQ.auto(forGenre: currentGenre?() ?? "").gains
        case "Custom": return eqCustomGains
        default:       return EQ.preset(named: name).gains
        }
    }

    // MARK: Per-album EQ ("Keep for this album")

    /// The playing album's kept EQ, loaded when one of its songs starts. nil = the global preset.
    @Published private(set) var albumEQ: AlbumEQ?
    private var albumEQKey: String?
    private var albumEQs: [String: AlbumEQ] = {
        guard let d = UserDefaults.standard.data(forKey: "cabin.eqAlbums"),
              let m = try? JSONDecoder().decode([String: AlbumEQ].self, from: d) else { return [:] }
        return m
    }()
    private var currentAlbumKey: String? { current?.albumID?.uuidString }

    /// The preset in effect right now: the album's ("Album" = its own curve) or the global one.
    var eqActivePreset: String { albumEQ?.preset ?? eqPresetName }

    /// Pick a preset. With an album EQ kept, the album remembers it; otherwise it's the global one.
    /// "Album" keeps the current curve as this album's own. `enable` turns the EQ on (the Equalizer
    /// page and the menu do; Settings has its own switch).
    func selectEQPreset(_ name: String, enable: Bool = false) {
        if enable, !eqEnabled { eqEnabled = true }
        if name == "Album" {
            if albumEQ == nil { keepEQForAlbum(true) }
            if let a = albumEQ, a.preset != "Album" { storeAlbumEQ(AlbumEQ(preset: "Album", gains: eqGains)) }
        } else if albumEQ != nil {
            storeAlbumEQ(AlbumEQ(preset: name, gains: albumEQ?.gains ?? eqGains))
        } else if eqPresetName != name {
            eqPresetName = name
        }
    }

    /// "Keep for this album": on saves the current curve for the playing album (restored whenever
    /// it plays); off forgets it and the album goes back to the global preset.
    func keepEQForAlbum(_ on: Bool) {
        guard let key = currentAlbumKey else { return }
        if on {
            let a = AlbumEQ(preset: eqActivePreset == "Custom" ? "Album" : eqActivePreset, gains: eqGains)
            albumEQKey = key
            if !eqEnabled { eqEnabled = true }
            storeAlbumEQ(a)
        } else {
            albumEQs[key] = nil
            persistAlbumEQs()
            albumEQ = nil
            refreshDSP()
        }
    }

    private func storeAlbumEQ(_ a: AlbumEQ) {
        guard let key = albumEQKey ?? currentAlbumKey else { return }
        albumEQKey = key
        albumEQ = a
        albumEQs[key] = a
        persistAlbumEQs()
        refreshDSP()
    }

    private func persistAlbumEQs() {
        if let d = try? JSONEncoder().encode(albumEQs) { UserDefaults.standard.set(d, forKey: "cabin.eqAlbums") }
    }

    /// A song is starting: load its album's kept EQ (or drop the last album's). Returns whether it
    /// changed; callers that don't build a fresh tap right after refresh the DSP themselves.
    @discardableResult
    private func syncAlbumEQ() -> Bool {
        let key = currentAlbumKey
        albumEQKey = key
        let next = key.flatMap { albumEQs[$0] }
        guard next != albumEQ else { return false }
        albumEQ = next
        return true
    }

    /// Drag a single band — switches to "Custom" (seeded from the current curve), enables the
    /// EQ, and updates the sound live without re-cueing. With an album EQ kept, the album's own
    /// curve is edited instead.
    func setEQBand(_ index: Int, _ db: Float) {
        guard EQ.bands.indices.contains(index) else { return }
        var g = eqGains
        g[index] = db
        setEQGains(g)
    }

    /// Set the whole curve at once: one DSP refresh, not ten. Goes to the album's own curve when
    /// it keeps one, else to the global "Custom".
    func setEQGains(_ gains: [Float]) {
        guard gains.count == EQ.bands.count else { return }
        let g = gains.map { max(-12, min(12, $0)) }
        if !eqEnabled { eqEnabled = true }                       // hear it immediately
        if albumEQ != nil {
            storeAlbumEQ(AlbumEQ(preset: "Album", gains: g))
            return
        }
        eqCustomGains = g
        UserDefaults.standard.set(g.map { String($0) }.joined(separator: ","), forKey: "cabin.eqCustom")
        if eqPresetName != "Custom" { eqPresetName = "Custom" }  // didSet → refreshDSP
        else { refreshDSP() }
    }

    /// Whether the EQ contributes any non-flat gain right now.
    private var eqActive: Bool { eqEnabled && eqGains.contains { abs($0) > 0.01 } }

    /// Result of preparing the EQ/room DSP for an item: no FX wanted, or a tap that must be attached
    /// once the item's audio track has loaded.
    private enum DSPAttach { case none; case pending(AudioEQ, AVAsset) }

    /// Build the EQ/room processor for `item`. The tap needs the item's audio track, which is always
    /// loaded asynchronously (`loadTracks`) — the synchronous accessor blocked the main thread on
    /// remote streams. The caller must attach BEFORE playback starts, because a tap set after an
    /// item begins playing is ignored (this is why FX was silent on instant-start local files).
    private func prepareDSP(for item: AVPlayerItem) -> DSPAttach {
        guard dspActive else { return .none }
        let eq = AudioEQ(gains: liveEQGains,
                         room: roomActive ? currentRoom : Room.off, amount: roomMix)
        eq.setCrackle(crackle)
        activeEQs.removeAll { $0.eq == nil }   // drop drained decks so this can't grow unbounded
        activeEQs.append(WeakEQ(eq))
        return .pending(eq, item.asset)
    }

    /// Load `asset`'s audio track and attach `eq`'s tap to `item`. Returns whether the tap went on.
    private func attachDSP(_ eq: AudioEQ, asset: AVAsset, to item: AVPlayerItem) async -> Bool {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio),
              let track = tracks.first, item.audioMix == nil,
              let mix = eq.audioMix(for: track) else { return false }
        item.audioMix = mix
        return true
    }

    /// Apply an EQ or room change: push new coefficients live if the tap is already (un)attached as
    /// needed, otherwise re-cue the current track to attach/detach the tap.
    private func refreshDSP() {
        applyDSPToVari()
        let want = dspActive
        if want == eqAttached {
            let g = liveEQGains
            let r = roomActive ? currentRoom : Room.off
            let m = roomMix
            activeEQs.removeAll { $0.eq == nil }
            for box in activeEQs { box.eq?.setGains(g); box.eq?.setRoom(r); box.eq?.setAmount(m); box.eq?.setCrackle(crackle) }
        } else if !djActive, let track = activeTrack, player != nil {
            let pos = currentTime, was = isPlaying
            cancelCrossfade()
            teardownAV()
            startAV(track, at: pos, playing: was)
        } else {
            eqAttached = want
        }
    }

    /// The varispeed engine carries its own copy of the EQ/room DSP (see `RoomEffectAU`), so the
    /// Room & vinyl and EQ settings keep working once Slowed + Reverb takes over a track.
    private func applyDSPToVari() {
        guard let dsp = vari.dsp else { return }
        dsp.setGains(liveEQGains)
        dsp.setRoom(roomActive ? currentRoom : Room.off)
        dsp.setAmount(roomMix)
        vari.crackle = crackle
    }

    /// Shuffle picks a random next track; repeat-one replays the current track on end.
    @Published var shuffle = false
    @Published var repeatOne = false
    /// The queue ran out: the last track is still loaded but parked at its end. Play then restarts
    /// it — resuming in place would "play" from the end and do nothing.
    private var playedOut = false

    /// Fired when a track stops being the active one (skipped, advanced, or played out),
    /// reporting how long it actually ran. Wired to listening-history logging in AppState.
    var trackFinished: (@MainActor (Track, _ elapsed: Double, _ duration: Double) -> Void)?

    /// Fired whenever the active track / play state / position changes materially, so the
    /// system Now Playing panel + media keys (see NowPlayingCenter) can be refreshed.
    var nowPlayingChanged: (@MainActor () -> Void)?
    private func pushNowPlaying() { nowPlayingChanged?() }

    /// Fired when the playhead moves to a new track, so radio mode can top up the queue
    /// before it runs dry (see AppState.radioTopUpIfNeeded).
    var queueAdvanced: (@MainActor () -> Void)?
    /// Play was asked for with nothing loaded (the bar, menu, media keys): the app picks up where
    /// you left off (`AppState.playFromIdle`).
    var playFromIdle: (@MainActor () -> Void)?

    /// Surfaces a user-facing playback problem (dead/stalled stream) — wired to a notice.
    var onError: (@MainActor (String) -> Void)?

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var bufferObserver: NSKeyValueObservation?
    private var stallWatchdog: Task<Void, Never>?
    /// The track we've already retried once, so a persistently-dead stream is skipped
    /// (rather than retried forever) on the second failure.
    private var retriedTrackID: UUID?
    private var activeTrack: Track?

    // Second deck + fade state for track-to-track transitions.
    private var deckB: AVPlayer?
    private var fadeTimer: Timer?
    private var fadeStart: Date?
    private var crossfading = false
    /// Whether deck B's EQ/room tap was attached before it started playing (i.e. is audible).
    private var deckBTapLive = false
    private var crossfadeTargetIndex: Int?

    // DJ playback (local files only).
    private let vari = VarispeedPlayer()
    private var djActive = false
    private var positionTimer: Timer?
    /// Coalescing of AVPlayer rate pushes (see `applyRate`).
    private var rateCoalesceTimer: Timer?
    private var lastRatePush = Date.distantPast
    private let rateCoalesceInterval: TimeInterval = 0.3
    private var scrubbing = false
    private var lastAppliedRate: Float = -1
    /// Target of an in-flight AVPlayer seek. While set, the periodic time observer must not
    /// overwrite `currentTime` — a remote seek is async, so the player still reports the OLD
    /// position for a moment, which would snap a just-scrubbed position back.
    private var pendingSeek: Double?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var hasPrev: Bool { index > 0 }
    var hasNext: Bool { index + 1 < queue.count }
    var progress: Double { duration > 0 ? min(1, currentTime / duration) : 0 }

    /// DJ engine applies to this track (local file we can stream through AVAudioEngine).
    /// A DJ effect is actually engaged — not merely the engine toggled on. Only then is a local
    /// file routed through the varispeed engine; otherwise it stays on AVPlayer so the room/EQ FX
    /// tap still applies. (Leaving "Slowed + reverb engine" on used to silently disable FX on every
    /// downloaded/imported track.)
    private var djEngaged: Bool { djMode && (speed != 1.0 || pitch != 0 || reverbMix > 0) }
    private func wantsDJ(_ track: Track) -> Bool { djEngaged && track.streamURL.isFileURL }

    // MARK: Transport

    /// `from`: start that many seconds in (resuming where you left off).
    func play(_ tracks: [Track], startAt i: Int = 0, from time: Double = 0) {
        loadingAlbumID = nil   // whatever plays now supersedes an album still being fetched
        guard !tracks.isEmpty else { return }
        queue = tracks
        index = min(max(0, i), tracks.count - 1)
        startCurrent(at: max(0, time))
    }

    /// Fill in the queue around the track that's already playing — a playlist starts on its
    /// first track as soon as that one resolves, and the rest arrive afterwards. Keeps anything
    /// queued after the current track in the meantime. No-op if playback moved on.
    func fillQueue(_ tracks: [Track], around currentID: UUID, near hint: Int) {
        // The same track can sit in a playlist twice — take the occurrence closest to `hint`.
        guard current?.id == currentID,
              let i = tracks.indices.filter({ tracks[$0].id == currentID })
                  .min(by: { abs($0 - hint) < abs($1 - hint) }) else { return }
        let queuedMeanwhile = Array(queue.dropFirst(index + 1))
        queue = tracks + queuedMeanwhile
        index = i
    }

    func toggle() {
        guard current != nil else { playFromIdle?(); return }
        cancelCrossfade()
        if !isPlaying, playedOut, current != nil { startCurrent(); return }
        if djActive {
            if isPlaying { vari.pause(); isPlaying = false }
            else { isPlaying = true; vari.resume() }
            pushNowPlaying()
            return
        }
        guard let p = player else { if let t = current { play([t]) }; return }
        if isPlaying { p.pause(); isPlaying = false; lastAppliedRate = 0; saveResumePoint() }
        else { isPlaying = true; applyRate() }
        pushNowPlaying()
    }

    // MARK: Queue editing (Up Next, play-next, drag-to-reorder)

    /// Insert tracks right after the current one — they play next. Starts fresh if idle.
    func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty || current == nil { play(tracks); return }
        queue.insert(contentsOf: tracks.map(\.reissued), at: min(index + 1, queue.count))
    }

    /// Append tracks to the end of the queue. Starts fresh if idle.
    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty || current == nil { play(tracks); return }
        queue.append(contentsOf: tracks.map(\.reissued))
    }

    /// Jump straight to a queue position and start it.
    func jump(to i: Int) {
        guard queue.indices.contains(i) else { return }
        index = i
        startCurrent()
    }

    /// Remove a queued track, keeping playback stable. Removing the current track advances.
    func removeFromQueue(at i: Int) {
        guard queue.indices.contains(i) else { return }
        if i == index {
            queue.remove(at: i)
            if queue.isEmpty { clearQueue() }
            else { index = min(index, queue.count - 1); startCurrent() }
        } else {
            queue.remove(at: i)
            if i < index { index -= 1 }
        }
    }

    /// Drag-to-reorder support: move rows and keep the current track pinned under the playhead.
    func moveInQueue(from source: IndexSet, to destination: Int) {
        let currentID = current?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentID, let ni = queue.firstIndex(where: { $0.id == currentID }) { index = ni }
    }

    /// Stop and empty the queue.
    func clearQueue() {
        cancelCrossfade()
        finalizeActive()
        teardownAV(); vari.stop(); stopPositionTimer(); djActive = false
        queue = []; index = 0
        isPlaying = false; currentTime = 0; duration = 0
        pushNowPlaying()
    }

    func next() {
        cancelCrossfade()
        if shuffle, queue.count > 1 {
            var n = index
            while n == index { n = Int.random(in: 0..<queue.count) }
            index = n; startCurrent(); return
        }
        if hasNext { index += 1; startCurrent() }
        else { stopPlayback(); playedOut = true }
    }

    /// A track finished on its own: repeat-one replays it, otherwise advance.
    private func trackEnded() {
        if repeatOne { startCurrent() } else { next() }
    }

    func prev() {
        cancelCrossfade()
        if currentTime > 3 { seek(fraction: 0) }
        else if hasPrev { index -= 1; startCurrent() }
        else { seek(fraction: 0) }
    }

    func seek(fraction: Double) {
        cancelCrossfade()
        guard duration > 0 else { return }
        let t = max(0, min(1, fraction)) * duration
        currentTime = t
        playedOut = false   // scrubbed back into the track: Play resumes from here
        if djActive {
            vari.play(fromSeconds: t)
            if !isPlaying { vari.pause() }
        } else {
            player?.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        }
        pushNowPlaying()
    }

    /// Jump `seconds` forward (or back, negative) within the current song.
    func skip(by seconds: Double) {
        guard duration > 0 else { return }
        seek(fraction: (currentTime + seconds) / duration)
    }

    // MARK: Rate (DJ speed / play-pause)

    /// The AVPlayer rate: DJ speed when playing (else 1.0), 0 when paused. Only ever pushed
    /// once the item is buffered (see `startAV`) — setting a non-1.0 rate on an *unbuffered*
    /// remote stream is what stalls it at 0:00.
    /// Output volume actually applied to the decks — 0 during the muted QA engine test.
    private var outVolume: Double { Self.qaMute ? 0 : volume }
    static var qaMute = false
    /// QA: which engine has the track, and how many AVPlayer rate re-primes happened.
    var qaEngine: String { djActive ? "vari" : "av" }
    private(set) var qaRatePushes = 0

    private var activeRate: Float { isPlaying ? Float(djMode ? speed : 1.0) : 0 }

    /// Push the current speed to whichever engine is active. The varispeed engine bends
    /// pitch live and smoothly; AVPlayer's rate is a best-effort fallback.
    /// AVPlayer re-primes its audio pipeline on *every* rate change — roughly half a second of
    /// silence, and a burst of changes (a slider drag) makes the playhead lurch forward. So while
    /// playing, speed changes are coalesced: the first is applied at once, further ones within
    /// `rateCoalesceInterval` wait and the latest value lands when the burst settles.
    /// Play/pause (to or from rate 0) is always immediate.
    private func applyRate() {
        if djActive { vari.rate = speed; return }
        guard let p = player, !crossfading else { return }   // fade timer owns the rate mid-crossfade
        let target = activeRate
        guard abs(target - lastAppliedRate) > 0.0005 else { return }
        let speedTweak = target > 0 && lastAppliedRate > 0
        if speedTweak, Date().timeIntervalSince(lastRatePush) < rateCoalesceInterval {
            if rateCoalesceTimer == nil {
                rateCoalesceTimer = Timer.scheduledTimer(withTimeInterval: rateCoalesceInterval, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.rateCoalesceTimer = nil
                        self.applyRate()
                    }
                }
            }
            return
        }
        rateCoalesceTimer?.invalidate(); rateCoalesceTimer = nil
        lastAppliedRate = target
        lastRatePush = Date()
        if isPlaying {
            // Only bend pitch (varispeed) while a speed is actually in play. Switching the
            // algorithm is itself a re-prime, so it rides along with the rate change rather than
            // costing a separate cut when DJ mode is merely toggled at 1.0×.
            let algo: AVAudioTimePitchAlgorithm = djMode ? .varispeed : .timeDomain
            if let item = p.currentItem, item.audioTimePitchAlgorithm != algo { item.audioTimePitchAlgorithm = algo }
            p.rate = target
            qaRatePushes += 1
        } else {
            p.pause()
        }
    }

    // MARK: Jog-wheel scrub (drag the disc to rewind / fast-forward)

    /// Silence the active engine while the user drags the disc (the scratch engine makes
    /// the sound). `isPlaying` is left unchanged so playback resumes cleanly on release.
    func beginScrub() {
        cancelCrossfade()
        scrubbing = true
        if djActive { vari.pause() } else { player?.pause(); lastAppliedRate = -1 }
    }

    /// Update the playback position during a scrub (UI + engines follow on release).
    func scrub(to time: Double) {
        guard duration > 0 else { return }
        let t = max(0, min(duration, time))
        currentTime = t
        if !djActive, let p = player {
            pendingSeek = t
            p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] done in
                Task { @MainActor in
                    // Only the latest seek clears the guard; earlier (cancelled) ones don't.
                    guard let self, done, let ps = self.pendingSeek, abs(ps - t) < 0.05 else { return }
                    self.pendingSeek = nil
                }
            }
        }
    }

    /// Resume (only if it was playing) once the disc is released.
    func endScrub(resumePlaying: Bool) {
        scrubbing = false
        if djActive {
            if resumePlaying { vari.play(fromSeconds: currentTime) } else { vari.play(fromSeconds: currentTime); vari.pause() }
        } else if resumePlaying {
            applyRate()
        }
    }

    // MARK: Engine setup / switching

    private func startCurrent(at start: Double = 0) {
        installResumeSaver()
        playedOut = false
        cancelCrossfade()
        finalizeActive()
        teardownAV()
        vari.stop()
        stopPositionTimer()
        djActive = false

        guard let track = current else { return }
        activeTrack = track
        syncAlbumEQ()
        currentTime = start
        duration = 0
        isPlaying = true

        // DJ mode plays local files through the varispeed engine — but only if it can actually
        // run with the file's format. `vari.load` now validates that and returns false otherwise,
        // so an unsupported format falls back to AVPlayer instead of stalling silently.
        if wantsDJ(track), vari.load(track.streamURL) {
            startVari(track, at: start)
        } else {
            startAV(track, at: start, playing: true)
        }
        pushNowPlaying()
        queueAdvanced?()
        saveResumePoint()
    }

    /// Play the current track through the varispeed (DJ) engine.
    private func startVari(_ track: Track, at t: Double) {
        djActive = true
        duration = vari.duration
        pushNowPlaying()
        vari.volume = Float(outVolume)
        vari.rate = speed
        applyFX()
        applyDSPToVari()
        vari.onFinish = { [weak self] in self?.trackEnded() }
        // If the engine can't start for this file (odd format, device trouble) fall back to
        // AVPlayer rather than sitting silent.
        guard vari.play(fromSeconds: t) else {
            vari.stop()
            djActive = false
            startAV(track, at: t, playing: isPlaying)
            return
        }
        if !isPlaying { vari.pause() }
        startPositionTimer()
    }

    /// Play the current track through AVPlayer (normal path / streams).
    private func startAV(_ track: Track, at t: Double, playing: Bool) {
        let item = BandcampStream.playerItem(for: track.streamURL)
        // DJ mode bends pitch with tempo (turntable feel); otherwise keep audio natural.
        item.audioTimePitchAlgorithm = djMode ? .varispeed : .timeDomain
        let p = player ?? AVPlayer()
        // Remote streams need to buffer before a rate is applied; local files start instantly.
        p.automaticallyWaitsToMinimizeStalling = !track.streamURL.isFileURL
        p.replaceCurrentItem(with: item)
        p.volume = Float(outVolume)
        player = p

        let attach = prepareDSP(for: item)
        // Intent, not `item.audioMix != nil`: a pending tap attaches after the track loads.
        eqAttached = dspActive
        installAVObservers(on: p, item: item, track: track)

        if t > 0 { p.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
        isPlaying = playing

        // Starting playback is deferred until any pending tap is on, because a tap set after an
        // item begins playing is ignored — the reason FX did nothing on instant-start local files.
        let begin = { [weak self] in
            guard let self, self.player === p, p.currentItem === item else { return }
            if playing {
                if track.streamURL.isFileURL {
                    // Local files are ready instantly — set the rate directly so playback starts.
                    // (applyRate() would no-op here: its guard sees the rate is already 1.0.)
                    let rate = self.activeRate
                    p.rate = rate
                    self.lastAppliedRate = rate
                } else {
                    p.play()         // stream: start at 1.0× and buffer; DJ speed applied when ready
                    self.lastAppliedRate = 1.0
                }
            } else {
                p.pause()
                self.lastAppliedRate = 0
            }
        }

        switch attach {
        case .none:
            begin()
        case .pending(let eq, let asset):
            Task { @MainActor in
                _ = await self.attachDSP(eq, asset: asset, to: item)
                begin()   // start playback even if the tap couldn't be built, so audio never stalls
            }
        }
    }

    /// Attach the position / end / failure observers to a deck's current item. Reused both when
    /// starting a track and when a crossfade promotes deck B to the primary deck.
    private func installAVObservers(on p: AVPlayer, item: AVPlayerItem, track: Track) {
        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.djActive else { return }
                if !self.scrubbing && self.pendingSeek == nil { self.currentTime = time.seconds.isFinite ? time.seconds : 0 }
                if self.duration == 0, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                    // Item is ready now — safe to push the DJ speed (doing it earlier stalls streams).
                    self.applyRate()
                    self.pushNowPlaying()
                }
                // Actual playback progress — not merely a reported duration — is what proves the
                // asset is playable. Only then disarm the stall watchdog. A dead/blocked asset that
                // reports a bogus tiny duration but never advances stays armed and gets skipped.
                if self.isPlaying, self.currentTime > 0.35, self.stallWatchdog != nil {
                    self.retriedTrackID = nil   // it played — allow a fresh retry if it fails later
                    self.stallWatchdog?.cancel(); self.stallWatchdog = nil
                }
                self.maybeStartCrossfade()
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // If the track reaches its end mid-fade (timing jitter), finish the handoff now.
                if self.crossfading { self.commitCrossfade() } else { self.trackEnded() }
            }
        }
        // A dead/blocked stream would otherwise sit silently at 0:00 forever. Catch an
        // explicit failure, and (for remote streams) a stall that never reaches ready.
        // `.initial` delivers an already-failed status set before we started observing — e.g. a
        // dead stream promoted from the crossfade deck (which had no observers during the fade).
        bufferObserver = p.observe(\.timeControlStatus, options: [.new, .initial]) { [weak self] pl, _ in
            let waiting = pl.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in
                guard let self, self.player === pl, self.isBuffering != waiting else { return }
                self.isBuffering = waiting
            }
        }
        statusObserver = item.observe(\.status, options: [.new, .initial]) { [weak self] it, _ in
            if it.status == .failed {
                Task { @MainActor in self?.handlePlaybackFailure() }
            }
        }
        let watched = track.id
        let isFile = track.streamURL.isFileURL
        stallWatchdog?.cancel()
        stallWatchdog = Task { @MainActor [weak self] in
            // A working track advances within a few seconds (local) or after buffering (remote).
            // If it's still parked at 0:00 while "playing", the asset is dead/blocked/truncated —
            // even if it reported a (bogus) duration, so we no longer gate on duration == 0.
            // Generous for streams (slow connections buffer); a truly dead stream is also caught
            // immediately by the .failed observer above.
            try? await Task.sleep(nanoseconds: isFile ? 6_000_000_000 : 30_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.activeTrack?.id == watched, self.isPlaying, !self.scrubbing,
               self.pendingSeek == nil, self.currentTime < 0.35 {
                self.handlePlaybackFailure()
            }
        }
    }

    /// Toggling DJ mode mid-track: hand playback between engines at the current position.
    /// Called on every DJ-related change (mode, speed, pitch, reverb).
    ///
    /// The first non-neutral effect on a local track hands playback from AVPlayer to the
    /// varispeed engine at the current position — the engine is spun up *before* AVPlayer is
    /// silenced so the only gap is the engine's own latency. Once the engine has the track it
    /// keeps it: going back to neutral (or turning DJ mode off) just drives the effects flat
    /// instead of swapping engines again, so dialling effects in and out never cuts the music or
    /// moves the playhead. The next track picks the normal path if no effect is engaged.
    /// For streams (AVPlayer either way) only the speed changes — see `applyRate`.
    private func switchEngineForDJChange() {
        cancelCrossfade()
        applyFX()
        guard let track = activeTrack ?? current, activeTrack != nil else { return }
        let shouldDJ = wantsDJ(track)
        guard shouldDJ, !djActive else { applyRate(); return }   // same engine — just push the new speed

        guard vari.load(track.streamURL) else { applyRate(); return }
        vari.prepare()
        // AVPlayer's own clock, not the 0.2 s-granular observer copy — otherwise the hand-off
        // replays up to a fifth of a second.
        var pos = currentTime
        if let t = player?.currentTime().seconds, t.isFinite, t >= 0 { pos = t }
        teardownAV()
        startVari(track, at: pos)
    }

    private func stopPlayback() {
        finalizeActive()
        if djActive { vari.pause() } else { player?.pause(); lastAppliedRate = 0 }
        isPlaying = false
        pushNowPlaying()
    }

    // MARK: Crossfade

    /// Called from the periodic observer: begin overlapping the next track once we're within
    /// the fade window of the current one. Only for normal (non-DJ) AVPlayer playback.
    private func maybeStartCrossfade() {
        guard effectiveTransition != .off, !crossfading, !djActive, !djMode,
              !repeatOne, !shuffle, !scrubbing, pendingSeek == nil,
              isPlaying, hasNext, duration > crossfadeSeconds + 3 else { return }
        let remaining = duration - currentTime
        guard remaining > 0.25, remaining <= crossfadeSeconds else { return }
        beginCrossfade()
    }

    private func beginCrossfade() {
        guard player != nil, hasNext, activeTrack != nil else { return }
        let nextTrack = queue[index + 1]
        // If the next track would play through the varispeed (DJ) engine, don't crossfade —
        // the decks are AVPlayer-only.
        guard !wantsDJ(nextTrack) else { return }

        let item = BandcampStream.playerItem(for: nextTrack.streamURL)
        item.audioTimePitchAlgorithm = .timeDomain
        let attach = prepareDSP(for: item)
        deckBTapLive = false
        let b = deckB ?? AVPlayer()
        b.automaticallyWaitsToMinimizeStalling = !nextTrack.streamURL.isFileURL
        b.replaceCurrentItem(with: item)
        b.volume = 0
        deckB = b

        crossfading = true
        crossfadeTargetIndex = index + 1
        // Like startAV, deck B only starts once its tap is on — a tap set after play is ignored,
        // so starting first left every crossfaded track without EQ/room.
        let start = { [weak self] in
            guard let self, self.crossfading, self.deckB === b, b.currentItem === item else { return }
            b.play()
            self.startFadeTimer()
            self.pushNowPlaying()
        }
        switch attach {
        case .none:
            start()
        case .pending(let eq, let asset):
            Task { @MainActor in
                let live = await self.attachDSP(eq, asset: asset, to: item)
                if self.deckB === b, b.currentItem === item { self.deckBTapLive = live }
                start()
            }
        }
    }

    private func startFadeTimer() {
        fadeStart = Date()
        fadeTimer?.invalidate()
        // Scheduled on the main run loop, so the block is already on main — run it inline rather
        // than enqueueing a Task per tick (60 Hz jitter on the volume ramp).
        fadeTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickFade() }
        }
    }

    private func tickFade() {
        guard crossfading, let start = fadeStart else { return }
        let t = min(1, Date().timeIntervalSince(start) / max(0.5, crossfadeSeconds))
        // Equal-power curve: perceived loudness stays constant across the overlap.
        player?.volume = Float(cos(t * .pi / 2) * outVolume)
        deckB?.volume = Float(sin(t * .pi / 2) * outVolume)
        if t >= 1 { commitCrossfade() }
    }

    /// The fade finished (or the outgoing track hit its natural end): promote deck B to be the
    /// primary deck and advance to it — no re-seek, so the incoming audio never skips.
    private func commitCrossfade() {
        guard crossfading, let incoming = deckB, let target = crossfadeTargetIndex else {
            cancelCrossfade(); return
        }
        fadeTimer?.invalidate(); fadeTimer = nil
        fadeStart = nil

        finalizeActive()                 // log the outgoing track's play time
        teardownAVObservers()            // detach from the still-primary (outgoing) deck
        let outgoing = player
        outgoing?.pause()
        outgoing?.rate = 0
        outgoing?.replaceCurrentItem(with: nil)

        // Swap: deck B becomes primary, the drained deck is kept for the next transition.
        player = incoming
        deckB = outgoing
        crossfading = false
        crossfadeTargetIndex = nil

        index = min(max(0, target), max(0, queue.count - 1))
        let track = current
        activeTrack = track
        isPlaying = true
        // Only a tap attached before deck B started is live; otherwise refreshDSP re-cues it.
        eqAttached = deckBTapLive
        if syncAlbumEQ() { refreshDSP() }   // the new album keeps its own EQ (or drops the last one's)
        deckBTapLive = false
        if incoming.rate == 0 { incoming.play() }   // outgoing ended before deck B's tap was ready
        incoming.volume = Float(outVolume)
        lastAppliedRate = 1.0
        duration = 0
        currentTime = incoming.currentTime().seconds.isFinite ? incoming.currentTime().seconds : 0
        if let item = incoming.currentItem, let track {
            installAVObservers(on: incoming, item: item, track: track)
            let d = item.duration.seconds
            if d.isFinite, d > 0 { duration = d }
        }
        pushNowPlaying()
        queueAdvanced?()
    }

    /// Abort an in-progress crossfade and restore the outgoing (primary) deck to full volume /
    /// normal rate. Safe to call when not crossfading.
    private func cancelCrossfade() {
        guard crossfading else { return }
        fadeTimer?.invalidate(); fadeTimer = nil
        fadeStart = nil
        crossfading = false
        crossfadeTargetIndex = nil
        deckB?.pause()
        deckB?.replaceCurrentItem(with: nil)
        player?.volume = Float(outVolume)
        lastAppliedRate = -1
        if isPlaying { applyRate() }
    }

    // MARK: Position timer (varispeed engine has no periodic observer)

    private func startPositionTimer() {
        stopPositionTimer()
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.djActive, self.isPlaying, !self.scrubbing else { return }
                self.currentTime = min(self.duration, self.vari.currentSeconds)
            }
        }
    }

    private func stopPositionTimer() { positionTimer?.invalidate(); positionTimer = nil }

    // MARK: Resume (pick up where you left off)

    /// The last song and moment, kept across launches. Albums are re-resolved on resume (Bandcamp
    /// stream URLs expire), so only the album, the track's place in it and the time are stored.
    struct ResumePoint: Codable, Equatable {
        var albumID: UUID
        var trackIndex: Int
        var title: String
        var time: Double
    }

    static let resumeKey = "cabin.resume"

    static var savedResume: ResumePoint? {
        UserDefaults.standard.data(forKey: resumeKey).flatMap { try? JSONDecoder().decode(ResumePoint.self, from: $0) }
    }

    private var resumeTimer: Timer?
    private var lastResume: ResumePoint?

    /// Saves every few seconds while playing and once more on quit, so even a force-quit loses
    /// at most a few seconds.
    private func installResumeSaver() {
        guard resumeTimer == nil else { return }
        resumeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isPlaying { self.saveResumePoint() } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveResumePoint() }
        }
    }

    func saveResumePoint() {
        guard let t = current, let album = t.albumID, let i = t.trackIndex else { return }
        // Within the last few seconds counts as heard: next time starts the following song.
        let done = duration > 0 && currentTime > duration - 5
        let point = ResumePoint(albumID: album, trackIndex: done ? i + 1 : i, title: done ? "" : t.title,
                                time: done ? 0 : (currentTime * 10).rounded() / 10)
        guard point != lastResume, let data = try? JSONEncoder().encode(point) else { return }
        lastResume = point
        UserDefaults.standard.set(data, forKey: Self.resumeKey)
    }

    // MARK: Housekeeping

    private func finalizeActive() {
        guard let t = activeTrack else { return }
        trackFinished?(t, currentTime, duration)
        activeTrack = nil
    }

    /// A stream failed or never became playable. Retry the same track once (covers a transient
    /// network hiccup), then tell the user and skip past it instead of hanging silently at 0:00.
    private func handlePlaybackFailure() {
        stallWatchdog?.cancel(); stallWatchdog = nil
        guard let track = activeTrack else { return }
        if retriedTrackID != track.id {
            retriedTrackID = track.id
            startCurrent()          // rebuild the item + observers for a fresh attempt
            return
        }
        onError?("Couldn’t play “\(track.title)” — skipping.")
        if hasNext { next() } else { stopPlayback() }
    }

    private func teardownAVObservers() {
        statusObserver?.invalidate(); statusObserver = nil
        bufferObserver?.invalidate(); bufferObserver = nil
        isBuffering = false
        stallWatchdog?.cancel(); stallWatchdog = nil
        if let o = timeObserver { player?.removeTimeObserver(o); timeObserver = nil }
        if let e = endObserver { NotificationCenter.default.removeObserver(e); endObserver = nil }
    }

    private func teardownAV() {
        teardownAVObservers()
        // Silence the AVPlayer so a stream doesn't keep playing under a new varispeed (DJ)
        // track. startAV re-attaches an item on the normal path, so clearing here is safe.
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}
