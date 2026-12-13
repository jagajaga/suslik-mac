import AppKit
import Foundation
import Synchronization
import SwiftUI
import SuslikUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// Every question he asks in the live panel ends in an answer, or in an error he can see with Try Again: never in
/// nothing (owner: "when I ask a question, the answer never appears"). feature: live.session
@MainActor @Suite(.serialized) struct LiveAnswersTests {
  /// A gateway whose answers can be held, refused, lost with the socket, or answered at once.
  final class Gw: LiveTransport, @unchecked Sendable {
    enum Mode { case answer, hold, refuse, hangSend }
    struct State {
      var mode = Mode.answer
      /// Whether a live.end is answered (saved) or met with silence (a save that never finishes).
      var endSilent = false
      /// What a resume answers about the call's questions (nil: a gateway from before it said).
      var known: [String]? = []
      var asks: [String] = []
      var conns = 0
    }
    let st = Mutex(State())
    let conns = Mutex<[Conn]>([])

    final class Conn: LiveConnection, @unchecked Sendable {
      let gw: Gw
      let (inbox, cont) = AsyncStream.makeStream(of: String.self)
      let dead = Mutex(false)
      init(_ gw: Gw) { self.gw = gw }
      func send(_ text: String) async throws {
        if dead.withLock({ $0 }) { throw URLError(.networkConnectionLost) }
        let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        let id = o["id"] as? String ?? ""
        switch o["type"] as? String {
        case "live.start":
          cont.yield(#"{"type":"live.started","id":"\#(id)","session":\#(Gw.session(nil))}"#)
        case "live.resume":
          cont.yield(#"{"type":"live.started","id":"\#(id)","session":\#(Gw.session(gw.st.withLock { $0.known }))}"#)
        case "live.ask":
          let mode = gw.st.withLock { $0.asks.append(id); return $0.mode }
          switch mode {
          case .answer:
            cont.yield(#"{"type":"live.answer","id":"\#(id)","state":"thinking"}"#)
            cont.yield(#"{"type":"live.answer","id":"\#(id)","state":"done","text":"The pilot is $40k [00:05]","quotes":[]}"#)
          case .hold:
            cont.yield(#"{"type":"live.answer","id":"\#(id)","state":"thinking"}"#)
          case .refuse:
            cont.yield(#"{"type":"live.error","id":"\#(id)","of":"live.ask","status":429,"error":"Too many questions: wait a little"}"#)
          case .hangSend:
            try await Task.sleep(for: .seconds(3600))
          }
        case "live.end":
          if !gw.st.withLock({ $0.endSilent }) {
            cont.yield(#"{"type":"live.ended","id":"\#(id)","state":"saved","session":\#(Gw.session(nil).replacingOccurrences(of: #""state":"open""#, with: #""state":"saved""#))}"#)
          }
        default: break
        }
      }
      func receive() async throws -> String {
        for await s in inbox { return s }
        throw URLError(.networkConnectionLost)
      }
      func close() { dead.withLock { $0 = true }; cont.finish() }
    }

    static func session(_ known: [String]?) -> String {
      let answers = known.map { ids in #","answers":[\#(ids.map { #"{"id":"\#($0)","state":"done","text":"Answered while you were away"}"# }.joined(separator: ","))]"# } ?? ""
      return #"{"id":"S","startedAt":"2026-12-04T17:37:36.000Z","state":"open","lang":"en","people":[],"lastSeq":0,"meeting":null\#(answers)}"#
    }

    func connect() async throws -> LiveConnection {
      let c = Conn(self)
      st.withLock { $0.conns += 1 }
      conns.withLock { $0.append(c) }
      return c
    }

    /// The socket goes (a deploy, the network), the app reconnects and resumes.
    func dropSocket() { for c in conns.withLock({ $0 }) { c.close() } }
  }

  static func listening(_ gw: Gw) async throws -> LiveController {
    let live = LiveController()
    let client = LiveClient(transport: gw)
    await client.setBackoff([0.01])
    await client.setTimings(pingEvery: 3600, pongTimeout: 3600, ioTimeout: 0.3, resendAfter: 3600)
    _ = try await client.start(lang: "en", app: nil, event: nil)
    live.client = client
    live.phase = .listening
    live.startedAt = Date().addingTimeInterval(-60)
    Task { @MainActor in for await f in client.frames { live.handle(f) } }
    return live
  }

  static func ask(_ live: LiveController, _ q: String) {
    live.question = q
    live.ask()
  }

  /// The card is up the moment he asks, before anything has gone out; the answer fills it.
  @Test func theCardIsUpAtOnceAndTheAnswerFillsIt() async throws {
    let gw = Gw()
    let live = try await Self.listening(gw)
    Self.ask(live, "How much is the pilot?")
    #expect(live.answers.count == 1 && live.answers[0].state == "thinking" && live.answers[0].question == "How much is the pilot?")
    await until("the answer") { live.answers.first?.state == "done" }
    #expect(live.answers[0].text == "The pilot is $40k [00:05]")
    #expect(gw.st.withLock { $0.asks } == [live.answers[0].id])
  }

  /// A send that never returns (a socket dead without a word): the card says the question was not sent.
  @Test func aSendThatHangsEndsInAnError() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .hangSend }
    let live = try await Self.listening(gw)
    Self.ask(live, "Who signs?")
    #expect(live.answers.first?.waiting == true)
    await until("the error") { live.answers.first?.state == "error" }
    #expect(live.answers[0].error?.isEmpty == false)
  }

  /// The gateway refuses the question at once (its error can come before the send has returned): the card shows it.
  @Test func aRefusalReachesItsCard() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .refuse }
    let live = try await Self.listening(gw)
    Self.ask(live, "Again?")
    await until("the refusal on the card") { live.answers.first?.state == "error" }
    #expect(live.answers[0].error == "Too many questions: wait a little")
    #expect(live.notice == nil)
  }

  /// The socket goes while the bot answers (2026-12-04: the answer went to the lost socket). Back on a new socket, the
  /// gateway says what became of the call's questions: a finished one shows its answer, an unknown one says it was
  /// lost, with Try Again, which asks again and is answered.
  @Test func aQuestionLostWithTheSocketIsAnsweredOrSaysSo() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .hold }
    let live = try await Self.listening(gw)
    Self.ask(live, "First?")
    Self.ask(live, "Second?")
    await until("both asked") { gw.st.withLock { $0.asks.count } == 2 }
    let (first, second) = (live.answers[1].id, live.answers[0].id)
    // The gateway finished the first while the socket was gone; it never had the second (it restarted).
    gw.st.withLock { $0.known = [first]; $0.mode = .answer }
    gw.dropSocket()
    await until("the first answered from the resume") { live.answers.first { $0.id == first }?.state == "done" }
    #expect(live.answers.first { $0.id == first }?.text == "Answered while you were away")
    await until("the second says it was lost") { live.answers.first { $0.id == second }?.state == "error" }
    // Try Again: a new card in its place, answered.
    await live.retry(second)?.value
    #expect(!live.answers.contains { $0.id == second })
    #expect(live.answers.first?.question == "Second?")
    await until("the retry answered") { live.answers.first?.state == "done" }
  }

