import Foundation

// The live meeting assistant's frames on the gateway's /api/v1/live socket (gateway docs/API.md "Live meeting
// assistant"). Text only, by construction: no frame the app sends has a Data, buffer or sample field, and
// LiveNoAudioGuardTests fails the build if one appears. The gateway also refuses binary frames and sound-like fields.

/// Who said a piece of the call: the owner's microphone, or the call app's sound; `room` is everyone at the table of an
/// in-person meeting (one microphone, people not told apart: the iPhone's and Android's in-person mode).
public enum LiveSpeaker: String, Codable, Sendable, Hashable {
  case me, them, room
}

/// The calendar event of the call, as the gateway or the app knows it.
public struct LiveEventInfo: Codable, Sendable, Hashable {
  public var title: String?
  public var start: String?
  public var end: String?
  public var location: String?
  public var attendees: [LiveAttendee]?
  public init(title: String? = nil, start: String? = nil, end: String? = nil, location: String? = nil, attendees: [LiveAttendee]? = nil) {
    self.title = title; self.start = start; self.end = end; self.location = location; self.attendees = attendees
  }
}

public struct LiveAttendee: Codable, Sendable, Hashable {
  public var name: String?
  public var email: String?
  public init(name: String? = nil, email: String? = nil) { self.name = name; self.email = email }
}

/// An invited person and what the graph knows about them ("knows him directly: dm ×40 (last 2026-11-02); …").
public struct LivePerson: Codable, Sendable, Hashable, Identifiable {
  public var name: String
  public var email: String?
  public var personId: String?
  public var brief: String?
  public var id: String { personId ?? email ?? name }
  public init(name: String, email: String? = nil, personId: String? = nil, brief: String? = nil) {
    self.name = name; self.email = email; self.personId = personId; self.brief = brief
  }
}

public struct LiveMeetingRef: Codable, Sendable, Hashable {
  public var id: String
  public var title: String?
  public var link: String
  public init(id: String, title: String?, link: String) { self.id = id; self.title = title; self.link = link }
}

public struct LiveSessionInfo: Codable, Sendable, Hashable {
  public var id: String
  public var startedAt: String
  public var state: String
  public var lang: String
  public var app: String?
  public var event: LiveEventInfo?
  public var people: [LivePerson]
  public var lastSeq: Int
  public var meeting: LiveMeetingRef?
  /// How many segments the gateway holds for the call (gateways from before 2026-11-25 leave it out).
  public var stored: Int?
  /// In the answer to a resume: the call's questions as the gateway has them now (gateways from before 2026-12-04
  /// leave it out), so the app can show an answer that went to the socket it lost, or say that one is gone.
  public var answers: [LiveAnswerState]?
  /// "call" (me and them) or "room" (in person, one microphone); gateways from before rooms leave it out (a call).
  public var mode: String?
  public init(id: String, startedAt: String = "", state: String = "open", lang: String = "auto", app: String? = nil, event: LiveEventInfo? = nil,
              people: [LivePerson] = [], lastSeq: Int = 0, meeting: LiveMeetingRef? = nil, stored: Int? = nil, mode: String? = nil) {
    self.id = id; self.startedAt = startedAt; self.state = state; self.lang = lang; self.app = app; self.event = event
    self.people = people; self.lastSeq = lastSeq; self.meeting = meeting; self.stored = stored; self.mode = mode
  }
}

/// A question of the call as the gateway remembers it: its latest state and, once done, its answer.
public struct LiveAnswerState: Codable, Sendable, Hashable {
  public var id: String
  public var state: String
  public var text: String?
  public var quotes: [LiveQuote]?
  public var error: String?
  public init(id: String, state: String, text: String? = nil, quotes: [LiveQuote]? = nil, error: String? = nil) {
    self.id = id; self.state = state; self.text = text; self.quotes = quotes; self.error = error
  }
}

