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

  /// The update channel's choice says the two channels by name (feature: updates).
  @Test func theChannelsAreNamed() {
    #expect(UpdateChannelRow.title(.stable) == "Stable" && UpdateChannelRow.title(.upstream) == "Upstream")
    #expect(UpdatesInfo.Channel.allCases == [.stable, .upstream], "Stable first, as the choice shows them")
  }

  @Test func anEmptyDetailShowsNoLine() {
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "  \n")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: nil)) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: true, detail: "Ready")) == nil)
    #expect(UpdatesSettings.updateNowLine(.init(available: false, detail: "Run ./update on the server.")) == "Run ./update on the server.")
  }

  /// The server's own update check says what it is and when (daily, last at a clock time), never a bare "Checked 9
  /// hr. ago" over This App's "looks for them every few minutes" (the two read as a contradiction).
  @MainActor @Test func theServerCheckSaysDailyAndWhen() {
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
    let en = Locale(identifier: "en_GB")
    let now = Date(timeIntervalSince1970: 1_795_000_000)  // 18 Nov 2026, 11:06 UTC
    func line(_ s: UpdatesInfo.Server) -> String? { UpdatesSettings.checkedLine(s, now: now, calendar: utc, locale: en) }
    let t = now.timeIntervalSince1970
    #expect(line(.init(running: "untagged", checkedAt: t - 9 * 3600)) == "Server update check: daily, last 02:06")
    #expect(line(.init(running: "untagged", checkedAt: t - 30 * 3600)) == "Server update check: daily, last yesterday 05:06")
    #expect(line(.init(running: "v1.3.0", latest: "v1.3.0", checkedAt: t - 3 * 86400)) == "Latest v1.3.0 · checked daily, last 15 Nov, 11:06")
    #expect(line(.init(running: "untagged")) == "Server update check: daily, not run yet")
    #expect(line(.init(running: "v1.2.0", latest: "v1.2.0", checkedAt: t - 3600, problem: "check_failed"))
            == "Your server couldn't reach the list of releases. Last daily check: 10:06.")
    // a server clock a little ahead: its time, never one still to come
    #expect(line(.init(running: "untagged", checkedAt: t + 120)) == "Server update check: daily, last 11:06")
  }

  /// This App's action follows what the row says: a newer version is offered for install, else a check; when the
  /// updater cannot do either there is no greyed button but the reason (the Mac demo showed "Check for Updates" greyed
  /// beside "Version 2.2.0 is available", 5 Dec 2026).
  @Test func theAppActionFollowsTheState() {
    typealias A = UpdatesSettings.AppAction
    #expect(UpdatesSettings.appAction(newer: "2.2.0", canCheck: true, cannotCheck: nil) == A.install("2.2.0"))
    #expect(UpdatesSettings.appAction(newer: nil, canCheck: true, cannotCheck: nil) == A.check)
    #expect(UpdatesSettings.appAction(newer: "2.2.0", canCheck: false, cannotCheck: "The demo doesn't install updates.")
            == A.cannot("The demo doesn't install updates."))
    #expect(UpdatesSettings.appAction(newer: nil, canCheck: false, cannotCheck: "Suslik is checking for updates now.")
            == A.cannot("Suslik is checking for updates now."))
    // never a bare greyed button: a reason even when the updater gave none
    guard case .cannot(let why) = UpdatesSettings.appAction(newer: "2.2.0", canCheck: false, cannotCheck: " ") else {
      Issue.record("a greyed button"); return
    }
    #expect(!why.isEmpty)
    // and no `.disabled(` on This App's row: a button there is always one that can be pressed
    let text = (try? String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/UpdatesSettings.swift"), encoding: .utf8)) ?? ""
    if let start = text.range(of: "private var appSection"), let end = text.range(of: "@ViewBuilder private var appNotes", range: start.upperBound..<text.endIndex) {
      #expect(!text[start.upperBound..<end.lowerBound].contains(".disabled("), "This App's row greys a button")
    } else { Issue.record("appSection not found") }
  }

  /// The owner's order: the server's status, this app's version and Check for Updates, then what's new (the server's,
  /// then this app's) at the very end of the page.
  @Test func whatsNewComesLast() throws {
    let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/UpdatesSettings.swift"), encoding: .utf8)
    let body = try #require(text.range(of: "public var body: some View {"))
    let end = try #require(text.range(of: ".formStyle(.grouped)", range: body.upperBound..<text.endIndex))
    let page = String(text[body.upperBound..<end.lowerBound])
    let order = ["serverSection(server", "appSection", "whatsNew(server)", "releases(server)", "appNotes"]
    let at = try order.map { piece in try #require(page.range(of: piece), "\(piece) is not on the page").lowerBound }
    #expect(at == at.sorted(), "Settings ▸ Updates must read \(order.joined(separator: " → "))")
    // Two headers, two names: "This App" over the version, "What's New in This App" over its notes at the end.
    #expect(text.components(separatedBy: "Text(\"This App\")").count == 2, "one \"This App\" header only")
    #expect(text.contains("Text(\"What's New in This App\")"))
  }
}
