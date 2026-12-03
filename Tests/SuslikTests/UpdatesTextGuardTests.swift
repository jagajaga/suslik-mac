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

  /// The owner's order: the server's status, this app's version and Check for Updates, then what's new (the server's,
  /// then this app's) at the very end of the page.
  @Test func whatsNewComesLast() throws {
    let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/UpdatesSettings.swift"), encoding: .utf8)
    let body = try #require(text.range(of: "public var body: some View {"))
    let end = try #require(text.range(of: ".formStyle(.grouped)", range: body.upperBound..<text.endIndex))
    let page = String(text[body.upperBound..<end.lowerBound])
    let order = ["serverSection(server)", "appSection", "whatsNew(server)", "releases(server)", "appNotes"]
    let at = try order.map { piece in try #require(page.range(of: piece), "\(piece) is not on the page").lowerBound }
    #expect(at == at.sorted(), "Settings ▸ Updates must read \(order.joined(separator: " → "))")
    // Two headers, two names: "This App" over the version, "What's New in This App" over its notes at the end.
    #expect(text.components(separatedBy: "Text(\"This App\")").count == 2, "one \"This App\" header only")
    #expect(text.contains("Text(\"What's New in This App\")"))
  }
}
