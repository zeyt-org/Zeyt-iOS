// swift-tools-version: 5.9
// The sandbox of Pairx apps. WebKit only, so its tests run
// on macOS with `swift test` and on the iOS Simulator with `xcodebuild test`. The app does not use it yet.
import PackageDescription

let package = Package(
    name: "PairxApps",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "PairxApps", targets: ["PairxApps"])],
    targets: [
        .target(name: "PairxApps", path: "Sources/PairxApps", resources: [.copy("Resources/pairx-bridge.js")],
                swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]),
    ],
    swiftLanguageVersions: [.v5]
)
