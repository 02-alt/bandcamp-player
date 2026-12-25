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

    func testCrackleIsMixedInAndTurnsOff() {
        // A loop shorter than one block, so it also has to wrap.
        let loop = CrackleLoop(interleaved: (0..<200).map { Int16($0 % 2 == 0 ? 8000 : -8000) }, sampleRate: 44_100)
        let eq = AudioEQ(gains: EQ.flat.gains)
        XCTAssertEqual(peak(eq), 0)
        eq.setCrackle(loop)
        let on = peak(eq, frames: 64)
        XCTAssertGreaterThan(on, 0.05); XCTAssertLessThan(on, 1)
        eq.setCrackle(nil)
        XCTAssertEqual(peak(eq), 0, accuracy: 0.0001)
    }

    func testBundledRecordingDecodes() async {
        let loop = await CrackleLoop.load()
        XCTAssertNotNil(loop)
        XCTAssertGreaterThan(loop?.frames ?? 0, 44_100 * 30)
    }
}
