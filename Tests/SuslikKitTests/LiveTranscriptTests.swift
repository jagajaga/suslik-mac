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

  @Test func theCallIsEveryCallAppOrBrowserPlaying() {
    let music = CallApps.Process(id: 10, bundleID: "com.apple.Music", playing: true)
    let zoom = CallApps.Process(id: 11, bundleID: "us.zoom.xos", playing: true)
    let chrome = CallApps.Process(id: 12, bundleID: "com.google.Chrome.helper", playing: true)
    let telegramQuiet = CallApps.Process(id: 13, bundleID: "ru.keepcoder.Telegram", playing: false)
    // Everything call-like that plays, dedicated apps named first; music stays out.
    #expect(CallApps.pick([music, chrome, zoom]) == CallApps.Pick(ids: [11, 12], name: "Zoom, Chrome"))
    // Meet in a browser.
    #expect(CallApps.pick([music, chrome, telegramQuiet]) == CallApps.Pick(ids: [12], name: "Chrome"))
    // A case: a chat app open but silent, a browser call tab not playing yet when Live starts. The old
    // pick tapped Telegram and never heard the call; now the whole output is tapped until something call-like plays.
    #expect(CallApps.pick([music, telegramQuiet]) == .everything)
    #expect(CallApps.pick([telegramQuiet, CallApps.Process(id: 12, bundleID: "com.google.Chrome.helper", playing: false)]) == .everything)
    // Slack or Discord holding a stream open does not shut the browser's call out.
    let slack = CallApps.Process(id: 14, bundleID: "com.tinyspeck.slackmacgap.helper", playing: true)
    #expect(CallApps.pick([slack, chrome]) == CallApps.Pick(ids: [12, 14], name: "Slack, Chrome"))
    // Nothing known: the whole system output. FaceTime's daemon and Safari's GPU process idle are not a call.
    #expect(CallApps.pick([music]) == .everything)
    let idle = [CallApps.Process(id: 20, bundleID: "com.apple.avconferenced", playing: false), CallApps.Process(id: 21, bundleID: "com.apple.WebKit.GPU", playing: false), music]
    #expect(CallApps.pick(idle) == .everything)
    // FaceTime plays from avconferenced; two processes of one app are one name.
    let ft = CallApps.pick([CallApps.Process(id: 3, bundleID: "com.apple.avconferenced", playing: true), CallApps.Process(id: 2, bundleID: "com.apple.FaceTime", playing: true)])
    #expect(ft == CallApps.Pick(ids: [2, 3], name: "FaceTime"))
  }

  /// Every browser Meet runs in, by the bundle id its sound plays from (helpers, renderers, case as macOS reports it).
  @Test func browsersAndTheirHelpersAreKnown() {
    let ids: [(String, String)] = [
      ("com.google.Chrome", "Chrome"), ("com.google.Chrome.helper", "Chrome"), ("com.google.Chrome.canary", "Chrome"),
      ("com.google.Chrome.beta.helper", "Chrome"), ("com.google.Chrome.app.kjgfgldnnfoeklkmfkjfagphfepbbdan", "Chrome"),
      ("org.chromium.Chromium.helper", "Chromium"),
      ("com.apple.Safari", "Safari"), ("com.apple.WebKit.GPU", "Safari"), ("com.apple.SafariTechnologyPreview", "Safari Technology Preview"),
      ("org.mozilla.firefox", "Firefox"), ("org.mozilla.plugincontainer", "Firefox"), ("org.mozilla.firefoxdeveloperedition", "Firefox"), ("org.mozilla.nightly", "Firefox"),
      ("company.thebrowser.Browser", "Arc"), ("company.thebrowser.browser.helper", "Arc"), ("company.thebrowser.dia", "Dia"), ("company.thebrowser.dia.helper", "Dia"),
      ("ai.perplexity.comet", "Comet"), ("com.microsoft.edgemac", "Edge"), ("com.microsoft.edgemac.helper", "Edge"), ("com.microsoft.edgemac.Canary", "Edge"),
      ("com.brave.Browser", "Brave"), ("com.brave.Browser.helper", "Brave"), ("com.brave.Browser.beta", "Brave"),
      ("com.operasoftware.Opera", "Opera"), ("com.operasoftware.OperaGX", "Opera"), ("com.vivaldi.Vivaldi", "Vivaldi"),
      ("com.kagi.kagimacOS", "Orion"), ("app.zen-browser.zen", "Zen"), ("ru.yandex.desktop.yandex-browser", "Yandex Browser"),
      ("com.microsoft.teams2", "Microsoft Teams"), ("us.zoom.xos", "Zoom"),
    ]
    for (id, name) in ids { #expect(CallApps.name(id) == name, "\(id)") }
    // WebKit's helpers are their host app's: a call app built on a web view is itself, not Safari; a mail window's is no
    // call app; with no host known it is Safari's, as before.
    #expect(CallApps.name(CallApps.owner("com.apple.WebKit.GPU", host: "com.microsoft.teams2")) == "Microsoft Teams")
    #expect(CallApps.name(CallApps.owner("com.apple.WebKit.GPU", host: "com.apple.Safari")) == "Safari")
    #expect(CallApps.name(CallApps.owner("com.apple.WebKit.WebContent", host: "com.apple.mail")) == nil)
    #expect(CallApps.name(CallApps.owner("com.apple.WebKit.GPU", host: nil)) == "Safari")
    #expect(CallApps.owner("us.zoom.xos", host: "com.apple.Safari") == "us.zoom.xos")
    for id in ["com.apple.Music", "com.spotify.client", "", "com.apple.WebKit.Networking"] { #expect(CallApps.name(id) == nil, "\(id)") }
  }

  /// The tap's frames arrive at another rate than its format says (the device changed under it): the true rate.
  @Test func theTapsTrueRateIsMeasured() {
    // As labelled (small jitter): nothing to correct.
    #expect(CallApps.trueRate(frames: 46_700 * 4, seconds: 4, claimed: 48_000) == nil)
    #expect(CallApps.trueRate(frames: 44_100 * 4 + 900, seconds: 4, claimed: 44_100) == nil)
    // AirPods in headset mode: 24 kHz (or 16 kHz) labelled 48 kHz.
    #expect(CallApps.trueRate(frames: 24_000 * 4, seconds: 4, claimed: 48_000) == 24_000)
    #expect(CallApps.trueRate(frames: 15_800 * 4, seconds: 4, claimed: 48_000) == 16_000)
    // The other way, and 44.1 kHz labelled 48 kHz is within 15 %: left alone.
    #expect(CallApps.trueRate(frames: 96_000 * 4, seconds: 4, claimed: 48_000) == 96_000)
    #expect(CallApps.trueRate(frames: 44_100 * 4, seconds: 4, claimed: 48_000) == nil)
    // Too short to tell.
    #expect(CallApps.trueRate(frames: 24_000, seconds: 1, claimed: 48_000) == nil)
  }

  /// The running tap is checked every few seconds; the call is never left unheard.
  @Test func theTapFollowsTheCall() {
    let heard = CallApps.Hearing(stalled: false, quietFor: 0)
    let chrome = CallApps.Process(id: 12, bundleID: "com.google.Chrome.helper", playing: true)
    let chromeQuiet = CallApps.Process(id: 12, bundleID: "com.google.Chrome.helper", playing: false)
    let tabHelper = CallApps.Process(id: 15, bundleID: "com.google.Chrome.helper", playing: true)
    let music = CallApps.Process(id: 10, bundleID: "com.apple.Music", playing: true)
    let chromePick = CallApps.Pick(ids: [12], name: "Chrome")
    // Started before the Meet tab played: the whole output, narrowed to Chrome once it plays.
    #expect(CallApps.next(current: .everything, widened: false, processes: [chromeQuiet], hearing: heard) == nil)
    #expect(CallApps.next(current: .everything, widened: false, processes: [chrome], hearing: heard) == chromePick)
    // A new helper starts playing: added, the old one kept while it is listed.
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chrome, tabHelper], hearing: heard) == CallApps.Pick(ids: [12, 15], name: "Chrome"))
    // The tapped app paused: kept (no flapping).
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chromeQuiet], hearing: heard) == nil)
    // Same processes, hearing sound: kept.
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chrome], hearing: heard) == nil)
    // The app's tap silent while sound plays (the call plays from a process not on the lists): the whole output.
    let quiet = CallApps.Hearing(stalled: false, quietFor: CallApps.widenAfter + 1)
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chrome, music], hearing: quiet) == .everything)
    // …and it stays there for the call.
    #expect(CallApps.next(current: .everything, widened: true, processes: [chrome], hearing: heard) == nil)
    // Silent but nothing plays anywhere: nothing to chase.
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chromeQuiet], hearing: quiet) == nil)
    // No buffers (AirPods connected, the old device gone): made again, also on the whole output.
    let stalled = CallApps.Hearing(stalled: true, quietFor: 4)
    #expect(CallApps.next(current: chromePick, widened: false, processes: [chrome], hearing: stalled) == chromePick)
    #expect(CallApps.next(current: .everything, widened: false, processes: [music], hearing: stalled) == .everything)
    #expect(CallApps.next(current: .everything, widened: true, processes: [chrome], hearing: stalled) == .everything)
    // The whole output silent while sound plays: System Audio Recording is probably off.
    let long = CallApps.Hearing(stalled: false, quietFor: CallApps.notAllowedAfter + 1)
    #expect(CallApps.probablyNotAllowed(current: .everything, processes: [music], hearing: long))
    #expect(!CallApps.probablyNotAllowed(current: .everything, processes: [chromeQuiet], hearing: long))
    #expect(!CallApps.probablyNotAllowed(current: chromePick, processes: [chrome], hearing: long))
    #expect(!CallApps.probablyNotAllowed(current: .everything, processes: [music], hearing: heard))
  }

}
