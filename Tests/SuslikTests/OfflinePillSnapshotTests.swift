import AppKit
import Foundation
import SwiftUI
import Testing
@testable import SuslikKit
@testable import SuslikUI

// feature: offline.cache
/// The chat list's indicator through a wake whose first list request is lost (2026-12-07): "Offline" while asleep, then,
/// with the server answering, never "Offline" again, and gone once the list comes. SUSLIK_SNAPSHOTS=<dir> writes each
/// step at two widths, light and dark.
@MainActor @Suite struct OfflinePillSnapshotTests {
  static let session = Session(server: "demo", token: "demo", ownerName: "A", botName: "B")

  /// The indicator where the window shows it: at the foot of the place, over its content.
  static func place(_ f: Freshness) -> some View {
    ZStack(alignment: .bottom) {
      Color.clear
      FreshnessIndicator(sources: [f]).padding(.bottom, 14)
    }
  }

  func draw(_ f: Freshness, _ step: String) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    let looks: [(String, NSAppearance.Name)] = dir == nil ? [("light", .aqua)] : [("light", .aqua), ("dark", .darkAqua)]
    for (look, name) in looks {
      for w: CGFloat in dir == nil ? [320] : [320, 560] {
        let rep = try #require(await Offscreen.draw(Self.place(f), size: NSSize(width: w, height: 120), look: name, settle: 0.3))
        if let dir { try Offscreen.write(rep, "\(dir)/pill-\(step)-\(Int(w))-\(look).png") }
      }
    }
  }

  @Test func aWakeWithALostListRequest() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let s = Store(session: Self.session, backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    // Asleep: the live stream dropped 54 minutes ago and nothing answered.
    s.chatsFreshness.unreachable(since: Date().addingTimeInterval(-54 * 60 - 5))
    #expect(s.chatsFreshness.indicator.map { Freshness.text($0) } == "Offline · updated 54 min ago")
    try await draw(s.chatsFreshness, "1-asleep-offline")
    // Awake: the live stream is back, the list's request is lost.
    await backend.setChatsUnreachable(true)
    s.start()
    defer { s.stop() }
    try await untilOrStop("live") { s.live }
    // The hello's own catch-up refreshes too, and may finish after this one (it supersedes it): its settled word counts.
    await s.refresh()
    try await untilOrStop("the list's failure said") { s.chatsFreshness.indicator == .failed }
    #expect(s.chatsFreshness.state != .offline, "the server answers: Couldn't update · Retry, not Offline")
    try await draw(s.chatsFreshness, "2-awake-list-lost")
    // The list's connection works again: it comes by itself, the indicator goes.
    await backend.setChatsUnreachable(false)
    // By itself: the next try is the backoff's (ChatsRevive: 5, 10, 20, 40, at most 60 s after the last failed one).
    // A busy Mac fails more tries before the list's connection is back, and waits longer for the next: 20 s ran out
    // (run 48833976597). Past the longest backoff, so only a list that never comes back fails.
    try await untilOrStop("the list again", timeout: .seconds(120)) { s.chatsFreshness.state == .fresh }
    #expect(s.chatsFreshness.indicator == nil)
    try await draw(s.chatsFreshness, "3-list-back")
  }
}
