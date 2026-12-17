@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import SuslikKit

// feature: meetings.call_record
/// The call recorder's logic: what counts as a call, how the two sides line up, the parts a call is written in and
/// what survives a crash, and the uploads (deleted on this Mac only once the server holds them). Synthetic sound only.
@Suite struct CallDetectorTests {
  let t0 = Date(timeIntervalSince1970: 1_800_000_000)
  func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
  static func zoom(mic: Bool, playing: Bool) -> [CallDetector.Activity] { [.init(app: "Zoom", microphone: mic, playing: playing)] }

  static func heard(_ s: Double) -> [String: CallDetector.Evidence] { ["Zoom": .listening(heard: s)] }
  static func deaf(_ s: Double = 0) -> [String: CallDetector.Evidence] { ["Zoom": .deaf(heard: s)] }

  @Test func aVoiceMessageOfFiveSecondsIsNoCall() {
    var d = CallDetector()
    // Telegram holds the microphone for 5 s while it plays (its start sound): a provisional recording, dropped once
    // the microphone has been free for 5 s.
    let tg: (Bool) -> [CallDetector.Activity] = { [.init(app: "Telegram", microphone: $0, playing: true)] }
    #expect(d.update(tg(true), now: at(0)) == [.begin("Telegram")])
    #expect(d.nextDeadline == at(10))
    #expect(d.update(tg(false), now: at(5)).isEmpty)
    #expect(d.nextDeadline == at(10))
    #expect(d.tick(now: at(10)) == [.discard("Telegram")])
    #expect(d.state == .idle)
    #expect(d.nextDeadline == nil)
  }

