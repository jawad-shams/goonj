// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Goonj",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "Goonj", targets: ["Goonj"])
    ],
    targets: [
        // Plain logic with no UI: the wire protocol and the jitter buffer. Unit-tested.
        .target(name: "GoonjCore"),
        // The menu-bar app: networking, audio output and the popover.
        .executableTarget(
            name: "Goonj",
            dependencies: ["GoonjCore"]
        ),
        .testTarget(
            name: "GoonjCoreTests",
            dependencies: ["GoonjCore"]
        )
    ],
    swiftLanguageModes: [.v5]
)
