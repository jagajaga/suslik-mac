// swift-tools-version:6.2
import PackageDescription

let package = Package(
  name: "Suslik",
  defaultLocalization: "en",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Suslik", targets: ["Suslik"]),
    .library(name: "SuslikKit", targets: ["SuslikKit"]),
  ],
  dependencies: [
    // Updates (scripts/bundle.sh copies Sparkle.framework into the app; the feed is the gateway's /app/mac/appcast.xml).
    .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
  ],
  targets: [
    // Gateway client, models, live events, outbox, markdown: no UI, unit-tested.
    .target(name: "SuslikKit"),
    // The macOS app (SwiftUI).
    // Localizable.xcstrings: English and Russian (scripts/strings-ru.py), copied into Suslik.app by scripts/bundle.sh.
    .executableTarget(name: "Suslik", dependencies: ["SuslikKit", .product(name: "Sparkle", package: "Sparkle")], resources: [.process("Resources")]),
    // End-to-end check of the client against a real gateway (a throwaway test account).
    .executableTarget(name: "SuslikCheck", dependencies: ["SuslikKit"]),
    .testTarget(name: "SuslikKitTests", dependencies: ["SuslikKit"]),
  ]
)
