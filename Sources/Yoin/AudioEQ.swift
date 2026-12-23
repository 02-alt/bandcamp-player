import AVFoundation
import Accelerate
import os
import SwiftUI

/// A named 10-band graphic-EQ curve (gains in dB at ISO octave centres).
struct EQPreset: Equatable, Identifiable, Sendable {
    let name: String
    let gains: [Float]
    var id: String { name }
    var isFlat: Bool { gains.allSatisfy { abs($0) < 0.01 } }
}

/// One album's remembered EQ ("Keep for this album"): a preset name, or "Album" for its own curve.
struct AlbumEQ: Codable, Equatable, Sendable {
    var preset: String
    var gains: [Float]
}

/// EQ presets + the ISO band centres. Values are conservative starting points drawn from the
/// common genre-EQ guides (rock = V-curve, loudness = bass+treble, etc.).
enum EQ {
    static let bands: [Double] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    static let flat = EQPreset(name: "Flat", gains: Array(repeating: 0, count: 10))
    /// Sound shapes.
    static let presets: [EQPreset] = [
        flat,
        EQPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EQPreset(name: "Treble",     gains: [0, 0, 0, 0, 0, 0, 1, 2, 3, 4]),
        EQPreset(name: "Vocal",      gains: [-2, -1, 0, 1, 3, 3, 2, 1, 0, -1]),
        EQPreset(name: "Loudness",   gains: [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
    ]
    /// Styles of music (also what "Auto" picks from an album's Bandcamp tags).
    /// Bands: 32 · 64 · 125 · 250 · 500 · 1k · 2k · 4k · 8k · 16k Hz.
    static let styles: [EQPreset] = [
        EQPreset(name: "Rock",       gains: [4, 3, 1, -1, -1, 0, 1, 2, 3, 3]),      // V: kick + guitars' bite
        EQPreset(name: "Pop",        gains: [2, 1, 0, 1, 2, 2, 1, 0, 1, 2]),        // vocals forward, a little sheen
        EQPreset(name: "Hip-Hop",    gains: [6, 5, 3, 1, -1, -1, 1, 1, 2, 2]),      // sub + kick, clear voice
        EQPreset(name: "Electronic", gains: [5, 4, 2, 0, -2, 0, 1, 2, 4, 4]),       // deep low end, crisp top
        EQPreset(name: "Jazz",       gains: [3, 2, 1, 1, -1, -1, 0, 1, 2, 2]),      // warm bass, airy cymbals
        EQPreset(name: "Classical",  gains: [2, 1, 0, 0, -1, -1, 0, 1, 2, 3]),      // gentle smile, hall air
        EQPreset(name: "Folk",       gains: [1, 2, 2, 1, 0, 0, 2, 3, 2, 1]),        // body + string detail
        EQPreset(name: "Metal",      gains: [5, 4, 2, -1, -3, -1, 2, 4, 4, 3]),     // scooped mids, chug + edge
        EQPreset(name: "R&B",        gains: [3, 5, 3, 1, -1, 0, 1, 1, 2, 1]),       // round bass, smooth voice
        EQPreset(name: "Lo-fi",      gains: [2, 3, 3, 2, 1, 0, -2, -4, -6, -8]),    // warm and dusty, no highs
        EQPreset(name: "Spoken",     gains: [-6, -4, -2, 0, 2, 3, 3, 2, 0, -2]),    // podcasts: voice, no rumble
    ]
    static let all: [EQPreset] = presets + styles

    static func preset(named name: String) -> EQPreset { all.first { $0.name == name } ?? flat }

    /// Bandcamp tag keywords → style, checked in this order for each tag (the album's first tag
    /// that matches wins), so "jazz piano" is Jazz and "synthpop" is Pop.
    private static let styleKeys: [(style: String, keys: [String])] = [
        ("Lo-fi",      ["lo-fi", "lofi", "lo fi", "chillhop"]),
        ("Spoken",     ["spoken", "podcast", "audiobook", "poetry", "comedy"]),
        ("Metal",      ["metal", "doom", "sludge", "grind", "djent", "deathcore"]),
        ("Hip-Hop",    ["hip hop", "hip-hop", "hiphop", "rap", "trap", "boom bap", "grime", "drill"]),
        ("R&B",        ["r&b", "rnb", "soul", "funk", "gospel", "motown"]),
        ("Jazz",       ["jazz", "bebop", "swing", "big band"]),
        ("Classical",  ["classical", "orchestra", "chamber", "opera", "baroque", "piano", "ambient", "drone", "modern composition"]),
        ("Folk",       ["folk", "acoustic", "singer-songwriter", "country", "americana", "bluegrass"]),
        ("Pop",        ["pop"]),
        ("Rock",       ["rock", "punk", "indie", "grunge", "shoegaze", "emo", "hardcore", "noise"]),
        ("Electronic", ["electronic", "techno", "house", "edm", "dubstep", "drum and bass", "dnb", "jungle", "idm",
                        "trance", "electro", "dance", "garage", "breakbeat", "synth", "bass music", "footwork"]),
    ]

    /// The style matching an album's genre tags (comma-separated, as stored), or nil.
    static func style(forGenre genre: String) -> EQPreset? {
        for tag in genre.lowercased().split(separator: ",") {
            let t = tag.trimmingCharacters(in: .whitespaces)
            if let hit = styleKeys.first(where: { $0.keys.contains { t.contains($0) } }) {
                return preset(named: hit.style)
            }
        }
        return nil
    }

    /// Pick a preset from an album's genre tags (the "Auto" mode); Flat when nothing matches.
    static func auto(forGenre genre: String) -> EQPreset { style(forGenre: genre) ?? flat }
}

/// A "room / vinyl" tone-shaping profile: a low-pass "muffle" + high-pass rolloff (like hearing
/// music through a wall or a cheap speaker) plus a `tanh` tube-saturation drive. Applied on the
/// same processing tap as the EQ, so it stacks with any EQ curve. `trim` makes up the perceived
/// loudness lost when a band is squeezed. All-zero = neutral (leaves the audio untouched).
struct RoomProfile: Equatable, Identifiable, Sendable {
    let name: String
    let lowpassHz: Double   // 0 = no low-pass (keep the highs)
    let highpassHz: Double  // 0 = no high-pass (keep the lows)
    let drive: Float        // tube saturation, 0 = clean; ~1–2.5 is musical
    let trim: Float         // linear output gain to recover lost energy
    var id: String { name }
    var isNeutral: Bool {
        lowpassHz == 0 && highpassHz == 0 && drive == 0 && abs(trim - 1) < 0.001
    }

    init(name: String, lowpassHz: Double, highpassHz: Double, drive: Float, trim: Float) {
        self.name = name; self.lowpassHz = lowpassHz; self.highpassHz = highpassHz
        self.drive = drive; self.trim = trim
    }
}

/// The vinyl / room presets. Cutoffs and drives are deliberately gentle so music stays listenable;
/// the point is character, not destruction.
enum Room {
    static let off = RoomProfile(name: "Off", lowpassHz: 0, highpassHz: 0, drive: 0, trim: 1)
    static let presets: [RoomProfile] = [
        RoomProfile(name: "Tube Warmth",    lowpassHz: 0,    highpassHz: 0,   drive: 2.2, trim: 0.92),
        RoomProfile(name: "Old Radio",      lowpassHz: 3200, highpassHz: 400, drive: 1.2, trim: 1.4),
        RoomProfile(name: "Through a Wall", lowpassHz: 1500, highpassHz: 120, drive: 0,   trim: 1.7),
    ]

    static func preset(named name: String) -> RoomProfile {
        name == off.name ? off : (presets.first { $0.name == name } ?? off)
    }
}

/// Real-time 10-band EQ implemented as a cascade of peaking biquads, driven by an
/// `MTAudioProcessingTap` on an `AVPlayerItem`. One instance per deck; gains can be updated
/// live from the main thread and are picked up by the render callback under a fast lock.
///
/// The tap is only attached when the EQ is enabled (see `PlayerEngine`), so a Flat/off EQ
/// leaves the normal AVPlayer path completely untouched.
final class AudioEQ: @unchecked Sendable {
    private var gains: [Float]
    /// Heap-allocated so the lock has a stable address: `&lock` on a stored class property isn't
    /// guaranteed to point at the same memory each time (undefined behaviour for os_unfair_lock).
    /// A raw lock (not OSAllocatedUnfairLock) keeps the render callback free of closures.
    private let lock: os_unfair_lock_t = {
        let l = os_unfair_lock_t.allocate(capacity: 1)
        l.initialize(to: os_unfair_lock_s())
        return l
    }()

    // Set in prepare(), used in process().
    private var sampleRate: Double = 44_100
    private var channels: Int = 2
    // `setup` is only read/used by the render thread. New coefficient sets are built off the
    // render thread and published via `pendingSetup`; the render thread swaps the pointer under a
    // short lock (no allocation/free on the audio thread) and hands the superseded one back via
    // `retiredSetup` for the builder to free. This keeps the render callback allocation- and
    // free-free, avoiding the glitch/priority-inversion that live coeff rebuilds used to cause.
    private var setup: vDSP_biquad_Setup?
    private var pendingSetup: vDSP_biquad_Setup?
    private var retiredSetup: vDSP_biquad_Setup?
    private var delays: [[Float]] = []            // per-channel delay state (length 2*M+2)
    // 10 peaking EQ bands + 2 fixed "room" sections (low-pass muffle, high-pass rolloff). The room
    // sections are identity biquads when the room profile doesn't use them, so the cascade length —
    // and therefore the per-channel delay-state size — never changes at runtime.
    private let eqSections = EQ.bands.count
    private let sections = EQ.bands.count + 2

    /// Room/vinyl tone shaping applied after the EQ+filter cascade. `satDrive`/`satTrim` are the
    /// render-thread snapshot of it, updated (under `lock`) whenever a new setup is published.
    private var room: RoomProfile
    private var satDrive: Float = 0
    private var satTrim: Float = 1

    /// Wet/dry mix for the room effect, 0 = bypass … 1 = full strength — drives the FX "Amount"
    /// bar. `wetMix` is the render-thread snapshot; `scratch` holds the per-channel dry copy used
    /// only when the effect is dialled below full (allocated in prepare, never on the audio thread).
    private var wetMix: Float = 1
    /// The last `Spectrum.size` output samples of the first channel (after the effects), for the
    /// Equalizer page's live spectrum. Preallocated; the render thread copies into it under `lock`.
    private var recent = [Float](repeating: 0, count: Spectrum.size)
    /// A copy of the latest samples and their sample rate (main thread, for the spectrum).
    func recentSamples() -> (samples: [Float], sampleRate: Double) {
        os_unfair_lock_lock(lock)
        let r = (recent, sampleRate)
        os_unfair_lock_unlock(lock)
        return r
    }
    private var scratch: [[Float]] = []
    private var maxFrames: Int = 4096

    /// Record surface noise, mixed in before everything else so the room effects shape it along with
    /// the music (nil = off). `crackleAt` is the render thread's place in the loop; it starts somewhere
    /// random so two tracks don't open on the same click.
    private var crackle: CrackleLoop?
    private var crackleAt: Double = -1
    /// The noise's gain at full level. The level slider's default (50 %) lands on the Mac's fixed
    /// 0.28: faint on purpose.
    static let crackleFullGain: Float = 0.56
    private var crackleGain: Float = 0.28

    init(gains: [Float], room: RoomProfile = Room.off, amount: Float = 1) {
        self.gains = gains
        self.room = room
        satDrive = room.drive
        satTrim = room.trim
        wetMix = max(0, min(1, amount))
    }

    func setGains(_ g: [Float]) {
        os_unfair_lock_lock(lock)
        gains = g
        let sr = sampleRate
        os_unfair_lock_unlock(lock)
        buildSetup(sampleRate: sr)
    }

    func setRoom(_ r: RoomProfile) {
        os_unfair_lock_lock(lock)
        room = r
        let sr = sampleRate
        os_unfair_lock_unlock(lock)
        buildSetup(sampleRate: sr)
    }

    /// Update gains + room together with a single coefficient rebuild (the live EQ/room path changes
    /// both at once; calling setGains then setRoom would build the biquad cascade twice).
    func set(gains g: [Float], room r: RoomProfile) {
        os_unfair_lock_lock(lock)
        gains = g
        room = r
        let sr = sampleRate
        os_unfair_lock_unlock(lock)
        buildSetup(sampleRate: sr)
    }

    /// Live-update the wet/dry amount (0…1). Cheap — no coefficient rebuild.
    func setAmount(_ a: Float) {
        os_unfair_lock_lock(lock)
        wetMix = max(0, min(1, a))
        os_unfair_lock_unlock(lock)
    }

    /// Turn the surface noise on (with its recording) or off. Live, like the amount.
    func setCrackle(_ loop: CrackleLoop?) {
        os_unfair_lock_lock(lock)
        crackle = loop
        os_unfair_lock_unlock(lock)
    }

    /// The surface noise's level, 0 (silent) … 1 (twice the Mac's level). Live, like the amount.
    func setCrackleLevel(_ level: Float) {
        os_unfair_lock_lock(lock)
        crackleGain = Self.crackleFullGain * max(0, min(1, level))
        os_unfair_lock_unlock(lock)
    }

    // MARK: Tap

    /// Build an `AVAudioMix` that runs this EQ over the item's first audio track. Returns nil when
    /// the track isn't available yet (remote streams load their tracks asynchronously — the caller
    /// should retry via `audioMix(for track:)` once they've loaded).
    func audioMix(for item: AVPlayerItem) -> AVAudioMix? {
        guard let track = item.asset.tracks(withMediaType: .audio).first else { return nil }
        return audioMix(for: track)
    }

    /// Build an `AVAudioMix` that runs this EQ over an already-loaded audio track.
    func audioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: UnsafeMutableRawPointer(Unmanaged.passRetained(self).toOpaque()),
            init: tapInit, finalize: tapFinalize, prepare: tapPrepare,
            unprepare: tapUnprepare, process: tapProcess)
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks,
                                                kMTAudioProcessingTapCreationFlag_PostEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged<AudioEQ>.fromOpaque(callbacks.clientInfo!).release()   // balance passRetained
            return nil
        }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }

    // MARK: Called from the tap callbacks (fromOpaque)

    fileprivate func prepare(sampleRate sr: Double, channels ch: Int, maxFrames mf: Int) {
        os_unfair_lock_lock(lock)
        sampleRate = sr
        channels = max(1, ch)
        // Allocate the dry scratch with generous headroom over the reported max frames, so a
        // later format/route change delivering a bigger render buffer still gets the blend
        // (rather than silently jumping to full-wet). Allocation only happens here, never on the RT
        // thread; `count <= maxFrames` in process() stays as the final overflow guard.
        maxFrames = max(mf, 8192)
        delays = Array(repeating: [Float](repeating: 0, count: 2 * sections + 2), count: channels)
        // Pre-allocated dry-signal scratch (one contiguous buffer per channel) for the wet/dry mix.
        scratch = Array(repeating: [Float](repeating: 0, count: maxFrames), count: channels)
        os_unfair_lock_unlock(lock)
        buildSetup(sampleRate: sr)
    }

    fileprivate func unprepareTap() {
        os_unfair_lock_lock(lock)
        let s = setup, p = pendingSetup, r = retiredSetup
        setup = nil; pendingSetup = nil; retiredSetup = nil
        delays = []
        scratch = []
        os_unfair_lock_unlock(lock)
        if let s { vDSP_biquad_DestroySetup(s) }
        if let p { vDSP_biquad_DestroySetup(p) }
        if let r { vDSP_biquad_DestroySetup(r) }
    }

    /// Compute coefficients and create a new biquad setup OFF the render thread, then publish it
    /// for the render thread to pick up. Any setup already superseded (an unconsumed pending, or
    /// one the render thread retired) is freed here — never on the audio thread.
    private func buildSetup(sampleRate sr: Double) {
        os_unfair_lock_lock(lock)
        let g = gains
        let r = room
        os_unfair_lock_unlock(lock)

        // 5 coefficients per section: b0, b1, b2, a1, a2 (a0 normalised to 1).
        var coeffs = [Double](); coeffs.reserveCapacity(sections * 5)
        let q = 1.41   // ~1 octave bandwidth
        for (i, f0) in EQ.bands.enumerated() {
            let gain = Double(g.indices.contains(i) ? g[i] : 0)
            let A = pow(10, gain / 40)
            let w0 = 2 * Double.pi * f0 / sr
            let alpha = sin(w0) / (2 * q)
            let cosw = cos(w0)
            let b0 = 1 + alpha * A
            let b1 = -2 * cosw
            let b2 = 1 - alpha * A
            let a0 = 1 + alpha / A
            let a1 = -2 * cosw
            let a2 = 1 - alpha / A
            appendBiquad(&coeffs, b0, b1, b2, a0, a1, a2)
        }
        // Room low-pass "muffle", then high-pass rolloff (RBJ, Q≈0.707). Identity when unused so
        // the cascade always has `sections` sections and the delay buffers keep their size.
        appendLowpass(&coeffs, cutoff: r.lowpassHz, sampleRate: sr)
        appendHighpass(&coeffs, cutoff: r.highpassHz, sampleRate: sr)

        let newSetup = vDSP_biquad_CreateSetup(coeffs, vDSP_Length(sections))

        // Publish for the render thread, and reclaim anything already superseded (off-RT).
        os_unfair_lock_lock(lock)
        satDrive = r.drive
        satTrim = r.trim
        let stalePending = pendingSetup
        pendingSetup = newSetup
        let retired = retiredSetup
        retiredSetup = nil
        os_unfair_lock_unlock(lock)
        if let stalePending { vDSP_biquad_DestroySetup(stalePending) }
        if let retired { vDSP_biquad_DestroySetup(retired) }
    }

    /// Append one normalised biquad section (a0 divided out).
    private func appendBiquad(_ c: inout [Double], _ b0: Double, _ b1: Double, _ b2: Double,
                              _ a0: Double, _ a1: Double, _ a2: Double) {
        c.append(b0 / a0); c.append(b1 / a0); c.append(b2 / a0)
        c.append(a1 / a0); c.append(a2 / a0)
    }

    private func appendLowpass(_ c: inout [Double], cutoff: Double, sampleRate sr: Double) {
        guard cutoff > 0 else { appendBiquad(&c, 1, 0, 0, 1, 0, 0); return }   // identity
        let f = min(cutoff, sr * 0.45)
        let w0 = 2 * Double.pi * f / sr, cosw = cos(w0), alpha = sin(w0) / (2 * 0.707)
        appendBiquad(&c, (1 - cosw) / 2, 1 - cosw, (1 - cosw) / 2, 1 + alpha, -2 * cosw, 1 - alpha)
    }

    private func appendHighpass(_ c: inout [Double], cutoff: Double, sampleRate sr: Double) {
        guard cutoff > 0 else { appendBiquad(&c, 1, 0, 0, 1, 0, 0); return }   // identity
        let f = min(max(cutoff, 20), sr * 0.45)
        let w0 = 2 * Double.pi * f / sr, cosw = cos(w0), alpha = sin(w0) / (2 * 0.707)
        appendBiquad(&c, (1 + cosw) / 2, -(1 + cosw), (1 + cosw) / 2, 1 + alpha, -2 * cosw, 1 - alpha)
    }

    fileprivate func process(_ bufferList: UnsafeMutablePointer<AudioBufferList>, frames: CMItemCount) {
        // Pointer-swap only — no allocation or free on the audio thread.
        os_unfair_lock_lock(lock)
        if let np = pendingSetup {
            retiredSetup = setup   // hand the old one back for the builder to free off-RT
            setup = np
            pendingSetup = nil
        }
        let setup = self.setup
        let drive = satDrive
        let trim = satTrim
        let mix = wetMix
        let noise = crackle
        let noiseGain = crackleGain
        let sr = sampleRate
        os_unfair_lock_unlock(lock)
        guard let setup else { return }
        let abl = UnsafeMutableAudioBufferListPointer(bufferList)
        let n = vDSP_Length(frames)
        let count = Int(frames)
        // Below full strength, keep a dry copy so the effect can be blended back (the "Amount" bar).
        let blend = mix < 0.999 && count <= maxFrames

        // Where this block of surface noise starts (the same for every channel).
        var noiseAt = 0.0, noiseStep = 1.0
        if let noise {
            let length = Double(noise.frames)
            if crackleAt < 0 { crackleAt = Double.random(in: 0..<length) }
            noiseAt = crackleAt
            noiseStep = noise.sampleRate / sr
            crackleAt = (noiseAt + noiseStep * Double(count)).truncatingRemainder(dividingBy: length)
        }
        // Handles both non-interleaved (one buffer per channel) and interleaved (one buffer,
        // mNumberChannels > 1) float32 layouts.
        var channelIndex = 0
        var tapped: UnsafeMutablePointer<Float>?
        var tappedStride = 1
        for buffer in abl {
            let ch = Int(buffer.mNumberChannels)
            guard let data = buffer.mData else { continue }
            let floats = data.assumingMemoryBound(to: Float.self)
            for c in 0..<ch {
                guard channelIndex < delays.count else { break }
                let base = floats + c
                let stride = vDSP_Stride(ch)
                noise?.mix(into: base, stride: ch, count: count, channel: channelIndex,
                           from: noiseAt, step: noiseStep, gain: noiseGain)
                // Stash the dry (pre-effect) signal for the wet/dry blend below.
                if blend, channelIndex < scratch.count {
                    scratch[channelIndex].withUnsafeMutableBufferPointer { s in
                        cblas_scopy(Int32(count), base, Int32(ch), s.baseAddress!, 1)
                    }
                }
                delays[channelIndex].withUnsafeMutableBufferPointer { d in
                    vDSP_biquad(setup, d.baseAddress!, base, stride, base, stride, n)
                }
                // Room post-pass: tube saturation (soft-clip) and/or output trim. `tanh(d·x)/d`
                // is ≈ x for small signals (unity gain) and compresses peaks — a musical warmth.
                if drive > 0 {
                    let invD = 1 / drive
                    var i = 0
                    while i < count { base[i * ch] = tanhf(drive * base[i * ch]) * invD * trim; i += 1 }
                } else if trim != 1 {
                    var t = trim
                    vDSP_vsmul(base, stride, &t, base, stride, n)
                }
                // Wet/dry blend: out = wet·mix + dry·(1−mix).
                if blend, channelIndex < scratch.count {
                    var wet = mix, dry = 1 - mix
                    vDSP_vsmul(base, stride, &wet, base, stride, n)
                    scratch[channelIndex].withUnsafeMutableBufferPointer { s in
                        vDSP_vsma(s.baseAddress!, 1, &dry, base, stride, base, stride, n)
                    }
                }
                if channelIndex == 0 { tapped = base; tappedStride = ch }
                channelIndex += 1
            }
        }
        // Keep the block's last samples for the spectrum (no allocation: copies into `recent`).
        if let tapped {
            let m = min(count, Spectrum.size)
            os_unfair_lock_lock(lock)
            recent.withUnsafeMutableBufferPointer { r in
                if m < Spectrum.size {   // short block: slide the old samples down first
                    memmove(r.baseAddress!, r.baseAddress! + m, (Spectrum.size - m) * MemoryLayout<Float>.size)
                }
                cblas_scopy(Int32(m), tapped + (count - m) * tappedStride, Int32(tappedStride),
                            r.baseAddress! + (Spectrum.size - m), 1)
            }
            os_unfair_lock_unlock(lock)
        }
    }

    deinit {
        if let s = setup { vDSP_biquad_DestroySetup(s) }
        if let p = pendingSetup { vDSP_biquad_DestroySetup(p) }
        if let r = retiredSetup { vDSP_biquad_DestroySetup(r) }
        lock.deinitialize(count: 1)
        lock.deallocate()
    }
}

