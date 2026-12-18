// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Pillowcast",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Pillowcast",
            path: "Sources/Pillowcast"
        )
    ],
    swiftLanguageModes: [.v5]
)
