import Foundation
import Observation

// Following a live call or meeting that runs on the owner's other device (gateway docs/API.md "Live meeting
// assistant", live.join): the same transcript, questions and answers as they happen, and questions asked from here.
// The gateway answers a question on the device that asked it; the owner's other joined devices see it too. Text only,
// as the rest of the live code: this device hears nothing and sends only its questions.

/// What the gateway sends a device that joined (and what it answers to its questions).
public enum LiveFollowFrame: Sendable, Equatable {
  /// A question of the call as the gateway remembers it (in live.joined): its words and its latest state.
  public struct Asked: Sendable, Equatable {
    public var id: String
    public var question: String
    public var voice: Bool
    public var action: LiveQuickAction?
    /// When it was asked, in ms since 1970 (nil: the gateway did not say).
    public var at: Double?
    public var answer: LiveAnswerState
    public init(id: String, question: String, voice: Bool = false, action: LiveQuickAction? = nil, at: Double? = nil, answer: LiveAnswerState) {
      self.id = id; self.question = question; self.voice = voice; self.action = action; self.at = at; self.answer = answer
    }
  }

  /// The answer to live.join: the owner's open session (nil: nothing live now) with what was said and asked so far.
  case joined(session: LiveSessionInfo?, segments: [LiveSegment], answers: [Asked])
  /// A new session started on another device.
  case opened(LiveSessionInfo)
  case transcript(session: String, segments: [LiveSegment])
  /// A question asked on another device.
  case question(id: String, session: String, question: String, voice: Bool, action: LiveQuickAction?)
  /// An answer as it comes: to a question asked here (no session) or on another device.
  case answer(id: String, session: String?, state: String, text: String?, quotes: [LiveQuote], error: String?)
  case context(session: String, event: LiveEventInfo?, people: [LivePerson])
  case lang(session: String, lang: String)
  /// The call ended on its device: saving, then saved, discarded or failed.
  case ended(state: String, session: LiveSessionInfo?)
  case error(id: String?, of: String?, message: String)
  case other(String)

  /// The live.join frame (`id`: the request's own).
  public static func join(id: String) -> String { #"{"id":"\#(id)","type":"live.join"}"# }

  public static func decode(_ text: String) -> LiveFollowFrame? {
    guard let data = text.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = o["type"] as? String else { return nil }
    let sid = o["session"] as? String ?? ""
    switch type {
    case "live.joined":
      let asked = (o["answers"] as? [[String: Any]] ?? []).compactMap(Self.asked)
      return .joined(session: sub(o["session"], LiveSessionInfo.self), segments: sub(o["segments"], [LiveSegment].self) ?? [], answers: asked)
    case "live.opened":
      guard let s = sub(o["session"], LiveSessionInfo.self) else { return nil }
      return .opened(s)
    case "live.transcript":
      return .transcript(session: sid, segments: sub(o["segments"], [LiveSegment].self) ?? [])
    case "live.question":
      guard let id = o["id"] as? String else { return nil }
      return .question(id: id, session: sid, question: o["question"] as? String ?? "", voice: o["via"] as? String == "voice",
                       action: (o["action"] as? String).flatMap(LiveQuickAction.init(rawValue:)))
    case "live.answer":
      guard let id = o["id"] as? String, let state = o["state"] as? String else { return nil }
      return .answer(id: id, session: o["session"] as? String, state: state, text: o["text"] as? String,
                     quotes: sub(o["quotes"], [LiveQuote].self) ?? [], error: o["error"] as? String)
    case "live.context":
      return .context(session: sid, event: sub(o["event"], LiveEventInfo.self), people: sub(o["people"], [LivePerson].self) ?? [])
    case "live.lang":
      guard let lang = o["lang"] as? String else { return nil }
      return .lang(session: sid, lang: lang)
    case "live.ended":
      return .ended(state: o["state"] as? String ?? "", session: sub(o["session"], LiveSessionInfo.self))
    case "live.error":
      return .error(id: o["id"] as? String, of: o["of"] as? String, message: o["error"] as? String ?? "")
    default:
      return .other(type)
    }
  }

  /// A JSON object or array of the frame as `T` (nil when it is missing, null, or not one).
  private static func sub<T: Decodable>(_ v: Any?, _ t: T.Type) -> T? {
    guard let v, !(v is NSNull), JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
    return try? JSONDecoder().decode(T.self, from: d)
  }

  private static func asked(_ a: [String: Any]) -> Asked? {
    guard let id = a["id"] as? String else { return nil }
    let answer = LiveAnswerState(id: id, state: a["state"] as? String ?? "thinking", text: a["text"] as? String,
                                 quotes: sub(a["quotes"], [LiveQuote].self), error: a["error"] as? String)
    return Asked(id: id, question: a["question"] as? String ?? "", voice: a["via"] as? String == "voice",
                 action: (a["action"] as? String).flatMap(LiveQuickAction.init(rawValue:)), at: (a["at"] as? NSNumber)?.doubleValue, answer: answer)
  }
}

/// What a following device shows: the other device's session, its transcript and its questions (newest first).
public struct LiveFollowState: Sendable, Equatable {
  public enum Phase: Sendable, Equatable {
    /// Not joined yet (or joining again).
    case connecting
    /// Joined: nothing is live on another device.
    case nothing
    case live
    /// The call ended on its device: saving, saved (with its meeting), discarded or failed.
    case ended(state: String, meeting: LiveMeetingRef?)
  }

