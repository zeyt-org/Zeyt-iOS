// swift-tools-version: 5.9
// libzeyt for the iPhone and Mac apps: the library as an xcframework and its Swift bindings, both
// built by `cargo xtask ios` in libzeyt/ (xcodegen runs it before generating the project). Neither is committed.
// One library, two modules: ZeytCrypto (chats, calls, keys) and ZeytDocs (Zeyt Docs and Tables, isomorph/crates/docs). A
// target links the code of only the modules it imports, so the notification extension takes ZeytCrypto alone.
import PackageDescription

let package = Package(
    name: "ZeytCrypto",
    platforms: [.macOS(.v13), .iOS(.v16)],
    products: [
        .library(name: "ZeytCrypto", targets: ["ZeytCrypto"]),
        .library(name: "ZeytDocs", targets: ["ZeytDocs"]),
    ],
    targets: [
        .binaryTarget(name: "ZeytCryptoFFI", path: "ZeytCryptoFFI.xcframework"),
        // SQLCipher inside the library encrypts with CommonCrypto, which lives in Security.framework.
        .target(
            name: "ZeytCrypto", dependencies: ["ZeytCryptoFFI"], path: "Sources/ZeytCrypto",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(
            name: "ZeytDocs", dependencies: ["ZeytCryptoFFI"], path: "Sources/ZeytDocs",
            linkerSettings: [.linkedFramework("Security")]
        ),
        .testTarget(name: "ZeytCryptoTests", dependencies: ["ZeytCrypto"], path: "Tests/ZeytCryptoTests"),
    ],
    swiftLanguageVersions: [.v5]
)
