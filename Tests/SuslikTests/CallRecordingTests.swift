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
  var hearsOthers = true
  private(set) var started = 0

  func start(app: String, sink: @escaping @Sendable (StereoMixer.Side, [Float]) -> Void) { self.sink = sink; started += 1 }
  func stop() { sink = nil }
  private(set) var confirmations = 0
  func confirmed() { confirmations += 1 }

  /// `seconds` of a tone: his side at 0.5, theirs at 0.25 (0: a silent output held open), in 0.1 s buffers taking turns (as the microphone and the
  /// tap deliver them).
  func push(_ seconds: Double, theirs: Float = 0.25) {
    let chunk = Int(StereoMixer.rate / 10)
    let n = Int(seconds * StereoMixer.rate)
    let wave = (0..<n).map { sin(Float($0) * 2 * .pi * 330 / Float(StereoMixer.rate)) }
    for at in stride(from: 0, to: n, by: chunk) {
      let piece = Array(wave[at..<min(n, at + chunk)])
      sink?(.mine, piece.map { $0 * 0.5 })
      sink?(.theirs, piece.map { $0 * theirs })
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

  static func rig(automatic: Bool = true, shelf: RecordingShelf? = nil, server: @escaping @MainActor () -> String? = { "https://a" },
                  sounds: ((Int) -> FakeSound)? = nil)
    throws -> (CallRecording, FakeSound, Uploads, RecordingShelf) {
    let shelf = try shelf ?? RecordingShelf(root: CallSegmentsTestsDir.make())
    let sound = FakeSound()
    let uploads = Uploads()
    let defaults = try #require(UserDefaults(suiteName: "callrec-\(UUID().uuidString)"))
    defaults.set(automatic, forKey: CallRecording.autoKey)
    var made = 0
    let rec = CallRecording(shelf: shelf, sound: { made += 1; return sounds?(made - 1) ?? sound }, server: server, send: { file, meta in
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

  /// A 15 s voice message in an app that keeps a silent output open (Slack, Discord), with its start sound: recorded
  /// until the microphone goes, then deleted; no banner, no permission asked, no upload.
  @Test func aLongVoiceMessageWithASilentOutputOpenLeavesNoFileAndNoUpload() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    var banners: [CallRecording.Phase] = []
    rec.banner = { banners.append($0.phase) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(0.8)
    sound.push(14.2, theirs: 0)
    for s in 1...15 { rec.tick(now: at(Double(s))) }
    #expect(rec.phase == .provisional(app: "Zoom"))
    rec.update(Self.zoom(mic: false), now: at(15))
    rec.tick(now: at(20))
    await rec.settle()
    await rec.queue.runOnce()
    #expect(rec.phase == .idle && banners.isEmpty)
    #expect(((try? FileManager.default.contentsOfDirectory(atPath: shelf.root.path)) ?? []).isEmpty, "no file left")
    #expect(uploads.sent.isEmpty && sound.confirmations == 0)
  }

  /// A call in which nobody says anything for its first 20 s: nothing of it is lost once they do.
  @Test func aCallQuietAtFirstIsKeptFromItsFirstSecond() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(20, theirs: 0)
    rec.tick(now: at(20))
    #expect(rec.phase == .provisional(app: "Zoom"))
    sound.push(4)
    rec.tick(now: at(24))
    #expect(rec.phase == .recording(app: "Zoom", since: at(0)))
    rec.update([], now: at(25))
    rec.tick(now: at(30))
    await rec.settle()
    await rec.queue.runOnce()
    #expect(abs((uploads.sent.first?.seconds ?? 0) - 24) < 0.3, "\(uploads.sent)")
  }

  /// Alone in a voice channel, then somebody comes: the recording keeps the last of the time alone, not all of it, and
  /// its start says so.
  @Test func hoursAloneBeforeTheCallAreNotUploaded() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.leadIn = 6
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(21, theirs: 0)
    sound.push(4)
    rec.tick(now: at(25))
    #expect(rec.recording)
    rec.update([], now: at(26))
    rec.tick(now: at(31))
    await rec.settle()
    await rec.queue.runOnce()
    let sent = try #require(uploads.sent.first)
    #expect(sent.seconds > 6 && sent.seconds < 11, "\(sent.seconds) s of 25")
    #expect(abs(sent.start.timeIntervalSince(at(25)) + sent.seconds) < 1.1, "it starts where its sound does")
  }

  /// System Audio Recording not allowed: macOS gives silence for the others. A call is recorded with his microphone
  /// all the same (from 30 s on it is known to be one), and the permission is asked for then.
  @Test func aCallIsRecordedWithTheMicrophoneOnlyWhenTheOthersCantBeHeard() async throws {
    let (rec, sound, uploads, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    sound.hearsOthers = false
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(30, theirs: 0)
    rec.tick(now: at(29))
    #expect(rec.phase == .provisional(app: "Zoom"))
    rec.tick(now: at(30))
    #expect(rec.phase == .recording(app: "Zoom", since: at(0)))
    #expect(sound.confirmations == 1)
    rec.update([], now: at(31))
    rec.tick(now: at(36))
    await rec.settle()
    await rec.queue.runOnce()
    #expect(abs((uploads.sent.first?.seconds ?? 0) - 30) < 0.3)
  }

  /// The others' first words wake the recorder by themselves (no change from Core Audio, no timer while it is silent).
  @Test func theOthersSoundConfirmsTheCallByItself() async throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.wakesBySelf = true
    rec.update(Self.zoom(mic: true), now: Date().addingTimeInterval(-20))
    sound.push(1, theirs: 0)
    try await Task.sleep(for: .milliseconds(200))
    #expect(!rec.recording)
    sound.push(4)
    for _ in 0..<50 where !rec.recording { try await Task.sleep(for: .milliseconds(50)) }
    #expect(rec.recording)
  }

  /// Discord silent in a channel, then a Zoom call: each has its own recording; the call's is kept, Discord's goes.
  @Test func aCallBesideASilentHoldIsRecorded() async throws {
    let discord = FakeSound(), zoom = FakeSound()
    let (rec, _, uploads, shelf) = try Self.rig(sounds: { $0 == 0 ? discord : zoom })
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    let idle = CallApps.Process(id: 9, bundleID: "com.hnc.Discord", playing: true, pid: 90, recording: true)
    rec.update([idle], now: at(0))
    discord.push(2, theirs: 0)
    rec.update([idle] + Self.zoom(mic: true), now: at(60))
    #expect(shelf.all().count == 2)
    zoom.push(12)
    rec.tick(now: at(72))
    #expect(rec.phase == .recording(app: "Zoom", since: at(60)))
    #expect(shelf.all().map(\.app) == ["Zoom"], "Discord's is gone")
    rec.update([], now: at(73))
    rec.tick(now: at(78))
    await rec.settle()
    await rec.queue.runOnce()
    #expect(uploads.sent.count == 1 && abs((uploads.sent.first?.seconds ?? 0) - 12) < 0.3)
  }

  /// "Record calls automatically" turned off, or the app added to "Never record calls in", while it is not yet known to
  /// be a call: its recording goes at once; during a call, the latter stops and saves it at once.
  @Test func theSettingsTakeEffectDuringTheCall() async throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    let now = Date()
    rec.update(Self.zoom(mic: true), now: now.addingTimeInterval(-5))
    sound.push(5)
    rec.automatic = false
    #expect(rec.phase == .idle && shelf.all().isEmpty, "off: nothing is kept")
    rec.tick(now: now.addingTimeInterval(6))
    #expect(rec.phase == .offered(app: "Zoom"), "only offered")
    let (other, s2, _, shelf2) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf2.root) }
    other.update(Self.zoom(mic: true), now: now.addingTimeInterval(-20))
    other.never = ["Zoom"]
    #expect(other.phase == .idle && shelf2.all().isEmpty)
    other.never = []
    s2.push(12)
    other.tick(now: now.addingTimeInterval(12))
    #expect(other.recording)
    other.never = ["Zoom"]
    #expect(!other.recording, "stopped at once")
    await other.settle()
    #expect(shelf2.all().map(\.state) == [.ready], "and saved, as Stop does")
  }

  /// Call A's parts can't be joined while call B has the banner: A's failure is said after B, and A saved later does not
  /// answer for B.
  @Test func anEarlierCallsFailureIsSaidAfterTheNextCall() async throws {
    let (rec, sound, _, shelf) = try Self.rig()
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.savedFor = 0.2
    rec.update(Self.zoom(mic: true), now: at(0))
    sound.push(11)
    rec.tick(now: at(10))
    // Its folder goes from under it: nothing can be joined.
    let a = try #require(shelf.all().first)
    rec.update([], now: at(11))
    try FileManager.default.removeItem(at: shelf.folder(a.id))
    rec.tick(now: at(16))
    #expect(rec.phase == .saving(app: "Zoom"))
    let slack = [CallApps.Process(id: 8, bundleID: "com.tinyspeck.slackmacgap", playing: true, pid: 80, recording: true)]
    rec.update(slack, now: at(17))
    sound.push(11)
    rec.tick(now: at(28))
    #expect(rec.phase == .recording(app: "Slack", since: at(17)))
    await rec.settle()
    #expect(rec.recording, "B keeps the banner")
    rec.update([], now: at(29))
    rec.tick(now: at(34))
    await rec.settle()
    #expect(rec.phase == .saved(app: "Slack"))
    for _ in 0..<40 where rec.phase != .unsaved(app: "Zoom") { try await Task.sleep(for: .milliseconds(50)) }
    #expect(rec.phase == .unsaved(app: "Zoom"))
  }

  /// Signed out with automatic recording off: no Record that does nothing; it is offered once signed in, and goes at
  /// sign-out.
  @Test func recordIsOfferedOnlyToSomeoneSignedIn() throws {
    final class SignedIn { var server: String? }
    let signedIn = SignedIn()
    let (rec, _, _, shelf) = try Self.rig(automatic: false, server: { signedIn.server })
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    let now = Date()
    rec.update(Self.zoom(mic: true), now: now.addingTimeInterval(-20))
    rec.tick(now: now)
    #expect(rec.phase == .idle)
    signedIn.server = "https://a"
    rec.identified()
    rec.tick(now: now.addingTimeInterval(11))
    #expect(rec.phase == .offered(app: "Zoom"))
    signedIn.server = nil
    rec.signedOut()
    #expect(rec.phase == .idle)
  }

  /// Paired again with the same account mid-call: the recording goes on; with another user, or another server, it stops
  /// and is saved. A new session that does not say who it is: decided once the server has said.
  @Test func pairingAgainWithTheSameAccountKeepsRecording() async throws {
    func session(_ server: String, _ user: Int64?) -> Session { Session(server: server, token: UUID().uuidString, ownerName: "", botName: "", userId: user) }
    final class SignedIn { var server: String? = "https://a/1" }
    func call(_ signedIn: SignedIn) throws -> (CallRecording, RecordingShelf) {
      let (rec, sound, _, shelf) = try Self.rig(server: { signedIn.server })
      rec.update(Self.zoom(mic: true), now: at(0))
      sound.push(11)
      rec.tick(now: at(10))
      #expect(rec.recording)
      return (rec, shelf)
    }
    let who = SignedIn()
    let (rec, shelf) = try call(who)
    defer { try? FileManager.default.removeItem(at: shelf.root) }
    rec.paired(session("https://a", 1), with: session("https://a/", 1))
    #expect(rec.recording)
    rec.paired(session("https://a", 1), with: session("https://a", nil))
    rec.identified()
    #expect(rec.recording, "the same account, once known")
    who.server = "https://a/2"
    rec.identified()
    #expect(!rec.recording, "another one")
    for other in [session("https://a", 2), session("https://b", 1), session("https://b", nil)] {
      let (rec, shelf) = try call(SignedIn())
      defer { try? FileManager.default.removeItem(at: shelf.root) }
      rec.paired(session("https://a", 1), with: other)
      #expect(!rec.recording)
      await rec.settle()
      #expect(shelf.all().map(\.state) == [.ready], "kept for the account it was recorded under")
    }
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

/// MacCallSound with a fake microphone and tap: what it starts, what it starts again, and what it leaves alone.
@MainActor @Suite struct MacCallSoundTests {
  final class Mic: MicSource {
    var fails = false, stalled = false, running = false
    func start(_ sink: @escaping SoundSink) throws { if fails { throw LiveAudioError.noMicrophone }; running = true }
    func stop() { running = false }
  }
  final class Tap: TapSource {
    var tapped: CallApps.Pick?
    var hearing = CallApps.Hearing(stalled: false, quietFor: 0)
    func start(_ pick: CallApps.Pick, sink: @escaping SoundSink) throws { tapped = pick }
    func stop() { tapped = nil }
  }
  @MainActor final class Rig {
    var mics: [Mic] = [], taps: [Tap] = []
    var micFails = false, micAllowed = true, allowed: Bool? = true
    var processes = [CallApps.Process(id: 7, bundleID: "com.tinyspeck.slackmacgap", playing: true, recording: true),
                     CallApps.Process(id: 8, bundleID: "com.google.Chrome.helper", playing: true),
                     CallApps.Process(id: 9, bundleID: "com.spotify.client", playing: true)]
    func sound(asked: Bool = false) throws -> MacCallSound {
      let defaults = try #require(UserDefaults(suiteName: "callsound-\(UUID().uuidString)"))
      defaults.set(asked, forKey: MacCallSound.askedKey)
      let s = MacCallSound(devices: CallDevices(
        mic: { let m = Mic(); m.fails = self.micFails; self.mics.append(m); return m },
        tap: { let t = Tap(); self.taps.append(t); return t },
        processes: { self.processes }, micAllowed: { self.micAllowed }, askForMic: { self.micAllowed },
        systemAudioAllowed: { self.allowed }, defaults: defaults, every: nil))
      s.start(app: "Slack") { _, _ in }
      return s
    }
  }

  /// The microphone fails as the call starts, then works; later it stops giving sound without a word.
  @Test func theMicrophoneIsTriedAgain() throws {
    let r = Rig()
    r.micFails = true
    let s = try r.sound()
    #expect(s.micMissing)
    s.look()
    #expect(s.micMissing && r.mics.count == 2)
    r.micFails = false
    s.look()
    #expect(!s.micMissing && r.mics.last?.running == true)
    s.look()
    #expect(r.mics.count == 3, "left alone while it gives sound")
    r.mics[2].stalled = true
    r.micFails = true
    s.look()
    #expect(s.micMissing, "said while it is gone")
    #expect(r.mics[2].running == false)
    r.micFails = false
    s.look()
    #expect(!s.micMissing && r.mics.count == 5)
    r.micAllowed = false
    r.mics[4].stalled = true
    s.look()
    #expect(r.mics.count == 5, "not without the permission")
  }

  /// Until it is a call only the app itself is heard (a song or a video beside a voice message says nothing about it);
  /// then every call app that plays.
  @Test func onlyTheAppItselfIsHeardUntilItIsACall() throws {
    let r = Rig()
    let s = try r.sound()
    #expect(r.taps.last?.tapped == CallApps.Pick(ids: [7], name: "Slack"))
    r.taps[0].hearing = CallApps.Hearing(stalled: false, quietFor: 100)
    s.look()
    #expect(r.taps.count == 1, "silent for long: still not the whole output")
    r.processes.append(CallApps.Process(id: 10, bundleID: "com.tinyspeck.slackmacgap.helper", playing: true))
    s.look()
    #expect(r.taps.last?.tapped?.ids == [7, 10], "a helper of it that starts playing is added")
    r.taps[1].hearing = CallApps.Hearing(stalled: true, quietFor: 0)
    s.look()
    #expect(r.taps.count == 3 && r.taps.last?.tapped?.ids == [7, 10], "a stalled tap is made again")
    s.confirmed()
    s.look()
    #expect(r.taps.last?.tapped?.ids == [7, 8, 10])
  }

  /// Silence means something only while the app is tapped and macOS is known to allow it.
  @Test func silenceCountsOnlyWhenTheOthersCanBeHeard() throws {
    let r = Rig()
    let s = try r.sound()
    #expect(s.hearsOthers)
    for unsure in [false, nil] as [Bool?] {
      r.allowed = unsure
      s.look()
      #expect(!s.hearsOthers)
    }
    // Allowed again: the running tap still hears nothing until it is made anew.
    let early = Rig()
    early.allowed = false
    let e = try early.sound(asked: true)
    #expect(early.taps.count == 1 && !e.hearsOthers)
    early.allowed = true
    e.look()
    #expect(early.taps.count == 2 && e.hearsOthers)
    let never = Rig()
    never.allowed = false
    let n = try never.sound()
    #expect(never.taps.isEmpty && !n.hearsOthers, "nothing that would ask, before it is a call")
    n.confirmed()
    #expect(never.taps.count == 1, "asked now")
  }

  /// Stopping ends the ticker's sleep, which looks once more, and may come while the microphone's prompt is open:
  /// nothing starts again.
  @Test func nothingStartsAfterStop() async throws {
    let r = Rig()
    let s = try r.sound()
    s.stop()
    for _ in 0..<10 { s.look() }
    #expect(r.mics.count == 1 && r.taps.count == 1)
    let asked = Rig()
    asked.micAllowed = false
    let p = try asked.sound()
    asked.micAllowed = true
    p.confirmed()
    p.stop()
    try await Task.sleep(for: .milliseconds(200))
    #expect(asked.mics.isEmpty)
  }
}