  /// Slack keeps a silent output open all day: a voice message there, however long, with its start sound and a
  /// notification, is no call; nothing is waited for while it is silent.
  @Test func aLongVoiceMessageWithASilentOutputOpenIsNoCall() {
    var d = CallDetector()
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(0)) == [.begin("Zoom")])
    #expect(d.tick(evidence: Self.heard(0.4), now: at(1)).isEmpty)
    #expect(d.nextDeadline == nil, "silence waits for sound, not for a time")
    #expect(d.tick(evidence: Self.heard(1.2), now: at(10)).isEmpty)
    #expect(d.tick(evidence: Self.heard(2.9), now: at(600)).isEmpty, "ten minutes do not make it one")
    #expect(d.update(Self.zoom(mic: false, playing: true), evidence: Self.heard(2.9), now: at(601)).isEmpty)
    #expect(d.tick(evidence: Self.heard(2.9), now: at(606)) == [.discard("Zoom")])
    #expect(d.state == .idle)
  }

  /// Alone in a voice channel for hours, a notification every 20 minutes: they do not add up to a call.
  @Test func chimesHoursApartAreNoCall() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    for i in 1...12 { #expect(d.tick(evidence: Self.heard(Double(i) * 0.8), now: at(Double(i) * 1200)).isEmpty) }
    #expect(d.tick(evidence: Self.heard(12.6), now: at(14_410)) == [.confirm("Zoom")], "then somebody speaks")
  }

  /// The others are heard: a call after 10 s, not sooner; nobody at first (they join later, or are muted): the
  /// recording waits and then is the call's from its first second.
  @Test func aCallIsOneOnceTheOthersAreHeardHoweverLate() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    #expect(d.tick(evidence: Self.heard(4), now: at(6)).isEmpty, "10 s at least")
    #expect(d.nextDeadline == at(10))
    #expect(d.tick(evidence: Self.heard(4), now: at(10)) == [.confirm("Zoom")])
    var quiet = CallDetector()
    _ = quiet.update(Self.zoom(mic: true, playing: true), now: at(0))
    #expect(quiet.tick(evidence: Self.heard(0), now: at(1500)).isEmpty)
    #expect(quiet.tick(evidence: Self.heard(3), now: at(1510)) == [.confirm("Zoom")])
    #expect(quiet.state == .call(app: "Zoom", since: at(0), freeSince: nil), "from its first second")
  }

  /// System Audio Recording not allowed (or not asked for yet): silence proves nothing, so the microphone held with the
  /// output open for 30 s is a call; a shorter hold is not, and neither is one without an open output.
  @Test func whenNobodyCanBeHeardALongHoldIsACall() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    #expect(d.tick(evidence: Self.deaf(), now: at(15)).isEmpty)
    #expect(d.nextDeadline == at(30))
    #expect(d.tick(evidence: Self.deaf(), now: at(30)) == [.confirm("Zoom")])
    var clip = CallDetector()
    _ = clip.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = clip.update(Self.zoom(mic: false, playing: true), evidence: Self.deaf(), now: at(15))
    #expect(clip.tick(evidence: Self.deaf(), now: at(20)) == [.discard("Zoom")], "a 15 s voice message")
    var off = CallDetector()
    _ = off.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = off.update(Self.zoom(mic: true, playing: false), evidence: Self.deaf(), now: at(2))
    #expect(off.tick(evidence: Self.deaf(), now: at(60)).isEmpty, "its output closed")
    // Heard after all: as any call.
    var heard = CallDetector()
    _ = heard.update(Self.zoom(mic: true, playing: true), now: at(0))
    #expect(heard.tick(evidence: Self.deaf(3), now: at(10)) == [.confirm("Zoom")])
  }

  /// The microphone goes for 3 s before it is known to be a call (a switch to AirPods): the recording goes on. What
  /// plays while the microphone is free (a voice message he listens to between two of his own) is not heard in a call,
  /// and two short holds are not one long one.
  @Test func aShortDropBeforeItIsACallIsBridged() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    #expect(d.update(Self.zoom(mic: false, playing: false), evidence: Self.heard(1), now: at(8)).isEmpty)
    #expect(d.update(Self.zoom(mic: true, playing: true), evidence: Self.heard(1), now: at(11)).isEmpty)
    #expect(d.tick(evidence: Self.heard(3), now: at(14)) == [.confirm("Zoom")])
    #expect(d.state == .call(app: "Zoom", since: at(0), freeSince: nil))
    var two = CallDetector()
    _ = two.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = two.update(Self.zoom(mic: false, playing: true), evidence: Self.heard(0.5), now: at(20))
    #expect(two.update(Self.zoom(mic: true, playing: true), evidence: Self.heard(4.5), now: at(24)).isEmpty, "4 s were between his holds")
    #expect(two.tick(evidence: Self.heard(5), now: at(30)).isEmpty, "0.5 s and 0.5 s were in his holds")
    var deaf = CallDetector()
    _ = deaf.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = deaf.update(Self.zoom(mic: false, playing: true), evidence: Self.deaf(), now: at(20))
    _ = deaf.update(Self.zoom(mic: true, playing: true), evidence: Self.deaf(), now: at(24))
    #expect(deaf.tick(evidence: Self.deaf(), now: at(40)).isEmpty)
    #expect(deaf.tick(evidence: Self.deaf(), now: at(54)) == [.confirm("Zoom")])
  }

  /// Discord sits silent in a channel for an hour while a Zoom call comes: the call has its own recording from its own
  /// first second; once it is the call, Discord's goes.
  @Test func aSilentHoldDoesNotHideACallInAnotherApp() {
    var d = CallDetector()
    let discord = CallDetector.Activity(app: "Discord", microphone: true, playing: true)
    #expect(d.update([discord], now: at(0)) == [.begin("Discord")])
    #expect(d.update([discord] + Self.zoom(mic: true, playing: true), evidence: ["Discord": .listening(heard: 0)], now: at(3600)) == [.begin("Zoom")])
    #expect(d.candidates == ["Discord", "Zoom"])
    let both: [String: CallDetector.Evidence] = ["Discord": .listening(heard: 0), "Zoom": .listening(heard: 5)]
    #expect(d.tick(evidence: both, now: at(3609)).isEmpty)
    #expect(d.tick(evidence: both, now: at(3610)) == [.discard("Discord"), .confirm("Zoom")])
    #expect(d.state == .call(app: "Zoom", since: at(3600), freeSince: nil))
  }

  /// "Never record calls in Zoom", chosen during its call: it ends now, not at Core Audio's next change; a recording
  /// not yet known to be a call goes.
  @Test func anAppExcludedDuringItsCallEndsAtOnce() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = d.tick(now: at(10))
    #expect(d.exclude(["Zoom"], now: at(20)) == [.end("Zoom")])
    #expect(d.state == .idle)
    #expect(d.exclude([], now: at(30)) == [.begin("Zoom")], "allowed again: looked at again")
    #expect(d.exclude(["Zoom"], now: at(31)) == [.discard("Zoom")])
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(40)).isEmpty)
  }

  @Test func aLongHoldWithoutSoundIsNoCall() {
    // A 15 s voice message, nothing playing: no recording at all.
    var d = CallDetector()
    #expect(d.update(Self.zoom(mic: true, playing: false), now: at(0)).isEmpty)
    #expect(d.tick(now: at(15)).isEmpty)
    #expect(d.update(Self.zoom(mic: false, playing: false), now: at(15)).isEmpty)
    #expect(d.state == .idle)
  }

  @Test func aCallIsConfirmedAfterTenSecondsAndEndsFiveSecondsAfterTheMicrophoneGoes() {
    var d = CallDetector()
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(0)) == [.begin("Zoom")])
    #expect(d.tick(now: at(9.9)).isEmpty)
    #expect(d.tick(now: at(10)) == [.confirm("Zoom")])
    // A switch to AirPods: 3 s with neither the microphone nor sound is bridged.
    #expect(d.update(Self.zoom(mic: false, playing: false), now: at(60)).isEmpty)
    #expect(d.nextDeadline == at(65))
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(63)).isEmpty)
    #expect(d.nextDeadline == nil)
    // Muted for minutes while the others talk (a browser lets the microphone go): the call goes on.
    #expect(d.update(Self.zoom(mic: false, playing: true), now: at(70)).isEmpty)
    #expect(d.nextDeadline == at(670))
    #expect(d.tick(now: at(300)).isEmpty)
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(300)).isEmpty)
    // Hung up.
    #expect(d.update(Self.zoom(mic: false, playing: false), now: at(120)).isEmpty)
    #expect(d.tick(now: at(124.9)).isEmpty)
    #expect(d.tick(now: at(125)) == [.end("Zoom")])
    #expect(d.state == .idle)
  }

  /// A Meet call in Chrome ends while a video plays in another tab: Chrome still plays, so the call is bridged for a
  /// minute at most, not ten.
  @Test func aBrowserStillPlayingEndsTheCallWithinAMinute() {
    var d = CallDetector()
    let chrome: (Bool) -> [CallDetector.Activity] = { [.init(app: "Chrome", microphone: $0, playing: true, browser: true)] }
    _ = d.update(chrome(true), now: at(0))
    #expect(d.tick(now: at(10)) == [.confirm("Chrome")])
    #expect(d.update(chrome(false), now: at(100)).isEmpty)
    #expect(d.nextDeadline == at(160))
    #expect(d.tick(now: at(160)) == [.end("Chrome")])
  }

  @Test func theStartIsWhenTheMicrophoneWasTakenNotWhenTheCallWasConfirmed() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = d.tick(now: at(10))
    #expect(d.state == .call(app: "Zoom", since: at(0), freeSince: nil))
  }

  @Test func neverRecordedAppsAreLeftOut() {
    var d = CallDetector(excluded: ["Zoom"])
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(0)).isEmpty)
    #expect(d.tick(now: at(20)).isEmpty)
  }

  @Test func stopKeepsThisCallFromStartingAgain() {
    var d = CallDetector()
    _ = d.update(Self.zoom(mic: true, playing: true), now: at(0))
    _ = d.tick(now: at(10))
    d.decline()
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(30)).isEmpty)
    // Another app's call is recorded meanwhile.
    #expect(d.update(Self.zoom(mic: true, playing: true) + [.init(app: "Slack", microphone: true, playing: true)], now: at(31)) == [.begin("Slack")])
    #expect(d.update(Self.zoom(mic: false, playing: false), now: at(40)).isEmpty)
    #expect(d.nextDeadline == at(45))
    #expect(d.tick(now: at(45)) == [.discard("Slack")])
    // The next call is recorded again.
    #expect(d.update(Self.zoom(mic: true, playing: true), now: at(100)) == [.begin("Zoom")])
  }

  @Test func appsAreTheirProcessesTogetherAndOnlyCallAppsCount() {
    let ps = [
      CallApps.Process(id: 1, bundleID: "com.google.Chrome", playing: false, recording: true),
      CallApps.Process(id: 2, bundleID: "com.google.Chrome.helper", playing: true),
      CallApps.Process(id: 3, bundleID: "com.apple.dictation", playing: false, recording: true),
      CallApps.Process(id: 4, bundleID: "us.zoom.xos", playing: false, recording: false),
      CallApps.Process(id: 5, bundleID: "com.apple.telephonyutilities.callservicesd", playing: false, recording: true),
      CallApps.Process(id: 6, bundleID: "com.apple.avconferenced", playing: true),
    ]
    let a = CallDetector.activity(ps)
    #expect(a.map(\.app) == ["Zoom", "FaceTime", "Chrome"], "dedicated apps first, each once; dictation is no call app")
    #expect(a.first { $0.app == "Chrome" } == .init(app: "Chrome", microphone: true, playing: true, browser: true))
    #expect(a.first { $0.app == "FaceTime" } == .init(app: "FaceTime", microphone: true, playing: true), "an iPhone call taken on the Mac")
  }
}