// MARK: - C tap callbacks (no context capture; state travels via the tap storage pointer)

private func tapInit(_ tap: MTAudioProcessingTap, _ clientInfo: UnsafeMutableRawPointer?,
                     _ tapStorageOut: UnsafeMutablePointer<UnsafeMutableRawPointer?>) {
    tapStorageOut.pointee = clientInfo   // the retained AudioEQ passed in clientInfo
}

private func tapFinalize(_ tap: MTAudioProcessingTap) {
    let storage = MTAudioProcessingTapGetStorage(tap)
    Unmanaged<AudioEQ>.fromOpaque(storage).release()   // balance passRetained
}

private func tapPrepare(_ tap: MTAudioProcessingTap, _ maxFrames: CMItemCount,
                        _ format: UnsafePointer<AudioStreamBasicDescription>) {
    let eq = Unmanaged<AudioEQ>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    eq.prepare(sampleRate: format.pointee.mSampleRate,
               channels: Int(format.pointee.mChannelsPerFrame), maxFrames: Int(maxFrames))
}

private func tapUnprepare(_ tap: MTAudioProcessingTap) {
    let eq = Unmanaged<AudioEQ>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    eq.unprepareTap()
}

private func tapProcess(_ tap: MTAudioProcessingTap, _ numberFrames: CMItemCount,
                        _ flags: MTAudioProcessingTapFlags,
                        _ bufferListInOut: UnsafeMutablePointer<AudioBufferList>,
                        _ numberFramesOut: UnsafeMutablePointer<CMItemCount>,
                        _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
    var frames = numberFrames
    let status = MTAudioProcessingTapGetSourceAudio(tap, numberFrames, bufferListInOut,
                                                    flagsOut, nil, &frames)
    guard status == noErr else { return }
    numberFramesOut.pointee = frames
    let eq = Unmanaged<AudioEQ>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
    eq.process(bufferListInOut, frames: frames)
}