/// The live answers' "[mm:ss]" citations (feature: live.session): the gateway's bot cites the moments it relies on, and
/// the quotes under the answer show them, so the Mac's panel and the iPhone's card read the answer without the marks.
public enum LiveCitations {
  /// The answer without its "[mm:ss]" / "[h:mm:ss]" marks (and the space before each).
  public static func plain(_ s: String) -> String {
    s.replacingOccurrences(of: #"\s*\[\d{1,2}:\d{2}(:\d{2})?\]"#, with: "", options: .regularExpression)
  }
}

/// A moment an answer relies on: when (seconds from the start), who, what.
public struct LiveQuote: Codable, Sendable, Hashable {
  public var t: Double
  public var speaker: LiveSpeaker
  public var text: String
  public init(t: Double, speaker: LiveSpeaker, text: String) { self.t = t; self.speaker = speaker; self.text = text }
}

/// One finished piece of the transcript as the gateway stores it.
public struct LiveSegment: Codable, Sendable, Hashable, Identifiable {
  public var seq: Int
  public var speaker: LiveSpeaker
  public var t0: Double
  public var t1: Double
  public var text: String
  public var lang: String?
  public var id: Int { seq }
  public init(seq: Int, speaker: LiveSpeaker, t0: Double, t1: Double, text: String, lang: String? = nil) {
    self.seq = seq; self.speaker = speaker; self.t0 = t0; self.t1 = t1; self.text = text; self.lang = lang
  }
}

/// The live panel's one-tap asks (like Fireflies' Live Assist). The gateway turns each into its own instruction for
/// the bot; for catch-up it takes the last minute of the transcript by the segments' timestamps.
public enum LiveQuickAction: String, CaseIterable, Sendable, Codable, Hashable {
  /// 3–5 sharp questions he could ask next (the conversation so far and what is known about the attendees).
  case questions
  /// What was said in the last ~60 s, in 2–3 lines.
  case catchup
  /// A short running summary and the decisions so far.
  case summary
  /// Who owes what so far.
  case actions
}

/// What the app sends. Every case carries text and numbers only.
public enum LiveOutFrame: Sendable, Equatable {
  /// `mode`: "room" for an in-person meeting (the gateway's default is "call").
  case start(id: String, lang: String, app: String?, event: LiveEventInfo?, mode: String? = nil)
  case resume(id: String, session: String)
  case segment(session: String, LiveSegment)
  case lang(session: String, lang: String)
  case ask(id: String, session: String, question: String, voice: Bool)
  /// A quick action: `question` is its label as the card shows it (the language of the app).
  case quick(id: String, session: String, action: LiveQuickAction, question: String)
  /// `count`: how many segments the app made for the call; the gateway ends it only once it has them all (409 until then).
  case end(id: String, session: String, discard: Bool, count: Int? = nil)

  /// The JSON text frame (keys sorted, so equal frames are equal strings).
  public func json() -> String {
    var o: [String: Any]
    switch self {
    case let .start(id, lang, app, event, mode):
      o = ["type": "live.start", "id": id, "lang": lang]
      if let app { o["app"] = app }
      if let mode { o["mode"] = mode }
      if let event, let d = try? JSONEncoder().encode(event), let e = try? JSONSerialization.jsonObject(with: d) { o["event"] = e }
    case let .resume(id, session):
      o = ["type": "live.resume", "id": id, "session": session]
    case let .segment(session, s):
      o = ["type": "live.segment", "session": session, "seq": s.seq, "speaker": s.speaker.rawValue, "t0": Self.round(s.t0), "t1": Self.round(max(s.t1, s.t0)), "text": String(s.text.prefix(2000))]
      if let l = s.lang { o["lang"] = l }
    case let .lang(session, lang):
      o = ["type": "live.lang", "session": session, "lang": lang]
    case let .ask(id, session, question, voice):
      o = ["type": "live.ask", "id": id, "session": session, "question": String(question.prefix(1000)), "via": voice ? "voice" : "typed"]
    case let .quick(id, session, action, question):
      o = ["type": "live.ask", "id": id, "session": session, "action": action.rawValue, "question": String(question.prefix(1000)), "via": "typed"]
    case let .end(id, session, discard, count):
      o = ["type": "live.end", "id": id, "session": session, "discard": discard]
      if let count { o["count"] = count }
    }
    let d = (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  static func round(_ x: Double) -> Double { (max(0, x) * 100).rounded() / 100 }
}

/// What the gateway sends.
public enum LiveInFrame: Sendable, Equatable {
  case started(id: String?, session: LiveSessionInfo)
  case context(session: String, event: LiveEventInfo?, people: [LivePerson])
  /// The segments the gateway has stored since its last ack (a gap stays unacknowledged and is sent again).
  case ack(seqs: [Int])
  case answer(id: String, state: String, text: String?, quotes: [LiveQuote], error: String?)
  case ended(id: String?, state: String, session: LiveSessionInfo?)
  case error(id: String?, of: String?, status: Int, message: String, retryAfterMs: Int?)
  case unknown(String)

  public static func decode(_ text: String) -> LiveInFrame? {
    guard let data = text.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = o["type"] as? String else { return nil }
    func sub<T: Decodable>(_ k: String, _ t: T.Type) -> T? {
      guard let v = o[k], !(v is NSNull), let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
      return try? JSONDecoder().decode(T.self, from: d)
    }
    switch type {
    case "live.started":
      guard let s = sub("session", LiveSessionInfo.self) else { return nil }
      return .started(id: o["id"] as? String, session: s)
    case "live.context":
      return .context(session: o["session"] as? String ?? "", event: sub("event", LiveEventInfo.self), people: sub("people", [LivePerson].self) ?? [])
    case "live.ack":
      if let seqs = o["seqs"] as? [Int] { return .ack(seqs: seqs) }
      return (o["seq"] as? Int).map { .ack(seqs: [$0]) }
    case "live.answer":
      guard let id = o["id"] as? String, let state = o["state"] as? String else { return nil }
      return .answer(id: id, state: state, text: o["text"] as? String, quotes: sub("quotes", [LiveQuote].self) ?? [], error: o["error"] as? String)
    case "live.ended":
      return .ended(id: o["id"] as? String, state: o["state"] as? String ?? "", session: sub("session", LiveSessionInfo.self))
    case "live.error":
      return .error(id: o["id"] as? String, of: o["of"] as? String, status: o["status"] as? Int ?? 0, message: o["error"] as? String ?? "", retryAfterMs: o["retryAfterMs"] as? Int)
    default:
      return .unknown(type)
    }
  }
}
