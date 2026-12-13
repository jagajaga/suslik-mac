import AVFoundation
import Observation
import Speech
import SwiftUI
import UIKit
import SuslikKit
import SuslikUI

// feature: live.room
// The iPhone's live meetings: in person only, as Android's room mode. iOS gives no app a phone or app call's sound, so
// the iPhone on the table listens to the room through its microphone; SuslikKit's recognizer writes it down on the
// phone, SuslikKit's LiveClient sends the words (never sound) to the gateway's /api/v1/live in mode "room", and the
// gateway makes the Meetings entry when he stops. The demo runs the same client against a scripted gateway
// (DemoLiveTransport) with a scripted meeting instead of the microphone.

/// The in-person meeting on this iPhone: microphone, on-device recognition, the session, the answers. One per app, so
/// a meeting goes on (and finishes saving) when its screen is closed.
@MainActor @Observable
final class PhoneLive {
  static let shared = PhoneLive()

  enum Phase: Equatable {
    case idle
    case preparing(String)
    case listening
    /// Stop was pressed: the rest of the words go and the gateway makes the meeting (`endingStep` says which).
    case ending
    /// saved (with its meeting), discarded (too few words), pending (the server had not said in `LiveEnd.patience`:
    /// it goes on saving), or failed.
    case ended(state: String, meeting: LiveMeetingRef?)
    case failed(String)
  }

  var phase: Phase = .idle
  /// "en" or "ru": the meeting's language, chosen before it starts.
  var language: String = Locale.preferredLanguages.first?.hasPrefix("ru") == true ? "ru" : "en"
  var lines: [LiveSegment] = []
  /// What the recognizer hears now, before it is final.
  var partial: String?
  var answers: [LiveAnswer] = []
  var question = ""
  var notice: String?
  /// The gateway is out of reach: the words are kept on this phone until it is back.
  var reconnecting = false
  var startedAt: Date?
  /// The time on screen (moves every second).
  var now = Date()
  /// The demo's meeting played faster (tests, captures): its clock runs this much faster too.
  private var speed = 1.0

  var listening: Bool { phase == .listening }
  /// What Stop is doing now, shown under "Finishing…" (nil otherwise).
  var endingStep: String?
  /// The transport of the last meeting (a pending end is handed to LiveRecovery on it).
  private var lastTransport: LiveTransport?
  var active: Bool { if case .preparing = phase { return true }; return phase == .listening || phase == .ending }
  /// Seconds of the meeting as the screen shows them.
  var elapsed: Double { startedAt.map { now.timeIntervalSince($0) * speed } ?? 0 }
  /// Seconds of the meeting now (the transcript's times).
  private var at: Double { startedAt.map { Date().timeIntervalSince($0) * speed } ?? 0 }

  private(set) var client: LiveClient?
  private var recognizer: LiveRecognizer?
  private var mic: RoomMicrophone?
  private var segmenter = LiveSegmenter()
  private var frameTask: Task<Void, Never>?
  private var ticker: Task<Void, Never>?
  private var script: Task<Void, Never>?
  private var outgoing: [LiveSegment] = []
  private var sender: Task<Void, Never>?
  private(set) var demo = false

  static let app = "iPhone (in person)"

  // MARK: - start / stop

  /// Starts listening: the demo plays its scripted meeting (`speed` > 1 plays it faster, for tests).
  func start(store: Store, speed: Double = 1) {
    guard !active else { return }
    // This iPhone's own meeting from now on: following another device's would show it twice (feature: live.companion).
    LiveFollower.shared.leave()
    reset()
    demo = store.backend is DemoBackend || store.session.server == "demo"
    self.speed = demo ? max(1, speed) : 1
    phase = .preparing(String(localized: "Getting ready…"))
    Task { await begin(server: store.session.server, token: store.session.token, speed: speed) }
  }

  func reset() {
    lines = []; partial = nil; answers = []; question = ""; notice = nil; reconnecting = false; startedAt = nil
    segmenter = LiveSegmenter(); outgoing = []; sender = nil; endingStep = nil
    if !active { phase = .idle }
  }