@Suite struct AudibleMeterTests {
  static func tone(_ seconds: Double, _ amplitude: Float) -> [Float] {
    (0..<Int((seconds * StereoMixer.rate).rounded())).map { sin(Float($0) * 2 * .pi * 440 / Float(StereoMixer.rate)) * amplitude }
  }

  @Test func onlySoundAboveSilenceCounts() {
    var m = AudibleMeter()
    m.add([Float](repeating: 0, count: 96_000))
    m.add(Self.tone(2, 0.001))
    #expect(m.seconds == 0, "digital silence and an idle stream's faint noise")
    for _ in 0..<150 { m.add(Self.tone(0.01, 0.05)) }
    #expect(abs(m.seconds - 1.5) < 0.11, "in buffers of any size: \(m.seconds)")
    m.add([Float](repeating: 0, count: 480_000))
    #expect(abs(m.seconds - 1.5) < 0.11, "the silence after it adds nothing: \(m.seconds)")
  }
}

@Suite struct StereoMixerTests {
  @Test func mineIsLeftAndTheirsIsRight() {
    var m = StereoMixer()
    m.add(.mine, [1, 2, 3])
    m.add(.theirs, [-1, -2])
    #expect(m.take() == [1, -1, 2, -2])
    m.add(.theirs, [-3])
    #expect(m.take() == [3, -3])
  }

