import AppKit
import Foundation
import Network
import Observation
import SuslikKit

// feature: meetings.call_record
/// Records calls by themselves (owner, 2026-12-17: "recording always, assistance: propose"). When a call app or a
/// browser holds the microphone with its output open, both sides are recorded at once (a provisional recording); once the
/// others are heard it is a call (CallDetector has the rule), and a banner says "Recording" and "Zoom" with Stop and
/// Start Live (Live never starts by itself). A hold in which nobody is heard (a voice message) is no call: its
/// recording is deleted when the microphone goes, never uploaded. After the
/// call the parts are joined and the recording goes to Meetings as Upload Recording… sends a file; it leaves this Mac
/// only once the server holds it. Settings ▸ General ▸ Call recording turns it off, or off for some apps.
@MainActor @Observable
final class CallRecording {
  static let shared = CallRecording(shelf: .standard, sound: { MacCallSound() }, server: CallRecording.signedInAccount,
                                    send: CallRecording.upload, defaults: .standard, watcher: CallWatcher())

  enum Phase: Equatable {
    case idle
    /// Recording, not yet sure it is a call (no banner).
    case provisional(app: String)
    case recording(app: String, since: Date)
    /// A call, while "Record calls automatically" is off: the banner offers Record and Start Live.
    case offered(app: String)
    /// Stop was pressed, or Record was not: nothing more of this call.
    case declined(app: String)
    /// The call is over: its parts are being joined.
    case saving(app: String)
    /// Saved, and going to Meetings (the banner says so for a moment).
    case saved(app: String)
    /// It could not be recorded or saved (the folder can't be written, nothing readable): the banner says so until ×.
    case unsaved(app: String)

    var isRecording: Bool { if case .recording = self { true } else { false } }

    /// What happened to the last call, on the banner (a voice message must not take its place).
    var saysAnOutcome: Bool {
      switch self {
      case .saving, .saved, .unsaved: true
      default: false
      }
    }
  }

  private(set) var phase: Phase = .idle
  /// The banner was closed with ×: hidden until the next call (the recording goes on).
  var bannerHidden = false
  var micMissing: Bool { soundNow?.micMissing ?? false }
  /// A part could not be written (a full disk): read each second while the banner shows (`refresh`).
  private(set) var writeFailed = false
  var othersMissing: Bool { soundNow?.othersMissing ?? false }
  let queue: RecordingQueue
  let shelf: RecordingShelf

  static let autoKey = "recordCallsAutomatically"
  static let neverKey = "neverRecordCallsIn"
  var automatic: Bool {
    get { access(keyPath: \.automatic); return defaults.object(forKey: Self.autoKey) as? Bool ?? true }
    set {
      withMutation(keyPath: \.automatic) { defaults.set(newValue, forKey: Self.autoKey) }
      // Off while it is not yet known whether this is a call: what is recorded of it goes now (a confirmed call has its
      // own Stop). On: a call only offered so far is recorded from now on.
      if !newValue { for app in takes.keys.sorted() { drop(app) } } else { recordNow() }
      tick()
    }
  }
  var never: Set<String> {
    get { access(keyPath: \.never); return Set(defaults.stringArray(forKey: Self.neverKey) ?? []) }
    set {
      withMutation(keyPath: \.never) { defaults.set(newValue.sorted(), forKey: Self.neverKey) }
      handle(detector.exclude(newValue, now: Date()), now: Date())
    }
  }

  /// Is it recording now (a confirmed call)? The live panel says so in its header and its pill.
  var recording: Bool { if case .recording = phase { return true }; return false }

