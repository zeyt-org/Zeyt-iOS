// swift-tools-version: 5.9
// Video stickers: the WebM a sticker comes as, read in Swift, and its VP9 frames
// decoded by libvpx into pictures with alpha. Libvpx.xcframework is built by scripts/build-libvpx.sh (xcodegen runs it
// before generating the project) and is not committed.
import PackageDescription

let package = Package(
    name: "StickerVideo",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [.library(name: "StickerVideo", targets: ["StickerVideo"])],
    targets: [
        .binaryTarget(name: "Libvpx", path: "Libvpx.xcframework"),
        .target(name: "StickerVideo", dependencies: ["Libvpx"], path: "Sources/StickerVideo",
                linkerSettings: [.linkedFramework("Accelerate")]),
        .testTarget(name: "StickerVideoTests", dependencies: ["StickerVideo"], path: "Tests/StickerVideoTests"),
    ],
    swiftLanguageVersions: [.v5]
)