  @Test func aSideThatFallsBehindIsFilledWithSilence() {
    var m = StereoMixer(maxLag: 4)
    m.begin(.mine, late: 0)
    m.begin(.theirs, late: 0)
    m.add(.mine, [1, 1, 1, 1])
    #expect(m.take().isEmpty, "within the lag: waits for the other side")
    m.add(.mine, [1])
    #expect(m.take() == [1, 0, 1, 0, 1, 0, 1, 0, 1, 0], "past it: the other side is silence")
    m.add(.theirs, [Float](repeating: 0.5, count: 8))
    #expect(m.take().isEmpty, "his longest buffer (4) and the lag: waits")
    m.add(.theirs, [0.5])
    #expect(m.take() == [0, 0.5, 0, 0.5, 0, 0.5, 0, 0.5, 0, 0.5])
  }

  @Test func aSideThatStartsLateBeginsWithThatMuchSilence() {
    var m = StereoMixer(maxLag: 1_000_000)
    m.begin(.theirs, late: 0)
    m.add(.theirs, [Float](repeating: 1, count: 4800))
    // The microphone's first buffer arrives 0.05 s after the tap's: its samples line up with that time.
    m.begin(.mine, late: 0.05)
    m.add(.mine, [Float](repeating: 0.5, count: 2400))
    let out = m.take()
    #expect(out.count == 4800 * 2)
    #expect(out[0] == 0 && out[1] == 1, "his side silent at first")
    #expect(out[2 * 2399] == 0 && out[2 * 2400] == 0.5, "his voice from 0.05 s")
    m.begin(.mine, late: 9)
    #expect(m.flush().isEmpty, "once per side")
  }

