import AppKit
import Foundation
import Network
import Observation
import SuslikKit

// feature: meetings.call_record
/// Records calls by themselves (owner, 2026-12-17: "recording always, assistance: propose"). When a call app or a
/// browser holds the microphone and plays sound, both sides are recorded at once (a provisional recording); held for
/// `CallDetector.confirmAfter` it is a call, and a banner says "Recording" and "Zoom" with Stop and Start Live (Live never
/// starts by itself). Let go sooner (a voice message) and the recording is deleted then, never uploaded. After the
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
    set { withMutation(keyPath: \.automatic) { defaults.set(newValue, forKey: Self.autoKey) } }
  }
  var never: Set<String> {
    get { access(keyPath: \.never); return Set(defaults.stringArray(forKey: Self.neverKey) ?? []) }
    set {
      withMutation(keyPath: \.never) { defaults.set(newValue.sorted(), forKey: Self.neverKey) }
      detector.excluded = newValue
    }
  }

  /// Is it recording now (a confirmed call)? The live panel says so in its header and its pill.
  var recording: Bool { if case .recording = phase { return true }; return false }

  @ObservationIgnored private var detector: CallDetector
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored private let makeSound: () -> CallSound
  @ObservationIgnored private let server: @MainActor () -> String?
  @ObservationIgnored private let watcher: CallWatcher?
  @ObservationIgnored private var soundNow: CallSound?
  @ObservationIgnored private var pipe: RecorderPipe?
  @ObservationIgnored private var current: CallRecordingMeta?
  @ObservationIgnored private var deadline: Task<Void, Never>?
  @ObservationIgnored private var savedFade: Task<Void, Never>?
  @ObservationIgnored private var finishing: [Task<Void, Never>] = []
  /// Seconds of sound in each part (tests shorten it).
  @ObservationIgnored var partSeconds = CallSegments.seconds
  /// The queue sends by itself (tests run it by hand).
  @ObservationIgnored var sendsBySelf = true
  /// The banner, shown and hidden as the phase changes (nil in tests).
  @ObservationIgnored var banner: ((CallRecording) -> Void)?
  @ObservationIgnored private var started = false

  init(shelf: RecordingShelf, sound: @escaping () -> CallSound, server: @escaping @MainActor () -> String?,
       send: @escaping RecordingQueue.Send, defaults: UserDefaults, watcher: CallWatcher?) {
    self.shelf = shelf
    self.makeSound = sound
    self.server = server
    self.defaults = defaults
    self.watcher = watcher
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

  /// The app quits: the part being written is closed, so all of the call so far survives; the next launch joins and
  /// sends it (its meta still says recording).
  /// Signing out: a call being recorded stops and is saved. This account's recordings not sent yet stay on this Mac
  /// and go up when it signs in again (a sign-out to fix a token loses no call); none goes to another account's
  /// server, as the queue sends each only to its own. Settings lists them meanwhile, to look at or delete.
  func signedOut() {
    guard current != nil else { return }
    detector.decline()
    save(Date())
    schedule()
  }

  func appWillQuit() {
    pipe?.close()
    soundNow?.stop()
  }

  // MARK: - detection

  func update(_ processes: [CallApps.Process], now: Date = Date()) {
    handle(detector.update(CallDetector.activity(processes), now: now), now: now)
  }

  func tick(now: Date = Date()) { handle(detector.tick(now: now), now: now) }

  private func handle(_ events: [CallDetector.Event], now: Date) {
    for e in events {
      switch e {
      case .begin(let app): begin(app, now)
      case .confirm(let app): confirm(app)
      case .discard: discard()
      case .end(let app): end(app, now)
      }
    }
    schedule()
  }

  /// The detector's next deadline, on a timer (no polling: nothing runs while nothing waits).
  private func schedule() {
    deadline?.cancel()
    guard watcher != nil, let at = detector.nextDeadline else { deadline = nil; return }
    deadline = Task { [weak self] in
      try? await Task.sleep(for: .seconds(max(0.05, at.timeIntervalSinceNow + 0.05)))
      guard !Task.isCancelled else { return }
      self?.tick()
    }
  }

  private func begin(_ app: String, _ now: Date) {
    guard automatic, let server = server() else { return }
    // A call being saved, or one that could not be, keeps the banner: a voice message must not hide that.
    guard record(app: app, since: now, server: server, state: .provisional), !phase.saysAnOutcome else { return }
    phase = .provisional(app: app)
  }

  private func confirm(_ app: String) {
    if let made = current, made.state == .provisional {
      var m = made
      m.state = .recording
      guard (try? shelf.save(m)) != nil else {
        // Its folder is still the provisional one that was made: that is what goes.
        stopSound(); shelf.discard(made); current = nil
        show(.unsaved(app: app))
        return
      }
      current = m
      // A call: the permissions a voice message must not ask for are asked now.
      soundNow?.confirmed()
      show(.recording(app: m.app, since: m.start))
    } else if automatic {
      // Signed in only now, or the provisional recording could not start: from now on.
      guard let server = server() else { return }
      startConfirmed(app)
    } else {
      show(.offered(app: app))
    }
  }

  private func discard() {
    guard let m = current, m.state == .provisional else { return }
    stopSound()
    shelf.discard(m)
    current = nil
    if case .provisional = phase { phase = .idle }
  }

  private func end(_ app: String, _ now: Date) {
    if current != nil {
      save(now)
    } else if case .saving = phase {
      // Stopped earlier: its saving shows to the end.
    } else if case .saved = phase {
      // Stopped earlier: the "saved" line stays its few seconds.
    } else if case .unsaved = phase {
      // The problem stays until ×.
    } else {
      show(.idle)
    }
  }

  // MARK: - the banner's buttons

  /// Stop: this call's recording so far is kept and sent; nothing more of it is recorded.
  func stop() {
    guard case .recording = phase else { return }
    detector.decline()
    save(Date())
    schedule()
  }

  /// Record (automatic recording off): from now on.
  func recordNow() {
    guard case .offered(let app) = phase, server() != nil else { return }
    startConfirmed(app)
  }

  private func startConfirmed(_ app: String) {
    guard let server = server() else { return }
    if record(app: app, since: Date(), server: server, state: .recording), let m = current {
      soundNow?.confirmed()
      show(.recording(app: app, since: m.start))
    } else {
      show(.unsaved(app: app))
    }
  }

  /// The banner's problems, read each second while it shows.
  func refresh() {
    let failed = pipe?.writeFailed ?? false
    if failed != writeFailed { writeFailed = failed }
  }

  /// The banner's ×: hidden for this call; the recording goes on.
  func hideBanner() {
    bannerHidden = true
    banner?(self)
  }

  // MARK: - recording

  /// Starts recording into a new folder; false when its folder could not be made (nothing is recorded then).
  @discardableResult
  private func record(app: String, since: Date, server: String, state: CallRecordingMeta.State) -> Bool {
    guard current == nil, let made = try? shelf.create(app: app, start: since, server: server) else { return false }
    var m = made
    if state != .provisional {
      m.state = state
      guard (try? shelf.save(m)) != nil else { shelf.discard(made); return false }
    }
    current = m
    let pipe = RecorderPipe(folder: shelf.folder(m.id), seconds: partSeconds)
    self.pipe = pipe
    let sound = makeSound()
    soundNow = sound
    sound.start(app: app) { side, samples in pipe.add(side, samples) }
    writeFailed = false
    return true
  }

  private func stopSound() {
    soundNow?.stop()
    soundNow = nil
    pipe?.close()
    pipe = nil
  }

  /// The call is over (or Stop): the parts are joined in the background, then sent. The banner says "Saving", then
  /// "Saved" once the file is made, or that it could not be saved (it stays on this Mac; the next start tries again).
  private func save(_ end: Date) {
    guard let m = current else { return }
    stopSound()
    current = nil
    let shelf = shelf, queue = queue, kick = sendsBySelf
    if m.state == .provisional {
      shelf.discard(m)
      show(.idle)
      return
    }
    show(.saving(app: m.app))
    let t = Task.detached {
      let done = try? shelf.finish(m, end: end)
      await MainActor.run {
        if kick { queue.kick() }
        self.saved(m.app, ok: done?.state == .ready)
      }
    }
    finishing.append(t)
  }

  private func saved(_ app: String, ok: Bool) {
    guard case .saving(let showing) = phase, showing == app else { return }
    show(ok ? .saved(app: app) : .unsaved(app: app))
    guard ok else { return }
    savedFade?.cancel()
    savedFade = Task { [weak self] in
      try? await Task.sleep(for: .seconds(6))
      guard !Task.isCancelled, let self, case .saved = self.phase else { return }
      self.show(.idle)
    }
  }

  /// A phase as it would be, with that sound's hints (the banner's pictures: Screenshots.captureRecorder).
  func preview(_ p: Phase, sound: CallSound? = nil) {
    soundNow = sound
    phase = p
  }

  /// Waits for the recordings being joined (tests).
  func settle() async {
    let all = finishing
    finishing = []
    for t in all { await t.value }
  }

  private func show(_ p: Phase) {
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

  /// The server has said who is signed in: what waits for this account goes up.
  func identified() { if sendsBySelf { queue.kick() } }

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