  private func begin(server: String, token: String, speed: Double) async {
    do {
      let transport: LiveTransport
      if demo {
        transport = DemoLiveTransport()
      } else {
        guard await AVAudioApplication.requestRecordPermission() else {
          throw LiveClientError(status: 0, message: String(localized: "Suslik can't use the microphone. Allow it in Settings ▸ Suslik."))
        }
        _ = await Self.speechPermission()
        let locale = Locale(identifier: Self.locales[language] ?? "en-US")
        phase = .preparing(String(localized: "Getting the speech model ready…"))
        try await LiveRecognizer.prepare(locale) { _ in }
        phase = .preparing(String(localized: "Connecting…"))
        transport = GatewayLiveTransport(server: server, token: token)
        lastTransport = transport
        // A meeting from an earlier run goes first: this start would end it on the gateway if it were still open.
        await LiveRecovery.shared.run(transport: transport, mayStartSession: Self.noneLive)
        await LiveRecovery.shared.settle(timeout: 10)
      }
      let client = LiveClient(transport: transport, journalDir: demo ? nil : LiveJournal.directory)
      self.client = client
      _ = try await client.start(lang: language, app: Self.app, event: nil, mode: "room")
      // Cancelled while getting ready.
      guard case .preparing = phase else { await teardown(); return }
      frameTask = Task { [weak self] in for await f in client.frames { self?.handle(f) } }
      let start = Date()
      startedAt = start
      now = start
      if demo {
        script = Task { [weak self] in await self?.play(speed: speed) }
      } else {
        try await listen(start)
      }
      phase = .listening
      UIApplication.shared.isIdleTimerDisabled = true
      ticker = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          self?.tick()
        }
      }
    } catch {
      await teardown()
      phase = .failed(Self.message(error))
    }
  }

  /// The microphone into the recognizer: the sound stays in memory and goes nowhere else.
  private func listen(_ start: Date) async throws {
    let locale = Self.locales[language] ?? "en-US"
    let r = LiveRecognizer(channel: .mic, locale: Locale(identifier: locale), callStart: start)
    try await r.start { [weak self] result in
      Task { @MainActor in self?.heard(result) }
    }
    recognizer = r
    let m = RoomMicrophone()
    try m.start { buffer in r.feed(buffer) }
    mic = m
  }

  /// The demo's meeting, line by line as the recognizer would give it: heard first, final a moment later.
  private func play(speed: Double) async {
    for (at, text) in DemoLive.script {
      let wait = (at - self.at) / speed
      if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
      guard active, !Task.isCancelled else { return }
      let words = text.split(separator: " ")
      let half = words.prefix(max(1, words.count / 2)).joined(separator: " ")
      heard(LiveRecognizer.Result(text: half, start: at, end: at + 0.5, isFinal: false, confidence: nil))
      try? await Task.sleep(for: .seconds(0.6 / speed))
      if Task.isCancelled { return }
      heard(LiveRecognizer.Result(text: text, start: at, end: at + 1, isFinal: true, confidence: 0.9))
    }
  }

  // feature: live.meeting
  /// Stops listening: the last words go, then the gateway makes the meeting (or says there were too few words).
  func stop() {
    guard listening else {
      if case .preparing = phase { Task { await teardown(); phase = .idle } }
      return
    }
    phase = .ending
    endingStep = String(localized: "Sending the rest of the transcript…")
    UIApplication.shared.isIdleTimerDisabled = false
    Task {
      script?.cancel(); script = nil
      mic?.stop(); mic = nil
      await recognizer?.finish()
      // The recognizer's last words arrive on the main actor: let them land, then send what is waiting.
      try? await Task.sleep(for: .milliseconds(300))
      partial = nil
      for s in segmenter.flush(now: .infinity, force: true) { emit(s) }
      while let t = sender { await t.value }
      endingStep = String(localized: "Saving the meeting on the server…")
      let next: Phase
      switch await LiveEnd.first(LiveEnd.patience, { [client] in try await client?.end(discard: false) }) {
      case .done(let s): next = .ended(state: s?.state ?? "failed", meeting: s?.meeting)
      case .failed(let error): next = .failed(Self.message(error))
      // The server has not said yet: the screen says so instead of "Finishing…" for ever. The server saves what it has;
      // the rest stays in the journal on this iPhone and LiveRecovery hands it over.
      case .late: next = .ended(state: "pending", meeting: nil)
      }
      let transport = demo ? nil : lastTransport
      // Torn down before the end shows: its questions still waiting say the meeting ended before their answer.
      await teardown()
      endingStep = nil
      phase = next
      if case .ended("pending", _) = next, let transport {
        await LiveRecovery.shared.run(transport: transport, mayStartSession: Self.noneLive)
      }
    }
  }

  private func teardown() async {
    UIApplication.shared.isIdleTimerDisabled = false
    ticker?.cancel(); ticker = nil
    script?.cancel(); script = nil
    mic?.stop(); mic = nil
    await recognizer?.cancel(); recognizer = nil
    frameTask?.cancel(); frameTask = nil
    await client?.close()
    client = nil
    // A question still waiting can no longer be answered: its card says so, never "Thinking…" for ever.
    for a in answers where a.waiting { fail(a.id, LiveEnd.unanswered) }
  }

  // feature: live.control
  /// Start Live from the system (Shortcuts, Siri, Spotlight, the Action Button, Control Center's Shortcut control):
  /// Meetings opens its Live screen, which starts listening.
  var startRequested = false

  func requestStart() {
    guard !active else { return }
    startRequested = true
    PhonePush.shared.model?.tabRequest = .meetings
  }

  // MARK: - transcript

  func heard(_ r: LiveRecognizer.Result) {
    guard startedAt != nil, active else { return }
    guard r.isFinal else { partial = r.text; return }
    partial = nil
    guard !r.text.isEmpty else { return }
    let piece = TranscriptPiece(speaker: .room, text: r.text, start: r.start, end: r.end, lang: language)
    for s in segmenter.add(piece) { emit(s) }
  }

  private func emit(_ s: LiveSegment) {
    lines.append(s)
    if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
    outgoing.append(s)
    if sender == nil { sender = Task { await drain() } }
  }

  /// Sends the segments in order (the client keeps each until the gateway has it).
  private func drain() async {
    while !outgoing.isEmpty {
      let s = outgoing.removeFirst()
      await client?.send(s)
    }
    sender = nil
  }

  private func tick() {
    now = Date()
    if let client { Task { let up = await client.connected; if self.reconnecting == up { self.reconnecting = !up } } }
    expireAnswers()
    guard listening else { return }
    for s in segmenter.flush(now: at) { emit(s) }
  }

  /// How many words are written down so far (the gateway makes no meeting from fewer than 20).
  var words: Int { lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }

  // MARK: - questions

  func ask() {
    let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard listening, !q.isEmpty, client != nil else { return }
    question = ""
    send(LiveAnswer(id: Self.askId(), question: q, askedAt: at))
  }

  // feature: live.quick
  @discardableResult
  func quick(_ a: LiveQuickAction) -> Task<Void, Never>? {
    guard listening, client != nil else { return nil }
    return send(LiveAnswer(id: Self.askId(), question: a.roomQuestion, askedAt: at, action: a))
  }

  /// A card's Try Again: the same question once more, in a new card in its place.
  @discardableResult
  func retry(_ id: String) -> Task<Void, Never>? {
    guard listening, client != nil, let i = answers.firstIndex(where: { $0.id == id }), !answers[i].waiting else { return nil }
    let old = answers.remove(at: i)
    return send(LiveAnswer(id: Self.askId(), question: old.question, askedAt: at, action: old.action))
  }

  /// The card goes up at once ("Thinking…"), then the question goes out: every question ends in an answer or in an
  /// error with Try Again, never nothing (2026-12-04, the Mac's panel: a card made only once the send returned never
  /// showed when the send did not, and one whose answer went to a lost socket waited for ever).
  @discardableResult
  private func send(_ card: LiveAnswer) -> Task<Void, Never>? {
    guard let client else { return nil }
    answers.insert(card, at: 0)
    answerAdded += 1
    answerChangedAt = Date()
    let (id, q, action) = (card.id, card.question, card.action)
    return Task {
      do {
        if let action { try await client.ask(action, label: q, id: id) } else { try await client.ask(q, voice: false, id: id) }
      } catch {
        fail(id, Self.message(error))
      }
    }
  }

  /// The card's id, also the gateway's for its answer frames: unique across meetings and clients.
  static func askId() -> String { "q-" + UUID().uuidString.prefix(13).lowercased() }

  /// Bumped when a card is added: the screen scrolls it into view.
  var answerAdded = 0
  /// When a card last appeared or changed: the transcript does not pull the list down to its newest line for a while
  /// after (it would carry the answer out of view as it arrives).
  var answerChangedAt = Date.distantPast

  /// How long a card waits for a word from the gateway (its "thinking" comes at once; a bot turn ends in 90 s and may
  /// queue behind the one before it).
  static var answerTimeout: Double = 200

  private func fail(_ id: String, _ message: String) {
    guard let i = answers.firstIndex(where: { $0.id == id }), answers[i].waiting else { return }
    answers[i].state = "error"
    answers[i].error = message
    answerChangedAt = Date()
  }

  /// Every second: a card that has heard nothing for `answerTimeout` gives up, with Try Again.
  func expireAnswers(now: Date = Date()) {
    for a in answers where a.waiting && now.timeIntervalSince(a.heardAt) > Self.answerTimeout {
      fail(a.id, String(localized: "No answer came from the server."))
    }
  }

  func handle(_ f: LiveInFrame) {
    switch f {
    case .answer(let id, let state, let text, let quotes, let error):
      // Every card is up before its question goes out: no card, a question tried again since.
      guard let i = answers.firstIndex(where: { $0.id == id }) else { return }
      // A finished card stays as it is (an answer that comes after its time-out still shows).
      guard answers[i].waiting || state == "done" else { return }
      answers[i].state = state
      answers[i].heardAt = Date()
      if let text { answers[i].text = text }
      if state == "done" { answers[i].quotes = quotes; answers[i].error = nil; answerChangedAt = Date() }
      if state == "error" { answers[i].error = error ?? String(localized: "No answer"); answerChangedAt = Date() }
    case .error(let id, let of, _, let message, _):
      if of == "live.ask" {
        // The card is up before its question goes out: an error with its id is that card's.
        if let id { fail(id, message) }
      } else if of != "live.segment" {
        notice = message
      }
    default: break
    }
  }

  // MARK: - helpers

  static let locales = ["en": "en-US", "ru": "ru-RU"]

  nonisolated static let noneLive: @Sendable () async -> Bool = { await MainActor.run { !PhoneLive.shared.active } }

  /// SpeechAnalyzer runs on the device; the permission prompt says what it is for.
  nonisolated static func speechPermission() async -> Bool {
    await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
  }

  static func message(_ e: Error) -> String {
    if let c = e as? LiveClientError {
      switch c.status {
      case 403: return String(localized: "Only the owner's account can use the live assistant.")
      default: return c.message
      }
    }
    if let u = e as? URLError, u.code == .badServerResponse { return String(localized: "Your server has no live assistant yet.") }
    return PlainReason.of(e)
  }

  /// "12:34" (or "1:02:05") from seconds.
  static func clock(_ s: Double) -> String {
    let t = max(0, Int(s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
  }
}

/// The iPhone's microphone for a meeting in the room: an audio session for recording and the input's sound, in memory,
/// handed to the recognizer (the only sink). A phone call or Siri interrupts it; it goes on when they end.
final class RoomMicrophone: @unchecked Sendable {
  private let engine = AVAudioEngine()
  private var sink: (@Sendable (AVAudioPCMBuffer) -> Void)?
  private var observers: [NSObjectProtocol] = []
  private var running = false

  func start(_ sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void) throws {
    self.sink = sink
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement, options: [])
    try session.setActive(true)
    try startEngine()
    running = true
    let nc = NotificationCenter.default
    observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] n in
      guard let self, self.running,
            let raw = n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt, AVAudioSession.InterruptionType(rawValue: raw) == .ended else { return }
      try? AVAudioSession.sharedInstance().setActive(true)
      self.restart()
    })
    observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
      guard let self, self.running else { return }
      self.restart()
    })
  }

  private func restart() {
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    try? startEngine()
  }

  private func startEngine() throws {
    guard let sink else { return }
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0 else {
      throw LiveClientError(status: 0, message: String(localized: "No microphone is available."))
    }
    input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, _ in sink(buffer) }
    engine.prepare()
    try engine.start()
  }

  func stop() {
    running = false
    for o in observers { NotificationCenter.default.removeObserver(o) }
    observers = []
    engine.inputNode.removeTap(onBus: 0)
    engine.stop()
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }
}

