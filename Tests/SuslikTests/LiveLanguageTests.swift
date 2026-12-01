import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

/// The language is decided per channel (feature: live.session): he may speak English while the others speak Russian.
/// One decision for both cancelled the call's Russian recognizer, and the English one writes nothing for Russian
/// speech: "Them" stayed blank while its level moved (2026-12-01).
@MainActor @Suite struct LiveLanguageTests {
  static func result(_ text: String, _ start: Double, _ end: Double, confidence: Double) -> LiveRecognizer.Result {
    LiveRecognizer.Result(text: text, start: start, end: end, isFinal: true, confidence: confidence)
  }

  @Test func theCallKeepsItsOwnLanguage() {
    let live = LiveController()
    live.phase = .listening
    live.startedAt = Date().addingTimeInterval(-30)
    // He speaks English: his microphone's English recognizer is sure, the Russian one is not.
    live.heard(Self.result("Okay let us start the meeting now and look at the budget", 1, 5, confidence: 0.95), channel: .mic, locale: "en-US")
    live.heard(Self.result("Окей лет ас старт", 1, 5, confidence: 0.15), channel: .mic, locale: "ru-RU")
    #expect(live.channelLocale[.mic] == "en-US")
    #expect(live.channelLocale[.call] == nil)
    // The others answer in Russian: the English model writes nothing (as measured), the Russian one is sure.
    live.heard(Self.result("Давайте обсудим бюджет на следующий квартал и сроки проекта", 10, 14, confidence: 0.85), channel: .call, locale: "ru-RU")
    #expect(live.channelLocale[.call] == "ru-RU")
    #expect(live.language == "ru")
    // He speaks again: the others' words before it go out as a segment.
    live.heard(Self.result("Sounds good to me thanks", 20, 22, confidence: 0.95), channel: .mic, locale: "en-US")
    let them = live.lines.filter { $0.speaker == .them }.map(\.text)
    #expect(them == ["Давайте обсудим бюджет на следующий квартал и сроки проекта"], "\(live.lines)")
    #expect(live.lines.first?.speaker == .me)
  }

  @Test func bothSidesInOneLanguageStillAgree() {
    let live = LiveController()
    live.phase = .listening
    live.startedAt = Date()
    live.heard(Self.result("Hello everyone let us discuss the budget for the next quarter", 1, 5, confidence: 0.93), channel: .call, locale: "en-US")
    live.heard(Self.result("Hello every one", 1, 5, confidence: 0.16), channel: .call, locale: "ru-RU")
    #expect(live.channelLocale[.call] == "en-US")
    #expect(live.language == "en")
    // His microphone has said nothing yet: undecided, both of its recognizers listen on.
    #expect(live.channelLocale[.mic] == nil)
  }
}
