import AppKit
import CoreServices
import Foundation
import Network
import Observation
import SuslikKit

// feature: meetings.call_record
/// Records calls by themselves (owner, 2026-12-17: "recording always, assistance: propose"). When a call app or a
/// browser holds the microphone and plays sound, both sides are recorded at once (a provisional recording); held for
/// `CallDetector.confirmAfter` it is a call, and a banner says "Recording · Zoom" with Stop and Start Live (Live never
/// starts by itself). Let go sooner (a voice message) and the recording is deleted then, never uploaded. After the
/// call the parts are joined and the recording goes to Meetings as Upload Recording… sends a file; it leaves this Mac
/// only once the server holds it. Settings ▸ General ▸ Call recording turns it off, or off for some apps.
@MainActor @Observable
final class CallRecording {
  static let shared = CallRecording(shelf: .standard, sound: { MacCallSound() }, server: CallRecording.signedInServer,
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
    /// The call is over: its recording is saved and goes to Meetings (the banner says so for a moment).
    case saved(app: String)
  }

  private(set) var phase: Phase = .idle
  /// The banner was closed with ×: hidden until the next call (the recording goes on).
  var bannerHidden = false
  var micMissing: Bool { soundNow?.micMissing ?? false }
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
      _ = shelf.recover()
      watcher?.start { [weak self] in self?.update(CallAudioTap.processes()) }
      if watcher != nil { update(CallAudioTap.processes()) }
    }
    if sendsBySelf { queue.kick() }
  }

  /// The app quits: the part being written is closed, so all of the call so far survives; the next launch joins and
  /// sends it (its meta still says recording).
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
    record(app: app, since: now, server: server, state: .provisional)
    phase = .provisional(app: app)
  }

  private func confirm(_ app: String) {
    if var m = current, m.state == .provisional {
      m.state = .recording
      m.app = BrowserTab.callName(app) ?? app
      try? shelf.save(m)
      current = m
      show(.recording(app: m.app, since: m.start))
    } else if automatic {
      // Signed in only now: nothing provisional to keep.
      guard let server = server() else { return }
      record(app: app, since: Date(), server: server, state: .recording)
      show(.recording(app: app, since: current?.start ?? Date()))
    } else {
      show(.offered(app: BrowserTab.callName(app) ?? app))
    }
  }

  private func discard() {
    guard let m = current, m.state == .provisional else { return }
    stopSound()
    shelf.discard(m)
    current = nil
    phase = .idle
  }

  private func end(_ app: String, _ now: Date) {
    if current != nil {
      save(now)
    } else if case .saved = phase {
      // Stopped earlier: the "saved" line stays its few seconds.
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
    guard case .offered(let app) = phase, let server = server() else { return }
    record(app: app, since: Date(), server: server, state: .recording)
    show(.recording(app: app, since: current?.start ?? Date()))
  }

  /// The banner's ×: hidden for this call; the recording goes on.
  func hideBanner() {
    bannerHidden = true
    banner?(self)
  }

  // MARK: - recording

  private func record(app: String, since: Date, server: String, state: CallRecordingMeta.State) {
    guard current == nil, var m = try? shelf.create(app: app, start: since, server: server) else { return }
    if state != .provisional { m.state = state; try? shelf.save(m) }
    current = m
    let pipe = RecorderPipe(folder: shelf.folder(m.id), seconds: partSeconds)
    self.pipe = pipe
    let sound = makeSound()
    soundNow = sound
    sound.start(app: app) { side, samples in pipe.add(side, samples) }
  }

  private func stopSound() {
    soundNow?.stop()
    soundNow = nil
    pipe?.close()
    pipe = nil
  }

  /// The call is over (or Stop): the parts are joined in the background, then sent.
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
    show(.saved(app: m.app))
    let t = Task.detached {
      _ = try? shelf.finish(m, end: end)
      if kick { await MainActor.run { queue.kick() } }
    }
    finishing.append(t)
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
      network.pathUpdateHandler = { path in
        guard path.status == .satisfied else { return }
        DispatchQueue.main.async { MainActor.assumeIsolated { CallRecording.shared.queue.kick() } }
      }
      network.start(queue: DispatchQueue(label: "suslik.recorder.network"))
    }
    start()
  }

  @ObservationIgnored private let network = NWPathMonitor()

  /// The server of the account signed in (not the demo's).
  static func signedInServer() -> String? {
    guard let s = AppModel.shared?.store?.session.server, s != "demo", !s.isEmpty else { return nil }
    return s
  }

  /// Sends a recording as Upload Recording… does, to the signed-in server (the queue sends each only to its own).
  static let upload: RecordingQueue.Send = { file, meta in
    guard let backend = await MainActor.run(body: { AppModel.shared?.store?.backend }) else {
      throw UploadFailure(String(localized: "Not signed in."))
    }
    _ = try await RecordingUpload.send(file, to: backend, recordedAt: meta.start)
  }
}

/// The call service in a browser's front tab ("Google Meet" for Chrome), read only when the browser already lets
/// Suslik ask it: Suslik never asks for Automation itself.
enum BrowserTab {
  /// Browser names (CallApps) → the bundle id that answers AppleScript and the script for its front tab's address.
  static let scripts: [String: (bundle: String, script: String)] = [
    "Chrome": ("com.google.Chrome", "tell application id \"com.google.Chrome\" to get URL of active tab of front window"),
    "Edge": ("com.microsoft.edgemac", "tell application id \"com.microsoft.edgemac\" to get URL of active tab of front window"),
    "Brave": ("com.brave.Browser", "tell application id \"com.brave.Browser\" to get URL of active tab of front window"),
    "Arc": ("company.thebrowser.Browser", "tell application id \"company.thebrowser.Browser\" to get URL of active tab of front window"),
    "Safari": ("com.apple.Safari", "tell application id \"com.apple.Safari\" to get URL of front document"),
  ]

  @MainActor static func callName(_ app: String) -> String? {
    guard let s = scripts[app], allowed(s.bundle) else { return nil }
    var error: NSDictionary?
    guard let url = NSAppleScript(source: s.script)?.executeAndReturnError(&error).stringValue else { return nil }
    return BrowserMeetings.name([url])
  }

  /// Whether Automation of `bundle` is already allowed (never asks: askUserIfNeeded is false).
  static func allowed(_ bundle: String) -> Bool {
    guard NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first != nil else { return false }
    var target = AEAddressDesc()
    let made = bundle.withCString { AECreateDesc(typeApplicationBundleID, $0, strlen($0), &target) }
    guard made == noErr else { return false }
    defer { AEDisposeDesc(&target) }
    return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) == noErr
  }
}

extension Notification.Name {
  /// A call's recording is on the server (the Meetings list reloads).
  static let suslikCallRecordingUploaded = Notification.Name("suslik.callRecording.uploaded")
}
