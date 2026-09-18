import SwiftUI
import AVFoundation

private let djModeKey = "yoin.djMode"
private let djPitchKey = "yoin.djPitch"
private let djReverbKey = "yoin.djReverb"

/// Audio playback over a track queue. Normal playback uses AVPlayer (handles local files
/// and remote streams). In DJ mode, local tracks play through `VarispeedPlayer`
/// (AVAudioEngine) so the speed/pitch can be bent live with no dropouts.
@MainActor
final class PlayerEngine: ObservableObject {
    @Published var queue: [Track] = []
    @Published var index = 0
    @Published var isPlaying = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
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
    /// Playback speed multiplier (1.0 = normal). Only meaningful in DJ mode.
    @Published var speed: Double = 1.0 { didSet { applyRate() } }
    /// Extra pitch shift in semitones on top of the speed-coupled drop (0 = none). Applies to
    /// the varispeed engine only (downloaded files); AVPlayer streams get the speed drop alone.
    @Published var pitch: Double = UserDefaults.standard.double(forKey: djPitchKey) {
        didSet { UserDefaults.standard.set(pitch, forKey: djPitchKey); vari.pitchSemitones = pitch }
    }
    /// Reverb wet/dry mix, 0 (dry) … 100 (fully wet). Varispeed engine only.
    @Published var reverbMix: Double = UserDefaults.standard.double(forKey: djReverbKey) {
        didSet { UserDefaults.standard.set(reverbMix, forKey: djReverbKey); vari.reverbMix = reverbMix }
    }

    // MARK: Equalizer (10-band, applied via an MTAudioProcessingTap on the AVPlayer path)
    @Published var eqEnabled: Bool = UserDefaults.standard.bool(forKey: "yoin.eqEnabled") {
        didSet { UserDefaults.standard.set(eqEnabled, forKey: "yoin.eqEnabled"); refreshEQ() }
    }
    @Published var eqPresetName: String = UserDefaults.standard.string(forKey: "yoin.eqPreset") ?? EQ.flat.name {
        didSet { UserDefaults.standard.set(eqPresetName, forKey: "yoin.eqPreset"); refreshEQ() }
    }
    /// The user's hand-tuned band gains (dB), used when the preset is "Custom".
    @Published var eqCustomGains: [Float] = PlayerEngine.loadCustomGains()
    /// Supplies the now-playing album's genre for the "Auto" EQ preset.
    var currentGenre: (@MainActor () -> String?)?

    private var eqAttached = false
    private final class WeakEQ { weak var eq: AudioEQ?; init(_ e: AudioEQ) { eq = e } }
    private var activeEQs: [WeakEQ] = []

    private static func loadCustomGains() -> [Float] {
        let saved = (UserDefaults.standard.string(forKey: "yoin.eqCustom") ?? "")
            .split(separator: ",").compactMap { Float($0) }
        return saved.count == EQ.bands.count ? saved : EQ.flat.gains
    }

    /// The band gains actually in effect for the current preset.
    var eqGains: [Float] {
        switch eqPresetName {
        case "Auto":   return EQ.auto(forGenre: currentGenre?() ?? "").gains
        case "Custom": return eqCustomGains
        default:       return EQ.preset(named: eqPresetName).gains
        }
    }

    /// Drag a single band — switches to "Custom" (seeded from the current curve), enables the
    /// EQ, and updates the sound live without re-cueing.
    func setEQBand(_ index: Int, _ db: Float) {
        if eqPresetName != "Custom" { eqCustomGains = eqGains }
        guard eqCustomGains.indices.contains(index) else { return }
        eqCustomGains[index] = max(-12, min(12, db))
        UserDefaults.standard.set(eqCustomGains.map { String($0) }.joined(separator: ","), forKey: "yoin.eqCustom")
        if !eqEnabled { eqEnabled = true }
        if eqPresetName != "Custom" { eqPresetName = "Custom" } else { refreshEQ() }
    }

    /// A fresh EQ audio mix for `item`, or nil when EQ is off / flat (leave the item untouched).
    private func makeEQMix(for item: AVPlayerItem) -> AVAudioMix? {
        guard eqEnabled, eqGains.contains(where: { abs($0) > 0.01 }) else { return nil }
        let eq = AudioEQ(gains: eqGains)
        activeEQs.removeAll { $0.eq == nil }
        activeEQs.append(WeakEQ(eq))
        return eq.audioMix(for: item)
    }

