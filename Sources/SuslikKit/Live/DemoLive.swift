import Foundation

// feature: live.session
/// The demo's live assistant: a scripted gateway behind the real LiveClient (start, acks, streamed answers, the end
/// with the gateway's rule that under 20 words make no meeting) and a scripted in-person meeting to transcribe. Nothing
/// leaves the device and no microphone is used: the demo works without a server, and the captures show a transcript.
public enum DemoLive {
  /// The scripted meeting: seconds from the start, then what was said (everyone in one transcript, as in the room).
  public static let script: [(at: Double, text: String)] = [
    (1.0, "Thanks for coming in. Let's go through the plan for the pilot before Friday."),
    (4.5, "Sure. The supplier confirmed the first batch ships on the twelfth."),
    (8.0, "Good. Jan, can you send the order form to finance today?"),
    (11.0, "Yes, I'll do it after this meeting."),
    (14.0, "And the budget stays at forty thousand for the first quarter."),
    (17.5, "Agreed. Let's check in again next Tuesday at ten."),
    (21.0, "One more thing: Marcus asked for the test results by Monday."),
    (24.5, "I'll ask the lab and copy him on the email."),
  ]

  /// The meeting the demo's saved call becomes (one of the demo's meetings, so it opens).
  public static let meeting = LiveMeetingRef(id: "rec_coffee", title: "Coffee with Jan", link: "suslik://meeting/rec_coffee")

  /// How long the demo's server takes to write a saved meeting, in seconds (the captures of a meeting finishing and of
  /// one still saving make it longer; set before the meeting starts).
  nonisolated(unsafe) public static var saveTime: Double = 1.2

  /// What the demo answers to any question (the real one comes from the transcript and memory).
  static func answer(_ question: String) -> String {
    "So far: the first batch ships on the twelfth [00:04], Jan sends the order form to finance today [00:08], and the budget stays at forty thousand for the first quarter [00:14]."
  }
}

/// The scripted gateway (DemoLive): one connection per connect, as the real socket.
public struct DemoLiveTransport: LiveTransport {
  public init() {}
  public func connect() async throws -> LiveConnection { DemoLiveConnection() }
}

final class DemoLiveConnection: LiveConnection, @unchecked Sendable {
  private let lock = NSLock()
  private let inbox: AsyncStream<String>
  private let cont: AsyncStream<String>.Continuation
  private var words = 0
  private var lang = "en"

  init() {
    (inbox, cont) = AsyncStream.makeStream(of: String.self)
  }

  func send(_ text: String) async throws {
    guard let data = text.data(using: .utf8),
          let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = o["type"] as? String else { return }
    let id = o["id"] as? String
    switch type {
    case "live.start", "live.resume":
      if let l = o["lang"] as? String, l != "auto" { lang = l }
      reply(["type": "live.started", "id": id ?? "", "session": session(state: "open")])
    case "live.segment":
      let w = (o["text"] as? String ?? "").split(whereSeparator: \.isWhitespace).count
      lock.withLock { words += w }
      reply(["type": "live.ack", "seqs": [o["seq"] as? Int ?? 0]])
    case "live.ask":
      guard let id else { return }
      let full = DemoLive.answer(o["question"] as? String ?? "")
      let cut = full.index(full.startIndex, offsetBy: full.count / 2)
      Task {
        try? await Task.sleep(for: .milliseconds(400))
        self.reply(["type": "live.answer", "id": id, "state": "delta", "text": String(full[..<cut])])
        try? await Task.sleep(for: .milliseconds(500))
        self.reply(["type": "live.answer", "id": id, "state": "done", "text": full,
                    "quotes": [["t": 4.5, "speaker": "room", "text": "The supplier confirmed the first batch ships on the twelfth."]]])
      }
    case "live.end":
      let discard = o["discard"] as? Bool ?? false
      let enough = lock.withLock { words } >= 20
      let state = discard || !enough ? "discarded" : "saved"
      Task {
        // The gateway takes a moment to write the meeting.
        try? await Task.sleep(for: .seconds(state == "saved" ? DemoLive.saveTime : 0.3))
        self.reply(["type": "live.ended", "id": id ?? "", "state": state, "session": self.session(state: state, meeting: state == "saved")])
      }
    default:
      break
    }
  }

  private func session(state: String, meeting: Bool = false) -> [String: Any] {
    var s: [String: Any] = ["id": "demo-live", "startedAt": "", "state": state, "lang": lang, "app": "iPhone (in person)",
                            "people": [], "lastSeq": 0]
    if meeting { s["meeting"] = ["id": DemoLive.meeting.id, "title": DemoLive.meeting.title ?? "", "link": DemoLive.meeting.link] }
    return s
  }

  private func reply(_ o: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
    cont.yield(String(decoding: d, as: UTF8.self))
  }

  /// One reader at a time (the client's), as on the real socket.
  func receive() async throws -> String {
    for await s in inbox { return s }
    throw CancellationError()
  }

  func close() { cont.finish() }
}
