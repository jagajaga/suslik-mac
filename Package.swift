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
  ],
  dependencies: [
    // Updates (scripts/bundle.sh copies Sparkle.framework into the app; the feed is the gateway's /app/mac/appcast.xml).
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.2"),
    // Telegram for macOS's UI kit: the chat's message list is its TableView (Vendor/TelegramUI/README.md).
    .package(path: "Vendor/TelegramUI/packages/TGUIKit"),
  ],
  targets: [
    // Gateway client, models, live events, outbox, markdown: no UI, unit-tested.
    // Resources/connect: the server's generated extension catalogue and kinds (scripts/sync-catalog.sh), read by
    // ConnectResources (not Bundle.module: scripts/bundle.sh copies them into the app's own Resources).
    // Resources/drawing: the icons a drawing in an answer may name (Lucide), read by DrawingIcons the same way.
    .target(name: "SuslikKit", resources: [.copy("Resources/connect"), .copy("Resources/drawing")]),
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
    // The app's own logic that needs AppKit (the chat list's row layouts): the app target, tested in place.
    .testTarget(name: "SuslikTests", dependencies: ["Suslik", "SuslikUI", .product(name: "TGUIKit", package: "TGUIKit")]),
  ]
)