  @ObservationIgnored private var detector: CallDetector
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let makeSound: () -> CallSound
  @ObservationIgnored private let server: @MainActor () -> String?
  @ObservationIgnored private let watcher: CallWatcher?
  /// A recording being made: its folder, what it hears with and what writes it.
  private struct Take {
    var meta: CallRecordingMeta
    let sound: CallSound
    let pipe: RecorderPipe
    @MainActor func stop() { sound.stop(); pipe.close() }
  }
  /// The call being recorded (confirmed).
  @ObservationIgnored private var current: Take?
  /// The provisional recordings, one for each app that may be in a call.
  @ObservationIgnored private var takes: [String: Take] = [:]
  /// The pictures' sound (`preview`).
  @ObservationIgnored private var previewSound: CallSound?
  private var soundNow: CallSound? { current?.sound ?? previewSound }
  /// The recording whose parts are being joined while the banner says Saving.
  @ObservationIgnored private var saving: UUID?
  /// Apps whose call could not be saved, found out while the banner spoke of another call: said after it.
  @ObservationIgnored private var unsaid: [String] = []
  @ObservationIgnored private var deadline: Task<Void, Never>?
  @ObservationIgnored private var savedFade: Task<Void, Never>?
  @ObservationIgnored private var finishing: [Task<Void, Never>] = []
  /// Seconds of sound in each part (tests shorten it).
  @ObservationIgnored var partSeconds = CallSegments.seconds
  /// Seconds kept from before the others were heard (tests shorten it).
  @ObservationIgnored var leadIn = CallDetector.leadIn
  /// The detector's deadlines and the others' sound wake it by themselves (tests call `tick`).
  @ObservationIgnored var wakesBySelf: Bool
  /// The queue sends by itself (tests run it by hand).
  @ObservationIgnored var sendsBySelf = true
  /// The banner, shown and hidden as the phase changes (nil in tests).
  @ObservationIgnored var banner: ((CallRecording) -> Void)?
  @ObservationIgnored private var started = false
  /// Seconds the banner says "Call saved" (tests shorten it).
  @ObservationIgnored var savedFor: Double = 6

  init(shelf: RecordingShelf, sound: @escaping () -> CallSound, server: @escaping @MainActor () -> String?,
       send: @escaping RecordingQueue.Send, defaults: UserDefaults, watcher: CallWatcher?) {
    self.shelf = shelf
    self.makeSound = sound
    self.server = server
    self.defaults = defaults
    self.watcher = watcher
    wakesBySelf = watcher != nil
    detector = CallDetector(excluded: Set(defaults.stringArray(forKey: Self.neverKey) ?? []))
    queue = RecordingQueue(shelf: shelf, server: server, send: send)
  }

  // MARK: - lifecycle

  /// At launch and at each sign-in: what an earlier run left is finished and sent, and calls are watched for.
  func start() {
    if !started {
      started = true
      // What an earlier run left, read now (before a new call can add its own) and finished off the main thread: joining
      // a long call's parts takes a while.
      let leftovers = shelf.all(), shelf = shelf, queue = queue, kick = sendsBySelf
      if !leftovers.isEmpty {
        finishing.append(Task.detached {
          _ = shelf.recover(leftovers)
          if kick { await MainActor.run { queue.kick() } }
        })
      }
      watcher?.start { [weak self] in self?.update(CallAudioTap.processes()) }
      if watcher != nil { update(CallAudioTap.processes()) }
    }
    if sendsBySelf { queue.kick() }
  }

  /// Signing out: a call being recorded stops and is saved; a recording not yet known to be a call goes. This account's
  /// recordings not sent yet stay on this Mac and go up when it signs in again (a sign-out to fix a token loses no
  /// call); none goes to another account's server, as the queue sends each only to its own. Settings lists them
  /// meanwhile, to look at or delete.
  func signedOut() {
    for app in takes.keys.sorted() { drop(app) }
    if current != nil {
      detector.decline()
      save(Date())
      tick()
    } else if case .offered = phase {
      // Record needs an account: the offer comes back once there is one (`identified`).
      rest()
    }
    schedule()
  }

