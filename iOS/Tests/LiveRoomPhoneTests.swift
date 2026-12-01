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
