@preconcurrency import AVFoundation
import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: meetings.call_record
/// The call recorder end to end in the app, with synthetic sound in place of the microphone and the tap, and the
/// upload recorded: a voice message leaves nothing, a call is recorded from its first second, saved when it ends,
/// uploaded and only then deleted; Stop keeps what was recorded; a quit mid-call loses nothing that was written.
@MainActor final class FakeSound: CallSound {
  private var sink: (@Sendable (StereoMixer.Side, [Float]) -> Void)?
  var micMissing = false
  var othersMissing = false
  private(set) var started = 0

  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void) { self.sink = sink; started += 1 }
  func stop() { sink = nil }
  private(set) var confirmations = 0
  func confirmed() { confirmations += 1 }

  /// `seconds` of a tone: his side at 0.5, theirs at 0.25, in 0.1 s buffers taking turns (as the microphone and the
  /// tap deliver them).
  func push(_ seconds: Double) {
    let chunk = Int(StereoMixer.rate / 10)
    let n = Int(seconds * StereoMixer.rate)
    let wave = (0..<n).map { sin(Float($0) * 2 * .pi * 330 / Float(StereoMixer.rate)) }
    for at in stride(from: 0, to: n, by: chunk) {
      let piece = Array(wave[at..<min(n, at + chunk)])
      sink?(.mine, piece.map { $0 * 0.5 })
      sink?(.theirs, piece.map { $0 * 0.25 })
    }
  }
}

@MainActor final class Uploads: @unchecked Sendable {
  var sent: [(name: String, seconds: Double, start: Date)] = []
  var fail = false
}

@MainActor @Suite(.serialized) struct CallRecordingTests {
  let t0 = Date()
  func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
  static func zoom(mic: Bool, playing: Bool = true) -> [CallApps.Process] {
    [CallApps.Process(id: 7, bundleID: "us.zoom.xos", playing: playing, pid: 70, recording: mic)]
  }

  static func rig(automatic: Bool = true, shelf: RecordingShelf? = nil, server: @escaping @MainActor () -> String? = { "https://a" })
    throws -> (CallRecording, FakeSound, Uploads, RecordingShelf) {
    let shelf = try shelf ?? RecordingShelf(root: CallSegmentsTestsDir.make())
    let sound = FakeSound()
    let uploads = Uploads()
    let defaults = try #require(UserDefaults(suiteName: "callrec-\(UUID().uuidString)"))
    defaults.set(automatic, forKey: CallRecording.autoKey)
    let rec = CallRecording(shelf: shelf, sound: { sound }, server: server, send: { file, meta in
      let seconds = CallSegments.duration(file) ?? 0
      let fail = await MainActor.run { uploads.fail }
      if fail { throw UploadFailure("The server did not take it (503).") }
      await MainActor.run { uploads.sent.append((file.lastPathComponent, seconds, meta.start)) }
    }, defaults: defaults, watcher: nil)
    rec.partSeconds = 2
    rec.sendsBySelf = false
    return (rec, sound, uploads, shelf)
  }

