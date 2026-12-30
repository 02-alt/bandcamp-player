import SwiftUI
import AVFoundation

private let djModeKey = "yoin.djMode"
private let djPitchKey = "yoin.djPitch"
private let djReverbKey = "yoin.djReverb"

/// Audio playback over a track queue. Normal playback uses AVPlayer (handles local files
/// and remote streams). In DJ mode, local tracks play through `VarispeedPlayer`
/// (AVAudioEngine) so the speed/pitch can be bent live with no dropouts.
/// Holds just the moving playhead (position + track length). Split out of `PlayerEngine` so the
/// 5–10 Hz position updates only invalidate views that actually show progress — not the root
/// TabView and every screen that observes `PlayerEngine` for other reasons (they all used to
/// re-render on every tick while music played).
@MainActor
final class PlaybackClock: ObservableObject {
    @Published var time: Double = 0
    @Published var duration: Double = 0
}

/// The effect amounts a slider sets many times a second (speed, pitch, reverb, mix, room amount,
/// crackle level, the EQ curve). Split out of `PlayerEngine` like `PlaybackClock`: a drag tick
/// used to republish the engine and redraw every screen that observes it (root, Now Playing, the
/// album page, the crate). Now only the views that SHOW an amount observe this
/// (`@EnvironmentObject var fx: FXLevels`). Write through `PlayerEngine` (its setters push the
/// sound and save the value), never here directly.
@MainActor
final class FXLevels: ObservableObject {
    @Published var speed: Double = 1.0
    @Published var pitch: Double = UserDefaults.standard.double(forKey: djPitchKey)
    @Published var reverbMix: Double = UserDefaults.standard.double(forKey: djReverbKey)
    @Published var fxMix: Double = 1
    @Published var roomAmount: Double = 1
    @Published var crackleLevel: Double = 0.5
    @Published var eqCustomGains: [Float] = []
    @Published var albumEQ: AlbumEQ?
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
    /// Something was asked to play but there's no sound yet: tracks still resolving, or the stream
    /// still buffering. Play buttons show a spinner meanwhile, so a slow Bandcamp doesn't look like
    /// a dead button (and a second tap doesn't restart the wait).
    var isLoading: Bool { loadingAlbumID != nil || (isPlaying && isBuffering) }
    /// The playhead lives on `clock`; these proxy to it so every call site keeps working, but the
    /// engine itself no longer republishes at the position-update rate. Views that DISPLAY the
    /// position observe the clock (`@EnvironmentObject var clock: PlaybackClock`).
    let clock = PlaybackClock()
    var currentTime: Double { get { clock.time } set { clock.time = newValue } }
    var duration: Double { get { clock.duration } set { clock.duration = newValue } }
    @Published var volume: Double = 0.8 {
        didSet { player?.volume = Float(volume); vari.volume = Float(volume) }
    }
    /// Whether the full-window Now Playing screen is showing.
    @Published var expanded = false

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
    /// The slider-driven amounts live on `fx` (see `FXLevels`); these proxy to it, so call sites and
    /// `$player.speed` bindings keep working while a drag only redraws the views that show them.
    let fx = FXLevels()
    /// Playback speed multiplier (1.0 = normal). Only meaningful in DJ mode.
    var speed: Double {
        get { fx.speed }
        set { fx.speed = newValue; applyRate() }
    }
    /// Extra pitch shift in semitones on top of the speed-coupled drop (0 = none). Applies to
    /// the varispeed engine only (downloaded files); AVPlayer streams get the speed drop alone.
    var pitch: Double {
        get { fx.pitch }
        set { fx.pitch = newValue; persistSoon(newValue, forKey: djPitchKey); vari.pitchSemitones = livePitch }
    }
    /// Reverb wet/dry mix, 0 (dry) … 100 (fully wet). Varispeed engine only.
    var reverbMix: Double {
        get { fx.reverbMix }
        set { fx.reverbMix = newValue; persistSoon(newValue, forKey: djReverbKey); vari.reverbMix = liveReverb }
    }

    // MARK: Mix + Bypass (the Effects sheet's last row)
    /// How much of the effects' wet signal you hear, 0 … 1: scales the reverb, the room amount and
    /// the crackle level together (speed and pitch aren't a blend, so they stay). Persisted.
    var fxMix: Double {
        get { fx.fxMix }
        set { fx.fxMix = newValue; persistSoon(min(1, max(0, newValue)), forKey: "cabin.fxMix"); applyLiveFX() }
    }
    private static func loadFXMix() -> Double {
        UserDefaults.standard.object(forKey: "cabin.fxMix") == nil
            ? 1 : min(1, max(0, UserDefaults.standard.double(forKey: "cabin.fxMix")))
    }
    /// While held: the song as it is — normal speed, no pitch, reverb, room or crackle — without
    /// changing any setting or switching engines, so letting go snaps straight back. Not persisted.
    @Published var fxBypass = false { didSet { if fxBypass != oldValue { applyLiveFX() } } }

