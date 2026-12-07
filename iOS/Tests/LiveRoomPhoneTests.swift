import Foundation
import SwiftUI
import Testing
import UIKit
import SuslikKit
import SuslikUI
@testable import Suslik

/// The iPhone's in-person meeting (feature: live.room) on the demo: the scripted meeting goes through the same
/// segmenter and LiveClient as the microphone's words, and the ends the screen shows.
@MainActor @Suite(.serialized) struct LiveRoomPhoneTests {
  private func demoStore() -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    return m.store!
  }

  private func wait(_ live: PhoneLive, _ done: () -> Bool) async {
    for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
  }

  @Test func theDemoMeetingIsTranscribedAndSaved() async throws {
    let live = PhoneLive()
    live.start(store: demoStore(), speed: 40)
    #expect(live.active)
    await wait(live) { live.lines.count >= DemoLive.script.count }
    #expect(live.listening)
    #expect(live.demo)
    #expect(live.lines.allSatisfy { $0.speaker == .room })
    #expect(live.words >= 20)
    live.question = "What did we agree?"
    live.ask()
    await wait(live) { live.answers.first?.state == "done" }
    #expect(live.answers.first?.text.isEmpty == false)
    live.stop()
    #expect(live.phase == .ending)
    await wait(live) { if case .ended = live.phase { return true }; return false }
    #expect(live.phase == .ended(state: "saved", meeting: DemoLive.meeting))
    live.reset()
    #expect(live.phase == .idle && live.lines.isEmpty)
  }

  /// Every question ends in an answer or in an error with Try Again, never nothing (2026-12-04): its card is up the
  /// moment it is asked, an error with its id lands on it, Try Again asks again in its place, and a card that hears
  /// nothing gives up after its time.
  @Test func everyQuestionEndsInAnAnswerOrAnErrorWithTryAgain() async throws {
    let live = PhoneLive()
    live.start(store: demoStore(), speed: 40)
    await wait(live) { live.listening && live.lines.count >= 2 }
    live.question = "What did we agree?"
    live.ask()
    #expect(live.answers.count == 1 && live.answers[0].state == "thinking")
    let first = live.answers[0].id
    await wait(live) { live.answers.first?.state == "done" }
    #expect(live.answers.first?.state == "done")
    // Refused by the gateway: the card says why.
    live.question = "And the price?"
    live.ask()
    let refused = live.answers[0].id
    live.handle(.error(id: refused, of: "live.ask", status: 429, message: "Too many questions: wait a little", retryAfterMs: nil))
    #expect(live.answers[0].state == "error" && live.answers[0].error == "Too many questions: wait a little")
    #expect(live.notice == nil)
    // Try Again: a new card in its place, answered.
    await live.retry(refused)?.value
    #expect(!live.answers.contains { $0.id == refused } && live.answers[0].question == "And the price?")
    await wait(live) { live.answers.first?.state == "done" }
    #expect(live.answers.first?.state == "done" && live.answers.contains { $0.id == first })
    // Nothing heard for its time: an error, not a spinner for ever.
    live.answers.insert(LiveAnswer(id: "q-held", question: "Still there?", askedAt: 1), at: 0)
    live.expireAnswers(now: Date().addingTimeInterval(PhoneLive.answerTimeout + 5))
    #expect(live.answers[0].state == "error" && live.answers[0].error == "No answer came from the server.")
    live.stop()
    await wait(live) { if case .ended = live.phase { return true }; return false }
  }

  /// Stopped after a few words: not saved, which the warning on the screen said might happen.
  @Test func aShortMeetingIsNotSaved() async throws {
    let live = PhoneLive()
    live.start(store: demoStore())
    // The first line is being heard; a moment later it is final, and Stop sends it.
    await wait(live) { live.partial != nil }
    try await Task.sleep(for: .milliseconds(800))
    live.stop()
    await wait(live) { if case .ended = live.phase { return true }; return false }
    #expect(live.phase == .ended(state: "discarded", meeting: nil))
  }

  /// Stop with a question still waiting: the meeting ends as saved and the card says its answer did not come (it no
  /// longer spins for ever on the finished screen); Stop says what it is doing while it finishes.
  @Test func aQuestionWaitingWhenTheMeetingEndsSaysSo() async throws {
    let live = PhoneLive()
    live.start(store: demoStore(), speed: 40)
    await wait(live) { live.lines.count >= DemoLive.script.count }
    // Asked, and no word from the server yet.
    live.answers.insert(LiveAnswer(id: "q-held", question: "Still there?", askedAt: 1), at: 0)
    live.stop()
    #expect(live.phase == .ending && live.endingStep == "Sending the rest of the transcript…")
    await wait(live) { live.endingStep == "Saving the meeting on the server…" || live.phase != .ending }
    #expect(live.endingStep == "Saving the meeting on the server…", "Stop says that the server is saving the meeting")
    await wait(live) { if case .ended = live.phase { return true }; return false }
    #expect(live.phase == .ended(state: "saved", meeting: DemoLive.meeting))
    #expect(live.endingStep == nil)
    #expect(live.answers.count == 1 && live.answers[0].state == "error" && live.answers[0].error == "The call ended before the answer came.")
  }

  /// A server that never says the meeting is saved: the screen does not sit on "Finishing…" for ever. It ends as
  /// "Still saving" and keeps the answers.
  @Test func finishingNeverWaitsForEver() async throws {
    let (patience, saveTime) = (LiveEnd.patience, DemoLive.saveTime)
    LiveEnd.patience = 1
    DemoLive.saveTime = 3600
    defer { LiveEnd.patience = patience; DemoLive.saveTime = saveTime }
    let live = PhoneLive()
    live.start(store: demoStore(), speed: 40)
    await wait(live) { live.lines.count >= DemoLive.script.count }
    live.question = "What did we agree?"
    live.ask()
    await wait(live) { live.answers.first?.state == "done" }
    live.stop()
    await wait(live) { if case .ended = live.phase { return true }; return false }
    #expect(live.phase == .ended(state: "pending", meeting: nil))
    #expect(live.endingStep == nil && live.client == nil)
    #expect(live.answers.first?.state == "done" && live.answers.first?.text.isEmpty == false, "the answer stays")
    #expect(LiveRoomScreen.endedTitle("pending") == "Still saving")
  }

  /// While the meeting finishes it takes no more questions: one typed then makes no card and goes nowhere.
  @Test func noQuestionGoesOutWhileTheMeetingFinishes() async throws {
    let saveTime = DemoLive.saveTime
    DemoLive.saveTime = 3600
    defer { DemoLive.saveTime = saveTime }
    let live = PhoneLive()
    live.start(store: demoStore(), speed: 40)
    await wait(live) { live.lines.count >= DemoLive.script.count }
    live.stop()
    live.question = "Too late?"
    live.ask()
    #expect(live.quick(.summary) == nil)
    #expect(live.answers.isEmpty)
    live.phase = .idle
  }

  // MARK: - the answers as laid out

  /// The two iPhone sizes the screen is checked at: the smallest (SE) and the largest (Pro Max).
  static let sizes: [(name: String, size: CGSize)] = [("SE", CGSize(width: 375, height: 667)), ("Pro Max", CGSize(width: 440, height: 956))]

  /// A meeting under way with three answers: an error (oldest), a quick action's with a quote, a typed one (newest).
  static func sample(phase: PhoneLive.Phase) -> PhoneLive {
    let live = PhoneLive()
    live.lines = (0..<40).map { LiveSegment(seq: $0, speaker: .room, t0: Double($0 * 5), t1: Double($0 * 5 + 4), text: "Line \($0) of the Northwind pilot pricing talk: the batch, the budget and the dates.") }
    live.answers = [
      LiveAnswer(id: "new", question: "How much is the pilot and when do we pay?", text: "The pilot is $40k [00:05], paid upfront.", state: "done",
                 quotes: [LiveQuote(t: 5, speaker: .room, text: "The pilot is forty thousand, paid upfront.")], askedAt: 190),
      LiveAnswer(id: "quick", question: LiveQuickAction.catchup.roomQuestion, text: "The supplier ships on the twelfth [00:04].", state: "done",
                 quotes: [LiveQuote(t: 4, speaker: .room, text: "The first batch ships on the twelfth.")], askedAt: 120, action: .catchup),
      LiveAnswer(id: "lost", question: "Who signs the contract?", state: "error", error: "No answer came from the server.", askedAt: 60),
    ]
    live.phase = phase
    return live
  }

  @MainActor final class Seen { var frames: [String: CGRect] = [:]; var retry: [String: Bool] = [:] }

  static func host(_ live: PhoneLive, _ size: CGSize, _ seen: Seen, store: Store) -> UIWindow {
    let window = UIWindow(frame: CGRect(origin: .zero, size: size))
    let probe = LiveAnswerProbe(frame: { id, r in seen.frames[id] = r }, retry: { id, can in seen.retry[id] = can })
    window.rootViewController = UIHostingController(rootView: LiveRoomScreen(live: live, store: store)
      .environment(\.liveAnswerProbe, probe))
    window.makeKeyAndVisible()
    return window
  }

  static func settle(_ window: UIWindow, _ seconds: Double = 0.6) async {
    for _ in 0..<Int(seconds / 0.05) {
      window.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  /// The newest card is on screen below the title and above the ask box (or the end's buttons): its question and the
  /// start of its answer can be read without scrolling.
  static func inView(_ r: CGRect?, _ size: CGSize) -> Bool {
    guard let r else { return false }
    return r.minY >= 44 && r.minY + 60 <= size.height - 110 && r.height >= 60
  }

  static func views<T: UIView>(_ type: T.Type, in v: UIView) -> [T] {
    ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views(type, in: $0) }
  }

  /// Every question shows its answer right under it in every state of the screen: while listening (a new one is
  /// brought into view even when the list followed the transcript to its end), while the meeting finishes, and on
  /// every end (saved, still saving, not kept, not saved, failed). Measured as laid out, on the SE and the Pro Max.
  @Test func theAnswersShowInEveryState() async throws {
    let ends: [(String, PhoneLive.Phase)] = [
      ("saved", .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Northwind pilot pricing", link: "suslik://meeting/M1"))),
      ("still saving", .ended(state: "pending", meeting: nil)), ("not kept", .ended(state: "discarded", meeting: nil)),
      ("not saved", .ended(state: "failed", meeting: nil)), ("failed", .failed("The server did not answer")),
    ]
    for (device, size) in Self.sizes {
      // Listening, then Stop.
      let live = Self.sample(phase: .listening)
      let newest = live.answers.removeFirst()
      let seen = Seen()
      let window = Self.host(live, size, seen, store: demoStore())
      await Self.settle(window)
      // The list follows the transcript to its newest line, then a question is answered.
      live.answerChangedAt = .distantPast
      live.lines.append(LiveSegment(seq: 40, speaker: .room, t0: 200, t1: 204, text: "And that is the plan for Friday."))
      await Self.settle(window, 1.2)
      live.answers.insert(newest, at: 0)
      live.answerAdded += 1
      live.answerChangedAt = Date()
      await Self.settle(window, 1.2)
      #expect(Self.inView(seen.frames["new"], size), "listening on the \(device): the new answer at \(String(describing: seen.frames["new"]))")
      #expect(seen.retry["lost"] == true, "listening on the \(device): Try Again on the lost answer")
      live.phase = .ending
      live.endingStep = "Saving the meeting on the server…"
      await Self.settle(window)
      #expect(Self.inView(seen.frames["new"], size), "finishing on the \(device): the new answer at \(String(describing: seen.frames["new"]))")
      #expect(seen.retry["lost"] == false, "finishing on the \(device): no Try Again after Stop")
      // The header says what Stop does.
      let bars = Self.views(UINavigationBar.self, in: window)
      #expect(bars.contains { $0.topItem?.subtitle == "Saving the meeting on the server…" }, "finishing on the \(device): the step in the header")
      window.isHidden = true

      // Each end, opened on its own.
      for (name, phase) in ends {
        let live = Self.sample(phase: phase)
        let seen = Seen()
        let window = Self.host(live, size, seen, store: demoStore())
        await Self.settle(window)
        #expect(Self.inView(seen.frames["new"], size), "\(name) on the \(device): the newest answer at \(String(describing: seen.frames["new"]))")
        for a in live.answers {
          // (A card scrolled out of the list's view is not laid out.)
          guard let r = seen.frames[a.id], !r.isNull else { continue }
          // Its question and at least a line of its answer under it.
          #expect(r.height >= 44, "\(name) on the \(device): “\(a.question)” is \(r)")
        }
        #expect(seen.retry.values.allSatisfy { !$0 } && !seen.retry.isEmpty, "\(name) on the \(device): no Try Again after the meeting")
        window.isHidden = true
      }
    }
  }

  /// While the meeting finishes the ask box says it takes no more questions and is off (SwiftUI keeps a disabled
  /// field's UIKit view as it is, so the screen's code is read: the field and its button follow `live.listening`).
  @Test func theAskBoxIsOffWhileTheMeetingFinishes() throws {
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("App/LiveScreen.swift"), encoding: .utf8)
    let bar = try #require(src.components(separatedBy: "private var askBar: some View {").dropFirst().first?.components(separatedBy: "\n  }\n").first)
    #expect(bar.contains("TextField(live.listening ? \"Ask about the meeting\" : \"No more questions\""), "the box says there are no more questions")
    #expect(bar.contains(".focused($asking)\n        .disabled(!live.listening)"), "the box is off")
    #expect(bar.contains(".disabled(!live.listening || live.question"), "the Ask button is off")
  }

  @Test func theWarningIsAndroidsAndTheMacs() {
    #expect(RoomText.mayNotBeSaved == "If very few words are written down, they may not be saved.")
    #expect(RoomText.consent.hasPrefix("Tell the others that you are transcribing"))
  }
}