extension LiveQuickAction {
  /// The card's question as the gateway gets it (the Mac's panel says the same).
  var roomQuestion: String {
    switch self {
    case .questions: String(localized: "Suggest questions")
    case .catchup: String(localized: "Catch up (last 1 min)")
    case .summary: String(localized: "Summarize so far")
    case .actions: String(localized: "Action items")
    }
  }

  var roomTitle: String {
    switch self {
    case .questions: String(localized: "Suggest questions")
    case .catchup: String(localized: "Catch up")
    case .summary: String(localized: "Summarize so far")
    case .actions: String(localized: "Action items")
    }
  }
}

// MARK: - the screen

/// The words every live screen says (the same as Android's and the Mac's).
enum RoomText {
  static let consent = String(localized: "Tell the others that you are transcribing this meeting. Only the words are kept: no sound is recorded or sent.")
  static let mayNotBeSaved = String(localized: "If very few words are written down, they may not be saved.")
  static let how = String(localized: "Put your iPhone on the table. Suslik writes down what's said, on this iPhone; only the words go to your server. Everyone is in one transcript. For phone or app calls, use Live on your Mac.")
}

// iOS only: the iPhone listens to meetings in the room (the Mac's live panel floats over calls and is AppKit's, Android's
// is its own screen); opened from Meetings.
struct LiveRoomScreen: View {
  /// How long after an answer appears or changes the list stays put instead of following the transcript (seconds).
  static let answerHold: Double = 45
  @Bindable var live: PhoneLive
  let store: Store
  /// Opens a saved meeting in Meetings.
  var openMeeting: (String) -> Void = { _ in }
  @Environment(\.dismiss) private var dismiss
  @FocusState private var asking: Bool
  /// A call or meeting on another device, followed while this iPhone listens to nothing (feature: live.companion).
  @State private var follower = LiveFollower.shared

