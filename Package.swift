// swift-tools-version:5.9
// Platform-independent core of Glass HTML Studio (library, search, network policy, bridge validation,
// syntax highlighting). Lets the core logic be built and tested with `swift test` on macOS or Linux.
// The iOS app itself is generated from project.yml with XcodeGen.
import PackageDescription

let package = Package(
    name: "GlassCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "GlassCore", targets: ["GlassCore"])],
    targets: [
        .target(name: "GlassCore", path: "GlassHTMLStudio/Core"),
        .testTarget(name: "GlassCoreTests", dependencies: ["GlassCore"], path: "Tests/GlassCoreTests"),
    ]
)
