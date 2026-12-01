import Foundation
import Testing
@testable import SuslikKit

/// In-person meetings (the iPhone's and Android's room mode) on the shared live client, and the demo's scripted gateway.
@Suite(.serialized) struct LiveRoomTests {
  @Test func roomFramesAreTheGatewaysMode() {
    #expect(LiveOutFrame.start(id: "s1", lang: "en", app: "iPhone (in person)", event: nil, mode: "room").json()
            == #"{"app":"iPhone (in person)","id":"s1","lang":"en","mode":"room","type":"live.start"}"#)
    // A call says no mode (the gateway's default), as before.
    #expect(!LiveOutFrame.start(id: "s1", lang: "en", app: "Zoom", event: nil).json().contains("mode"))
    let seg = LiveSegment(seq: 1, speaker: .room, t0: 1, t1: 2, text: "Hello.", lang: "en")
    #expect(LiveOutFrame.segment(session: "S", seg).json().contains(#""speaker":"room""#))
  }

  /// The gateway hears one speaker in the room: the segmenter keeps the room's pieces in order and joins close ones.
  @Test func theRoomIsOneSpeaker() {
    var s = LiveSegmenter()
    var out = s.add(TranscriptPiece(speaker: .room, text: "One.", start: 0, end: 1))
    out += s.add(TranscriptPiece(speaker: .room, text: "Two.", start: 1.5, end: 2))
    out += s.add(TranscriptPiece(speaker: .room, text: "Three.", start: 5, end: 6))
    out += s.flush(now: .infinity, force: true)
    #expect(out.map(\.text) == ["One. Two.", "Three."])
    #expect(out.allSatisfy { $0.speaker == .room })
  }

  /// A recovered room meeting goes to a new session as a room again: the journal keeps the mode.
  @Test func theJournalKeepsTheMode() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-room-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let j = try LiveJournal.create(in: dir, lang: "en", app: "iPhone (in person)", event: nil, mode: "room")
    j.release()
    #expect(try LiveJournal.open(j.url).mode == "room")
  }

  private func call(_ texts: [String]) async throws -> LiveSessionInfo? {
    let client = LiveClient(transport: DemoLiveTransport())
    let s = try await client.start(lang: "en", app: "iPhone (in person)", event: nil, mode: "room")
    #expect(s.state == "open")
    for (i, t) in texts.enumerated() {
      await client.send(LiveSegment(seq: i + 1, speaker: .room, t0: Double(i), t1: Double(i) + 1, text: t))
    }
    let end = try await client.end(discard: false, timeout: 10)
    await client.close()
    return end
  }

  /// The demo's whole meeting makes a meeting (one of the demo's, so it opens).
  @Test func theDemoMeetingIsSaved() async throws {
    let s = try await call(DemoLive.script.map(\.text))
    #expect(s?.state == "saved")
    #expect(s?.meeting?.id == DemoLive.meeting.id)
  }

  /// Under 20 words: no meeting, as the gateway does (what the "may not be saved" warning is about).
  @Test func aFewWordsAreNotSaved() async throws {
    let s = try await call(["Thanks for coming in."])
    #expect(s?.state == "discarded")
    #expect(s?.meeting == nil)
  }

  /// A question streams its answer with a quote of the room.
  @Test func theDemoAnswersQuestions() async throws {
    let client = LiveClient(transport: DemoLiveTransport())
    _ = try await client.start(lang: "en", app: nil, event: nil, mode: "room")
    let id = try await client.ask("What did we agree?", voice: false)
    var done: LiveInFrame?
    for await f in client.frames {
      if case .answer(let a, "done", _, _, _) = f, a == id { done = f; break }
    }
    await client.close()
    guard case .answer(_, _, let text?, let quotes, _) = done else { Issue.record("no answer"); return }
    #expect(!text.isEmpty)
    #expect(quotes.first?.speaker == .room)
  }
}
