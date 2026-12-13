import AppKit
import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: live.room
/// The Mac on the table at an in-person meeting (Listen to the Room in the live panel and the File menu): a room
/// session on the gateway, the microphone alone, everyone in one transcript; a call after it is a call again.
@MainActor @Suite(.serialized) struct LiveRoomMacTests {
  @Test func listenToTheRoomStartsARoomMeeting() async throws {
    _ = NSApplication.shared
    defer { LivePanel.shared.window?.orderOut(nil) }
    let live = LiveController()
    live.opener = { l, _, _ in
      l.startedAt = Date()
      l.phase = .listening
    }
    live.start(server: "https://example.invalid", token: "t", room: true)
    #expect(live.room)
    try await LiveNewCallTests.until(live, "listening") { $0 == .listening }

    live.phase = .idle
    live.start(server: "https://example.invalid", token: "t")
    #expect(!live.room, "a call after a meeting in the room is a call")
    try await LiveNewCallTests.until(live, "listening again") { $0 == .listening }
    live.phase = .idle
  }

  /// What the gateway gets: a room session from the Mac, its words as the room's.
  @Test func theRoomIsARoomSessionOnTheGateway() async throws {
    #expect(LiveOutFrame.start(id: "s1", lang: "en", app: LiveController.roomApp, event: nil, mode: "room").json()
            == #"{"app":"Mac (in person)","id":"s1","lang":"en","mode":"room","type":"live.start"}"#)
    #expect(LiveRouter.route(.mic, dictatingQuestion: false, micMuted: false, room: true) == .transcript(.room))
    let client = LiveClient(transport: DemoLiveTransport())
    let s = try await client.start(lang: "en", app: LiveController.roomApp, event: nil, mode: "room")
    #expect(s.state == "open")
    await client.close()
  }
}