  var body: some View {
    NavigationStack {
      content
        .navigationTitle(title)
        // While the meeting finishes, what Stop is doing now: never a bare "Finishing…".
        .navigationSubtitle(live.phase == .ending ? live.endingStep ?? "" : "")
        .navigationBarTitleDisplayMode(.inline)
        // An opaque bar: in a sheet the scroll edge alone left the lines under the title legible through the glass.
        .toolbarBackground(Color(.systemGroupedBackground), for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            if !live.listening {
              Button(live.phase == .ending ? "Hide" : "Close") { dismiss() }
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            if live.listening {
              Button(role: .destructive) { live.stop() } label: { Label("Stop", systemImage: "stop.fill") }
                .buttonStyle(.borderedProminent).tint(.red)
                .accessibilityIdentifier("live.stop")
            }
          }
        }
    }
    .interactiveDismissDisabled(live.listening)
    // feature: live.companion
    // While the screen is up and this iPhone listens to nothing, it follows the owner's other devices (his Mac's call).
    .onAppear { follow() }
    .onDisappear { follower.leave() }
    .onChange(of: live.active) { _, on in if on { follower.leave() } }
    // feature: live.control
    .onChange(of: live.startRequested, initial: true) { _, asked in
      guard asked else { return }
      live.startRequested = false
      live.start(store: store)
    }
  }