    /// Push new gains live if the tap is already (un)attached as needed, else re-cue to (de)attach.
    private func refreshEQ() {
        let want = eqEnabled && eqGains.contains { abs($0) > 0.01 }
        if want == eqAttached {
            let g = eqGains
            activeEQs.removeAll { $0.eq == nil }
            for box in activeEQs { box.eq?.setGains(g) }
        } else if !djActive, let track = activeTrack, player != nil {
            let pos = currentTime, was = isPlaying
            teardownAV()
            startAV(track, at: pos, playing: was)
        } else {
            eqAttached = want
        }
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
    private var activeTrack: Track?

    // DJ playback (local files only).
    private let vari = VarispeedPlayer()
    private var djActive = false
    private var positionTimer: Timer?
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
    private func wantsDJ(_ track: Track) -> Bool { djMode && track.streamURL.isFileURL }

    // MARK: Transport

    func play(_ tracks: [Track], startAt i: Int = 0) {
        guard !tracks.isEmpty else { return }
        queue = tracks
        index = min(max(0, i), tracks.count - 1)
        startCurrent()
    }

    func toggle() {
        if djActive {
            if isPlaying { vari.pause(); isPlaying = false }
            else { isPlaying = true; vari.resume() }
            pushNowPlaying()
            return
        }
        guard let p = player else { if let t = current { play([t]) }; return }
        if isPlaying { p.pause(); isPlaying = false; lastAppliedRate = 0 }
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
    }

    /// Append tracks to the end of the queue. Starts fresh if idle.
    func addToQueue(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        if queue.isEmpty || current == nil { play(tracks); return }
        queue.append(contentsOf: tracks)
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
        finalizeActive()
        teardownAV(); vari.stop(); stopPositionTimer(); djActive = false
        queue = []; index = 0
        isPlaying = false; currentTime = 0; duration = 0
        pushNowPlaying()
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
        if djActive {
            vari.play(fromSeconds: t)
            if !isPlaying { vari.pause() }
        } else {
            player?.seek(to: CMTime(seconds: t, preferredTimescale: 600))
        }
        pushNowPlaying()
    }

    // MARK: Rate (DJ speed / play-pause)

    /// The AVPlayer rate: DJ speed when playing (else 1.0), 0 when paused. Only ever pushed
    /// once the item is buffered (see `startAV`) — setting a non-1.0 rate on an *unbuffered*
    /// remote stream is what stalls it at 0:00.
    private var activeRate: Float { isPlaying ? Float(djMode ? speed : 1.0) : 0 }

    /// Push the current speed to whichever engine is active. The varispeed engine bends
    /// pitch live and smoothly; AVPlayer's rate is a best-effort fallback.
    private func applyRate() {
        if djActive { vari.rate = speed; return }
        guard let p = player else { return }
        let target = activeRate
        guard abs(target - lastAppliedRate) > 0.0005 else { return }
        lastAppliedRate = target
        if isPlaying { p.rate = target } else { p.pause() }
    }

    // MARK: Jog-wheel scrub (drag the disc to rewind / fast-forward)

    /// Silence the active engine while the user drags the disc (the scratch engine makes
    /// the sound). `isPlaying` is left unchanged so playback resumes cleanly on release.
    func beginScrub() {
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

    private func startCurrent() {
        finalizeActive()
        teardownAV()
        vari.stop()
        stopPositionTimer()
        djActive = false

        guard let track = current else { return }
        activeTrack = track
        cappedCurrent = false
        currentTime = 0
        duration = 0
        isPlaying = true

        if wantsDJ(track), vari.load(track.streamURL) {
            startVari(at: 0)
        } else {
            startAV(track, at: 0, playing: true)
        }
        pushNowPlaying()
    }

    /// Play the current track through the varispeed (DJ) engine.
    private func startVari(at t: Double) {
        djActive = true
        duration = vari.duration
        pushNowPlaying()
        vari.volume = Float(volume)
        vari.rate = speed
        vari.pitchSemitones = pitch
        vari.reverbMix = reverbMix
        vari.onFinish = { [weak self] in self?.trackEnded() }
        vari.play(fromSeconds: t)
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
        // Attach the 10-band EQ tap when enabled + non-flat (leaves the item untouched otherwise).
        if let mix = makeEQMix(for: item) { item.audioMix = mix }
        eqAttached = item.audioMix != nil
        let p = player ?? AVPlayer()
        // Remote streams need to buffer before a rate is applied; local files start instantly.
        p.automaticallyWaitsToMinimizeStalling = !track.streamURL.isFileURL
        p.replaceCurrentItem(with: item)
        p.volume = Float(volume)
        player = p

        let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, !self.djActive else { return }
                if !self.scrubbing && self.pendingSeek == nil { self.currentTime = time.seconds.isFinite ? time.seconds : 0 }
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

        if t > 0 { p.seek(to: CMTime(seconds: t, preferredTimescale: 600)) }
        isPlaying = playing
        // Sentinel (not 1.0): a normal local file's target rate IS 1.0, and applyRate() skips a
        // no-change rate — so seeding 1.0 here made the first play() a no-op (needed play→pause→
        // play to start). -1 guarantees the first applyRate() actually pushes the rate.
        lastAppliedRate = -1
        if playing {
            if track.streamURL.isFileURL {
                applyRate()          // local files are ready instantly — apply DJ speed now
            } else {
                p.play()             // stream: start at 1.0× and buffer; DJ speed applied when ready
            }
        } else {
            p.pause()
        }
        prewarmNextItem()            // get a head start on the next track's asset
    }

    /// Toggling DJ mode mid-track: hand playback between engines at the current position.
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
        positionTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.djActive, self.isPlaying, !self.scrubbing else { return }
                self.currentTime = min(self.duration, self.vari.currentSeconds)
            }
        }
    }

    private func stopPositionTimer() { positionTimer?.invalidate(); positionTimer = nil }

    // MARK: Housekeeping

    private func finalizeActive() {
        guard let t = activeTrack else { return }
        trackFinished?(t, currentTime, duration)
        activeTrack = nil
    }

    private func teardownAV() {
        if let o = timeObserver { player?.removeTimeObserver(o); timeObserver = nil }
        if let e = endObserver { NotificationCenter.default.removeObserver(e); endObserver = nil }
        // Silence the AVPlayer so a stream doesn't keep playing under a new varispeed (DJ)
        // track. startAV re-attaches an item on the normal path, so clearing here is safe.
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}
