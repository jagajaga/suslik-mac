import Foundation
import Testing
import SuslikKit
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
    live.answers.insert(RoomAnswer(id: "q-held", question: "Still there?", askedAt: 1), at: 0)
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

  @Test func theWarningIsAndroidsAndTheMacs() {
    #expect(RoomText.mayNotBeSaved == "If very few words are written down, they may not be saved.")
    #expect(RoomText.consent.hasPrefix("Tell the others that you are transcribing"))
  }
}