/// An interactive 10-band graphic EQ: drag each vertical fader to set that band's gain, with
/// the frequency labelled under each column. Drives `onChange(band, dB)`.
struct EQEditor: View {
    let gains: [Float]
    let onChange: (Int, Float) -> Void
    @Environment(\.palette) private var p

    private let range: Float = 12   // ±12 dB

    var body: some View {
        HStack(alignment: .top, spacing: 5) {
            ForEach(Array(EQ.bands.enumerated()), id: \.offset) { i, f in
                VStack(spacing: 5) {
                    fader(i).frame(maxWidth: .infinity)
                    Text(label(f)).font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundStyle(p.muted2)
                }
            }
        }
        .accessibilityLabel("Equalizer")
    }

    private func fader(_ i: Int) -> some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let mid = h / 2
            let g = gains.indices.contains(i) ? gains[i] : 0
            let frac = CGFloat(max(-range, min(range, g)) / range)   // -1 … +1
            let handleY = mid - frac * mid
            ZStack {
                Capsule().fill(p.glassFill).frame(width: 4)                    // track
                Rectangle().fill(p.edgeSoft).frame(height: 1).position(x: w / 2, y: mid)  // 0 dB
                // Fill from centre to the handle.
                Capsule().fill(p.text.opacity(0.55))
                    .frame(width: 4, height: abs(frac) * mid)
                    .position(x: w / 2, y: (mid + handleY) / 2)
                Circle().fill(p.text).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                    .position(x: w / 2, y: handleY)
            }
            .frame(width: w, height: h)
            .contentShape(Rectangle())
            .modifier(LinkCursor())
            .gesture(DragGesture(minimumDistance: 0).onChanged { v in
                let f = Float((mid - v.location.y) / mid)                       // +1 top … -1 bottom
                onChange(i, max(-range, min(range, f * range)))
            })
        }
        .frame(height: 104)
    }

    private func label(_ hz: Double) -> String {
        hz >= 1000 ? "\(Int(hz / 1000))k" : "\(Int(hz))"
    }
}