    private var mixScale: Double { fxBypass ? 0 : min(1, max(0, fxMix)) }
    /// What the engines actually get, after Mix and Bypass.
    private var liveSpeed: Double { fxBypass ? 1 : speed }
    private var livePitch: Double { fxBypass ? 0 : pitch }
    private var liveReverb: Double { reverbMix * mixScale }
    private var liveCrackleLevel: Float { Float(min(1, max(0, crackleLevel)) * mixScale) }

    /// Push the live (mixed / bypassed) values to every running stage. Cheap: rate, unit params and
    /// tap gains only — no re-cue, no engine switch.
    private func applyLiveFX() {
        applyRate()
        vari.pitchSemitones = livePitch
        vari.reverbMix = liveReverb
        let m = roomMix
        let c = liveCrackleLevel
        activeEQs.removeAll { $0.eq == nil }
        for box in activeEQs { box.eq?.setAmount(m); box.eq?.setCrackleLevel(c) }
        vari.dsp?.setAmount(m)
        vari.dsp?.setCrackleLevel(c)
    }

    // MARK: Equalizer (10-band, applied via an MTAudioProcessingTap on the AVPlayer path)
    @Published var eqEnabled: Bool = UserDefaults.standard.bool(forKey: "yoin.eqEnabled") {
        didSet { UserDefaults.standard.set(eqEnabled, forKey: "yoin.eqEnabled"); refreshDSP() }
    }
    @Published var eqPresetName: String = UserDefaults.standard.string(forKey: "yoin.eqPreset") ?? EQ.flat.name {
        didSet { UserDefaults.standard.set(eqPresetName, forKey: "yoin.eqPreset"); refreshDSP() }
    }
    /// The user's hand-tuned band gains (dB), used when the preset is "Custom".
    var eqCustomGains: [Float] {
        get { fx.eqCustomGains }
        set { fx.eqCustomGains = newValue }
    }
    /// Supplies the now-playing album's genre for the "Auto" EQ preset.
    var currentGenre: (@MainActor () -> String?)?

