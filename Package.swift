// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "RangeTaChambre",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "RTCCore"),
        .executableTarget(name: "rtc", dependencies: ["RTCCore"]),
        .executableTarget(name: "RangeTaChambre", dependencies: ["RTCCore"]),
        // Swift Testing and XCTest need full Xcode; this runs with the command line tools.
        .executableTarget(name: "rtc-tests", dependencies: ["RTCCore"]),
    ]
)
