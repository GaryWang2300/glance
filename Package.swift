// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Glance",
    platforms: [.macOS(.v26)],
    dependencies: [.package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.18.8", traits: [])],
    targets: [
        .executableTarget(name: "Glance", dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
                          swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
