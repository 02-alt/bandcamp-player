import XCTest
import AVFoundation
import CabinCore
@testable import Cabin

final class SoundEffectTests: XCTestCase {
    /// Runs `frames` of silence through the DSP and returns the loudest sample.
    private func peak(_ eq: AudioEQ, frames: AVAudioFrameCount = 512) -> Float {
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        eq.prepare(sampleRate: 48_000, channels: 2, maxFrames: Int(frames))
        for _ in 0..<8 { eq.process(buffer.mutableAudioBufferList, frames: CMItemCount(frames)) }
        let data = buffer.floatChannelData!
        return (0..<2).flatMap { c in (0..<Int(frames)).map { abs(data[c][$0]) } }.max()!
    }

    func testOnlyTheKeptRoomsRemain() {
        XCTAssertEqual(Room.presets.map(\.name), ["Tube Warmth", "Old Radio", "Through a Wall"])
        XCTAssertTrue(Room.preset(named: "Boombox").isNeutral)   // a saved, removed one reads as Off
    }

    func testFlatDSPKeepsSilenceSilent() {
        XCTAssertEqual(peak(AudioEQ(gains: EQ.flat.gains)), 0, accuracy: 0.0001)
    }
}
