import SwiftUI

#if canImport(AppKit)
import AppKit
/// The platform's bitmap image type. `NSImage` on macOS, `UIImage` on iOS/iPadOS.
typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
typealias PlatformImage = UIImage
#endif

extension PlatformImage {
    /// Load an image from a file URL, bridging `NSImage(contentsOf:)` / `UIImage(contentsOfFile:)`.
    static func load(contentsOf url: URL) -> PlatformImage? {
        #if canImport(AppKit)
        return NSImage(contentsOf: url)
        #else
        return UIImage(contentsOfFile: url.path)
        #endif
    }
}

extension View {
    /// Apply a fixed frame on macOS only (window / sheet sizing). No-op on iOS,
    /// where sheets and covers size themselves to the content and the screen.
    @ViewBuilder
    func macFrame(width: CGFloat? = nil, height: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        self
        #endif
    }
}

extension Image {
    /// Build a SwiftUI `Image` from the platform image type without `#if` at every call site.
    init(platformImage: PlatformImage) {
        #if canImport(AppKit)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

extension ImageRenderer {
    /// PNG bytes of the rendered content, bridging `NSImage` (tiff→NSBitmapImageRep)
    /// and `UIImage.pngData()` so callers don't branch per platform.
    @MainActor func pngData() -> Data? {
        #if canImport(AppKit)
        guard let img = nsImage, let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
        #elseif canImport(UIKit)
        return uiImage?.pngData()
        #endif
    }
}

/// Cross-platform clipboard, bridging `NSPasteboard` / `UIPasteboard`.
enum PlatformPasteboard {
    static func copy(_ string: String) {
        #if canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        #elseif canImport(UIKit)
        UIPasteboard.general.string = string
        #endif
    }
}
