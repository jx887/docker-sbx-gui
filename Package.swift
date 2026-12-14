// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "SbxControl",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SbxControl", targets: ["SbxControl"]),
    ],
    targets: [
        // CLI runner, JSON handling and output parsers (no UI).
        .target(name: "SbxKit"),
        // SwiftUI app.
        .executableTarget(name: "SbxControl", dependencies: ["SbxKit"]),
        .testTarget(name: "SbxKitTests", dependencies: ["SbxKit"]),
    ]
)