  private var following: Bool { live.phase == .idle && follower.state.showing }

  private func follow() {
    guard !live.active else { return }
    let transport: LiveTransport
    if store.backend is DemoBackend || store.session.server == "demo" {
      transport = DemoLiveTransport()
    } else {
      transport = GatewayLiveTransport(server: store.session.server, token: store.session.token)
    }
    follower.follow(transport: transport)
  }

  private var title: String {
    switch live.phase {
    case .listening: String(localized: "Listening · \(PhoneLive.clock(live.elapsed))")
    case .ending: String(localized: "Finishing…")
    case .ended(let s, _): Self.endedTitle(s)
    default: following ? String(localized: "Live on Another Device") : String(localized: "Meeting in the Room")
    }
  }

  /// A finished meeting's word, as the Mac's panel says it.
  static func endedTitle(_ state: String) -> String {
    switch state {
    case "saved": String(localized: "Saved")
    case "discarded": String(localized: "Not kept")
    case "pending": String(localized: "Still saving")
    default: String(localized: "Not saved")
    }
  }

  @ViewBuilder private var content: some View {
    switch live.phase {
    case .idle:
      if following {
        LiveFollowView(follower: follower) { meeting in openMeeting(meeting.id); dismiss() }
      } else {
        idle
      }
    case .preparing(let what): preparing(what)
    // A meeting's questions stay with their answers under its end, whatever the end (nothing to show when none was asked).
    case .failed(let message): if live.answers.isEmpty { failed(message) } else { finished(state: "failed", meeting: nil, reason: message) }
    // Listening and finishing share their list: the answers and where it was scrolled stay as they were at Stop.
    case .listening, .ending: listening
    case .ended(let state, let meeting): if live.answers.isEmpty { ended(state, meeting) } else { finished(state: state, meeting: meeting, reason: nil) }
    }
  }

