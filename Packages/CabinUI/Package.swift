// swift-tools-version:6.0
import PackageDescription

/// Cabin's shared SwiftUI layer: the design tokens (palette, spacing, radii, type scale), the
/// cover-colour ambient, small shared views, and the listening-stats models. CabinCore stays free of
/// UI frameworks (the play log and its iCloud sync live there); anything that needs SwiftUI/CoreImage
/// and is the same on Mac and iPhone lives here. `#if os(...)` only where the platforms genuinely differ.
let package = Package(
    name: "CabinUI",
    platforms: [.macOS(.v14), .iOS("26.0")],
    products: [
        .library(name: "CabinUI", targets: ["CabinUI"])
    ],
    targets: [
        .target(name: "CabinUI", path: "Sources/CabinUI"),
        .testTarget(name: "CabinUITests", dependencies: ["CabinUI"], path: "Tests/CabinUITests")
    ]
)
