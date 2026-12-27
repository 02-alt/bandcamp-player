import AVFoundation
import CabinCore
import CryptoKit
import Foundation

/// Converted copies for the Wi-Fi transfer (M6): WAV/AIFF → Apple Lossless, and lossless → AAC
/// 256 kbps for "Save space". AVFoundation decodes and encodes; the result is cached under
/// Caches/…/TransferConversions keyed by the source's path, size, date and the encoding, so a
/// resumed or repeated transfer serves the same bytes. The original is only ever read.
actor TransferTranscoder {
    static let shared = TransferTranscoder()

    let cache: URL
    /// The cache is trimmed to this when sharing starts (oldest first).
    static let cacheLimit: Int64 = 8 << 30
    private var running: [String: Task<URL, Error>] = [:]

    init(cache: URL = TransferTranscoder.defaultCache) {
        self.cache = cache
    }

    static var defaultCache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "com.cabin.player", isDirectory: true)
            .appendingPathComponent("TransferConversions", isDirectory: true)
    }

    enum TranscodeError: Error { case noAudioTrack, cantRead, cantWrite(String) }

    /// The converted file for `source` (made once, then cached).
    func converted(_ source: URL, to encoding: TransferEncoding) async throws -> URL {
        guard encoding != .original else { return source }
        let out = cache.appendingPathComponent(try key(source, encoding) + ".m4a")
        if FileManager.default.fileExists(atPath: out.path) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: out.path)   // recently used
            return out
        }
        if let task = running[out.path] { return try await task.value }
        let task = Task.detached(priority: .userInitiated) { () throws -> URL in
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tmp = out.appendingPathExtension("tmp")
            try? FileManager.default.removeItem(at: tmp)
            do {
                try await Self.transcode(source, to: tmp, encoding: encoding)
                try FileManager.default.moveItem(at: tmp, to: out)
            } catch {
                try? FileManager.default.removeItem(at: tmp)
                throw error
            }
            return out
        }
        running[out.path] = task
        defer { running[out.path] = nil }
        return try await task.value
    }

    /// Path, size and modification date: an edited or replaced file gets a fresh conversion.
    private func key(_ source: URL, _ encoding: TransferEncoding) throws -> String {
        let a = try FileManager.default.attributesOfItem(atPath: source.path)
        let size = (a[.size] as? NSNumber)?.int64Value ?? 0
        let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let digest = SHA256.hash(data: Data("\(source.path)|\(size)|\(date)|\(encoding.rawValue)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// Delete the least recently used copies until the cache fits `limit`.
    func trim(to limit: Int64 = TransferTranscoder.cacheLimit) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: cache, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]) else { return }
        var entries = files.compactMap { url -> (URL, Int64, Date)? in
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) else { return nil }
            return (url, Int64(v.fileSize ?? 0), v.contentModificationDate ?? .distantPast)
        }
        var total = entries.reduce(0) { $0 + $1.1 }
        entries.sort { $0.2 < $1.2 }
        for (url, size, _) in entries where total > limit {
            try? fm.removeItem(at: url)
            total -= size
        }
    }

    // MARK: AVFoundation

    static func transcode(_ source: URL, to dest: URL, encoding: TransferEncoding) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw TranscodeError.noAudioTrack }
        let asbd = try await track.load(.formatDescriptions).first
            .flatMap { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee }
        let sourceRate = asbd.map { $0.mSampleRate } ?? 44_100
        let sourceChannels = Int(asbd?.mChannelsPerFrame ?? 2)
        let sourceBits = Int(asbd?.mBitsPerChannel ?? 0)

        let rate: Double, channels: Int, bits: Int
        let output: [String: Any]
        switch encoding {
        case .alac:
            rate = sourceRate
            channels = sourceChannels
            // ALAC takes 16/20/24/32-bit integers; float or unknown sources go as 24-bit.
            bits = [16, 20, 24, 32].contains(sourceBits) && (asbd?.mFormatFlags ?? 0) & kAudioFormatFlagIsFloat == 0 ? sourceBits : 24
            output = [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: rate,
                      AVNumberOfChannelsKey: channels, AVEncoderBitDepthHintKey: bits]
        case .aac256:
            // The AAC encoder tops out at 48 kHz and stereo; the reader resamples/downmixes.
            rate = sourceRate.truncatingRemainder(dividingBy: 44_100) == 0 ? 44_100 : 48_000
            channels = min(sourceChannels, 2)
            bits = 16
            output = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate,
                      AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 256_000]
        case .original:
            return
        }

        let reader = try AVAssetReader(asset: asset)
        let pcm = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: bits == 20 ? 24 : bits, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        ])
        pcm.alwaysCopiesSampleData = false
        guard reader.canAdd(pcm) else { throw TranscodeError.cantRead }
        reader.add(pcm)

        let writer = try AVAssetWriter(outputURL: dest, fileType: .m4a)
        writer.metadata = (try? await asset.load(.metadata)) ?? []   // keep the tags
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: output)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw TranscodeError.cantWrite("input") }
        writer.add(input)

        guard reader.startReading() else { throw reader.error ?? TranscodeError.cantRead }
        guard writer.startWriting() else { throw writer.error ?? TranscodeError.cantWrite("start") }
        writer.startSession(atSourceTime: .zero)

        let pump = Pump(reader: reader, output: pcm, input: input)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            input.requestMediaDataWhenReady(on: DispatchQueue(label: "cabin.transcode")) {
                if pump.run() { done.resume() }
            }
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? TranscodeError.cantRead
        }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? TranscodeError.cantWrite("finish") }
    }

    /// Moves samples from the reader to the writer while the writer wants more. Runs only on the
    /// writer's serial queue.
    private final class Pump: @unchecked Sendable {
        let reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput
        private var finished = false
        init(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput) {
            self.reader = reader; self.output = output; self.input = input
        }
        /// True once, when everything was handed over (or reading failed).
        func run() -> Bool {
            guard !finished else { return false }
            while input.isReadyForMoreMediaData {
                guard let buffer = output.copyNextSampleBuffer() else {
                    input.markAsFinished()
                    finished = true
                    return true
                }
                if !input.append(buffer) {
                    reader.cancelReading()
                    finished = true
                    return true
                }
            }
            return false
        }
    }
}
