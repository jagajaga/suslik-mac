import AppKit
import AVFoundation
import Foundation
import Observation
import Speech
import SuslikKit
import SuslikUI

/// The live meeting assistant: capture, on-device transcription, the session with the gateway, the answers.
@MainActor @Observable
final class LiveController {
  static let shared = LiveController()

  enum Phase: Equatable {
    case idle
    /// Getting ready: permissions, the speech model, the session.
    case preparing(String)
    case listening
    /// Stop was pressed: the rest of the transcript goes, then the gateway makes the meeting (`endingStep` says which).
    case ending
    /// The call is over: saved as a meeting (with its link), discarded, or saving failed.
    case ended(state: String, meeting: LiveMeetingRef?)
    case failed(String)
  }

  var phase: Phase = .idle
  // feature: live.room
  /// An in-person meeting (Listen to the Room): the microphone hears everyone at the table, one speaker ("room"); no
  /// call app's sound, no dictated questions. Set by each start.
  var room = false
  /// The session's app for the gateway when the Mac is on the table.
  static let roomApp = "Mac (in person)"
  var startedAt: Date?
  /// "en" / "ru" once known; nil while detecting.
  var language: String?
  /// Settings ▸ Live: auto | en | ru.
  var languageSetting: String { UserDefaults.standard.string(forKey: Self.languageKey) ?? "auto" }
  static let languageKey = "liveLanguage"
  /// What it hears as "them": "Zoom", "Chrome", or nil = the whole system output.
  var source: String?
  var lines: [LiveSegment] = []
  var partial: [LiveSpeaker: String] = [:]
  var answers: [LiveAnswer] = []
  var question = ""
  var dictating = false
  var micOff = false
  /// A hint when the call can't be heard: the whole output's tap stays silent while sound plays (System Audio
  /// Recording not allowed, or everyone muted).
  var callSilent = false
  /// How loud the other side (the tap) and his microphone are now, 0…1: the panel's two levels, so he sees both
  /// sides arrive.
  var callLevel: Float = 0
  var micLevel: Float = 0
  /// The tap went to the whole output because an app's tap stayed silent while sound played: it stays there.
  private var widened = false
  private var levels: Task<Void, Never>?
  /// Results and transcript lines per side, for the diagnostics.
  private var heardCount: [LiveSpeaker: Int] = [:]
  private var lineCount: [LiveSpeaker: Int] = [:]
  var event: LiveEventInfo?
  var people: [LivePerson] = []
  var notice: String?
  /// After Send Live Diagnostics: where it went, or why not (feature: live.session).
  var diagnosticsNote: DiagnosticsNote?

  /// The confirmation after Send Live Diagnostics, shown on its own under the header (a sent one goes after a while).
  struct DiagnosticsNote: Equatable {
    enum Kind { case sending, sent, failed }
    var kind: Kind
    var text: String
  }
  /// The gateway is out of reach mid-call or while saving (a deploy, the network): the panel says "Reconnecting…";
  /// the transcript goes on and is kept on disk until the gateway has it.
  var reconnecting = false

  var listening: Bool { phase == .listening }
  // feature: live.panel
  /// The panel folded to its pill (the minimise button): it still says it listens; a click brings the panel back, and
  /// it comes back by itself when the call ends.
  /// Folding it ends a dictated question (the words so far stay in the box): nothing on the pill would show that the
  /// microphone still writes there.
  var minimised = false { didSet { if minimised { endDictation() } } }
  /// What the pill says: that it listens only while it does.
  enum PillState: Equatable { case listening, notHearing, reconnecting }
  var pillState: PillState { callSilent ? .notHearing : reconnecting ? .reconnecting : .listening }
  /// What Stop is doing now, shown under "Finishing the call…" (nil otherwise).
  var endingStep: String?
  /// How long the panel waits on Stop for the gateway's word before it ends in a clear card ("still saving"): the
  /// gateway goes on saving by itself, and what it has not got stays on this Mac for LiveRecovery (2026-12-07: the
  /// panel said "Finishing the call…" with nothing more).
  /// This controller's own (a test shortens it on its controller only: the shared value made another suite's call end
  /// as "still saving" while it ran at the same time).
  var endPatience: Double = LiveEnd.patience
  var active: Bool { if case .preparing = phase { return true }; return phase == .listening || phase == .ending }

