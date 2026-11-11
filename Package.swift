// swift-tools-version:6.2
import PackageDescription

let package = Package(
  name: "Suslik",
  platforms: [.macOS(.v26)],
  products: [
    .executable(name: "Suslik", targets: ["Suslik"]),
    .library(name: "SuslikKit", targets: ["SuslikKit"]),
  ],
  targets: [
    // Gateway client, models, live events, outbox, markdown: no UI, unit-tested.
    .target(name: "SuslikKit"),
    // The macOS app (SwiftUI).
    .executableTarget(name: "Suslik", dependencies: ["SuslikKit"]),
    // End-to-end check of the client against a real gateway (a throwaway test account).
    .executableTarget(name: "SuslikCheck", dependencies: ["SuslikKit"]),
    .testTarget(name: "SuslikKitTests", dependencies: ["SuslikKit"]),
  ]
)
