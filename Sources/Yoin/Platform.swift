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

/// Presents the system share sheet for arbitrary items (e.g. a rendered poster file URL).
enum PlatformShare {
    @MainActor static func present(_ items: [Any]) {
        #if canImport(UIKit)
        guard let scene = UIApplication.shared.connectedScenes
                .first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              var top = scene.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        // iPad: anchor the popover to the screen centre so it isn't dismissed for lack of a source.
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
        #elseif canImport(AppKit)
        guard let view = NSApp.keyWindow?.contentView else { return }
        let picker = NSSharingServicePicker(items: items)
        picker.show(relativeTo: .zero, of: view, preferredEdge: .minY)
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
