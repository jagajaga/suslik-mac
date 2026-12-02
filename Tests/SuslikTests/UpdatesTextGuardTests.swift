import Foundation
import Testing
import SuslikKit
@testable import SuslikUI

/// Settings ▸ Updates shows only what the server and the publisher wrote: no placeholder of the app's own, such as
/// "coming soon", in the screen, its model, the demo or the strings catalog, and no line when the server's
/// `updateNow.detail` is empty. feature: updates
@Suite struct UpdatesTextGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static let files = ["Sources/SuslikUI/UpdatesSettings.swift", "Sources/SuslikKit/UpdatesInfo.swift",
                      "Sources/SuslikKit/DemoAccount.swift", "Sources/Suslik/Resources/Localizable.xcstrings"]

  @Test func noComingSoon() throws {
    for f in Self.files {
      let text = try String(contentsOf: Self.root.appendingPathComponent(f), encoding: .utf8)
      #expect(text.range(of: "coming soon", options: .caseInsensitive) == nil, "\(f) says \"coming soon\"")
    }
    for info in [UpdatesInfo.Demo.updateAvailable(app: "2.1.4"), .Demo.upToDate(app: "2.1.4"), .Demo.development(app: "2.1.4")] {
      #expect(info.server.flatMap { UpdatesSettings.updateNowLine($0.updateNow) } == nil)
    }
  }

  @Test func anEmptyDetailShowsNoLine() {
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "  \n")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: nil)) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: true, detail: "Ready")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "Run ./update on the server.")) == "Run ./update on the server.")
  }
}