  /// The session's link (internal: tests give the controller one on a scripted gateway).
  var client: LiveClient?
  private var mic: MicCapture?
  private var tap: CallAudioTap?
  /// Recognizers by channel and language (two languages while detecting).
  private var recognizers: [String: LiveRecognizer] = [:]
  /// The language is decided per channel: the others may speak another language than he does, and an English model
  /// writes nothing at all for Russian speech (measured: confidence 0.00, no words). One decision for the whole call
  /// from both channels cancelled the call's right recognizer and left "Them" blank while its level moved (2026-12-01).
  private var pickers: [LiveChannel: LanguagePicker] = [:]
  /// The locale decided for each channel ("en-US", "ru-RU").
  private(set) var channelLocale: [LiveChannel: String] = [:]
  /// Final results held per channel and language until that channel's language is known.
  private var held: [LiveChannel: [String: [TranscriptPiece]]] = [:]
  private var candidates = ["en-US", "ru-RU"]
  private var segmenter = LiveSegmenter()
  private var bleed = BleedFilter()
  private var ticker: Task<Void, Never>?
  private var frameTask: Task<Void, Never>?
  private var questionBase = ""
  /// When he dictated a question (seconds of the call): microphone speech said then is the question, also when its
  /// final result arrives after he pressed send (the recognizer is a second or two behind).
  private var dictation: [(start: Double, end: Double?)] = []
  /// Segments in the order they go out; one task sends them, so they never overtake each other or the end of the call.
  private var outgoing: [LiveSegment] = []
  private var sender: Task<Void, Never>?

  static let locales: [String: String] = ["en": "en-US", "ru": "ru-RU"]

  // MARK: - start / stop

  /// The call is over (saved, not kept, not saved, or it could not start): the panel shows its card.
  var finished: Bool {
    switch phase {
    case .ended, .failed: true
    default: false
    }
  }

  /// Every way in (the File menu, the menu bar's row, ⌥⇧Space): a finished call's card never stands in the way, a new
  /// call starts; else the panel as it is (the call going on, or the start card).
  func open(store: Store?, focusAsk: Bool = false) {
    if finished { start(store: store) } else { LivePanel.shared.show(focusAsk: focusAsk) }
  }

  /// × or Esc on a finished call's card: everything of that call goes, the next open is a clean start.
  func clearFinished() {
    guard finished else { return }
    reset()
    phase = .idle
  }

  func start(store: Store?, room: Bool = false) {
    guard !active else { LivePanel.shared.show(); return }
    guard let store else { MainWindow.show(); return }
    guard store.session.server != "demo" else {
      phase = .failed(String(localized: "The live assistant needs your server: it is not in the demo."))
      LivePanel.shared.show()
      return
    }
    start(server: store.session.server, token: store.session.token, room: room)
  }

  /// A new call after any earlier one (a finished call's card included): everything of the last call goes first.
  func start(server: String, token: String, room: Bool = false) {
    guard !active else { LivePanel.shared.show(); return }
    reset()
    self.room = room
    // This Mac's own call from now on: following another device's would show it twice (feature: live.companion).
    LiveFollower.shared.leave()
    LiveDiagnostics.shared.begin(Self.diagnosticsHeader())
    phase = .preparing(String(localized: "Getting ready…"))
    LivePanel.shared.show()
    Task { await opener(self, server, token) }
  }

  /// What gets a call going once the panel says "Getting ready…" (tests put a scripted gateway in its place).
  var opener: @MainActor (LiveController, String, String) async -> Void = { live, server, token in
    await live.begin(server: server, token: token)
  }

  private func reset() {
    lines = []; partial = [:]; answers = []; question = ""; dictating = false; micOff = false; callSilent = false; reconnecting = false
    minimised = false
    callLevel = 0; micLevel = 0; widened = false; heardCount = [:]; lineCount = [:]
    event = nil; people = []; notice = nil; diagnosticsNote = nil; language = nil; source = nil; startedAt = nil
    held = [:]; segmenter = LiveSegmenter(); bleed = BleedFilter(); pickers = [:]; channelLocale = [:]
    dictation = []; outgoing = []; sender = nil; questionBase = ""; endingStep = nil
  }

