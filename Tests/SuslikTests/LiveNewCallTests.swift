import AppKit
import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

/// After a call has ended, a new one starts from every way in, and × leaves nothing of the last one (owner,
/// 2026-12-02: the panel stayed on "Saved" and no new call could be started). feature: live.session
@MainActor @Suite(.serialized) struct LiveNewCallTests {
  /// A controller whose calls go to the demo's scripted gateway: each start opens a session there and sends enough
  /// words for a meeting, so Stop ends as "saved". `opened` counts the calls started.
  @MainActor final class Scripted {
    let live = LiveController()
    var opened = 0
    init() {
      live.opener = { [unowned self] l, _, _ in
        let client = LiveClient(transport: DemoLiveTransport())
        do { _ = try await client.start(lang: "en", app: nil, event: nil) } catch { l.phase = .failed("\(error)"); return }
        await client.send(LiveSegment(seq: 1, speaker: .them, t0: 0, t1: 9, text: String(repeating: "the pilot ships on the twelfth ", count: 5)))
        l.client = client
        l.startedAt = Date()
        l.phase = .listening
        self.opened += 1
      }
    }
  }

  static let store = Store(session: Session(server: "https://example.invalid", token: "t", ownerName: "A", botName: "B"),
                           backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))

  static func until(_ live: LiveController, _ what: String, _ ok: (LiveController.Phase) -> Bool) async throws {
    // Up to the tests' wait (Eventually.swift), not 10 s: it returns the moment the phase holds.
    let end = ContinuousClock.now.advanced(by: waitLimit)
    while !ok(live.phase), ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
    #expect(ok(live.phase), "never \(what): \(live.phase)")
  }

  static func saved(_ p: LiveController.Phase) -> Bool { if case .ended("saved", _) = p { true } else { false } }

  /// Start, Stop, the Saved card, then the File menu / menu bar / ⌥⇧Space way in: a new call is listening, with
  /// nothing of the last one.
  @Test func aNewCallStartsAfterASavedOne() async throws {
    _ = NSApplication.shared
    defer { LivePanel.shared.window?.orderOut(nil) }
    let s = Scripted(), live = s.live
    live.open(store: Self.store)
    #expect(live.phase == .idle, "the first open shows the start card")
    live.start(store: Self.store)
    try await Self.until(live, "listening") { $0 == .listening }
    live.lines = [LiveSegment(seq: 1, speaker: .them, t0: 0, t1: 9, text: "the last call")]
    live.answers = [LiveAnswer(id: "A", question: "Price?", voice: false, askedAt: 3)]
    live.stop()
    try await Self.until(live, "saved", Self.saved)
    #expect(live.client == nil, "the last call is torn down before its card shows")
    #expect(live.finished && !live.active)

    live.open(store: Self.store)
    try await Self.until(live, "listening again") { $0 == .listening }
    #expect(s.opened == 2)
    #expect(live.lines.isEmpty && live.answers.isEmpty, "nothing of the last call")
    #expect(live.client != nil)

    // The Saved card's New Call does the same.
    live.stop()
    try await Self.until(live, "saved again", Self.saved)
    live.start(store: Self.store)
    try await Self.until(live, "listening a third time") { $0 == .listening }
    #expect(s.opened == 3)
    live.stop()
    try await Self.until(live, "saved a third time", Self.saved)
  }

  /// × (or Esc) on a finished call's card: back to the start card, nothing of the call kept; on a call going on it
  /// changes nothing.
  @Test func closingAFinishedCardClearsIt() {
    let live = LiveController()
    live.lines = [LiveSegment(seq: 1, speaker: .them, t0: 0, t1: 9, text: "the last call")]
    live.phase = .listening
    live.clearFinished()
    #expect(live.phase == .listening && live.lines.count == 1)
    for end in [LiveController.Phase.ended(state: "saved", meeting: LiveMeetingRef(id: "M", title: "T", link: "suslik://meeting/M")),
                .ended(state: "discarded", meeting: nil), .failed("no")] {
      live.phase = end
      live.notice = "old"
      live.clearFinished()
      #expect(live.phase == .idle && live.lines.isEmpty && live.notice == nil, "\(end)")
      live.lines = [LiveSegment(seq: 1, speaker: .them, t0: 0, t1: 9, text: "the last call")]
    }
  }

  /// Every way into the live assistant outside its panel goes through LiveController.open, which starts a new call
  /// after a finished one: showing the panel directly brought back the Saved card with no way on.
  @Test func everyWayInGoesThroughOpen() throws {
    var direct: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() where f.deletingLastPathComponent().lastPathComponent != "Live" {
      for (i, l) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated()
      where l.contains("LivePanel.shared.show(") || l.contains("LivePanel.shared.toggle(") && !l.contains("HotKey.livePressed") {
        direct.append("\(f.lastPathComponent):\(i + 1)")
      }
    }
    #expect(direct.isEmpty, "Open the live assistant with LiveController.shared.open(store:):\n\(direct.joined(separator: "\n"))")
  }
}