  /// A 5 s hold of the microphone with sound playing (a voice message): recorded for those 5 s, then deleted, never
  /// uploaded, no banner.
  @Test func aFiveSecondVoiceMessageLeavesNoFileAndNoUpload() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    var banners: [CallRecording.Phase] = []
    rec.banner = { banners.append($0.phase) }
    rec.update(Self.zoom(mic: true), now: at(0))
    #expect(rec.phase == .provisional(app: "Zoom"))
    sound.push(5)
    #expect(sound.confirmations == 0, "nothing asked for a voice message")
    #expect(shelf.all().map(\.state) == [.provisional], "the first seconds are recorded")
    rec.update(Self.zoom(mic: false, playing: false), now: at(5))
    rec.tick(now: at(30))
    await rec.settle()
    #expect(rec.phase == .idle)
    #expect(shelf.all().isEmpty)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: shelf.root.path)) ?? []).isEmpty, "no file left")
    await rec.queue.runOnce()
    #expect(uploads.sent.isEmpty)
    #expect(banners.isEmpty, "no banner for a voice message")
  }

  /// A call: recorded from the moment the microphone was taken (the first 10 s are kept), the banner once it is a
  /// call, saved when it ends, uploaded with its start, and deleted from this Mac only then.
  @Test func aCallIsRecordedFromItsFirstSecondUploadedAndThenDeleted() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    var banners: [CallRecording.Phase] = []
    rec.banner = { banners.append($0.phase) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(10)
    rec.tick(now: at(10))
    #expect(rec.phase == .recording(app: "Zoom", since: at(0)))
    #expect(rec.recording)
    #expect(sound.confirmations == 1, "a call: the permissions are asked now")
    #expect(shelf.all().map(\.state) == [.recording])
    sound.push(3)
    rec.update(Self.zoom(mic: false, playing: false), now: at(13))
    rec.tick(now: at(18))
    #expect(rec.phase == .saving(app: "Zoom"))
    await rec.settle()
    #expect(rec.phase == .saved(app: "Zoom"))
    let m = try #require(shelf.all().first)
    #expect(m.state == .ready)
    let file = try #require(shelf.file(m))
    #expect(abs((CallSegments.duration(file) ?? 0) - 13) < 0.3, "all 13 s, the first 10 included")
    let (l, r) = try peaks(file)
    #expect(abs(l - 0.5) < 0.1 && abs(r - 0.25) < 0.1, "him left (\(l)), them right (\(r))")
    uploads.fail = true
    await rec.queue.runOnce()
    #expect(shelf.all().count == 1, "kept while the server does not have it")
    uploads.fail = false
    await rec.queue.runOnce(now: Date().addingTimeInterval(60))
    #expect(uploads.sent.count == 1)
    #expect(uploads.sent.first?.name.hasPrefix("Zoom call ") == true)
    #expect(abs((uploads.sent.first?.seconds ?? 0) - 13) < 0.3)
    #expect(shelf.all().isEmpty, "deleted once uploaded")
    #expect(banners.first == .recording(app: "Zoom", since: at(0)))
  }

  /// A voice message while the last call is being saved: the banner still says Saving, then Saved, and the voice
  /// message (gone at once) does not take its place.
  @Test func aVoiceMessageDuringTheSaveKeepsItsBanner() async throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(11)
    rec.tick(now: at(10))
    rec.update(Self.zoom(mic: false, playing: false), now: at(11))
    rec.tick(now: at(16))
    #expect(rec.phase == .saving(app: "Zoom"))
    let telegram = [CallApps.Process(id: 8, bundleID: "ru.keepcoder.Telegram", playing: true, pid: 80, recording: true)]
    rec.update(telegram, now: at(17))
    #expect(rec.phase == .saving(app: "Zoom"), "still saying Saving")
    await rec.settle()
    #expect(rec.phase == .saved(app: "Zoom"))
    sound.push(3)
    rec.update([], now: at(20))
    rec.tick(now: at(40))
    await rec.settle()
    #expect(rec.phase == .saved(app: "Zoom"), "the voice message went without a word")
    #expect(shelf.all().map(\.state) == [.ready], "only the call is kept")
  }

  /// While Live listens its panel says Recording, so a plain recording has no banner; Record, a problem and the save's
  /// outcome still do.
  @Test func theBannerStepsAsideForLiveOnlyWhenItHasNothingMoreToSay() throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.preview(.recording(app: "Zoom", since: at(0)), sound: sound)
    #expect(RecorderBanner.wanted(rec, liveShown: false))
    #expect(!RecorderBanner.wanted(rec, liveShown: true))
    sound.othersMissing = true
    #expect(RecorderBanner.wanted(rec, liveShown: true), "a problem is said")
    sound.othersMissing = false
    for p in [CallRecording.Phase.offered(app: "Zoom"), .saving(app: "Zoom"), .saved(app: "Zoom"), .unsaved(app: "Zoom")] {
      rec.preview(p, sound: sound)
      #expect(RecorderBanner.wanted(rec, liveShown: true), "\(p)")
    }
    rec.preview(.provisional(app: "Zoom"), sound: sound)
    #expect(!RecorderBanner.wanted(rec, liveShown: false), "no banner for what may be a voice message")
  }

  /// A fresh sign-in's session does not say who it is: once the server has, calls are recorded and sent, under the
  /// same account as after a relaunch; another user of the same server is another account, and signing out forgets it.
  @Test func aFreshSignInRecordsOnceTheServerSaysWhoItIs() async throws {
    func session(_ user: Int64?) -> Session { Session(server: "https://s", token: "t", ownerName: "", botName: "", userId: user) }
    let bridge = LocalToolsBridge(host: LocalToolsHost(folder: nil), logRoot: nil)
    let source = NSObject()
    let (rec, sound, uploads, shelf) = try Self.rig(server: { CallRecording.account(session(nil), learned: bridge.account) })
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    #expect(CallRecording.account(session(nil), learned: nil) == nil)
    bridge.attach(source: source, backend: GatewayClient(server: "https://s", token: "t"), address: "https://s", account: nil,
                  identify: { AccountIdentity(serverId: nil, userId: 1) }, mayClaim: false)
    for _ in 0..<50 where bridge.account == nil { try await Task.sleep(for: .milliseconds(20)) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(11)
    rec.tick(now: at(10))
    #expect(rec.recording)
    rec.stop()
    await rec.settle()
    #expect(shelf.all().map(\.server) == [try #require(CallRecording.account(session(1), learned: nil))], "as after a relaunch")
    #expect(CallRecording.account(session(2), learned: nil) != CallRecording.account(session(1), learned: nil))
    await rec.queue.runOnce()
    #expect(uploads.sent.count == 1)
    bridge.detach()
    #expect(CallRecording.account(session(nil), learned: bridge.account) == nil)
    #expect(CallRecording.account(Session(server: "demo", token: "t", ownerName: "", botName: "", userId: 1), learned: "x") == nil)
  }

  /// Signing out mid-call: the recording stops and is saved, and waits on this Mac for that account (a sign-out to
  /// fix a token loses no call); it goes to no other account's server.
  @Test func signingOutStopsTheCallAndKeepsItForThatAccount() async throws {
    final class SignedIn { var server: String? = "https://a" }
    let signedIn = SignedIn()
    let (rec, sound, uploads, shelf) = try Self.rig(server: { signedIn.server })
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(11)
    rec.tick(now: at(10))
    #expect(rec.recording)
    signedIn.server = nil
    rec.signedOut()
    await rec.settle()
    #expect(!rec.recording)
    #expect(shelf.all().map(\.state) == [.ready], "kept")
    rec.update(Self.zoom(mic: true), now: at(20))
    #expect(sound.started == 1, "the rest of that call is not recorded")
    signedIn.server = "https://b"
    await rec.queue.runOnce()
    #expect(uploads.sent.isEmpty, "not to another account")
    signedIn.server = "https://a"
    await rec.queue.runOnce()
    #expect(uploads.sent.count == 1 && shelf.all().isEmpty, "sent once that account is back")
  }

  /// Stop: what was recorded is kept and sent, the rest of the call is not recorded, and it is not picked up again.
  @Test func stopKeepsWhatWasRecordedAndRecordsNoMore() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(12)
    rec.tick(now: at(10))
    rec.stop()
    sound.push(5)
    rec.update(Self.zoom(mic: true), now: at(20))
    #expect(sound.started == 1)
    await rec.settle()
    await rec.queue.runOnce()
    #expect(uploads.sent.count == 1)
    #expect(abs((uploads.sent.first?.seconds ?? 0) - 12) < 0.3)
    rec.update(Self.zoom(mic: false, playing: false), now: at(30))
    rec.tick(now: at(35))
    rec.update(Self.zoom(mic: true), now: at(60))
    #expect(sound.started == 2 && shelf.all().map(\.state) == [.provisional], "the next call is recorded again")
  }

  /// Automatic recording off: nothing is recorded by itself; the call offers Record, which records from then on.
  @Test func offOffersRecord() async throws {
    let (rec, sound, _, shelf) = try Self.rig(automatic: false)
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    #expect(rec.phase == .idle)
    #expect(shelf.all().isEmpty)
    rec.tick(now: at(10))
    #expect(rec.phase == .offered(app: "Zoom"))
    rec.recordNow()
    #expect(rec.recording)
    sound.push(3)
    #expect(shelf.all().map(\.state) == [.recording])
  }

  @Test func neverRecordedAppsAreLeftAlone() throws {
    let (rec, _, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.never = ["Zoom"]
    rec.update(Self.zoom(mic: true), now: at(0))
    rec.tick(now: at(20))
    #expect(rec.phase == .idle)
    #expect(shelf.all().isEmpty)
  }

  /// Quitting mid-call closes the part being written; the next launch joins all of it and sends it.
  @Test func aQuitMidCallLosesNothingWritten() async throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(11)
    rec.tick(now: at(10))
    sound.push(2.5)
    rec.appWillQuit()
    #expect(shelf.all().map(\.state) == [.recording])
    let (next, _, uploads, _) = try Self.rig(shelf: shelf)
    next.start()
    await next.settle()
    await next.queue.runOnce()
    #expect(uploads.sent.count == 1)
    #expect(abs((uploads.sent.first?.seconds ?? 0) - 13.5) < 0.3)
    #expect(shelf.all().isEmpty)
  }
}

