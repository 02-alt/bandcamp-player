import XCTest
import AppKit
import SwiftUI
import ImageIO
import UniformTypeIdentifiers
@testable import Cabin

/// Offscreen frames of the floating player's shrink and return, sampled from its real spring at
/// 60 fps. Opt-in: `CABIN_FLOATFRAMES=<dir> swift test --filter FloatMorphFrames` writes
/// shrink.png / return.png (contact sheets) and shrink.gif / return.gif. Solid glass
/// (Reduce Transparency) because ImageRenderer can't draw materials.
@MainActor final class FloatMorphFrames: XCTestCase {
    func testRenderMorphFrames() throws {
        guard let dir = ProcessInfo.processInfo.environment["CABIN_FLOATFRAMES"] else {
            throw XCTSkip("set CABIN_FLOATFRAMES=<dir>")
        }
        FloatStage.solidForRenders = true
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let spring = FloatGeometry.spring
        let times = stride(from: 0.0, through: 0.6, by: 1.0 / 60).map { $0 }
        for (name, from, to) in [("shrink", 0.0, 1.0), ("return", 1.0, 0.0)] {
            let frames = times.map { t -> CGImage in
                let v = from + (to - from) * spring.value(target: 1.0, time: t)
                return render(m: CGFloat(v), label: String(format: "%3.0f ms  m=%.2f", t * 1000, v))
            }
            try writeSheet(frames.enumerated().filter { $0.offset % 3 == 0 }.map(\.element), to: out.appendingPathComponent("\(name).png"))
            try writeGIF(frames, to: out.appendingPathComponent("\(name).gif"))
        }
    }

    private func render(m: CGFloat, label: String) -> CGImage {
        let p = Palette(scheme: .dark)
        let g = FloatGeometry(width: 666)
        let sym = { (s: String, size: CGFloat) in AnyView(Image(systemName: s).font(.system(size: size)).foregroundStyle(p.text)) }
        let title = AnyView(Text("Things Behind the Sun — Nick Drake").font(.system(size: 13, weight: .semibold)).foregroundStyle(p.text).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading))
        let stage = FloatStage(
            m: m, h: 0, g: g, canExpand: true,
            art: AnyView(RoundedRectangle(cornerRadius: 5).fill(LinearGradient(colors: [Color(white: 0.55), Color(white: 0.25)], startPoint: .top, endPoint: .bottom)).frame(width: 48, height: 48)),
            title: title, smallTitle: title,
            artist: AnyView(Text("Nick Drake").font(.system(size: 11)).foregroundStyle(p.muted).lineLimit(1)),
            time: AnyView(Text("1:42 / 3:56").font(.system(size: 11).monospacedDigit()).foregroundStyle(p.muted)),
            line: AnyView(Capsule().fill(p.text.opacity(0.25)).frame(height: 3).overlay(alignment: .leading) { Capsule().fill(p.text.opacity(0.8)).frame(width: 60, height: 3) }),
            ring: AnyView(Circle().stroke(p.text.opacity(0.5), lineWidth: 2)),
            prev: sym("backward.fill", 17), play: sym("play.fill", 22), next: sym("forward.fill", 17),
            utilities: AnyView(HStack(spacing: 24) { ForEach(["heart", "speaker.wave.2.fill", "airplayaudio", "list.bullet"], id: \.self) { Image(systemName: $0).foregroundStyle(p.muted) } }.frame(maxWidth: .infinity, alignment: .trailing).padding(.trailing, 8)),
            onExpand: {}, onHover: { _ in })
        let view = VStack(spacing: 6) {
            Text(label).font(.system(size: 11).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
            stage
        }
        .padding(12)
        .frame(width: 690)
        .background(Color(white: 0.11))
        .environment(\.palette, p)
        let r = ImageRenderer(content: view)
        r.scale = 2
        return r.cgImage!
    }

    private func writeSheet(_ frames: [CGImage], to url: URL) throws {
        let w = frames[0].width, h = frames.reduce(0) { $0 + $1.height }
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        var y = h
        for f in frames { y -= f.height; c.draw(f, in: CGRect(x: 0, y: y, width: f.width, height: f.height)) }
        let d = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(d, c.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(d))
    }

    private func writeGIF(_ frames: [CGImage], to url: URL) throws {
        // Hold the end states so the loop reads; 1/60 s frames (most viewers clamp to 20 ms).
        let all = Array(repeating: frames[0], count: 30) + frames + Array(repeating: frames.last!, count: 30)
        let d = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, all.count, nil))
        CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for f in all {
            CGImageDestinationAddImage(d, f, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.02, kCGImagePropertyGIFUnclampedDelayTime: 0.02]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(d))
    }
}