  private var idle: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 10) {
          Image(systemName: "person.3.sequence.fill").font(.title).foregroundStyle(.tint)
          Text("Listen to a meeting in the room").font(.title3.weight(.semibold))
          Text(RoomText.how).font(.callout).foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
      }
      Section {
        Picker("Language", selection: $live.language) {
          Text(verbatim: "English").tag("en")
          Text(verbatim: "Русский").tag("ru")
        }
      } footer: {
        Text("The language people speak in the meeting.")
      }
    }
    // The consent and the warning sit with Start, so they are read before it on every iPhone. A bar of the scroll
    // edge (hard: what scrolls under it is hidden, as on Meetings), so no card shows half under it.
    .scrollEdgeEffectStyle(.hard, for: .all)
    .safeAreaBar(edge: .bottom) {
      VStack(alignment: .leading, spacing: 10) {
        Group {
          Label(RoomText.consent, systemImage: "hand.raised")
          Label(RoomText.mayNotBeSaved, systemImage: "info.circle")
        }
        .font(.footnote).foregroundStyle(.secondary)
        Button { live.start(store: store) } label: {
          Label("Start Listening", systemImage: "waveform").frame(maxWidth: .infinity).padding(.vertical, 6)
        }
        .buttonStyle(.borderedProminent)
        .padding(.top, 2)
        .accessibilityIdentifier("live.start")
      }
      .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 8)
    }
  }

  private func preparing(_ what: String) -> some View {
    VStack(spacing: 12) {
      ProgressView()
      Text(what).foregroundStyle(.secondary)
      Button("Cancel") { live.stop() }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func failed(_ message: String) -> some View {
    ContentUnavailableView {
      Label("Not listening", systemImage: "exclamationmark.triangle")
    } description: {
      Text(message)
    } actions: {
      Button("Try Again") { live.start(store: store) }.buttonStyle(.borderedProminent)
      if message.contains("Settings") {
        Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) } }
      }
    }
  }

  private var listening: some View {
    ScrollViewReader { proxy in
      List {
        Section {
          RoomNotes(live: live)
          RoomQuickGrid(live: live)
        }
        if !live.answers.isEmpty {
          Section("Answers") {
            // Try Again only while the meeting goes on: after Stop there is nothing left to ask.
            ForEach(live.answers) { a in answerCard(a, retry: live.listening ? { live.retry(a.id) } : nil) }
          }
        }
        Section {
          if live.lines.isEmpty && live.partial == nil {
            Text("Nothing said yet.").foregroundStyle(.tertiary)
          }
          ForEach(live.lines) { RoomTranscriptRow(t: $0.t0, text: $0.text, partial: false) }
          if let p = live.partial, !p.isEmpty { RoomTranscriptRow(t: nil, text: p, partial: true) }
        } header: {
          Text("Transcript · \(live.words) words")
        }
      }
      .listStyle(.insetGrouped)
      // What scrolls under the title and the ask field is hidden, not read through the glass.
      .scrollEdgeEffectStyle(.hard, for: .all)
      .onChange(of: live.lines.count) { _, _ in
        // Not while an answer has just come or changed: following the transcript would carry it out of view.
        guard !asking, Date().timeIntervalSince(live.answerChangedAt) > Self.answerHold, let last = live.lines.last else { return }
        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
      }
      // A new card is brought into view (it goes at the top of the answers, above the transcript).
      // Stop puts the keyboard away: the box takes no more questions.
      .onChange(of: live.listening) { _, on in if !on { asking = false } }
      .onChange(of: live.answerAdded) { _, _ in
        guard let first = live.answers.first?.id else { return }
        withAnimation { proxy.scrollTo(first, anchor: .top) }
      }
    }
    .safeAreaBar(edge: .bottom) { askBar }
  }

  /// An answer's row: SuslikUI's card (the Mac's), in the list's own rounded group.
  private func answerCard(_ a: LiveAnswer, retry: (() -> Void)?) -> some View {
    LiveAnswerCard(answer: a, boxed: false, retry: retry)
      .id(a.id)
      // The divider under every card starts at the card's own leading edge, where the transcript's start (List puts it
      // under the first text otherwise: after the error's icon on one card, after the spinner on the next).
      .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
  }

  // feature: live.ask
  private var askBar: some View {
    HStack(spacing: 8) {
      // Once Stop is pressed the meeting takes no more questions (the server is saving it): the box says so instead of
      // taking one that would go nowhere.
      TextField(live.listening ? "Ask about the meeting" : "No more questions", text: $live.question, axis: .vertical)
        .lineLimit(1...4)
        .focused($asking)
        .disabled(!live.listening)
        .submitLabel(.send)
        .onSubmit { live.ask() }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .accessibilityIdentifier("live.ask")
      Button { live.ask(); asking = false } label: {
        Image(systemName: "arrow.up.circle.fill").font(.system(size: 30))
      }
      .disabled(!live.listening || live.question.trimmingCharacters(in: .whitespaces).isEmpty)
      .accessibilityLabel("Ask")
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
  }

  /// A finished meeting without questions: its end alone, in the middle.
  private func ended(_ state: String, _ meeting: LiveMeetingRef?) -> some View {
    ContentUnavailableView {
      endedLabel(state)
    } description: {
      endedText(state, meeting, reason: nil, inList: false)
    } actions: {
      endedActions(state, meeting, inList: false)
    }
  }

  /// A finished meeting with questions: its end at the top, then every question with its answer under it (the newest
  /// first, in view as the screen opens), and the end's buttons at the bottom.
  private func finished(state: String, meeting: LiveMeetingRef?, reason: String?) -> some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 6) {
          endedLabel(state).font(.headline)
          endedText(state, meeting, reason: reason, inList: true).font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
      }
      Section("Answers") {
        ForEach(live.answers) { a in answerCard(a, retry: nil) }
      }
    }
    .listStyle(.insetGrouped)
    .scrollEdgeEffectStyle(.hard, for: .all)
    .safeAreaBar(edge: .bottom) {
      VStack(spacing: 8) { endedActions(state, meeting, inList: true) }
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
    }
  }

  private func endedLabel(_ state: String) -> some View {
    let (symbol, tint): (String, Color) = switch state {
    case "saved": ("checkmark.circle.fill", .green)
    case "pending": ("clock.fill", .orange)
    default: ("exclamationmark.circle.fill", .red)
    }
    return Label(state == "saved" ? String(localized: "Saved to Meetings") : Self.endedTitle(state), systemImage: symbol)
      .foregroundStyle(tint)
  }

  @ViewBuilder private func endedText(_ state: String, _ meeting: LiveMeetingRef?, reason: String?, inList: Bool) -> some View {
    if let reason {
      Text(reason)
    } else if state == "saved" {
      VStack(alignment: inList ? .leading : .center, spacing: 6) {
        Text(meeting?.title ?? String(localized: "Live meeting")).font(.headline).foregroundStyle(.primary)
        Text("The summary, decisions and action items are in Meetings.")
      }
    } else if state == "pending" {
      Text("The server is still making the meeting. It will be in Meetings when it's done, and Suslik keeps the transcript on this iPhone until the server has it.")
    } else if state == "discarded" {
      Text("No new meeting was made. \(RoomText.mayNotBeSaved)")
    } else {
      Text("The meeting could not be saved. Your server has the transcript and keeps trying to make the meeting.")
    }
  }

  @ViewBuilder private func endedActions(_ state: String, _ meeting: LiveMeetingRef?, inList: Bool) -> some View {
    if state == "saved", let meeting {
      // Under the list: as wide as Start Listening was.
      Button { openMeeting(meeting.id); dismiss() } label: {
        Text("Open the Meeting").frame(maxWidth: inList ? .infinity : nil).padding(.vertical, inList ? 4 : 0)
      }
        .buttonStyle(.borderedProminent)
        .accessibilityIdentifier("live.open")
    }
    Button("Done") { live.reset(); dismiss() }
  }
}

