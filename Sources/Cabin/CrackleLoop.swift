import AVFoundation

/// The recorded surface noise of a record (`Resources/vinyl-crackle.mp3`), decoded once and looped
/// under the music by `AudioEQ`. Mixed into the track itself rather than played beside it, so it
/// follows the volume, pauses, crossfades and AirPlay without any code of its own.
///
/// Never freed once loaded: the audio thread reads it, and must not be the one to release it.
final class CrackleLoop: @unchecked Sendable {
    let sampleRate: Double
    let frames: Int
    /// Interleaved stereo, 16-bit (half the memory of floats).
    private let samples: UnsafeMutablePointer<Int16>

    @MainActor private(set) static var loaded: CrackleLoop?

    /// Decode it off the main thread. Returns nil (no crackle) if the recording isn't in the bundle.
    @MainActor static func load() async -> CrackleLoop? {
        if let loaded { return loaded }
        let url = Bundle.cabinResources?.url(forResource: "vinyl-crackle", withExtension: "mp3")
        guard let url else { return nil }
        let loop = await Task.detached(priority: .userInitiated) { CrackleLoop(url: url) }.value
        if loaded == nil { loaded = loop }
        return loaded
    }

    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.processingFormat.channelCount == 2, file.length > 1,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, buffer.frameLength > 1,
              let data = buffer.int16ChannelData else { return nil }
        sampleRate = file.processingFormat.sampleRate
        frames = Int(buffer.frameLength)
        samples = .allocate(capacity: frames * 2)
        samples.update(from: data[0], count: frames * 2)
    }

    /// Made-up samples, for tests.
    init(interleaved: [Int16], sampleRate: Double) {
        self.sampleRate = sampleRate
        frames = interleaved.count / 2
        samples = .allocate(capacity: interleaved.count)
        samples.update(from: interleaved, count: interleaved.count)
    }

    /// Adds `count` frames of one channel to `out`, reading from `position` (in this loop's frames)
    /// and wrapping at its end. Audio thread: no allocation, no locks.
    func mix(into out: UnsafeMutablePointer<Float>, stride: Int, count: Int, channel: Int,
             from position: Double, step: Double, gain: Float) {
        let scale = gain / 32768, side = min(channel, 1), length = Double(frames)
        var at = position
        for i in 0..<count {
            let a = Int(at), b = a + 1 == frames ? 0 : a + 1
            let between = Float(at - Double(a))
            let x = Float(samples[a * 2 + side]), y = Float(samples[b * 2 + side])
            out[i * stride] += (x + (y - x) * between) * scale
            at += step
            if at >= length { at -= length }
        }
    }
}
