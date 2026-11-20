import Foundation
import Testing
@testable import SuslikKit

/// The live transcript: whose words are whose, how recognizer pieces become segments, which microphone text is the
/// call's own sound picked up again, and which language the call is in.
@Suite struct LiveTranscriptTests {
  func piece(_ s: LiveSpeaker, _ text: String, _ a: Double, _ b: Double) -> TranscriptPiece {
    TranscriptPiece(speaker: s, text: text, start: a, end: b, lang: "en")
  }

  @Test func routing() {
    #expect(LiveRouter.route(.mic, dictatingQuestion: false, micMuted: false) == .transcript(.me))
    #expect(LiveRouter.route(.call, dictatingQuestion: false, micMuted: false) == .transcript(.them))
    // Dictating a question: his words are the question, never the transcript; the call goes on being transcribed.
    #expect(LiveRouter.route(.mic, dictatingQuestion: true, micMuted: false) == .question)
    #expect(LiveRouter.route(.call, dictatingQuestion: true, micMuted: false) == .transcript(.them))
    #expect(LiveRouter.route(.mic, dictatingQuestion: false, micMuted: true) == .drop)
    #expect(LiveRouter.route(.call, dictatingQuestion: false, micMuted: true) == .transcript(.them))
  }

  @Test func samSpeakerPiecesCloseTogetherJoin() {
    var seg = LiveSegmenter()
    #expect(seg.add(piece(.them, "The pilot is", 1, 2)).isEmpty)
    #expect(seg.add(piece(.them, "  forty thousand.  ", 2.5, 4)).isEmpty)
    #expect(seg.waiting(.them) == "The pilot is forty thousand.")
    // Quiet for less than the gap: still waiting; then it goes.
    #expect(seg.flush(now: 5).isEmpty)
    let out = seg.flush(now: 5.6)
    #expect(out == [LiveSegment(seq: 1, speaker: .them, t0: 1, t1: 4, text: "The pilot is forty thousand.", lang: "en")])
    #expect(seg.waiting(.them) == nil)
  }

  @Test func aLongPauseStartsANewSegment() {
    var seg = LiveSegmenter()
    _ = seg.add(piece(.me, "Hello", 0, 1))
    let out = seg.add(piece(.me, "Are you there", 4, 5))
    #expect(out.map(\.text) == ["Hello"])
    #expect(seg.flush(now: 0, force: true).map(\.text) == ["Are you there"])
    #expect(seg.nextSeq == 3)
  }

  @Test func theOtherSideSpeakingSendsWhatWasSaidBefore() {
    var seg = LiveSegmenter()
    _ = seg.add(piece(.me, "What does it include", 10, 12))
    let out = seg.add(piece(.them, "Setup and training", 12.4, 14))
    #expect(out.map(\.speaker) == [.me])
    #expect(out.first?.seq == 1)
    // Overlapping speech: the other side's piece started before mine ended, mine keeps waiting.
    _ = seg.add(piece(.me, "Right", 13.5, 14.2))
    #expect(seg.waiting(.me) == "Right")
    let rest = seg.flush(now: 30)
    #expect(rest.map(\.speaker) == [.them, .me])  // in the order they were said
    #expect(rest.map(\.seq) == [2, 3])
  }

  @Test func longSpeechSplitsAtSentenceEnds() {
    var seg = LiveSegmenter()
    let sentence = "This is one fairly long sentence about the quarterly budget and the hiring plan."
    var out: [LiveSegment] = []
    for i in 0..<4 { out += seg.add(piece(.them, sentence, Double(i) * 5, Double(i) * 5 + 4.5)) }
    #expect(!out.isEmpty)
    #expect(out.allSatisfy { $0.text.count <= 400 && $0.text.hasSuffix(".") })
    // One piece longer than the cap: cut at sentence ends, times shared out, in order.
    let huge = String(repeating: sentence + " ", count: 9)
    let parts = LiveSegmenter.split(piece(.them, huge.trimmingCharacters(in: .whitespaces), 100, 190), maxChars: 400)
    #expect(parts.count >= 2)
    #expect(parts.allSatisfy { $0.text.count <= 400 })
    #expect(parts.first?.start == 100)
    #expect(abs((parts.last?.end ?? 0) - 190) < 0.01)
    #expect(zip(parts, parts.dropFirst()).allSatisfy { $0.end <= $1.start + 0.0001 })
  }

  @Test func emptyTextIsNotASegment() {
    var seg = LiveSegmenter()
    #expect(seg.add(piece(.me, "   ", 0, 1)).isEmpty)
    #expect(seg.flush(now: 100, force: true).isEmpty)
  }

  @Test func resumedSessionsKeepNumbering() {
    var seg = LiveSegmenter(startingAt: 42)
    _ = seg.add(piece(.me, "Back", 0, 1))
    #expect(seg.flush(now: 9).first?.seq == 42)
  }