  /// This Mac was paired again while signed in: the same account goes on recording, another one's stops it. When the
  /// new session does not say who it is yet, `identified` decides.
  func paired(_ old: Session, with new: Session) {
    guard let was = old.userId, let now = new.userId else {
      if ToolAccount.address(old.server) != ToolAccount.address(new.server) { signedOut() }
      return
    }
    if was != now || ToolAccount.address(old.server) != ToolAccount.address(new.server) { signedOut() }
  }

  /// The app quits: the part being written is closed, so all of the call so far survives; the next launch joins and
  /// sends it (its meta still says recording).
  func appWillQuit() {
    for t in [current].compactMap({ $0 }) + takes.values { t.pipe.close(); t.sound.stop() }
  }

  // MARK: - detection

  func update(_ processes: [CallApps.Process], now: Date = Date()) {
    handle(detector.update(CallDetector.activity(processes), evidence: evidence(), now: now), now: now)
  }

  func tick(now: Date = Date()) {
    record(now)
    handle(detector.tick(evidence: evidence(), now: now), now: now)
  }

  /// What each provisional recording can tell about the others in it.
  private func evidence() -> [String: CallDetector.Evidence] {
    takes.mapValues { $0.sound.hearsOthers ? .listening(heard: $0.pipe.heard) : .deaf(heard: $0.pipe.heard) }
  }

  private func handle(_ events: [CallDetector.Event], now: Date) {
    for e in events {
      switch e {
      case .begin: record(now)
      case .confirm(let app): confirm(app)
      case .discard(let app): drop(app)
      case .end(let app): end(app, now)
      }
    }
    // The evidence decides what is waited for: a recording begun just now has some.
    if !events.isEmpty { handle(detector.tick(evidence: evidence(), now: now), now: now); return }
    schedule()
  }

