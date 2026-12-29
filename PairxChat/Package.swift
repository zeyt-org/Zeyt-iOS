// swift-tools-version: 5.9
// Builds only the Foundation-only chat core for `swift test` on macOS. The app
// target compiles Core and UI together (project.yml); this file is not part of it.
import PackageDescription

let package = Package(
    name: "PairxChatCore",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "PairxChatCore", targets: ["PairxChatCore"])],
    // The chat's binary frames; the same version as in project.yml.
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.36.1"),
        .package(path: "../ZeytCrypto"),
    ],
    targets: [
        .target(name: "PairxChatCore", dependencies: [
            .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            .product(name: "ZeytCrypto", package: "ZeytCrypto"),
            // Zeyt Docs' model (Core/Docs): the same library, its own module.
            .product(name: "ZeytDocs", package: "ZeytCrypto"),
        ], path: "Sources/Core",
                swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]),
        .testTarget(name: "PairxChatCoreTests", dependencies: ["PairxChatCore"], path: "Tests/Core"),
    ],
    swiftLanguageVersions: [.v5]
)
