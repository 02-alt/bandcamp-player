// swift-tools-version:6.0
import PackageDescription

// `swift test` here: loopback tests for the iPhone's push receiving (Sources/Yoin/MacPushCore.swift, symlinked)
// against CabinCore's real TransferServer, plus the .cabinalbum read path through ZIPFoundation.
let package = Package(
    name: "PushLoopback",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Packages/CabinCore"),
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", exact: "0.9.20"),
    ],
    targets: [
        .target(name: "PushCore", dependencies: ["CabinCore"], path: "Sources/PushCore",
                swiftSettings: [.define("CABIN_PUSH_LOOPBACK")]),
        .testTarget(name: "PushLoopbackTests", dependencies: ["PushCore", "CabinCore", "ZIPFoundation"],
                    path: "Tests/PushLoopbackTests"),
    ]
)
