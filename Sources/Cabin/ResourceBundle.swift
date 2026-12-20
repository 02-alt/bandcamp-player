import Foundation

extension Bundle {
    /// Non-trapping stand-in for SwiftPM's synthesized `Bundle.module`. That generated accessor
    /// calls `fatalError` when `Cabin_Cabin.bundle` isn't beside the executable — which crashed the
    /// hand-packaged .app (see AlbumTheme). This resolves the same bundle by hand and returns nil
    /// instead, so callers fall back gracefully. Resolved once and cached.
    static let cabinResources: Bundle? = {
        let bundleName = "Cabin_Cabin.bundle"
        let candidates = [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle(for: BundleToken.self).resourceURL,
            Bundle(for: BundleToken.self).bundleURL,
        ]
        for case let dir? in candidates {
            if let b = Bundle(url: dir.appendingPathComponent(bundleName)) { return b }
        }
        return nil
    }()
}

private final class BundleToken {}