  @Test func echoOfTheCallInTheMicIsDropped() {
    var f = BleedFilter()
    f.heard(LiveSegment(seq: 1, speaker: .them, t0: 10, t1: 14, text: "We can start the pilot next Monday, payment upfront."))
    let echo = LiveSegment(seq: 2, speaker: .me, t0: 10.5, t1: 14.5, text: "start the pilot next Monday payment upfront")
    #expect(f.isEcho(echo))
    // His own words: not echo, even with a few of theirs in them.
    #expect(!f.isEcho(LiveSegment(seq: 3, speaker: .me, t0: 15, t1: 17, text: "Monday works but upfront is a problem for us")))
    // The same words long after: not echo (he may repeat them on purpose).
    #expect(!f.isEcho(LiveSegment(seq: 4, speaker: .me, t0: 60, t1: 63, text: "start the pilot next Monday payment upfront")))
    // Russian too, and against text still waiting to be a segment.
    #expect(f.isEcho(LiveSegment(seq: 5, speaker: .me, t0: 80, t1: 82, text: "Давайте обсудим бюджет"), alsoWaiting: "Давайте обсудим бюджет на квартал"))
    #expect(!f.isEcho(LiveSegment(seq: 6, speaker: .me, t0: 80, t1: 82, text: "Да")))
  }

  @Test func languageIsPickedByConfidence() {
    var p = LanguagePicker(candidates: ["en-US", "ru-RU"])
    #expect(p.decision(elapsed: 3) == nil)
    // Russian speech: the dictation recognizer is sure, the English one hears little.
    p.add(locale: "ru-RU", text: "Добрый день коллеги давайте обсудим", confidence: 0.93)
    p.add(locale: "en-US", text: "", confidence: nil)
    #expect(p.decision(elapsed: 5) == nil)  // five words: not yet
    p.add(locale: "ru-RU", text: "бюджет на следующий квартал", confidence: 0.92)
    p.add(locale: "en-US", text: "Hello every one", confidence: 0.16)
    #expect(p.decision(elapsed: 8) == "ru-RU")

    var e = LanguagePicker(candidates: ["en-US", "ru-RU"])
    e.add(locale: "en-US", text: "Hello everyone let us discuss the budget for the next quarter", confidence: 0.95)
    e.add(locale: "ru-RU", text: "Hello Every one last Next I thank Queen", confidence: 0.155)
    #expect(e.decision(elapsed: 6) == "en-US")

    // Close call: wait, then go with the leader when time is up.
    var c = LanguagePicker(candidates: ["en-US", "ru-RU"])
    c.add(locale: "en-US", text: "ok ok yes", confidence: 0.6)
    c.add(locale: "ru-RU", text: "ок ок да", confidence: 0.55)
    #expect(c.decision(elapsed: 10) == nil)
    #expect(c.decision(elapsed: 31) == "en-US")
  }

  @Test func theCallIsTheCallAppNotTheMusic() {
    let music = CallApps.Process(id: 10, bundleID: "com.apple.Music", playing: true)
    let zoom = CallApps.Process(id: 11, bundleID: "us.zoom.xos", playing: true)
    let chrome = CallApps.Process(id: 12, bundleID: "com.google.Chrome.helper", playing: true)
    let telegramQuiet = CallApps.Process(id: 13, bundleID: "ru.keepcoder.Telegram", playing: false)
    // A call app playing wins over a browser playing (a YouTube tab next to the Zoom call).
    #expect(CallApps.pick([music, chrome, zoom]) == CallApps.Pick(ids: [11], name: "Zoom"))
    // Meet in a browser.
    #expect(CallApps.pick([music, chrome, telegramQuiet]) == CallApps.Pick(ids: [12], name: "Chrome"))
    // A call app open but silent so far: tapped anyway (the call has not said anything yet).
    #expect(CallApps.pick([music, telegramQuiet]) == CallApps.Pick(ids: [13], name: "Telegram"))
    // Nothing known: the whole system output. FaceTime's daemon and Safari's GPU process are always there (seen on a
    // Mac with no call): silent, they are not a call.
    #expect(CallApps.pick([music]) == CallApps.Pick(ids: [], name: nil))
    let idle = [CallApps.Process(id: 20, bundleID: "com.apple.avconferenced", playing: false), CallApps.Process(id: 21, bundleID: "com.apple.WebKit.GPU", playing: false), music]
    #expect(CallApps.pick(idle) == CallApps.Pick(ids: [], name: nil))
    // FaceTime plays from avconferenced; two processes of one app are one name.
    let ft = CallApps.pick([CallApps.Process(id: 3, bundleID: "com.apple.avconferenced", playing: true), CallApps.Process(id: 2, bundleID: "com.apple.FaceTime", playing: true)])
    #expect(ft == CallApps.Pick(ids: [2, 3], name: "FaceTime"))
  }
}
