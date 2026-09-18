#if os(macOS)
import SwiftUI

// Compatibility shims so shared iOS view code compiles unchanged on macOS. macOS has no
// navigation bar and sizes sheets itself, so these iOS-only modifiers become no-ops (or map
// to the nearest macOS equivalent). Keeps one code path for both platforms.

/// Stand-in for iOS `NavigationBarItem.TitleDisplayMode` (which doesn't exist on macOS).
enum NavBarTitleDisplayModeShim { case automatic, inline, large }

extension View {
    /// No-op on macOS (no navigation bar).
    func navigationBarTitleDisplayMode(_ mode: NavBarTitleDisplayModeShim) -> some View { self }
}

extension ToolbarItemPlacement {
    /// iOS-only placements → the macOS default toolbar slot.
    static var topBarTrailing: ToolbarItemPlacement { .automatic }
    static var topBarLeading: ToolbarItemPlacement { .automatic }
}
#endif
