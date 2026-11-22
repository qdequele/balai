// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RangeTaChambre",
    platforms: [.macOS(.v14)],
    dependencies: [
        // Auto-updates for the app only; pinned to the current 2.x release.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    ],
    targets: [
        .target(name: "RTCCore"),
        .executableTarget(name: "rtc", dependencies: ["RTCCore"]),
        .executableTarget(
            name: "RangeTaChambre",
            dependencies: ["RTCCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]),
        // Swift Testing and XCTest need full Xcode; this runs with the command line tools.
        .executableTarget(name: "rtc-tests", dependencies: ["RTCCore"]),
    ]
)