// MARK: - Room & vinyl DSP as an audio unit (the Slowed + Reverb engine's effects stage)


/// Hosts the EQ / room-and-vinyl DSP (`AudioEQ`) as an in-process audio unit, so the varispeed
/// (Slowed + Reverb) engine gets the same tone shaping the AVPlayer path applies through its
/// `MTAudioProcessingTap`. Without this, engaging Slowed + Reverb on a downloaded track silently
/// dropped the Room & vinyl effects and the EQ.
///
/// Registered once as an in-process v3 component; `AVAudioUnitEffect(audioComponentDescription:)`
/// then instantiates it synchronously, so it can sit in the chain from the engine's init.
final class RoomEffectAU: AUAudioUnit {
    static let componentDescription = AudioComponentDescription(
        componentType: kAudioUnitType_Effect,
        componentSubType: fourCC("cbrm"),
        componentManufacturer: fourCC("Cabn"),
        componentFlags: 0, componentFlagsMask: 0)

    /// Register the subclass with the system (idempotent — run before the first instantiation).
    static let register: Void = {
        AUAudioUnit.registerSubclass(RoomEffectAU.self, as: componentDescription,
                                     name: "Cabin: Room & vinyl", version: 1)
    }()

    /// The DSP. Push gains / room / amount here exactly as for the AVPlayer taps.
    let eq = AudioEQ(gains: EQ.flat.gains, room: Room.off, amount: 1)