// iOS only: the live screen's reminders at the top (consent, the short-meeting warning, the server's notices).
private struct RoomNotes: View {
  @Bindable var live: PhoneLive
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(RoomText.consent, systemImage: "hand.raised")
      Label(RoomText.mayNotBeSaved, systemImage: "info.circle")
      if live.reconnecting { Label("Reconnecting… the words are kept on this iPhone.", systemImage: "wifi.exclamationmark").foregroundStyle(.orange) }
      if let n = live.notice { Label(n, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
      if live.demo { Label("Demo: a made-up meeting, no microphone.", systemImage: "play.circle") }
    }
    .font(.footnote).foregroundStyle(.secondary)
  }
}

// iOS only: the quick actions two by two (the Mac's tiles are AppKit-tinted in its floating panel).
private struct RoomQuickGrid: View {
  @Bindable var live: PhoneLive
  var body: some View {
    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
      GridRow { tile(.questions); tile(.catchup) }
      GridRow { tile(.summary); tile(.actions) }
    }
    .fixedSize(horizontal: false, vertical: true)
    .disabled(!live.listening)
  }

  private func tile(_ a: LiveQuickAction) -> some View {
    Button { live.quick(a) } label: {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: a.symbol).foregroundStyle(a.tint).frame(width: 18)
        Text(a.roomTitle).foregroundStyle(.primary).frame(maxWidth: .infinity, alignment: .leading)
      }
      .font(.subheadline)
      .padding(.horizontal, 10).padding(.vertical, 9)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
      .contentShape(RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("live.quick.\(a.rawValue)")
  }
}

// iOS only: a line of the room's transcript (one speaker: the room; the Mac's lines tell Me from Them).
private struct RoomTranscriptRow: View {
  let t: Double?
  let text: String
  let partial: Bool
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(t.map(PhoneLive.clock) ?? "").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 40, alignment: .leading)
      Text(text).foregroundStyle(partial ? .secondary : .primary)
    }
  }
}