    // MARK: Room DSP (muffle + tube warmth, on the same tap as the EQ) + vinyl crackle
    @Published var roomEnabled: Bool = UserDefaults.standard.bool(forKey: "yoin.roomEnabled") {
        didSet { UserDefaults.standard.set(roomEnabled, forKey: "yoin.roomEnabled"); refreshDSP() }
    }
    /// A saved preset that no longer exists (Living Room, Boombox, Basement Show, Worn Tape,
    /// Warped Cassette) reads as Off.
    @Published var roomPresetName: String = Room.preset(named: UserDefaults.standard.string(forKey: "yoin.roomPreset") ?? "").name {
        didSet { UserDefaults.standard.set(roomPresetName, forKey: "yoin.roomPreset"); refreshDSP() }
    }
    /// Effect strength for the room DSP, 0 (barely there) … 1 (full). Applied as a wet/dry mix.
    var roomAmount: Double {
        get { fx.roomAmount }
        set {
            fx.roomAmount = newValue
            let v = min(1, max(0, roomAmount))
            persistSoon(v, forKey: "yoin.roomAmount")
            let m = roomMix
            activeEQs.removeAll { $0.eq == nil }
            for box in activeEQs { box.eq?.setAmount(m) }
            vari.dsp?.setAmount(m)
        }
    }
    private static func loadRoomAmount() -> Double {
        UserDefaults.standard.object(forKey: "yoin.roomAmount") == nil
            ? 1 : min(1, max(0, UserDefaults.standard.double(forKey: "yoin.roomAmount")))
    }
    /// The room profile actually in effect (Off when the feature is disabled).
    var currentRoom: RoomProfile { roomEnabled ? Room.preset(named: roomPresetName) : Room.off }
    private var roomActive: Bool { !currentRoom.isNeutral }
    private var roomMix: Float { roomActive ? Float(min(1, max(0, roomAmount)) * mixScale) : 1 }
    /// Record surface noise under the music, whatever is playing and whichever effect is on.
    /// Mixed into the track by the EQ tap, so it follows volume, pause and AirPlay.
    @Published var vinylCrackle: Bool = UserDefaults.standard.bool(forKey: "vinylCrackle") {
        didSet { UserDefaults.standard.set(vinylCrackle, forKey: "vinylCrackle"); applyCrackle() }
    }
    /// How loud the surface noise sits under the music, 0 … 1 (0.5 = the Mac's fixed level).
    var crackleLevel: Double {
        get { fx.crackleLevel }
        set {
            fx.crackleLevel = newValue
            let v = min(1, max(0, crackleLevel))
            persistSoon(v, forKey: "cabin.crackleLevel")
            activeEQs.removeAll { $0.eq == nil }
            let c = liveCrackleLevel
            for box in activeEQs { box.eq?.setCrackleLevel(c) }
            vari.dsp?.setCrackleLevel(c)
        }
    }
    private static func loadCrackleLevel() -> Double {
        UserDefaults.standard.object(forKey: "cabin.crackleLevel") == nil
            ? 0.5 : min(1, max(0, UserDefaults.standard.double(forKey: "cabin.crackleLevel")))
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
    private var dspActive: Bool { eqEnabled || eqPageOpen || roomActive || crackle != nil }

    // MARK: Hear it (Equalizer page): audition a band

    /// The Equalizer page is up: keep the tap on so auditions and the on/off switch (compare with
    /// the original) are coefficient pushes, never a re-cue. Opening it with the EQ and every effect off attaches the
    /// tap once; closing it leaves the tap until the next song (no re-cue on the way out either).
    var eqPageOpen = false {
        didSet {
            guard eqPageOpen != oldValue else { return }
            if eqPageOpen { refreshDSP() } else { eqAudition = nil }
        }
    }
    /// While set, this band is lifted (+9 dB over the curve, at least +9) so you hear what it does.
    var eqAudition: Int? { didSet { if eqAudition != oldValue { refreshDSP() } } }

    /// The gains the tap actually plays: the curve (flat when off), plus an audition.
    private var liveEQGains: [Float] {
        var g = eqActive ? eqGains : EQ.flat.gains
        if let b = eqAudition, g.indices.contains(b) { g[b] = min(12, max(g[b] + 9, 9)) }
        return g
    }
    /// True when the EQ is on and actually shaping the sound (a non-flat curve).
    private var eqActive: Bool { eqEnabled && eqGains.contains { abs($0) > 0.01 } }

    private var eqAttached = false
    private final class WeakEQ { weak var eq: AudioEQ?; init(_ e: AudioEQ) { eq = e } }
    private var activeEQs: [WeakEQ] = []

    private static func loadCustomGains() -> [Float] {
        let saved = (UserDefaults.standard.string(forKey: "yoin.eqCustom") ?? "")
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
    private(set) var albumEQ: AlbumEQ? {
        get { fx.albumEQ }
        set { fx.albumEQ = newValue }
    }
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
    /// page does; Settings has its own switch).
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
        if let d = try? JSONEncoder().encode(albumEQs) { persistSoon(d, forKey: "cabin.eqAlbums") }
    }

    /// A song is starting: load its album's kept EQ (or drop the last album's). No DSP refresh —
    /// the caller builds the tap right after, reading `eqGains`.
    private func syncAlbumEQ() {
        let key = currentAlbumKey
        albumEQKey = key
        let next = key.flatMap { albumEQs[$0] }
        if next != albumEQ { albumEQ = next }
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

    /// Set the whole curve at once: one DSP refresh, not ten. Goes to the
    /// album's own curve when it keeps one, else to the global "Custom".
    func setEQGains(_ gains: [Float]) {
        guard gains.count == EQ.bands.count else { return }
        let g = gains.map { max(-12, min(12, $0)) }
        if !eqEnabled { eqEnabled = true }
        if albumEQ != nil {
            storeAlbumEQ(AlbumEQ(preset: "Album", gains: g))
            return
        }
        eqCustomGains = g
        persistSoon(g.map { String($0) }.joined(separator: ","), forKey: "yoin.eqCustom")
        if eqPresetName != "Custom" { eqPresetName = "Custom" } else { refreshDSP() }
    }

    /// Result of trying to attach the EQ/room DSP to an item: no FX wanted, attached synchronously,
    /// or the track wasn't ready so it must be loaded before the tap can go on.
    private enum DSPAttach { case none; case attached; case pending(AudioEQ, AVAsset) }

    /// Build the EQ/room tap and set it on `item` if possible. Returns `.pending` when the item's
    /// audio track hasn't loaded yet (the tap can't be built inline) — the caller must load the
    /// track and attach BEFORE playback starts, because a tap set after an item begins playing is
    /// ignored (this is why FX was silent — or stalled the item — on instant-start files).
    private func prepareDSP(for item: AVPlayerItem) -> DSPAttach {
        guard dspActive else { return .none }
        let eq = AudioEQ(gains: liveEQGains,
                         room: roomActive ? currentRoom : Room.off, amount: roomMix)
        eq.setCrackle(crackle)
        eq.setCrackleLevel(liveCrackleLevel)
        activeEQs.removeAll { $0.eq == nil }
        activeEQs.append(WeakEQ(eq))
        if let mix = eq.audioMix(for: item) {
            item.audioMix = mix
            return .attached
        }
        return .pending(eq, item.asset)
    }

    /// Apply an EQ or room change: push new coefficients live if the tap is already (un)attached
    /// as needed, else re-cue to (de)attach.
    private func refreshDSP() {
        applyDSPToVari()
        let want = dspActive
        if want == eqAttached {
            let g = liveEQGains
            let r = roomActive ? currentRoom : Room.off
            let m = roomMix
            activeEQs.removeAll { $0.eq == nil }
            for box in activeEQs { box.eq?.set(gains: g, room: r); box.eq?.setAmount(m); box.eq?.setCrackle(crackle); box.eq?.setCrackleLevel(liveCrackleLevel) }
        } else if !djActive, let track = activeTrack, player != nil {
            let pos = currentTime, was = isPlaying
            teardownAV()
            startAV(track, at: pos, playing: was)
        } else {
            eqAttached = want
        }
    }

    /// The varispeed engine carries its own copy of the EQ/room DSP (see `RoomEffectAU`), so the
    /// room effects, crackle and EQ keep working — stacked — once Slowed + Reverb takes over a track.
    private func applyDSPToVari() {
        guard let dsp = vari.dsp else { return }
        dsp.set(gains: liveEQGains, room: roomActive ? currentRoom : Room.off)
        dsp.setAmount(roomMix)
        dsp.setCrackleLevel(liveCrackleLevel)
        vari.crackle = crackle
    }

    /// Shuffle picks a random next track; repeat-one replays the current track on end.
    @Published var shuffle = false
    @Published var repeatOne = false

    /// Fired when a track stops being the active one (skipped, advanced, or played out),
    /// reporting how long it actually ran. Wired to listening-history logging in AppState.
    var trackFinished: (@MainActor (Track, _ elapsed: Double, _ duration: Double) -> Void)?

    /// Fired whenever the active track / play state / position changes materially, so the
    /// system Now Playing panel + media keys (see NowPlayingCenter) can be refreshed.
    var nowPlayingChanged: (@MainActor () -> Void)?
    private func pushNowPlaying() { nowPlayingChanged?() }

    /// Playback cap (seconds) for a track, or nil for uncapped. Set by AppState (preview mode).
    var previewCap: (@MainActor (Track) -> Double?)?
    /// Fired once when the active preview track reaches its cap — AppState shows the buy wall.
    var previewCapReached: (@MainActor (Track) -> Void)?
    /// True once the current track hit its preview cap (so we stop only once). Reset per track.
    private var cappedCurrent = false

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var bufferObserver: NSKeyValueObservation?
    private var activeTrack: Track?

    // DJ playback (local files only).
    private let vari = VarispeedPlayer()
    /// Set when an interruption stops playback that was running, so it can resume afterwards.
    var resumeAfterInterruption = false
    private var djActive = false
    private var positionTimer: Timer?
    private var lastAppliedRate: Float = -1

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var hasPrev: Bool { index > 0 }
    var hasNext: Bool { index + 1 < queue.count }

    /// The run of queued songs from the playing song's album: the album line in the player bar and
    /// the ruler on Now Playing show this, not a whole mixed queue. `offset` is the run's first
    /// index in the queue, `current` the playing song's index inside the run.
    var albumRun: (tracks: [Track], current: Int, offset: Int)? {
        guard let cur = current else { return nil }
        let i = index
        guard let id = cur.albumID else { return ([cur], 0, i) }
        var lo = i, hi = i
        while lo > 0, queue[lo - 1].albumID == id { lo -= 1 }
        while hi + 1 < queue.count, queue[hi + 1].albumID == id { hi += 1 }
        return (Array(queue[lo...hi]), i - lo, lo)
    }
    var progress: Double { duration > 0 ? min(1, currentTime / duration) : 0 }

    /// DJ engine applies to this track (local file we can stream through AVAudioEngine).
    private func wantsDJ(_ track: Track) -> Bool { djMode && track.streamURL.isFileURL }

    // MARK: Transport

    func play(_ tracks: [Track], startAt i: Int = 0) {
        loadingAlbumID = nil   // whatever plays now supersedes an album still being fetched
        guard !tracks.isEmpty else { return }
        queue = tracks
        index = min(max(0, i), tracks.count - 1)
        restoredStale = false
        startCurrent()
    }

    init() {
        fx.fxMix = Self.loadFXMix()
        fx.roomAmount = Self.loadRoomAmount()
        fx.crackleLevel = Self.loadCrackleLevel()
        fx.eqCustomGains = Self.loadCustomGains()
        #if os(iOS)
        observeAudioSession()
        // Save a drag's last value before the app can be suspended or killed.
        NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushDefaults(); self?.saveResumePoint() }
        }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.saveResumePoint() }
            }
        }
        #endif
    }

    // MARK: Saving slider values

    private var pendingDefaults: [String: Any] = [:]
    private var flushTask: Task<Void, Never>?

    /// A slider drag sets its value many times a second: save the last one once the hand rests
    /// (and when the app leaves the foreground), not a UserDefaults write per tick.
    private func persistSoon(_ value: Any, forKey key: String) {
        pendingDefaults[key] = value
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.flushDefaults()
        }
    }

    func flushDefaults() {
        flushTask?.cancel(); flushTask = nil
        for (key, value) in pendingDefaults { UserDefaults.standard.set(value, forKey: key) }
        pendingDefaults.removeAll()
    }

    func toggle() {
        #if os(iOS)
        if !isPlaying { Self.activateAudioSession() }   // a call/Siri may have deactivated it
        #endif
        // Restored from last time (paused, nothing loaded yet): start there, at the saved moment.
        if let start = restoredStart { startCurrent(at: start); return }
        if djActive {
            if isPlaying { vari.pause(); isPlaying = false }
            else { isPlaying = true; vari.resume() }
            pushNowPlaying()
            return
        }
        guard let p = player else { if let t = current { play([t]) }; return }
        if isPlaying { p.pause(); isPlaying = false; lastAppliedRate = 0; saveResumePoint() }
        else {
            // Resuming after a preview hit its cap replays the sample from the top (never past it).
            if cappedCurrent { cappedCurrent = false; p.seek(to: .zero); currentTime = 0 }
            isPlaying = true; applyRate()
        }
        pushNowPlaying()
    }

    // MARK: Queue editing (Up Next, play-next, drag-to-reorder)

    /// Insert tracks right after the current one — they play next. Starts fresh if idle.
    func playNext(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty || current == nil { play(tracks); return }
        queue.insert(contentsOf: tracks, at: min(index + 1, queue.count))
        saveResumeSoon()
    }

    /// Append tracks to the end of the queue. Starts fresh if idle.
    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty || current == nil { play(tracks); return }
        queue.append(contentsOf: tracks)
        saveResumeSoon()
    }

    /// Swap in a fuller queue around the track that's already playing, without restarting it —
    /// used when a playlist starts on its first track and the rest resolves in the background.
    /// No-op if `tracks[i]` isn't the current track anymore (the user moved on meanwhile).
    func replaceQueue(_ tracks: [Track], currentAt i: Int) {
        guard tracks.indices.contains(i), let cur = current, tracks[i].id == cur.id else { return }
        queue = tracks
        index = i
        prewarmNextItem()
        saveResumeSoon()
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
            saveResumeSoon()
        }
    }

    /// Drag-to-reorder support: move rows and keep the current track pinned under the playhead.
    func moveInQueue(from source: IndexSet, to destination: Int) {
        let currentID = current?.id
        queue.move(fromOffsets: source, toOffset: destination)
        if let currentID, let ni = queue.firstIndex(where: { $0.id == currentID }) { index = ni }
        saveResumeSoon()
    }

    /// Stop and empty the queue.
    func clearQueue() {
        finalizeActive()
        teardownAV(); vari.stop(); stopPositionTimer(); djActive = false
        queue = []; index = 0
        restoredStart = nil; restoredStale = false
        isPlaying = false; currentTime = 0; duration = 0
        pushNowPlaying()
        resumeSaveTask?.cancel()
        lastResume = nil
        ResumePoint.clear()   // emptied on purpose: nothing to come back to
    }

    func next() {
        if shuffle, queue.count > 1 {
            var n = index
            while n == index { n = Int.random(in: 0..<queue.count) }
            index = n; startCurrent(); return
        }
        if hasNext { index += 1; startCurrent() }
        else { stopPlayback() }
    }

    /// A track finished on its own: repeat-one replays it, otherwise advance.
    private func trackEnded() {
        if repeatOne { startCurrent() } else { next() }
    }

    func prev() {
        if currentTime > 3 { seek(fraction: 0) }
        else if hasPrev { index -= 1; startCurrent() }
        else { seek(fraction: 0) }
    }

    /// A capped preview reached its limit: pause on the spot and raise the buy wall.
    private func hitPreviewCap(_ track: Track, cap: Double) {
        cappedCurrent = true
        player?.pause(); lastAppliedRate = 0
        isPlaying = false
        currentTime = cap
        pushNowPlaying()
        previewCapReached?(track)
    }

    func seek(fraction: Double) {
        guard duration > 0 else { return }
        var t = max(0, min(1, fraction)) * duration
        // A capped preview can't be scrubbed past its limit.
        if let track = activeTrack, let cap = previewCap?(track) { t = min(t, cap) }
        currentTime = t
        if restoredStart != nil { restoredStart = t; pushNowPlaying(); saveResumeSoon(); return }
        if djActive {
            vari.play(fromSeconds: t)
            if !isPlaying { vari.pause() }
        } else {
            player?.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        }
        pushNowPlaying()
        saveResumeSoon()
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
    private var activeRate: Float { isPlaying ? Float(djMode ? liveSpeed : 1.0) : 0 }

    /// Push the current speed to whichever engine is active. The varispeed engine bends
    /// pitch live and smoothly; AVPlayer's rate is a best-effort fallback.
    private func applyRate() {
        if djActive { vari.rate = liveSpeed; return }
        guard let p = player else { return }
        let target = activeRate
        guard abs(target - lastAppliedRate) > 0.0005 else { return }
        lastAppliedRate = target
        if isPlaying { p.rate = target } else { p.pause() }
    }

    // MARK: Engine setup / switching

    private func startCurrent(at start: Double = 0) {
        restoredStart = nil
        // Restored from saved pages: their stream links may have expired — refresh, then start.
        if restoredStale, let refresh = refreshRestoredQueue, let cur = current {
            restoredStale = false
            let token = cur.albumID ?? cur.id
            loadingAlbumID = token
            Task { [weak self] in
                guard let self else { return }
                let fresh = await refresh(self.queue)
                guard self.loadingAlbumID == token else { return }   // something else was played meanwhile
                self.loadingAlbumID = nil
                guard self.current?.id == cur.id else { return }
                let links = Dictionary(fresh.map { ($0.id, $0.streamURL) }, uniquingKeysWith: { a, _ in a })
                for i in self.queue.indices { if let u = links[self.queue[i].id] { self.queue[i].streamURL = u } }
                self.startCurrent(at: start)
            }
            return
        }
        #if os(iOS)
        Self.activateAudioSession()
        #endif
        finalizeActive()
        teardownAV()
        vari.stop()
        stopPositionTimer()
        djActive = false

        guard let track = current else { return }
        activeTrack = track
        syncAlbumEQ()
        cappedCurrent = false
        currentTime = start
        duration = 0
        isPlaying = true
        installResumeSaver()

        if wantsDJ(track), vari.load(track.streamURL) {
            startVari(at: start)
        } else {
            startAV(track, at: start, playing: true)
        }
        pushNowPlaying()
        saveResumePoint()
    }

    /// Play the current track through the varispeed (DJ) engine.
    private func startVari(at t: Double) {
        djActive = true
        duration = vari.duration
        pushNowPlaying()
        vari.volume = Float(volume)
        vari.rate = liveSpeed
        vari.pitchSemitones = livePitch
        vari.reverbMix = liveReverb
        vari.onFinish = { [weak self] in self?.trackEnded() }
        applyDSPToVari()
        guard vari.play(fromSeconds: t) else {
            // The engine couldn't start (unsupported format / device trouble): play it normally.
            vari.stop()
            djActive = false
            if let track = activeTrack { startAV(track, at: t, playing: isPlaying) }
            return
        }
        if !isPlaying { vari.pause() }
        startPositionTimer()
    }

    /// A pre-resolved asset for the upcoming track — its redirects/headers/format are already
    /// loaded, so building its `AVPlayerItem` on advance is quicker (shrinks the inter-track gap).
    private var prewarmed: (id: UUID, asset: AVURLAsset)?

    /// Warm the next queued track's asset in the background so advancing to it starts sooner.
    private func prewarmNextItem() {
        guard index + 1 < queue.count else { prewarmed = nil; return }
        let next = queue[index + 1]
        guard !next.streamURL.isFileURL else { prewarmed = nil; return }   // local files are instant
        if prewarmed?.id == next.id { return }                              // already warmed
        let asset = AVURLAsset(url: next.streamURL)
        prewarmed = (next.id, asset)
        Task.detached { _ = try? await asset.load(.isPlayable) }
    }

    /// Play the current track through AVPlayer (normal path / streams).
    private func startAV(_ track: Track, at t: Double, playing: Bool) {
        // Reuse the pre-warmed asset if it's this track (arrived here via a queue advance).
        let item: AVPlayerItem
        if let pw = prewarmed, pw.id == track.id {
            item = AVPlayerItem(asset: pw.asset)
        } else {
            item = AVPlayerItem(url: track.streamURL)
        }
        // DJ mode bends pitch with tempo (turntable feel); otherwise keep audio natural.
        item.audioTimePitchAlgorithm = djMode ? .varispeed : .timeDomain
        // Attach the EQ/room tap. `.pending` when the track hasn't loaded yet — playback is deferred
        // (below) until it's on, because a tap set after an item begins playing is ignored.
        let attach = prepareDSP(for: item)
        // Intent, not `item.audioMix != nil`: a pending tap attaches after the track loads.
        eqAttached = dspActive
        let p = player ?? AVPlayer()
        // Remote streams need to buffer before a rate is applied; local files start instantly.
        p.automaticallyWaitsToMinimizeStalling = !track.streamURL.isFileURL
        p.replaceCurrentItem(with: item)
        p.volume = Float(volume)
        player = p

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        // Delivered on the main queue: run inline rather than scheduling a Task per tick.
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.djActive else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                // Preview cap: stop at the limit and hand off to the buy wall (once per track).
                if !self.cappedCurrent, let track = self.activeTrack,
                   let cap = self.previewCap?(track), self.currentTime >= cap {
                    self.hitPreviewCap(track, cap: cap)
                    return
                }
                if self.duration == 0, let d = self.player?.currentItem?.duration.seconds, d.isFinite, d > 0 {
                    self.duration = d
                    // Item is ready now — safe to push the DJ speed (doing it earlier stalls streams).
                    self.applyRate()
                    self.pushNowPlaying()
                }
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.trackEnded() }
        }
        // Waiting on the network → the play buttons show a spinner (see `isLoading`).
        bufferObserver = p.observe(\.timeControlStatus, options: [.new, .initial]) { [weak self] pl, _ in
            let waiting = pl.timeControlStatus == .waitingToPlayAtSpecifiedRate
            Task { @MainActor in
                guard let self, self.player === pl, self.isBuffering != waiting else { return }
                self.isBuffering = waiting
            }
        }

        if t > 0 { p.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
        isPlaying = playing
        // Sentinel (not 1.0): a normal local file's target rate IS 1.0, and applyRate() skips a
        // no-change rate — so seeding 1.0 here made the first play() a no-op (needed play→pause→
        // play to start). -1 guarantees the first applyRate() actually pushes the rate.
        lastAppliedRate = -1
        // Starting playback is deferred until any pending tap is on: a tap set after the item begins
        // playing is silently ignored (and, mid-track, re-cueing without this stalled the audio).
        let begin = { [weak self] in
            guard let self, self.player === p, p.currentItem === item else { return }
            if playing {
                if track.streamURL.isFileURL {
                    self.applyRate()     // local files are ready instantly — apply DJ speed now
                } else {
                    p.play()             // stream: start at 1.0× and buffer; DJ speed applied when ready
                }
            } else {
                p.pause()
            }
        }
        switch attach {
        case .none, .attached:
            begin()
        case .pending(let eq, let asset):
            Task { @MainActor [weak item] in
                if let tracks = try? await asset.loadTracks(withMediaType: .audio),
                   let atrack = tracks.first, let item, item.audioMix == nil,
                   let mix = eq.audioMix(for: atrack) {
                    item.audioMix = mix
                }
                begin()   // start playback even if the tap couldn't be built, so audio never stalls
            }
        }
        prewarmNextItem()            // get a head start on the next track's asset
    }

    /// Toggling DJ mode mid-track: hand playback between engines at the current position.
    /// An album finished downloading under the queue: point its tracks at the local files. If the
    /// effects need the file engine (pitch / reverb), the playing song hands off to it right away at
    /// the same position — the same swap a Slowed toggle does.
    func adoptLocalFiles(albumID: UUID, files: [URL]) {
        var changed = false
        for i in queue.indices where queue[i].albumID == albumID && !queue[i].streamURL.isFileURL {
            guard let ti = queue[i].trackIndex, files.indices.contains(ti) else { continue }
            queue[i].streamURL = files[ti]
            changed = true
        }
        guard changed, let cur = current, cur.albumID == albumID, cur.streamURL.isFileURL,
              let active = activeTrack, active.id == cur.id, !active.streamURL.isFileURL else { return }
        // The stream keeps playing until the effects need the file; a later Slowed toggle swaps then.
        activeTrack = cur
        if djMode { switchEngineForDJChange() }
    }

    /// An album's download was removed: queued songs that point at its (now deleted) files go
    /// back to streaming. The song playing keeps its already-open file until it ends.
    func releaseLocalFiles(albumID: UUID, streams: [Track]) {
        for i in queue.indices where queue[i].albumID == albumID && queue[i].streamURL.isFileURL
            && queue[i].id != activeTrack?.id {
            guard let ti = queue[i].trackIndex, streams.indices.contains(ti),
                  !streams[ti].streamURL.isFileURL else { continue }
            queue[i].streamURL = streams[ti].streamURL
        }
    }

    private func switchEngineForDJChange() {
        guard let track = activeTrack ?? current, activeTrack != nil else { return }
        let shouldDJ = wantsDJ(track)
        if shouldDJ == djActive {
            applyRate()                       // same engine — just push the new speed
            if !djActive { player?.currentItem?.audioTimePitchAlgorithm = djMode ? .varispeed : .timeDomain }
            return
        }
        let pos = currentTime
        let wasPlaying = isPlaying
        if shouldDJ {
            guard vari.load(track.streamURL) else { applyRate(); return }
            teardownAV()
            player?.replaceCurrentItem(with: nil)
            startVari(at: pos)
        } else {
            stopPositionTimer()
            vari.stop()
            djActive = false
            startAV(track, at: pos, playing: wasPlaying)
        }
    }

    private func stopPlayback() {
        finalizeActive()
        if djActive { vari.pause() } else { player?.pause(); lastAppliedRate = 0 }
        isPlaying = false
        pushNowPlaying()
    }

    // MARK: Position timer (varispeed engine has no periodic observer)

    private func startPositionTimer() {
        stopPositionTimer()
        // Scheduled on the main run loop: run inline rather than scheduling a Task per tick.
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.djActive, self.isPlaying else { return }
                self.currentTime = min(self.duration, self.vari.currentSeconds)
            }
        }
    }

    private func stopPositionTimer() { positionTimer?.invalidate(); positionTimer = nil }

    // MARK: Resume (pick up where you left off)

    /// Set while the player holds last session's queue, paused, with no audio loaded yet: the
    /// moment Play starts from. (Restoring never plays on its own.)
    private(set) var restoredStart: Double?
    /// The restored queue was built from saved album pages whose stream links may have expired.
    private var restoredStale = false
    /// Re-resolves a restored queue's stale links before it first plays (set by AppState). Must
    /// return the same tracks (same ids) with fresh `streamURL`s where it could.
    var refreshRestoredQueue: (@MainActor ([Track]) async -> [Track])?
    /// The album the player was opened from, saved with the point (set by AppState).
    var resumeContextAlbumID: (@MainActor () -> UUID?)?

    /// Put last session's queue back, paused at `time` in song `i`: the mini player and Now
    /// Playing show it, Play starts it there. `stale`: links need a refresh before playing.
    func restore(_ tracks: [Track], at i: Int, time: Double, stale: Bool) {
        guard queue.isEmpty, tracks.indices.contains(i) else { return }
        queue = tracks
        index = i
        isPlaying = false
        currentTime = time
        duration = tracks[i].duration ?? 0
        restoredStart = time
        restoredStale = stale
        pushNowPlaying()
    }

    private var resumeTimer: Timer?
    private var resumeSaveTask: Task<Void, Never>?
    private var lastResume: ResumePoint?

    /// Saves every few seconds while playing (plus on pause, track change and leaving the
    /// foreground), so even a force-quit loses at most a few seconds.
    private func installResumeSaver() {
        guard resumeTimer == nil else { return }
        resumeTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.isPlaying { self.saveResumePoint() } }
        }
    }

    /// Queue edits and scrubs come in bursts: save once things settle.
    private func saveResumeSoon() {
        resumeSaveTask?.cancel()
        resumeSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveResumePoint()
        }
    }

    func saveResumePoint() {
        resumeSaveTask?.cancel(); resumeSaveTask = nil
        guard !queue.isEmpty else { return }
        let entries: [ResumePoint.Entry?] = queue.map { t in
            guard let a = t.albumID, let i = t.trackIndex else { return nil }
            return ResumePoint.Entry(albumID: a, trackIndex: i, title: t.title)
        }
        guard let point = ResumePoint.make(queue: entries, index: index, time: currentTime, duration: duration,
                                           contextAlbumID: resumeContextAlbumID?()),
              point != lastResume else { return }
        lastResume = point
        point.save()
    }

    // MARK: Housekeeping

    private func finalizeActive() {
        guard let t = activeTrack else { return }
        trackFinished?(t, currentTime, duration)
        activeTrack = nil
    }

    private func teardownAV() {
        if let o = timeObserver { player?.removeTimeObserver(o); timeObserver = nil }
        if let e = endObserver { NotificationCenter.default.removeObserver(e); endObserver = nil }
        bufferObserver?.invalidate(); bufferObserver = nil
        isBuffering = false
        // Silence the AVPlayer so a stream doesn't keep playing under a new varispeed (DJ)
        // track. startAV re-attaches an item on the normal path, so clearing here is safe.
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}