  /// The tap starts only once the call is confirmed (10 s in): the right side was already filled with silence while
  /// it waited, so it begins with no more; the two sides stay in time and there is no gap.
  @Test func aSideFilledWhileItWaitedIsNotFilledAgain() {
    var m = StereoMixer(maxLag: 100, firstWait: 500)
    m.begin(.mine, late: 0)
    var out: [Float] = []
    for _ in 0..<10 { m.add(.mine, [Float](repeating: 1, count: 1000)); out += m.take() }
    #expect(out.count == 9_500 * 2, "the microphone was held back by the first wait only")
    m.begin(.theirs, late: 10_000 / StereoMixer.rate)
    m.add(.theirs, [Float](repeating: 0.5, count: 500))
    m.add(.mine, [Float](repeating: 1, count: 500))
    out += m.take()
    #expect(out.count == 10_500 * 2)
    #expect(out[2 * 10_000] == 1 && out[2 * 10_000 + 1] == 0.5, "both sides at 10 s: no second silence")
    #expect(!stride(from: 0, to: out.count, by: 2).contains { out[$0] == 0 }, "his side never silent")
  }

  /// A Bluetooth headset's microphone hands over 0.4 s at a time (8 kHz), the tap 10 ms: a minute of call is a minute of
  /// recording, his voice in time with the others, with no silence cut into it.
  @Test func longBuffersDoNotStretchTheRecording() {
    var m = StereoMixer()
    let tick = 480, long = 19_200, total = 60 * 48_000
    var out: [Float] = []
    m.begin(.theirs, late: 0)
    for now in stride(from: tick, through: total, by: tick) {
      m.add(.theirs, [Float](repeating: 0.5, count: tick))
      if now % long == 0 {
        // Its buffer ends now and began 0.4 s ago.
        m.begin(.mine, late: Double(now - long) / StereoMixer.rate)
        m.add(.mine, [Float](repeating: 1, count: long))
      }
      out += m.take()
    }
    out += m.flush()
    #expect(out.count == total * 2, "\(Double(out.count) / 2 / StereoMixer.rate) s")
    #expect(!stride(from: 0, to: out.count, by: 2).contains { out[$0] != 1 }, "his side never silent")
    #expect(!stride(from: 1, to: out.count, by: 2).contains { out[$0] != 0.5 }, "nor theirs")
  }

  @Test func theEndFillsTheShorterSide() {
    var m = StereoMixer()
    m.add(.mine, [1, 2])
    #expect(m.flush() == [1, 0, 2, 0])
    #expect(m.flush().isEmpty)
  }
}

/// A sine tone (synthetic test sound) as interleaved stereo: `left` and `right` its amplitudes.
func tone(seconds: Double, left: Float, right: Float) -> [Float] {
  let n = Int(seconds * StereoMixer.rate)
  var out = [Float](repeating: 0, count: n * 2)
  for i in 0..<n {
    let s = sin(Float(i) * 2 * .pi * 440 / Float(StereoMixer.rate))
    out[2 * i] = s * left
    out[2 * i + 1] = s * right
  }
  return out
}

/// Each channel's peak in a sound file.
func peaks(_ url: URL) throws -> (Float, Float) {
  let f = try AVAudioFile(forReading: url)
  let b = try #require(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)))
  try f.read(into: b)
  let ch = try #require(b.floatChannelData)
  var l: Float = 0, r: Float = 0
  for i in 0..<Int(b.frameLength) { l = max(l, abs(ch[0][i])); r = max(r, abs(ch[1][i])) }
  return (l, r)
}