  public var phase: Phase = .connecting
  public var session: LiveSessionInfo?
  public var lines: [LiveSegment] = []
  public var answers: [LiveAnswer] = []
  /// The questions asked on this device (their answers come here).
  public var mine: Set<String> = []
  /// What the gateway said went wrong (not about a question).
  public var notice: String?

  public init() {}

  /// An in-person meeting (one speaker, the room), not a call.
  public var room: Bool { session?.mode == "room" }
  /// Something to show: a call going on, or how one ended.
  public var showing: Bool {
    switch phase {
    case .live, .ended: true
    case .connecting, .nothing: false
    }
  }

  public var startedAt: Date? { session.flatMap { Self.date($0.startedAt) } }
  /// Seconds of the call at `now`.
  public func elapsed(at now: Date) -> Double { startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0 }

  static func date(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
  }

  /// The words written down so far.
  public var words: Int { lines.reduce(0) { $0 + $1.text.split(whereSeparator: \.isWhitespace).count } }

  public mutating func apply(_ f: LiveFollowFrame, now: Date = Date()) {
    switch f {
    case .joined(let s, let segs, let asked):
      // Every join (also after a reconnect): the gateway's view replaces what was shown. A question asked here that the
      // gateway does not know (it went with the lost connection) says so, with Try Again.
      guard let s, s.state == "open" else {
        // How a call ended stays on screen; a call that ended while this device was away is simply gone.
        if case .ended = phase { return }
        self = LiveFollowState()
        phase = .nothing
        return
      }
      let lost = answers.filter { a in mine.contains(a.id) && a.waiting && !asked.contains { $0.id == a.id } }
      if session?.id != s.id { mine = [] }
      session = s
      lines = Array(segs.suffix(2000))
      let start = startedAt
      answers = asked.reversed().map { q in
        LiveAnswer(id: q.id, question: q.question, voice: q.voice, text: q.answer.text ?? "", state: q.answer.state, quotes: q.answer.quotes ?? [],
                   error: q.answer.error, askedAt: Self.seconds(q.at, from: start), action: q.action)
      }
      for var a in lost.reversed() where mine.contains(a.id) {
        a.state = "error"
        a.error = String(localized: "The connection to the server was lost before the answer came.")
        answers.insert(a, at: 0)
      }
      phase = .live
      notice = nil
    case .opened(let s):
      self = LiveFollowState()
      session = s
      phase = s.state == "open" ? .live : .nothing
    case .transcript(let sid, let segs):
      guard sid == session?.id, phase == .live else { return }
      let have = Set(lines.suffix(200).map(\.seq))
      for seg in segs where !have.contains(seg.seq) { lines.append(seg) }
      if lines.count > 2000 { lines.removeFirst(lines.count - 2000) }
    case .question(let id, let sid, let question, let voice, let action):
      guard sid == session?.id, !answers.contains(where: { $0.id == id }) else { return }
      answers.insert(LiveAnswer(id: id, question: question, voice: voice, askedAt: elapsed(at: now), action: action), at: 0)
    case .answer(let id, _, let state, let text, let quotes, let error):
      // Every card is up before its question goes out (here) or comes with its question (from another device).
      guard let i = answers.firstIndex(where: { $0.id == id }) else { return }
      // A finished card stays as it is (an answer that comes after its time-out still shows).
      guard answers[i].waiting || state == "done" else { return }
      answers[i].state = state
      answers[i].heardAt = now
      if let text { answers[i].text = text }
      if state == "done" { answers[i].quotes = quotes; answers[i].error = nil }
      if state == "error" { answers[i].error = error ?? String(localized: "No answer") }
    case .context(let sid, let event, let people):
      guard sid == session?.id else { return }
      session?.event = event
      session?.people = people
    case .lang(let sid, let lang):
      guard sid == session?.id else { return }
      session?.lang = lang
    case .ended(let state, let s):
      if let s, let cur = session?.id, s.id != cur { return }
      guard !state.isEmpty, state != "open", session != nil else { return }
      if let s { session = s }
      var meeting: LiveMeetingRef? = s?.meeting
      if meeting == nil, case .ended(_, let m) = phase { meeting = m }
      phase = .ended(state: state, meeting: meeting)
    case .error(let id, let of, let message):
      if of == "live.ask", let id { fail(id, message) } else if of != "live.segment" { notice = message }
    case .other:
      break
    }
  }

  /// A question's card ends in an error (with Try Again while the call goes on).
  public mutating func fail(_ id: String, _ message: String) {
    guard let i = answers.firstIndex(where: { $0.id == id }), answers[i].waiting else { return }
    answers[i].state = "error"
    answers[i].error = message
  }