enum CallSegmentsTestsDir {
  static func make() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("callrec-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }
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

@MainActor @Suite struct CallRecordingProblemTests {
  /// The folder can't be written: the banner never says "Recording", it says the call could not be recorded.
  @Test func aFolderThatCantBeWrittenIsNeverShownAsRecording() throws {
    let file = try CallSegmentsTestsDir.make().appendingPathComponent("not-a-folder")
    try Data("x".utf8).write(to: file)
    let (rec, _, _, _) = try CallRecordingTests.rig(shelf: RecordingShelf(root: file))
    let t0 = Date()
    rec.update(CallRecordingTests.zoom(mic: true), now: t0)
    #expect(rec.phase == .idle)
    rec.tick(now: t0.addingTimeInterval(10))
    #expect(rec.phase == .unsaved(app: "Zoom"))
    #expect(!rec.recording)
  }

  /// × during an earlier call hid that recording, not what becomes of the next: "could not be saved" is said.
  @Test func aFailureIsSaidEvenAfterTheBannerWasHidden() throws {
    let file = try CallSegmentsTestsDir.make().appendingPathComponent("not-a-folder")
    try Data("x".utf8).write(to: file)
    let (rec, _, _, _) = try CallRecordingTests.rig(shelf: RecordingShelf(root: file))
    rec.hideBanner()
    let t0 = Date()
    rec.update(CallRecordingTests.zoom(mic: true), now: t0)
    rec.tick(now: t0.addingTimeInterval(10))
    #expect(rec.phase == .unsaved(app: "Zoom"))
    #expect(RecorderBanner.wanted(rec, liveShown: false))
  }
}
