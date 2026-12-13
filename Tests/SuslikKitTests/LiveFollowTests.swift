import Foundation
import Testing
@testable import SuslikKit

// feature: live.companion
/// Following a live call or meeting that runs on another device (gateway live.join): what the gateway sends a joined
/// device becomes the same transcript and questions with their answers, and a question asked here is answered here.
@MainActor @Suite(.serialized) struct LiveFollowTests {
  static let joined = #"""
  {"type":"live.joined","id":"j1","session":{"id":"S","startedAt":"2026-12-13T10:00:00.000Z","state":"open","lang":"en","mode":"room",
  "app":"iPhone (in person)","event":null,"people":[],"lastSeq":2,"stored":2,"meeting":null},
  "segments":[{"seq":1,"speaker":"room","t0":1,"t1":2,"text":"Hello."},{"seq":2,"speaker":"room","t0":3,"t1":4,"text":"The pilot ships Friday."}],
  "answers":[{"id":"q1","question":"When?","via":"typed","state":"done","at":1797156030000,"text":"Friday [00:03].",
  "quotes":[{"t":3,"speaker":"room","text":"The pilot ships Friday."}]}]}
  """#

  static func state(_ frames: [String]) throws -> LiveFollowState {
    var s = LiveFollowState()
    for f in frames { s.apply(try #require(LiveFollowFrame.decode(f))) }
    return s
  }

  @Test func joiningShowsTheCallSoFar() throws {
    let s = try Self.state([Self.joined])
    #expect(s.phase == .live)
    #expect(s.room, "a meeting in the room: nobody told apart")
    #expect(s.session?.app == "iPhone (in person)")
    #expect(s.lines.map(\.seq) == [1, 2])
    #expect(s.words == 5, "Hello. + The pilot ships Friday.")
    let a = try #require(s.answers.first)
    #expect(a.id == "q1" && a.question == "When?" && a.state == "done" && a.text == "Friday [00:03]." && a.quotes.count == 1)
    #expect(abs(a.askedAt - 30) < 0.01, "asked 30 s into the meeting")
  }

  @Test func whatHappensThereShowsHere() throws {
    var s = try Self.state([Self.joined,
      #"{"type":"live.transcript","session":"S","segments":[{"seq":3,"speaker":"room","t0":5,"t1":6,"text":"Budget stays."}]}"#,
      // The same segment again (a resend there) is shown once.
      #"{"type":"live.transcript","session":"S","segments":[{"seq":3,"speaker":"room","t0":5,"t1":6,"text":"Budget stays."}]}"#,
      // Another session's words are not this one's.
      #"{"type":"live.transcript","session":"OTHER","segments":[{"seq":9,"speaker":"room","t0":5,"t1":6,"text":"No."}]}"#,
      #"{"type":"live.question","id":"q2","session":"S","question":"Catch up (last 1 min)","via":"typed","action":"catchup"}"#,
      #"{"type":"live.answer","id":"q2","session":"S","state":"delta","text":"So far"}"#,
      #"{"type":"live.lang","session":"S","lang":"ru"}"#])
    #expect(s.lines.map(\.seq) == [1, 2, 3])
    #expect(s.answers.map(\.id) == ["q2", "q1"], "newest first")
    #expect(s.answers[0].action == .catchup && s.answers[0].text == "So far" && s.answers[0].waiting)
    #expect(s.session?.lang == "ru")
    s.apply(try #require(LiveFollowFrame.decode(#"{"type":"live.answer","id":"q2","session":"S","state":"done","text":"So far: Friday.","quotes":[]}"#)))
    #expect(s.answers[0].state == "done" && !s.answers[0].waiting)
  }

  @Test func theEndShowsWithItsMeeting() throws {
    var s = try Self.state([Self.joined,
      #"{"type":"live.ended","state":"saving","session":{"id":"S","startedAt":"2026-12-13T10:00:00.000Z","state":"saving","lang":"en","people":[],"lastSeq":2}}"#])
    #expect(s.phase == .ended(state: "saving", meeting: nil))
    #expect(s.showing)
    s.apply(try #require(LiveFollowFrame.decode(#"{"type":"live.ended","state":"saved","session":{"id":"S","startedAt":"","state":"saved","lang":"en","people":[],"lastSeq":2,"meeting":{"id":"M1","title":"Pilot plan","link":"suslik://meeting/M1"}}}"#)))
    #expect(s.phase == .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Pilot plan", link: "suslik://meeting/M1")))
    // Joining again after a reconnect, with nothing live now: how it ended stays.
    s.apply(try #require(LiveFollowFrame.decode(#"{"type":"live.joined","id":"j2","session":null,"segments":[],"answers":[]}"#)))
    #expect(s.phase == .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Pilot plan", link: "suslik://meeting/M1")))
    // Another session's end is not this one's.
    var t = try Self.state([Self.joined, #"{"type":"live.ended","state":"saved","session":{"id":"X","startedAt":"","state":"saved","lang":"en","people":[],"lastSeq":0}}"#])
    #expect(t.phase == .live)
    // A new call there replaces the last one here.
    t.apply(try #require(LiveFollowFrame.decode(#"{"type":"live.opened","session":{"id":"N","startedAt":"","state":"open","lang":"auto","mode":"call","app":"Zoom","people":[],"lastSeq":0}}"#)))
    #expect(t.phase == .live && t.session?.id == "N" && t.lines.isEmpty && t.answers.isEmpty && !t.room)
  }

  @Test func nothingLiveShowsNothing() throws {
    let s = try Self.state([#"{"type":"live.joined","id":"j1","session":null,"segments":[],"answers":[]}"#])
    #expect(s.phase == .nothing)
    #expect(!s.showing)
  }

  /// A question asked here that the gateway does not know after a reconnect (it went with the lost connection) says
  /// so, with Try Again, instead of thinking for ever.
  @Test func aQuestionLostWithTheConnectionSaysSo() throws {
    var s = try Self.state([Self.joined])
    s.mine.insert("q-here")
    s.answers.insert(LiveAnswer(id: "q-here", question: "Who signs?", askedAt: 40), at: 0)
    s.apply(try #require(LiveFollowFrame.decode(Self.joined)))
    let a = try #require(s.answers.first { $0.id == "q-here" })
    #expect(a.state == "error" && a.error != nil)
    #expect(s.answers.contains { $0.id == "q1" })
  }

  /// On the demo's server: a call is going on elsewhere, this device joins it, asks, and gets the answer here.
  @Test func aQuestionAskedHereIsAnsweredHere() async throws {
    DemoLive.following = "call"
    defer { DemoLive.following = nil }
    let f = LiveFollower()
    f.follow(transport: DemoLiveTransport())
    for _ in 0..<100 where f.state.phase != .live { try await Task.sleep(for: .milliseconds(50)) }
    #expect(f.state.phase == .live)
    #expect(!f.state.room && f.state.lines.contains { $0.speaker == .them })
    #expect(f.canAsk)
    f.question = "How much is the pilot?"
    f.ask()
    #expect(f.question.isEmpty)
    #expect(f.state.answers.first?.question == "How much is the pilot?")
    for _ in 0..<100 where f.state.answers.first?.state != "done" { try await Task.sleep(for: .milliseconds(50)) }
    #expect(f.state.answers.first?.state == "done")
    #expect(f.state.answers.first?.text.isEmpty == false)
    f.leave()
    #expect(!f.following && f.state.phase == .connecting && f.state.answers.isEmpty)
  }

  /// A room's words and a call's: the microphone on the table is the room; the call's sound has no part in it.
  @Test func theRoomRoutesTheMicrophoneToTheRoom() {
    #expect(LiveRouter.route(.mic, dictatingQuestion: false, micMuted: false, room: true) == .transcript(.room))
    #expect(LiveRouter.route(.mic, dictatingQuestion: true, micMuted: false, room: true) == .transcript(.room))
    #expect(LiveRouter.route(.call, dictatingQuestion: false, micMuted: false, room: true) == .drop)
    #expect(LiveRouter.route(.mic, dictatingQuestion: false, micMuted: false, room: false) == .transcript(.me))
  }
}