  /// The detector's next deadline, on a timer (no polling: nothing runs while nothing waits).
  private func schedule() {
    deadline?.cancel()
    guard wakesBySelf, let at = detector.nextDeadline else { deadline = nil; return }
    deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0.05, at.timeIntervalSinceNow + 0.05)))
      guard !Task.isCancelled else { return }
      self?.tick()
    }
  }

  /// Every app that may be in a call has its provisional recording, once there is an account to record for.
  private func record(_ now: Date) {
    guard automatic, let server = server() else { return }
    for app in detector.candidates where takes[app] == nil {
      guard let t = take(app: app, since: now, server: server, state: .provisional) else { continue }
      takes[app] = t
      // A call being saved, or one that could not be, keeps the banner: a voice message must not hide that.
      if phase == .idle { phase = .provisional(app: app) }
    }
  }

  private func confirm(_ app: String) {
    if var t = takes.removeValue(forKey: app) {
      let made = t.meta
      t.pipe.settle()
      t.meta = shelf.keepLast(leadIn, of: made, partSeconds: partSeconds)
      t.meta.state = .recording
      guard (try? shelf.save(t.meta)) != nil else {
        // Its folder is still the provisional one that was made: that is what goes.
        t.stop(); shelf.discard(made)
        show(.unsaved(app: app))
        return
      }
      current = t
      writeFailed = false
      // A call: the permissions a voice message must not ask for are asked now.
      t.sound.confirmed()
      show(.recording(app: app, since: t.meta.start))
    } else if server() == nil {
      // Nobody to record for: once there is (`identified`), it is looked at afresh.
    } else if automatic {
      // The provisional recording could not start: now, or the banner says that it can't.
      startConfirmed(app)
    } else {
      show(.offered(app: app))
    }
  }

  /// Not a call, or not to be recorded: its provisional recording goes.
  private func drop(_ app: String) {
    guard let t = takes.removeValue(forKey: app) else { return }
    t.stop()
    shelf.discard(t.meta)
    if phase == .provisional(app: app) {
      if let other = takes.keys.min() { phase = .provisional(app: other) } else { phase = .idle }
    }
  }

  private func end(_ app: String, _ now: Date) {
    if current != nil {
      save(now)
    } else if phase.saysAnOutcome {
      // Stopped earlier: its saving, or what became of it, shows to the end.
    } else {
      rest()
    }
  }

  // MARK: - the banner's buttons

  /// Stop: this call's recording so far is kept and sent; nothing more of it is recorded.
  func stop() {
    guard case .recording = phase else { return }
    detector.decline()
    save(Date())
    tick()
  }

  /// Record (automatic recording off): from now on.
  func recordNow() {
    guard case .offered(let app) = phase, server() != nil else { return }
    startConfirmed(app)
  }

  private func startConfirmed(_ app: String) {
    guard let server = server() else { return }
    if let t = take(app: app, since: Date(), server: server, state: .recording) {
      current = t
      writeFailed = false
      t.sound.confirmed()
      show(.recording(app: app, since: t.meta.start))
    } else {
      show(.unsaved(app: app))
    }
  }

  /// The banner's problems, read each second while it shows.
  func refresh() {
    let failed = current?.pipe.writeFailed ?? false
    if failed != writeFailed { writeFailed = failed }
  }

  /// The banner's ×: hidden for this call; the recording goes on.
  func hideBanner() {
    // Read: the next failure, if another call's waits to be said.
    if case .unsaved = phase, !unsaid.isEmpty { rest(); return }
    bannerHidden = true
    banner?(self)
  }

  // MARK: - recording

  /// Starts recording into a new folder; nil when its folder could not be made (nothing is recorded then).
  private func take(app: String, since: Date, server: String, state: CallRecordingMeta.State) -> Take? {
    guard let made = try? shelf.create(app: app, start: since, server: server) else { return nil }
    var m = made
    if state != .provisional {
      m.state = state
      guard (try? shelf.save(m)) != nil else { shelf.discard(made); return nil }
    }
    // The others are heard: it may be a call now (a hop to the main actor, which reads how much).
    let pipe = RecorderPipe(folder: shelf.folder(m.id), seconds: partSeconds, onHeard: { [weak self] in
      DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.heard() } }
    })
    let sound = makeSound()
    sound.start(app: app) { side, samples in pipe.add(side, samples) }
    return Take(meta: m, sound: sound, pipe: pipe)
  }

  private func heard() { if wakesBySelf, !takes.isEmpty { tick() } }

  /// The call is over (or Stop): the parts are joined in the background, then sent. The banner says "Saving", then
  /// "Saved" once the file is made, or that it could not be saved (it stays on this Mac; the next start tries again).
  private func save(_ end: Date) {
    guard let t = current else { return }
    t.stop()
    current = nil
    let m = t.meta, shelf = shelf, queue = queue, kick = sendsBySelf
    saving = m.id
    show(.saving(app: m.app))
    let join = Task.detached {
      let done = try? shelf.finish(m, end: end)
      await MainActor.run {
        if kick { queue.kick() }
        self.saved(m, ok: done?.state == .ready)
      }
    }
    finishing.append(join)
  }

  private func saved(_ m: CallRecordingMeta, ok: Bool) {
    guard saving == m.id, case .saving = phase else {
      // The banner speaks of a newer call by now: a failure is said after it (that it was saved needs no word).
      if !ok {
        unsaid.append(m.app)
        if phase == .idle || (bannerHidden && phase.saysAnOutcome) { rest() }
      }
      return
    }
    saving = nil
    show(ok ? .saved(app: m.app) : .unsaved(app: m.app))
    guard ok else { return }
    savedFade?.cancel()
    savedFade = Task { [weak self] in
      try? await Task.sleep(for: .seconds(self?.savedFor ?? 6))
      guard !Task.isCancelled, let self, case .saved = self.phase else { return }
      self.rest()
    }
  }

  /// Nothing more to say of this call: what is still to be said of an earlier one, else nothing.
  private func rest() {
    show(unsaid.isEmpty ? .idle : .unsaved(app: unsaid.removeFirst()))
  }

  /// A phase as it would be, with that sound's hints (the banner's pictures: Screenshots.captureRecorder).
  func preview(_ p: Phase, sound: CallSound? = nil) {
    previewSound = sound
    phase = p
  }

  /// Waits for the recordings being joined (tests).
  func settle() async {
    let all = finishing
    finishing = []
    for t in all { await t.value }
  }

  private func show(_ p: Phase) {
    // A failure stays until ×: a new call takes the banner, then it is said again.
    if case .unsaved(let app) = phase, !bannerHidden {
      switch p {
      case .recording, .offered: unsaid.append(app)
      default: break
      }
    }
    if case .recording = p, !recording { bannerHidden = false }
    if case .offered = p { bannerHidden = false }
    // × hid the recording ("it keeps recording"), not what became of it: a failure is always said.
    if case .unsaved = p { bannerHidden = false }
    phase = p
    banner?(self)
  }

  // MARK: - the app's

  /// At each sign-in (not the demo): the banner, the uploads' reload of Meetings, the network coming back and quitting
  /// wired once; then `start`.
  func attach() {
    if banner == nil {
      banner = { RecorderBanner.shared.update($0) }
      queue.onUploaded = { _ in NotificationCenter.default.post(name: .suslikCallRecordingUploaded, object: nil) }
      NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
        MainActor.assumeIsolated { CallRecording.shared.appWillQuit() }
      }
      // Called on the monitor's queue: @Sendable, so it is not taken for the main actor's.
      network.pathUpdateHandler = { @Sendable path in
        guard path.status == .satisfied else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { CallRecording.shared.queue.kick() } }
      }
      network.start(queue: DispatchQueue(label: "suslik.recorder.network"))
    }
    start()
  }

  @ObservationIgnored private let network = NWPathMonitor()

  /// The account signed in (not the demo's), so a recording goes to the user it was recorded under, never to another
  /// user of that server. Nil until the server has said who this is (a moment after a first sign-in).
  static func signedInAccount() -> String? {
    account(AppModel.shared?.store?.session, learned: LocalTools.shared.bridge.account)
  }

  /// [session]'s account: kept with it since an earlier launch, else as this run [learned] it (a fresh sign-in's
  /// session does not say; the bridge asks the server, and forgets the answer at sign-out).
  static func account(_ session: Session?, learned: String?) -> String? {
    guard let s = session, s.server != "demo", !s.server.isEmpty else { return nil }
    return s.toolAccount ?? learned
  }

  /// The server has said who is signed in: what waits for this account goes up, a call recorded for another account
  /// (the Mac was paired again mid-call) stops, and a call that began while nobody was signed in is looked at now.
  func identified() {
    if let now = server() {
      if ([current].compactMap({ $0 }) + takes.values).contains(where: { $0.meta.server != now }) { signedOut() }
      if current == nil, phase == .idle, case .call = detector.state { detector.restart() }
      tick()
    }
    if sendsBySelf { queue.kick() }
  }

  /// Sends a recording as Upload Recording… does, to the signed-in server (the queue sends each only to its own).
  static let upload: RecordingQueue.Send = { file, meta in
    // Only to the server it was recorded under: the account may have changed while the queue waited.
    guard let backend = await MainActor.run(body: { () -> SectionsBackend? in
      guard signedInAccount() == meta.server else { return nil }
      return AppModel.shared?.store?.backend
    }) else {
      throw UploadFailure(String(localized: "Not signed in."))
    }
    _ = try await RecordingUpload.send(file, to: backend, recordedAt: meta.start, call: .init(app: meta.app))
  }
}

extension Notification.Name {
  /// A call's recording is on the server (the Meetings list reloads).
  static let suslikCallRecordingUploaded = Notification.Name("suslik.callRecording.uploaded")
}