  /// Seconds into the call of a time in ms since 1970.
  static func seconds(_ ms: Double?, from start: Date?) -> Double {
    guard let ms, let start else { return 0 }
    return max(0, Date(timeIntervalSince1970: ms / 1000).timeIntervalSince(start))
  }
}

/// This device following the owner's live sessions on his other devices (gateway live.join): one socket while a screen
/// shows it, joined again after every reconnect. Questions asked here go to that session and are answered here.
@MainActor @Observable
public final class LiveFollower {
  public static let shared = LiveFollower()

  public internal(set) var state = LiveFollowState()
  public private(set) var following = false
  /// Following, and the gateway is out of reach now: it joins again when it is back.
  public private(set) var reconnecting = false
  public var question = ""
  /// Bumped when a card is added: the screen scrolls it into view.
  public private(set) var answerAdded = 0

  @ObservationIgnored private var task: Task<Void, Never>?
  @ObservationIgnored private var conn: LiveConnection?
  @ObservationIgnored private var round = 0
  /// Seconds between tries to reach the gateway again.
  @ObservationIgnored var backoff: [Double] = [1, 2, 4, 8, 15]

  public init() {}

  /// A question can go now: a call is live there and the gateway is in reach.
  public var canAsk: Bool { state.phase == .live && !reconnecting }

  /// Follows until `leave` (a second call while following changes nothing).
  public func follow(transport: LiveTransport) {
    guard !following else { return }
    following = true
    state = LiveFollowState()
    round += 1
    let r = round
    task = Task { await self.run(transport, round: r) }
  }

  /// Stops following: the socket goes and nothing of the other device's call is kept here.
  public func leave() {
    guard following else { return }
    following = false
    round += 1
    task?.cancel(); task = nil
    conn?.close(); conn = nil
    reconnecting = false
    question = ""
    state = LiveFollowState()
  }

  /// Done on how a call ended: back to waiting for the next one.
  public func clearEnded() {
    guard case .ended = state.phase else { return }
    state = LiveFollowState()
    state.phase = .nothing
  }

  public func ask() {
    let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, send(q, voice: false, action: nil) else { return }
    question = ""
  }

  /// A quick action asked from here (its card shows its label).
  public func quick(_ action: LiveQuickAction, label: String) { send(label, voice: false, action: action) }

  /// A card's Try Again: the same question once more, in a new card in its place.
  public func retry(_ id: String) {
    guard canAsk, conn != nil, let old = state.answers.first(where: { $0.id == id }), !old.waiting else { return }
    state.answers.removeAll { $0.id == id }
    send(old.question, voice: old.voice, action: old.action)
  }

  /// The card goes up at once ("Thinking…"), then the question goes out; a send that fails says so on the card.
  @discardableResult
  private func send(_ q: String, voice: Bool, action: LiveQuickAction?) -> Bool {
    guard canAsk, let sid = state.session?.id, let c = conn else { return false }
    let id = "q-" + UUID().uuidString.prefix(13).lowercased()
    state.mine.insert(id)
    state.answers.insert(LiveAnswer(id: id, question: q, voice: voice, askedAt: state.elapsed(at: Date()), action: action), at: 0)
    answerAdded += 1
    let frame: LiveOutFrame
    if let action { frame = LiveOutFrame.quick(id: id, session: sid, action: action, question: q) } else { frame = LiveOutFrame.ask(id: id, session: sid, question: q, voice: voice) }
    let text = frame.json()
    Task {
      do { try await within(15) { try await c.send(text) } } catch {
        self.state.fail(id, String(localized: "The question could not be sent: the connection was lost."))
        c.close()
      }
    }
    return true
  }

  func apply(_ f: LiveFollowFrame) {
    let before = state.answers.count
    state.apply(f)
    if state.answers.count > before { answerAdded += 1 }
  }

  /// Connects, joins and reads until the socket goes; then again after a pause, for as long as it follows.
  private func run(_ transport: LiveTransport, round r: Int) async {
    var attempt = 0
    while following, round == r, !Task.isCancelled {
      do {
        let c = try await within(15) { try await transport.connect() }
        guard following, round == r else { c.close(); return }
        conn = c
        reconnecting = false
        attempt = 0
        let pulse = Task { await Self.beat(c) }
        defer { pulse.cancel() }
        let join = LiveFollowFrame.join(id: "j\(r)")
        try await within(15) { try await c.send(join) }
        while true {
          let text = try await c.receive()
          guard following, round == r else { return }
          if let f = LiveFollowFrame.decode(text) { apply(f) }
        }
      } catch {
        guard following, round == r, !Task.isCancelled else { return }
      }
      conn?.close(); conn = nil
      reconnecting = true
      let wait = backoff[min(attempt, backoff.count - 1)]
      attempt += 1
      try? await Task.sleep(for: .seconds(wait))
    }
  }

  /// Every 10 s the socket must answer a ping; one that does not is closed (and the reader joins again).
  private static func beat(_ c: LiveConnection) async {
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(10))
      if Task.isCancelled { return }
      do { try await within(10) { try await c.ping() } } catch { c.close(); return }
    }
  }
}