  /// A gateway from before it said what became of the questions: one waiting when the socket went says it was lost.
  @Test func anOlderGatewayStillEndsTheWait() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .hold; $0.known = nil }
    let live = try await Self.listening(gw)
    Self.ask(live, "Anything?")
    await until("asked") { gw.st.withLock { $0.asks.count } == 1 }
    gw.dropSocket()
    await until("the card says it was lost") { live.answers.first?.state == "error" }
  }

  /// Nothing more from the gateway (the bot hung): the card gives up after its time with an error, not a spinner for
  /// ever; an answer that comes later still shows.
  @Test func aCardThatHearsNothingGivesUp() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .hold }
    let live = try await Self.listening(gw)
    Self.ask(live, "Still there?")
    await until("thinking") { gw.st.withLock { $0.asks.count } == 1 }
    // Its time counts from the last word it heard (heardAt), not from this line: on a busy Mac more than 5 s passed
    // between the two, and "5 s before its time" was already past it (run 49058207954). Read again before each look,
    // as the gateway's "thinking" may only now have come.
    let heard = { live.answers[0].heardAt }
    live.expireAnswers(now: heard().addingTimeInterval(LiveController.answerTimeout - 5))
    #expect(live.answers[0].waiting)
    live.expireAnswers(now: heard().addingTimeInterval(LiveController.answerTimeout + 5))
    #expect(live.answers[0].state == "error" && live.answers[0].error == "No answer came from the server.")
    live.handle(.answer(id: live.answers[0].id, state: "done", text: "Late but here", quotes: [], error: nil))
    #expect(live.answers[0].state == "done" && live.answers[0].text == "Late but here" && live.answers[0].error == nil)
  }

  /// The panel brings a new card into view: he had scrolled down the transcript, and the card goes at the top of the
  /// list (2026-12-04: the answer was there, above where he was looking). Measured in a window, at both widths.
  @Test func aNewCardIsScrolledIntoView() async throws {
    _ = NSApplication.shared
    for width in LivePanelSnapshotTests.widths {
      let live = LiveTestSupport.sample()
      live.answers = []
      live.lines = (1...120).map { LiveSegment(seq: $0, speaker: $0 % 2 == 0 ? .me : .them, t0: Double($0) * 4, t1: Double($0) * 4 + 3, text: "Line \($0) of what was said on the call, long enough to wrap once.") }
      let size = NSSize(width: width, height: LivePanelSnapshotTests.height)
      let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: LivePanelView(live: live, close: {}))
      host.frame = NSRect(origin: .zero, size: size)
      window.contentView = host
      window.orderFront(nil)
      defer { window.orderOut(nil) }
      let scroll = try #require(await Self.scrollView(in: host))
      // Down at the newest lines, as he reads along.
      await until("scrolled down") {
        let doc = scroll.documentView?.frame.height ?? 0
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc - scroll.contentView.bounds.height)))
        scroll.reflectScrolledClipView(scroll.contentView)
        return scroll.contentView.bounds.minY > 400
      }
      live.answers.insert(LiveAnswer(id: "q-new", question: "What did Ann ask?", voice: false, askedAt: 600), at: 0)
      live.answerAdded += 1
      // The card's top (16 points into the list) is inside what the list shows.
      // The default wait (a minute), not 10 s: on a busy Mac the scroll's animation ran past 10 s (2026-12-05).
      let inView = await until("the new card in view at \(Int(width))") { scroll.contentView.bounds.minY <= 16 }
      if !inView { Issue.record("at \(Int(width)): list shows \(scroll.contentView.bounds) of \(scroll.documentView?.frame ?? .zero), flipped \(scroll.contentView.isFlipped)") }
    }
  }

  /// Every question he asked shows its answer right under it in every state of the panel: during the call, while it
  /// finishes, and on the finished call's card (2026-12-07: "Finishing the call…" and the transcript, no answer;
  /// the finished card had none at all). Measured as laid out, at both widths.
  @Test func theAnswersShowInEveryState() async throws {
    _ = NSApplication.shared
    let phases: [(String, LiveController.Phase)] = [
      ("listening", .listening), ("ending", .ending),
      ("saved", .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Northwind pilot pricing", link: "suslik://meeting/M1"))),
      ("still saving", .ended(state: "pending", meeting: nil)), ("not kept", .ended(state: "discarded", meeting: nil)),
      ("not saved", .ended(state: "failed", meeting: nil)), ("failed", .failed("The server did not answer")),
    ]
    for width in LivePanelSnapshotTests.widths {
      for (name, phase) in phases {
        let live = LiveTestSupport.sample(phase: phase)
        live.answers = Array(live.answers.suffix(2))   // a quick action's answer and a typed one with quotes
        let seen = AnswerFrames()
        let view = LivePanelView(live: live, close: {}).environment(\.liveAnswerProbe, LiveAnswerProbe { id, r in seen.frames[id] = r })
        let height = LivePanelSnapshotTests.height
        _ = await Offscreen.draw(view, size: NSSize(width: width, height: height), settle: 0.2)
        for (i, a) in live.answers.enumerated() {
          guard let r = seen.frames[a.id] else { Issue.record("\(name) at \(Int(width)): no card for “\(a.question)”"); continue }
          // Tall enough to hold its question and its answer under it; the newest in view (the list scrolls to the rest).
          #expect(r.height >= 60, "\(name) at \(Int(width)): card \(i) is \(r)")
          if i == 0 { #expect(r.minY >= 0 && r.minY < height - 60, "\(name) at \(Int(width)): the newest card at \(r)") }
        }
      }
    }
  }

  /// Stop with a question still waiting: the call ends as saved, and the card says its answer did not come (it no
  /// longer spins for ever on the finished card).
  @Test func aQuestionWaitingWhenTheCallEndsSaysSo() async throws {
    let gw = Gw()
    gw.st.withLock { $0.mode = .hold }
    let live = try await Self.listening(gw)
    Self.ask(live, "Still there?")
    await until("asked") { gw.st.withLock { $0.asks.count } == 1 }
    live.stop()
    #expect(live.phase == .ending && live.endingStep != nil, "Stop says what it does")
    await until("saved") { if case .ended("saved", _) = live.phase { true } else { false } }
    #expect(live.answers.count == 1 && live.answers[0].state == "error" && live.answers[0].error == "The call ended before the answer came.")
  }

  /// A gateway that never says the call is saved: the panel does not sit on "Finishing the call…" for ever. It ends
  /// in a clear card ("Still saving") and keeps the answers.
  @Test func finishingNeverWaitsForEver() async throws {
    let gw = Gw()
    gw.st.withLock { $0.endSilent = true }
    let live = try await Self.listening(gw)
    // This controller's patience only: LiveNewCallTests' calls run meanwhile and must keep the real one.
    live.endPatience = 1
    Self.ask(live, "How much?")
    await until("answered") { live.answers.first?.state == "done" }
    live.stop()
    await until("a finished card") { live.finished }
    #expect(live.phase == .ended(state: "pending", meeting: nil))
    #expect(live.endingStep == nil && live.client == nil)
    #expect(live.answers.first?.text == "The pilot is $40k [00:05]", "the answer stays")
  }

  /// While the call finishes it takes no more questions: one typed then makes no card and goes nowhere.
  @Test func noQuestionGoesOutWhileTheCallFinishes() async throws {
    let gw = Gw()
    gw.st.withLock { $0.endSilent = true }
    let live = try await Self.listening(gw)
    live.stop()
    Self.ask(live, "Too late?")
    #expect(live.answers.isEmpty && gw.st.withLock { $0.asks.isEmpty })
  }

  static func scrollView(in view: NSView) async -> NSScrollView? {
    for _ in 0..<100 {
      view.layoutSubtreeIfNeeded()
      if let s = find(view) { return s }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return nil
  }

  /// The tallest scroll view: the answers and transcript (the ask field's is a line or four).
  static func find(_ v: NSView) -> NSScrollView? {
    var all: [NSScrollView] = []
    func walk(_ v: NSView) { if let s = v as? NSScrollView { all.append(s) }; v.subviews.forEach(walk) }
    walk(v)
    return all.filter { ($0.documentView?.frame.height ?? 0) > 1000 }.max { $0.frame.height < $1.frame.height }
  }
}

@MainActor final class AnswerFrames {
  var frames: [String: CGRect] = [:]
}