@Suite struct CallSegmentsTests {
  static func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("callrec-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }

  @Test func aCallIsWrittenInClosedPartsAndJoinedStereo() throws {
    let dir = try Self.tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let w = SegmentWriter(folder: dir, seconds: 2)
    // His voice left, nothing right: the channels stay apart.
    for _ in 0..<5 { try w.write(tone(seconds: 1, left: 0.5, right: 0)) }
    #expect(w.closed == 2, "a part closes every 2 s")
    w.close()
    let parts = CallSegments.parts(in: dir)
    #expect(parts.map(\.lastPathComponent) == ["part-0001.m4a", "part-0002.m4a", "part-0003.m4a"])
    for p in parts { #expect(CallSegments.duration(p) != nil, "\(p.lastPathComponent) plays on its own") }
    let out = dir.appendingPathComponent("joined.m4a")
    let (joined, seconds) = try CallSegments.join(parts, into: out)
    #expect(joined == parts)
    #expect(abs(seconds - 5) < 0.2, "\(seconds)")
    #expect(abs((CallSegments.duration(out) ?? 0) - 5) < 0.2)
    let (l, r) = try peaks(out)
    #expect(l > 0.3 && r < 0.05, "left \(l), right \(r)")
  }
}

@Suite struct RecordingShelfTests {
  static func shelf() throws -> RecordingShelf { RecordingShelf(root: try CallSegmentsTests.tempDir()) }
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func theFileIsNamedAfterTheAppAndTheLocalStart() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Lisbon")!
    #expect(RecordingShelf.fileName(app: "Zoom", start: start, calendar: cal) == "Zoom call 2027-01-15 08.00.m4a")
    #expect(RecordingShelf.fileName(app: "A/B: C", start: start, calendar: cal) == "A-B- C call 2027-01-15 08.00.m4a")
  }

  @Test func aDiscardedRecordingLeavesNothing() throws {
    let s = try Self.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let m = try s.create(app: "Telegram", start: start, server: "https://a")
    try SegmentWriter(folder: s.folder(m.id), seconds: 2).write(tone(seconds: 1, left: 0.5, right: 0.5))
    s.discard(m)
    #expect(!FileManager.default.fileExists(atPath: s.folder(m.id).path))
    #expect(s.all().isEmpty)
  }

  /// A call that came after a long silence keeps the last of it, and says when that began; a confirmed one is never cut.
  @Test func aLongSilenceBeforeTheCallIsCut() throws {
    let s = try Self.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    var m = try s.create(app: "Discord", start: start, server: "https://a")
    let w = SegmentWriter(folder: s.folder(m.id), seconds: 1)
    try w.write(tone(seconds: 9.5, left: 0.5, right: 0))
    let cut = s.keepLast(4, of: m, partSeconds: 1)
    #expect(cut.start == start.addingTimeInterval(5))
    #expect(CallSegments.parts(in: s.folder(m.id)).first?.lastPathComponent == "part-0006.m4a")
    #expect(s.keepLast(60, of: m, partSeconds: 1) == m, "a short one is left whole")
    m.state = .recording
    #expect(s.keepLast(1, of: m, partSeconds: 1) == m)
    #expect(CallSegments.parts(in: s.folder(m.id)).count == 5)
    w.close()
  }

  @Test func onlyAProvisionalRecordingCanBeDiscardedAndOnlyAReadyOneUploaded() throws {
    let s = try Self.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    var m = try s.create(app: "Zoom", start: start, server: "https://a")
    m.state = .recording
    try s.save(m)
    s.discard(m)
    s.uploaded(m)
    #expect(s.all() == [m], "a confirmed call is never deleted before it is uploaded")
  }

  /// The app is killed mid-call: the part being written has no index and cannot be read. At the next launch the closed
  /// parts are joined (all but the last few seconds survive) and wait for the upload; the parts go once joined.
  @Test func aCrashMidCallLosesAtMostThePartBeingWritten() throws {
    let s = try Self.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    var m = try s.create(app: "Zoom", start: start, server: "https://a")
    m.state = .recording
    try s.save(m)
    let live = try CallSegmentsTests.tempDir()
    defer { try? FileManager.default.removeItem(at: live) }
    let w = SegmentWriter(folder: live, seconds: 2)
    for _ in 0..<5 { try w.write(tone(seconds: 1, left: 0.5, right: 0.3)) }
    // The disk as a kill leaves it: the closed parts, and the open one as written so far (its index never written).
    for p in CallSegments.parts(in: live) { try FileManager.default.copyItem(at: p, to: s.folder(m.id).appendingPathComponent(p.lastPathComponent)) }
    #expect(CallSegments.parts(in: s.folder(m.id)).count == 3)
    #expect(CallSegments.duration(CallSegments.parts(in: s.folder(m.id))[2]) == nil, "the open part can't be read")
    w.close()
    let recovered = s.recover()
    #expect(recovered.count == 1)
    let r = try #require(recovered.first)
    #expect(r.state == .ready)
    let file = try #require(s.file(r))
    #expect(abs((CallSegments.duration(file) ?? 0) - 4) < 0.2, "the two closed parts: \(CallSegments.duration(file) ?? 0)")
    #expect(CallSegments.parts(in: s.folder(m.id)).map(\.lastPathComponent) == ["part-0003.m4a"],
            "the joined parts go; the unreadable one goes with the folder once uploaded")
    #expect(file.lastPathComponent.hasPrefix("Zoom call "))
  }