    private let inputBus: AUAudioUnitBus
    private let outputBus: AUAudioUnitBus
    private var inBusses: AUAudioUnitBusArray!
    private var outBusses: AUAudioUnitBusArray!
    /// Backing storage for hosts that pull with null output buffers.
    private var scratch: AVAudioPCMBuffer?

    override init(componentDescription: AudioComponentDescription,
                  options: AudioComponentInstantiationOptions = []) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        inputBus = try AUAudioUnitBus(format: fmt)
        outputBus = try AUAudioUnitBus(format: fmt)
        try super.init(componentDescription: componentDescription, options: options)
        inBusses = AUAudioUnitBusArray(audioUnit: self, busType: .input, busses: [inputBus])
        outBusses = AUAudioUnitBusArray(audioUnit: self, busType: .output, busses: [outputBus])
        maximumFramesToRender = 4096
    }

    override var inputBusses: AUAudioUnitBusArray { inBusses }
    override var outputBusses: AUAudioUnitBusArray { outBusses }

    override func allocateRenderResources() throws {
        try super.allocateRenderResources()
        let fmt = outputBus.format
        eq.prepare(sampleRate: fmt.sampleRate, channels: Int(fmt.channelCount),
                   maxFrames: Int(maximumFramesToRender))
        scratch = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: maximumFramesToRender)
    }

    override func deallocateRenderResources() {
        eq.unprepareTap()
        scratch = nil
        super.deallocateRenderResources()
    }

    override var internalRenderBlock: AUInternalRenderBlock {
        let eq = self.eq
        let scratch = self.scratch
        return { _, timestamp, frameCount, _, outputData, _, pullInput in
            guard let pull = pullInput else { return kAudioUnitErr_NoConnection }
            let abl = UnsafeMutableAudioBufferListPointer(outputData)
            if let s = scratch {
                let src = UnsafeMutableAudioBufferListPointer(s.mutableAudioBufferList)
                for i in 0..<min(abl.count, src.count) where abl[i].mData == nil { abl[i].mData = src[i].mData }
            }
            for i in 0..<abl.count { abl[i].mDataByteSize = frameCount * UInt32(MemoryLayout<Float>.size) }
            var flags: AudioUnitRenderActionFlags = []
            let err = pull(&flags, timestamp, frameCount, 0, outputData)
            guard err == noErr else { return err }
            eq.process(outputData, frames: CMItemCount(frameCount))
            return noErr
        }
    }
}

