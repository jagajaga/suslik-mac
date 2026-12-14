// swift-tools-version:6.2
import PackageDescription

let package = Package(
  name: "Suslik",
  defaultLocalization: "en",
  platforms: [.macOS(.v26), .iOS(.v26)],
  products: [
    .executable(name: "Suslik", targets: ["Suslik"]),
    .library(name: "SuslikKit", targets: ["SuslikKit"]),
    .library(name: "SuslikUI", targets: ["SuslikUI"]),
    .library(name: "CirclesCore", targets: ["CirclesCore"]),
  ],
  dependencies: [
    // Updates (scripts/bundle.sh copies Sparkle.framework into the app; the feed is the gateway's /app/mac/appcast.xml).
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
    // Telegram for macOS's UI kit: the chat's message list is its TableView (Vendor/TelegramUI/README.md).
    .package(path: "Vendor/TelegramUI/packages/TGUIKit"),
  ],
  targets: [
    // Gateway client, models, live events, outbox, markdown: no UI, unit-tested.
    // Resources/connect: the server's generated extension catalogue and kinds (scripts/sync-catalog.sh), read by
    // ConnectResources (not Bundle.module: scripts/bundle.sh copies them into the app's own Resources).
    .target(name: "SuslikKit", dependencies: ["CirclesCore"], resources: [.copy("Resources/connect")]),
    // Circles' wire format (jagajaga/suslik frontdesk/PROTOCOL.md): dCBOR, owner envelopes and their Merkle tree,
    // P-256 raw signatures, the chains' replay, component signatures, X-Wing sealing, the recovery code. No UI, no
    // network; Tests/CirclesCoreTests checks it against the server's vectors, byte for byte.
    .target(name: "CirclesCore", dependencies: ["CArgon2"]),
    // Argon2id for the recovery code: the reference C implementation, pinned (Vendor/argon2/README.md).
    .target(name: "CArgon2", path: "Vendor/argon2",
            exclude: ["README.md", "LICENSE"],
            sources: ["src/argon2.c", "src/core.c", "src/encoding.c", "src/ref.c", "src/thread.c", "src/blake2/blake2b.c"],
            publicHeadersPath: "include",
            cSettings: [.define("ARGON2_NO_THREADS"), .headerSearchPath("src"),
                         // optimised in debug builds too: unoptimised, one derivation (256 MiB, t = 3) takes 8 s instead of 1
                         .unsafeFlags(["-O3"])]),
    // The screens and pieces both apps show (SwiftUI, macOS and iOS): written once, platform differences in small
    // adapters (Platform.swift). The iPhone app (iOS/) is a shell around them.
    .target(name: "SuslikUI", dependencies: ["SuslikKit"]),
    // The macOS app (SwiftUI).
    // Localizable.xcstrings: English (scripts/strings.py), copied into Suslik.app by scripts/bundle.sh.
    .executableTarget(name: "Suslik", dependencies: ["SuslikKit", "SuslikUI", .product(name: "Sparkle", package: "Sparkle"),
                                                     .product(name: "TGUIKit", package: "TGUIKit")], resources: [.process("Resources")]),
    // End-to-end check of the client against a real gateway (a throwaway test account).
    .executableTarget(name: "SuslikCheck", dependencies: ["SuslikKit"]),
    // Fixtures: read by path (#filePath); the meeting-export golden files are shared with the Android app's tests.
    .testTarget(name: "SuslikKitTests", dependencies: ["SuslikKit"], exclude: ["Fixtures"]),
    // The server's protocol vectors, copied (Vectors/SOURCE pins where from; a test fails when a copy differs).
    .testTarget(name: "CirclesCoreTests", dependencies: ["CirclesCore"], resources: [.copy("Vectors")]),
    // The app's own logic that needs AppKit (the chat list's row layouts): the app target, tested in place.
    .testTarget(name: "SuslikTests", dependencies: ["Suslik", "SuslikUI", .product(name: "TGUIKit", package: "TGUIKit")]),
  ]
)