  @Test func atLaunchAProvisionalRecordingGoesAndAnUnreadableOneIsKeptAsBroken() throws {
    let s = try Self.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let p = try s.create(app: "Telegram", start: start, server: "https://a")
    var b = try s.create(app: "Zoom", start: start, server: "https://a")
    b.state = .recording
    try s.save(b)
    try Data("not sound".utf8).write(to: s.folder(b.id).appendingPathComponent("part-0001.m4a"))
    let left = s.recover()
    #expect(!FileManager.default.fileExists(atPath: s.folder(p.id).path))
    #expect(left.map(\.state) == [.broken])
    #expect(FileManager.default.fileExists(atPath: s.folder(b.id).appendingPathComponent("part-0001.m4a").path), "kept")
  }
}

@MainActor @Suite struct RecordingQueueTests {
  final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
  }

  final class Sent: @unchecked Sendable {
    let lock = NSLock()
    var files: [String] = []
    var fail = false
    func add(_ f: String) throws { try lock.withLock { files.append(f); if fail { throw UploadFailure("The server did not take it (503).") } } }
  }

  static func ready(_ s: RecordingShelf, server: String) throws -> CallRecordingMeta {
    var m = try s.create(app: "Zoom", start: Date(), server: server)
    m.state = .recording
    try s.save(m)
    try SegmentWriter(folder: s.folder(m.id), seconds: 2).write(tone(seconds: 1, left: 0.4, right: 0.4))
    return try s.finish(m, end: Date())
  }

  @Test func aRecordingIsDeletedOnlyOnceTheServerHasItAndRetriedWithBackoff() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let m = try Self.ready(s, server: "https://a")
    let sent = Sent()
    sent.fail = true
    let now = Date()
    let q = RecordingQueue(shelf: s, server: { "https://a" }, clock: { now }) { file, _ in try sent.add(file.lastPathComponent) }
    let next = await q.runOnce(now: now)
    #expect(sent.files.count == 1)
    #expect(s.all().map(\.id) == [m.id], "a failed upload keeps the recording")
    #expect(next == now.addingTimeInterval(15))
    if case .waiting(let reason, _) = q.status[m.id] { #expect(reason.contains("503")) } else { Issue.record("no waiting status") }
    await q.runOnce(now: now.addingTimeInterval(10))
    #expect(sent.files.count == 1, "not before its time")
    await q.runOnce(now: now.addingTimeInterval(15))
    #expect(sent.files.count == 2)
    sent.fail = false
    #expect(await q.runOnce(now: now.addingTimeInterval(45)) == nil)
    #expect(sent.files.count == 3)
    #expect(s.all().isEmpty, "uploaded: gone from this Mac")
    #expect(q.status.isEmpty)
  }

  @Test func eachRecordingGoesOnlyToItsServerAndOnlyWhenReady() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    _ = try Self.ready(s, server: "https://other")
    _ = try s.create(app: "Telegram", start: Date(), server: "https://a")
    let sent = Sent()
    let q = RecordingQueue(shelf: s, server: { "https://a" }) { file, _ in try sent.add(file.lastPathComponent) }
    await q.runOnce()
    #expect(sent.files.isEmpty)
    #expect(s.all().count == 2)
  }

  /// The server refuses it for good (too big, a kind it does not take): kept on this Mac, never tried again.
  @Test func aRefusedRecordingIsKeptAndNotTriedAgain() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    let m = try Self.ready(s, server: "https://a")
    let sent = Sent()
    let q = RecordingQueue(shelf: s, server: { "https://a" }) { file, _ in
      try sent.add(file.lastPathComponent)
      throw UploadFailure("The file is too big for the server.", refused: true)
    }
    #expect(await q.runOnce() == nil)
    #expect(s.all().map(\.state) == [.refused])
    #expect(s.all().first?.reason == "The file is too big for the server.")
    await q.runOnce(now: Date().addingTimeInterval(3600))
    #expect(sent.files.count == 1)
    #expect(FileManager.default.fileExists(atPath: s.folder(m.id).path))
  }

  /// A 100 MB upload that fails after two minutes is tried again 15 s after it failed, not at once.
  @Test func theWaitCountsFromTheFailure() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    _ = try Self.ready(s, server: "https://a")
    let start = Date()
    let t = Box(start)
    let q = RecordingQueue(shelf: s, server: { "https://a" }, clock: { t.value }) { _, _ in
      t.value = start.addingTimeInterval(120)
      throw UploadFailure("The server did not take it (503).")
    }
    #expect(await q.runOnce(now: start) == start.addingTimeInterval(135))
  }

  /// Kicks in a row (sign-in, the network, the leftovers at launch): one pass sends the recording; none is cut off
  /// mid-upload and left behind.
  @Test func kicksInARowSendItOnceAndCutNothingOff() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    _ = try Self.ready(s, server: "https://a")
    let sent = Sent()
    let cut = Box(0)
    let q = RecordingQueue(shelf: s, server: { "https://a" }) { file, _ in
      do { try await Task.sleep(for: .milliseconds(200)) } catch { cut.value += 1; throw error }
      try sent.add(file.lastPathComponent)
    }
    q.kick()
    #expect(q.busy, "a pass is under way from the kick itself, before its task runs: the next kick joins it")
    q.kick()
    q.kick()
    for _ in 0..<40 where !s.all().isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(cut.value == 0, "no upload cut off")
    #expect(sent.files.count == 1)
    #expect(s.all().isEmpty)
  }

  /// Signed into another account while the queue sent one: the rest of the first account's wait for it.
  @Test func anAccountChangeMidPassStopsTheSending() async throws {
    let s = try RecordingShelfTests.shelf()
    defer { try? FileManager.default.removeItem(at: s.root) }
    _ = try Self.ready(s, server: "https://a")
    _ = try Self.ready(s, server: "https://a")
    let current = Box("https://a")
    let sent = Sent()
    let q = RecordingQueue(shelf: s, server: { current.value }) { file, _ in
      try sent.add(file.lastPathComponent)
      current.value = "https://b"
    }
    await q.runOnce()
    #expect(sent.files.count == 1, "the second is not sent to the new account")
    #expect(s.all().count == 1)
  }

  @Test func backoffDoublesUpToFifteenMinutes() {
    #expect((1...8).map(RecordingQueue.backoff) == [15, 30, 60, 120, 240, 480, 900, 900])
  }
}