private func fourCC(_ s: String) -> OSType { s.utf8.reduce(0) { ($0 << 8) | OSType($1) } }

// MARK: - Spectrum (the Equalizer page's faint live bars)

/// A small FFT over the EQ tap's latest output samples, folded into log-spaced bars.
enum Spectrum {
    static let size = 2048
    private static let log2n: vDSP_Length = 11
    nonisolated(unsafe) private static let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
    private static let window: [Float] = {
        var w = [Float](repeating: 0, count: size)
        vDSP_hann_window(&w, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        return w
    }()

    /// `count` bars from 30 Hz to 16 kHz, tilted +3 dB/octave so music's natural slope reads level.
    /// Raw magnitudes: the caller normalises them.
    static func bars(_ samples: [Float], sampleRate: Double, count: Int) -> [Float] {
        guard samples.count == size, let setup, count > 0, sampleRate > 0 else { return [] }
        var windowed = [Float](repeating: 0, count: size)
        vDSP_vmul(samples, 1, window, 1, &windowed, 1, vDSP_Length(size))
        let half = size / 2
        var re = [Float](repeating: 0, count: half), im = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                        vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }
        let binHz = sampleRate / Double(size)
        let lo = log2(30.0), hi = log2(16_000.0)
        return (0..<count).map { b in
            let f0 = pow(2, lo + (hi - lo) * Double(b) / Double(count))
            let f1 = pow(2, lo + (hi - lo) * Double(b + 1) / Double(count))
            let i0 = max(1, Int(f0 / binHz)), i1 = min(half - 1, max(i0, Int(f1 / binHz)))
            var sum: Float = 0
            for i in i0...i1 { sum += mags[i] }
            let mean = sum / Float(i1 - i0 + 1)
            return sqrtf(mean) * Float(sqrt((f0 + f1) / 2 / 100))
        }
    }
}