  private func begin(server: String, token: String) async {
    // Microphone: without it only the other side is transcribed (said in the panel).
    let micOK = await MicCapture.requestPermission()
    micOff = !micOK
    if room && !micOK {
      // In the room the microphone is all there is to hear.
      phase = .failed(String(localized: "Suslik can't use the microphone. Allow it in System Settings ▸ Privacy & Security ▸ Microphone."))
      return
    }
    let setting = languageSetting
    let candidates = setting == "auto" ? ["en-US", "ru-RU"] : [Self.locales[setting] ?? "en-US"]
    if setting != "auto" {
      language = setting
      let l = Self.locales[setting] ?? "en-US"
      channelLocale = [.call: l, .mic: l]
    }
    self.candidates = candidates
    do {
      for (i, id) in candidates.enumerated() {
        phase = .preparing(String(localized: "Getting the speech model ready (\(i + 1) of \(candidates.count))…"))
        try await LiveRecognizer.prepare(Locale(identifier: id)) { _ in }
      }
      phase = .preparing(String(localized: "Connecting…"))
      let transport = GatewayLiveTransport(server: server, token: token)
      lastTransport = transport
      // An earlier call still on this Mac goes first: this start would end it on the gateway if it were still open there.
      await LiveRecovery.shared.run(transport: transport, mayStartSession: Self.noCallLive)
      await LiveRecovery.shared.settle(timeout: 10)
      let client = LiveClient(transport: transport, journalDir: LiveJournal.directory)
      self.client = client
      var pick = CallApps.Pick.everything
      let info: LiveSessionInfo
      if room {
        LiveDiagnostics.shared.note("in the room: the microphone only")
        info = try await client.start(lang: setting, app: Self.roomApp, event: nil, mode: "room")
      } else {
        let procs = CallAudioTap.processes()
        LiveDiagnostics.shared.processes(procs, why: "start")
        pick = CallApps.pick(procs)
        LiveDiagnostics.shared.note("pick at start: \(pick.ids.isEmpty ? "whole system output" : "\(pick.name ?? "?") \(pick.ids)")")
        info = try await client.start(lang: setting, app: pick.name, event: nil)
      }
      frameTask = Task { [weak self] in
        for await f in client.frames { self?.handle(f) }
      }
      let callStart = Date()
      startedAt = callStart
      for id in candidates {
        if !room { try await startRecognizer(.call, id, callStart) }
        if micOK { try await startRecognizer(.mic, id, callStart) }
      }
      if room { try startRoomCapture() } else { try startCapture(pick: pick, mic: micOK) }
      event = info.event
      people = info.people
      phase = .listening
      ticker = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(1))
          self?.tick()
        }
      }
      levels = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(150))
          self?.readLevels()
        }
      }
    } catch {
      LiveDiagnostics.shared.note("start failed: \(error.localizedDescription)")
      await teardown()
      phase = .failed(Self.message(error))
    }
  }

  private func startRecognizer(_ channel: LiveChannel, _ locale: String, _ callStart: Date) async throws {
    let r = LiveRecognizer(channel: channel, locale: Locale(identifier: locale), callStart: callStart)
    recognizers["\(channel.rawValue)|\(locale)"] = r
    try await r.start { [weak self] result in
      Task { @MainActor in self?.heard(result, channel: channel, locale: locale) }
    }
  }

  private func startCapture(pick: CallApps.Pick, mic useMic: Bool) throws {
    let feed: (LiveChannel) -> SoundSink = { [recognizers] channel in
      let rs = recognizers.filter { $0.key.hasPrefix(channel.rawValue + "|") }.map(\.value)
      return { buffer in for r in rs { r.feed(buffer) } }
    }
    // The microphone first: its voice processing can change the output device's rate, and the tap reads its format
    // when it starts.
    if useMic {
      let m = MicCapture()
      do { try m.start(feed(.mic)); mic = m } catch {
        LiveDiagnostics.shared.note("mic failed: \(error.localizedDescription)")
        micOff = true; notice = Self.message(error)
      }
    }
    var tap = CallAudioTap()
    var pick = pick
    do { try tap.start(pick, sink: feed(.call)) } catch {
      LiveDiagnostics.shared.note("tap failed: \(error.localizedDescription)")
      // An app's tap that can't start: the whole system output instead (the call is still heard).
      let whole = CallApps.Pick.everything
      guard !pick.ids.isEmpty else { mic?.stop(); mic = nil; throw error }
      tap = CallAudioTap()
      do { try tap.start(whole, sink: feed(.call)) } catch {
        LiveDiagnostics.shared.note("whole output tap failed: \(error.localizedDescription)")
        mic?.stop(); mic = nil
        throw error
      }
      pick = whole
    }
    self.tap = tap
    source = pick.name
  }

  /// In the room: the microphone only, into the room's recognizers (no call app's sound to tap).
  private func startRoomCapture() throws {
    let rs = recognizers.filter { $0.key.hasPrefix(LiveChannel.mic.rawValue + "|") }.map(\.value)
    let m = MicCapture()
    try m.start { b in for r in rs { r.feed(b) } }
    mic = m
    source = nil
  }

  /// The channels this call hears: the call app's sound and the microphone, or (in the room) the microphone alone.
  private var channels: [LiveChannel] { room ? [.mic] : [.call, .mic] }

  /// Who a channel's words are: them (the call), me (the microphone), or the room.
  private func speaker(_ channel: LiveChannel) -> LiveSpeaker { channel == .call ? .them : room ? .room : .me }

  // feature: live.meeting
  /// Ends the call: the rest of the transcript goes, the gateway makes the meeting (or forgets it all with discard).
  func stop(discard: Bool = false) {
    guard listening else { if case .preparing = phase { Task { await teardown(); phase = .idle } }; return }
    phase = .ending
    minimised = false
    LiveDiagnostics.shared.note("stop\(discard ? " (discard)" : "")")
    endingStep = String(localized: "Sending the rest of the transcript…")
    Task {
      mic?.stop(); tap?.stop()
      for r in recognizers.values { if discard { await r.cancel() } else { await r.finish() } }
      for (key, r) in recognizers.sorted(by: { $0.key < $1.key }) { LiveDiagnostics.shared.note("recognizer \(key) at the end: \(r.snapshot.line)") }
      // The recognizers' last words arrive on the main actor: let them land, then send what is waiting.
      try? await Task.sleep(for: .milliseconds(300))
      if !discard { for c in channels { decideLanguage(c, force: true) } }
      if !discard { for s in segmenter.flush(now: .infinity, force: true) { emit(s) } }
      await drained()
      endingStep = discard ? nil : String(localized: "Saving the meeting on the server…")
      let next: Phase
      switch await LiveEnd.first(endPatience, { [client] in try await client?.end(discard: discard) }) {
      case .done(let s):
        next = .ended(state: s?.state ?? (discard ? "discarded" : "failed"), meeting: s?.meeting)
      case .failed(let error):
        next = .failed(Self.message(error))
      case .late:
        // The gateway has not said yet: the card says so, and the call is finished without the panel (the gateway saves
        // what it has; the rest stays in its journal on this Mac and LiveRecovery hands it over).
        LiveDiagnostics.shared.note("end: no word from the server in \(Int(endPatience)) s")
        next = .ended(state: discard ? "discarded" : "pending", meeting: nil)
      }
      let transport = lastTransport
      // Torn down before the card shows: a New Call pressed on it must not have this call's teardown close the new
      // call's link and recognizers.
      await teardown()
      endingStep = nil
      phase = next
      if case .ended("pending", _) = next, let transport {
        await LiveRecovery.shared.run(transport: transport, mayStartSession: Self.noCallLive)
      }
    }
  }

  /// The transport of the last call (a pending end is handed to LiveRecovery on it).
  var lastTransport: LiveTransport?

  private func teardown(keepPhase: Bool = false) async {
    ticker?.cancel(); ticker = nil
    levels?.cancel(); levels = nil
    callLevel = 0; micLevel = 0
    mic?.stop(); mic = nil
    tap?.stop(); tap = nil
    for r in recognizers.values { await r.cancel() }
    recognizers = [:]
    frameTask?.cancel(); frameTask = nil
    await client?.close()
    client = nil
    dictating = false
    // A question still waiting can no longer be answered: its card says so, never "Thinking…" for ever.
    for a in answers where a.waiting { fail(a.id, LiveEnd.unanswered) }
  }

  // MARK: - transcript

  private var elapsed: Double { startedAt.map { Date().timeIntervalSince($0) } ?? 0 }

  func heard(_ r: LiveRecognizer.Result, channel: LiveChannel, locale: String) {
    guard listening || phase == .ending else { return }
    let route = LiveRouter.route(channel, dictatingQuestion: inDictation(r.start), micMuted: micOff, room: room)
    if route == .question {
      // Only the chosen language's text (both are listening while detecting: take the one leading). Speech from a
      // dictation that has ended (the question was sent) is dropped: it is not part of the call's transcript.
      guard locale == currentLocale(.mic), dictating else { return }
      question = (questionBase + " " + r.text).trimmingCharacters(in: .whitespaces)
      if r.isFinal { questionBase = question }
      return
    }
    guard case .transcript(let speaker) = route else { return }
    heardCount[speaker, default: 0] += 1
    let piece = TranscriptPiece(speaker: speaker, text: r.text, start: r.start, end: r.end, lang: String(locale.prefix(2)))
    if channelLocale[channel] == nil {
      if r.isFinal {
        pickers[channel, default: LanguagePicker(candidates: candidates)].add(locale: locale, text: r.text, confidence: r.confidence)
        held[channel, default: [:]][locale, default: []].append(piece)
      }
      if locale == currentLocale(channel) { partial[speaker] = r.isFinal ? nil : r.text }
      decideLanguage(channel, force: false)
      return
    }
    guard locale == currentLocale(channel) else { return }
    if r.isFinal {
      partial[speaker] = nil
      for s in segmenter.add(piece) { emit(s) }
    } else {
      partial[speaker] = r.text
    }
  }

  /// The locale whose text a channel shows: its decided one, else the one leading its detection.
  func currentLocale(_ channel: LiveChannel) -> String {
    if let l = channelLocale[channel] { return l }
    guard let p = pickers[channel], candidates.count > 1 else { return candidates.first ?? "en-US" }
    return candidates.max { p.mean($0) < p.mean($1) } ?? "en-US"
  }

  /// Decides one channel's language when its words are clear enough (or at once with `force`): its other recognizer
  /// stops, and its words so far become the transcript. The call's language is the meeting's (sent to the gateway);
  /// the microphone's counts only while the call has none yet.
  func decideLanguage(_ channel: LiveChannel, force: Bool) {
    guard channelLocale[channel] == nil else { return }
    let picker = pickers[channel] ?? LanguagePicker(candidates: candidates)
    guard let pick = picker.decision(elapsed: force ? .infinity : elapsed) ?? (force ? currentLocale(channel) : nil) else { return }
    channelLocale[channel] = pick
    LiveDiagnostics.shared.note("language decided for \(channel.rawValue): \(pick)\(force ? " (forced)" : "")")
    for (key, r) in recognizers where key.hasPrefix(channel.rawValue + "|") && !key.hasSuffix("|" + pick) {
      recognizers[key] = nil
      Task { await r.cancel() }
    }
    let pieces = (held[channel]?[pick] ?? []).sorted { $0.start < $1.start }
    held[channel] = nil
    partial[speaker(channel)] = nil
    for p in pieces { for s in segmenter.add(p) { emit(s) } }
    let code = String(pick.prefix(2))
    if channel == .call || channelLocale[.call] == nil, language != code {
      language = code
      Task { await client?.setLanguage(code) }
    }
  }

  /// Switches the language by hand (EN / RU in the panel).
  func setLanguage(_ code: String) {
    guard listening, code != language, let locale = Self.locales[code], let start = startedAt else { return }
    language = code
    channelLocale = [.call: locale, .mic: locale]
    held = [:]; partial = [:]
    Task {
      for r in recognizers.values { await r.finish() }
      recognizers = [:]
      do {
        try await LiveRecognizer.prepare(Locale(identifier: locale)) { _ in }
        if !room { try await startRecognizer(.call, locale, start) }
        if mic != nil { try await startRecognizer(.mic, locale, start) }
        // The capture feeds the recognizers it was given: start it again with the new ones.
        if room {
          mic?.stop()
          try startRoomCapture()
        } else {
          let pick = tap?.tapped ?? CallApps.pick(CallAudioTap.processes())
          mic?.stop(); tap?.stop()
          try startCapture(pick: pick, mic: !micOff)
        }
        await client?.setLanguage(code)
      } catch {
        notice = Self.message(error)
      }
    }
  }

  private func emit(_ s: LiveSegment) {
    if s.speaker == .me && bleed.isEcho(s, alsoWaiting: segmenter.waiting(.them)) { return }
    if s.speaker == .them { bleed.heard(s) }
    lineCount[s.speaker, default: 0] += 1
    lines.append(s)
    if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
    outgoing.append(s)
    if sender == nil { sender = Task { await drain() } }
  }

  /// Sends the queued segments in order (the client keeps each until the gateway acknowledges it).
  private func drain() async {
    while !outgoing.isEmpty {
      let s = outgoing.removeFirst()
      await client?.send(s)
    }
    sender = nil
  }

  /// Waits until every queued segment has been handed to the client.
  private func drained() async {
    while let t = sender { await t.value }
  }

  private func inDictation(_ t: Double) -> Bool {
    dictation.contains { t >= $0.start - 0.3 && t <= ($0.end.map { $0 + 0.3 } ?? .infinity) }
  }

  /// Every second: the elapsed time moves, quiet speakers' text is sent, the call app is checked again, and whether
  /// the gateway is in reach shows.
  private func tick() {
    if let client {
      Task { let up = await client.connected; if self.reconnecting == up { self.reconnecting = !up } }
    }
    expireAnswers()
    guard listening else { return }
    let now = elapsed
    for c in channels { decideLanguage(c, force: false) }
    for s in segmenter.flush(now: now) { emit(s) }
    // The call's sound, every 2 s (CallApps.next): a call app that starts playing later is added, a stalled tap
    // (a new output device) is made again, an app's tap silent while sound plays widens to the whole output. The whole
    // output silent while sound plays → System Audio Recording is probably not allowed: the panel says so, and the tap
    // is made again every 10 s so allowing it takes effect without a restart. The old tap runs until the new one does.
    if let tap, let current = tap.tapped, Int(now) % 2 == 0 {
      let procs = CallAudioTap.processes()
      let hearing = tap.meter.hearing
      callSilent = CallApps.probablyNotAllowed(current: current, processes: procs, hearing: hearing)
      let log = LiveDiagnostics.shared
      log.processes(procs, why: "tick")
      if Int(now) % 6 == 0 {
        log.note("call (\(current.name ?? "whole output"), format \(Int(tap.tapFormat?.format.sampleRate ?? 0)) Hz): \(tap.counts.take()); mic: \(mic?.counts.take() ?? "off"); quiet \(Int(hearing.quietFor)) s, stalled \(hearing.stalled), callSilent \(callSilent)")
        for (key, r) in recognizers.sorted(by: { $0.key < $1.key }) { log.note("recognizer \(key): \(r.snapshot.line)") }
        log.note("transcript: them results=\(heardCount[.them] ?? 0) lines=\(lineCount[.them] ?? 0); me results=\(heardCount[.me] ?? 0) lines=\(lineCount[.me] ?? 0); call language \(channelLocale[.call] ?? "deciding"), mic language \(channelLocale[.mic] ?? "deciding")")
      }
      var next = CallApps.next(current: current, widened: widened, processes: procs, hearing: hearing)
      if next == nil, callSilent, Int(now) % 10 == 0 { next = .everything }
      if let next {
        if !current.ids.isEmpty, next.ids.isEmpty, !hearing.stalled { widened = true }
        log.note("retap → \(next.ids.isEmpty ? "whole system output" : "\(next.name ?? "?") \(next.ids)") (stalled \(hearing.stalled), quiet \(Int(hearing.quietFor)) s, widened \(widened))")
        retap(next)
      }
    }
  }

  /// Taps `pick` in place of the running tap, once the new one runs (a failed retap keeps the old one).
  private func retap(_ pick: CallApps.Pick) {
    let rs = recognizers.filter { $0.key.hasPrefix("call|") }.map(\.value)
    let fresh = CallAudioTap()
    do { try fresh.start(pick, sink: { b in for r in rs { r.feed(b) } }) } catch {
      LiveDiagnostics.shared.note("retap failed: \(error.localizedDescription)")
      return
    }
    tap?.stop()
    tap = fresh
    source = pick.name
  }

  /// The panel's two levels: the loudest sample of each side since the last read, falling off smoothly.
  private func readLevels() {
    let call = tap?.meter.take() ?? 0, me = mic?.meter.take() ?? 0
    // Set only when it moves: each set redraws the levels.
    let c = max(call, callLevel * 0.6) < SoundMeter.floor ? 0 : max(call, callLevel * 0.6)
    let m = max(me, micLevel * 0.6) < SoundMeter.floor ? 0 : max(me, micLevel * 0.6)
    if c != callLevel { callLevel = c }
    if m != micLevel { micLevel = m }
  }

  // MARK: - questions

  func ask() {
    let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard listening, !q.isEmpty, client != nil else { return }
    let voice = dictating
    endDictation()
    question = ""; questionBase = ""
    send(LiveAnswer(id: Self.askId(), question: q, voice: voice, askedAt: elapsed))
  }

  // feature: live.quick
  /// A quick action from the panel's grid: a card with the action's label at once, its answer streams into it as a
  /// typed question's does. Returns the task that sends it (nil when nothing is live to ask about).
  @discardableResult
  func quick(_ action: LiveQuickAction) -> Task<Void, Never>? {
    guard listening, client != nil else { return nil }
    return send(LiveAnswer(id: Self.askId(), question: action.question, voice: false, askedAt: elapsed, action: action))
  }

  /// A card's Try Again: the same question once more, in a new card in its place.
  @discardableResult
  func retry(_ id: String) -> Task<Void, Never>? {
    guard listening, client != nil, let i = answers.firstIndex(where: { $0.id == id }), !answers[i].waiting else { return nil }
    let old = answers.remove(at: i)
    return send(LiveAnswer(id: Self.askId(), question: old.question, voice: old.voice, askedAt: elapsed, action: old.action))
  }

  /// The card goes up at once ("Thinking…"), then the question goes out: every question has a card that ends in an
  /// answer or in an error with Try Again, never nothing (2026-12-04: a card made only once the send returned never
  /// showed when the send did not, and one whose answer went to a lost socket waited for ever).
  @discardableResult
  private func send(_ card: LiveAnswer) -> Task<Void, Never>? {
    guard let client else { return nil }
    answers.insert(card, at: 0)
    answerAdded += 1
    let (id, q, voice, action) = (card.id, card.question, card.voice, card.action)
    return Task {
      do {
        if let action { try await client.ask(action, label: q, id: id) } else { try await client.ask(q, voice: voice, id: id) }
      } catch {
        fail(id, Self.message(error))
      }
    }
  }

  /// The card's id, also the gateway's for its answer frames: unique across calls and clients.
  static func askId() -> String { "q-" + UUID().uuidString.prefix(13).lowercased() }

  /// Bumped when a card is added: the panel scrolls it into view (it goes at the top of the list, which the
  /// transcript under it may have scrolled away).
  var answerAdded = 0

  /// How long a card waits for a word from the gateway (its "thinking" comes at once; a bot turn ends in 90 s and may
  /// queue behind the one before it).
  static var answerTimeout: Double = 200

  private func fail(_ id: String, _ message: String) {
    guard let i = answers.firstIndex(where: { $0.id == id }), answers[i].waiting else { return }
    answers[i].state = "error"
    answers[i].error = message
  }

  /// Every second while listening: a card that has heard nothing for `answerTimeout` gives up, with Try Again.
  func expireAnswers(now: Date = Date()) {
    for a in answers where a.waiting && now.timeIntervalSince(a.heardAt) > Self.answerTimeout {
      fail(a.id, String(localized: "No answer came from the server."))
    }
  }

  /// The mic button: what he says goes into the question until he sends it or presses the button again.
  func toggleDictation() {
    // In the room a spoken question would be heard as the meeting's: questions are typed there.
    guard listening, mic != nil, !room else { return }
    if dictating { endDictation() } else {
      dictating = true
      dictation.append((start: elapsed, end: nil))
    }
    questionBase = question
  }

  private func endDictation() {
    guard dictating else { return }
    dictating = false
    if let i = dictation.indices.last, dictation[i].end == nil { dictation[i].end = elapsed }
  }

  func handle(_ f: LiveInFrame) {
    switch f {
    case .context(_, let ev, let ppl):
      event = ev; people = ppl
    case .answer(let id, let state, let text, let quotes, let error):
      // Every card is up before its question goes out: no card, a question tried again since (or none of this call).
      guard let i = answers.firstIndex(where: { $0.id == id }) else { return }
      // A finished card stays as it is (an answer that comes after its time-out still shows).
      guard answers[i].waiting || state == "done" else { return }
      answers[i].state = state
      answers[i].heardAt = Date()
      if let text { answers[i].text = text }
      if state == "done" { answers[i].quotes = quotes; answers[i].error = nil }
      if state == "error" { answers[i].error = error ?? String(localized: "No answer") }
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

  /// Whether no call is going on in this app (a recovered call may then open a new session on the gateway).
  nonisolated static let noCallLive: @Sendable () async -> Bool = { await MainActor.run { !LiveController.shared.active } }

  static func message(_ e: Error) -> String {
    if let c = e as? LiveClientError {
      switch c.status {
      case 403: return String(localized: "Only the owner's account can use the live assistant.")
      case 429: return c.message
      default: return c.message
      }
    }
    if let u = e as? URLError, u.code == .badServerResponse { return String(localized: "The server does not have the live assistant yet.") }
    return PlainReason.of(e)
  }

  /// "12:34" (or "1:02:05") from seconds.
  static func clock(_ s: Double) -> String {
    let t = max(0, Int(s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
  }

  // feature: live.session
  func sendDiagnostics() {
    diagnosticsNote = DiagnosticsNote(kind: .sending, text: String(localized: "Sending the diagnostics…"))
    Task {
      let note = await LiveDiagnosticsSender.send(store: AppModel.shared?.store)
      diagnosticsNote = note
      guard note.kind == .sent else { return }
      try? await Task.sleep(for: .seconds(6))
      if diagnosticsNote == note { diagnosticsNote = nil }
    }
  }

  /// The diagnostics report's first lines: the app, the system, the permissions as the app sees them, the devices.
  static func diagnosticsHeader() -> [String] {
    let mic: String = switch MicCapture.permission {
    case .authorized: "allowed"
    case .denied: "denied"
    case .restricted: "restricted"
    case .notDetermined: "not asked yet"
    @unknown default: "unknown"
    }
    let speech: String = switch SFSpeechRecognizer.authorizationStatus() {
    case .authorized: "allowed"
    case .denied: "denied"
    case .restricted: "restricted"
    case .notDetermined: "not asked yet"
    @unknown default: "unknown"
    }
    return [
      "Suslik live diagnostics (no sound, no transcript)",
      "app \(DiagnosticsReporter.appVersion) (\(DiagnosticsReporter.appBuild.map(String.init) ?? "-")), \(DiagnosticsReporter.macModel)",
      "system \(AppRun.demo ? "macOS 26.2 (demo)" : ProcessInfo.processInfo.operatingSystemVersionString)",
      "started \(ISO8601DateFormatter().string(from: Date()))",
      "microphone permission: \(mic); speech recognition: \(speech); screen recording preflight: \(CGPreflightScreenCaptureAccess())",
      "system audio recording: no system call tells; a tap that only ever has peak 0.0000 while something plays means it is not allowed",
      "language setting: \(UserDefaults.standard.string(forKey: languageKey) ?? "auto")",
    ] + CallAudioTap.describeDevices()
  }

  /// Opens the system pane where System Audio Recording is allowed.
  static func openAudioRecordingSettings() {
    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture") { Platform.open(u) }
  }

  static func openMicrophoneSettings() {
    if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { Platform.open(u) }
  }
}