#if os(iOS)
// MARK: - Audio session interruptions (calls, Siri, other apps, unplugged headphones)
//
// iOS stops our audio itself when something interrupts it — but nothing told the player, so it
// still believed it was playing: the lock screen kept a stale state, and its Play button did
// nothing (`playCommand` only acts when the player thinks it's paused). Mirror the system here.
extension PlayerEngine {
    /// Re-activate the playback session before starting/resuming — an interruption deactivates it.
    static func activateAudioSession() {
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    fileprivate func observeAudioSession() {
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            let typeRaw = info[AVAudioSessionInterruptionTypeKey] as? UInt
            let optsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optsRaw) }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated { self?.handleRouteChange(reasonRaw: reasonRaw) }
        }
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            // The system has already silenced us — record that, so Play (in the app, on the lock
            // screen, in Control Center) resumes instead of being ignored.
            resumeAfterInterruption = isPlaying
            if isPlaying { toggle() }
        case .ended:
            // A call or Siri hands the audio back with "should resume": pick up where we were,
            // like Apple Music. (Another app that took over doesn't — the user presses Play.)
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if resumeAfterInterruption, options.contains(.shouldResume), !isPlaying { toggle() }
            resumeAfterInterruption = false
        @unknown default:
            break
        }
    }

    private func handleRouteChange(reasonRaw: UInt?) {
        // Headphones unplugged / AirPods out / Bluetooth gone: iOS pauses the player — follow it,
        // and never blast the song out of the speaker when Play is pressed again by surprise.
        guard let reasonRaw, AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable,
              isPlaying else { return }
        toggle()
    }
}
#endif
