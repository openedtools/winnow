// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Winnow",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Winnow",
            path: "Sources/Winnow"
        ),
        .testTarget(
            name: "WinnowTests",
            dependencies: ["Winnow"],
            path: "Tests/WinnowTests"
        ),
    ],
    swiftLanguageModes: [.v5]
)
