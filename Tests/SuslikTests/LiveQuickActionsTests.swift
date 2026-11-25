import AppKit
import Foundation
import Synchronization
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// The live panel's quick actions (owner, 2026-11-24, after Fireflies' Live Assist): four buttons at the top of the
/// call, each one click to a predefined ask on the call's session. feature: live.quick
@MainActor @Suite(.serialized) struct LiveQuickActionsTests {
  /// A gateway that starts the session, records what it is sent and answers every ask at once.
  final class Recorder: LiveTransport, LiveConnection, @unchecked Sendable {
    let sent = Mutex<[String]>([])
    let inbox: AsyncStream<String>
    let cont: AsyncStream<String>.Continuation
    init() { (inbox, cont) = AsyncStream.makeStream(of: String.self) }
    func connect() async throws -> LiveConnection { self }
    func send(_ text: String) async throws {
      sent.withLock { $0.append(text) }
      let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
      let id = o["id"] as? String ?? ""
      switch o["type"] as? String {
      case "live.start":
        cont.yield(#"{"type":"live.started","id":"\#(id)","session":{"id":"S","startedAt":"2026-11-24T10:00:00.000Z","state":"open","lang":"en","people":[],"lastSeq":0,"meeting":null}}"#)
      case "live.ask":
        cont.yield(#"{"type":"live.answer","id":"\#(id)","state":"done","text":"• Ann asked for the pilot price [00:05]","quotes":[{"t":5,"speaker":"them","text":"What is the pilot price?"}]}"#)
      default: break
      }
    }
    func receive() async throws -> String {
      for await s in inbox { return s }
      throw URLError(.networkConnectionLost)
    }
    func close() { cont.finish() }
    func asks() -> [[String: Any]] {
      sent.withLock { $0 }.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }.filter { $0["type"] as? String == "live.ask" }
    }
  }

  /// A listening controller on [gw], its answers fed back as the real one's are.
  static func listening(_ gw: Recorder) async throws -> LiveController {
    let live = LiveController()
    let client = LiveClient(transport: gw)
    _ = try await client.start(lang: "en", app: nil, event: nil)
    live.client = client
    live.phase = .listening
    live.startedAt = Date().addingTimeInterval(-90)
    Task { @MainActor in for await f in client.frames { live.handle(f) } }
    return live
  }

  @Test func theGridIsTheFourInLiveAssistOrder() {
    #expect(LiveQuickAction.grid == [.questions, .catchup, .summary, .actions])
    #expect(Set(LiveQuickAction.grid) == Set(LiveQuickAction.allCases))
  }

  /// Each button's title, grey detail and card question, in English; and the Russian the catalog has for each.
  @Test func eachActionHasItsOwnWords() throws {
    let en: [LiveQuickAction: (String, String?, String)] = [
      .questions: ("Suggest questions", nil, "Suggest questions"),
      .catchup: ("Catch up", "last 1 min", "Catch up (last 1 min)"),
      .summary: ("Summarize so far", nil, "Summarize so far"),
      .actions: ("Action items", nil, "Action items"),
    ]
    for a in LiveQuickAction.allCases {
      let (t, d, q) = try #require(en[a])
      #expect(a.title == t && a.detail == d && a.question == q, "\(a)")
    }
    #expect(Set(LiveQuickAction.allCases.map(\.symbol)).count == 4)
    for a in LiveQuickAction.allCases { #expect(NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil) != nil, "\(a.symbol)") }
    let ru = Self.russian
    #expect(ru("Suggest questions") == "Подсказать вопросы")
    #expect(ru("Catch up") == "Что я пропустил" && ru("last 1 min") == "1 мин")
    #expect(ru("Catch up (last 1 min)") == "Что я пропустил (последняя минута)")
    #expect(ru("Summarize so far") == "Итоги на сейчас")
    #expect(ru("Action items") == "Задачи")
    for a in LiveQuickAction.allCases { #expect(ru(a.help) != nil, "no Russian for \(a.help)") }
  }

  /// Every button sends its own action with its label as the question, and the card that appears is that action's.
  @Test func eachButtonRoutesToItsAction() async throws {
    let gw = Recorder()
    let live = try await Self.listening(gw)
    for a in LiveQuickAction.grid {
      await live.quick(a)?.value
      let sent = try #require(gw.asks().last)
      #expect(sent["action"] as? String == a.rawValue, "\(a)")
      #expect(sent["question"] as? String == a.question, "\(a)")
      #expect(sent["via"] as? String == "typed")
      #expect(live.answers.first?.action == a && live.answers.first?.question == a.question && live.answers.first?.voice == false)
    }
    #expect(gw.asks().map { $0["action"] as? String } == ["questions", "catchup", "summary", "actions"])
    // The answers stream into their own cards.
    for _ in 0..<200 where live.answers.contains(where: { $0.state != "done" }) { try await Task.sleep(for: .milliseconds(10)) }
    #expect(live.answers.allSatisfy { $0.state == "done" && $0.text.hasPrefix("• ") && $0.quotes.count == 1 })
  }

  /// Not listening: nothing to ask about, nothing sent, no card.
  @Test func nothingIsSentWhenNotListening() async throws {
    let gw = Recorder()
    let live = try await Self.listening(gw)
    live.phase = .ending
    #expect(live.quick(.summary) == nil as Task<Void, Never>?)
    let fresh = LiveController()
    #expect(fresh.quick(.catchup) == nil as Task<Void, Never>?)
    #expect(gw.asks().isEmpty && live.answers.isEmpty)
  }

  // MARK: the catalog

  nonisolated(unsafe) static let catalog: [String: Any] = {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/Suslik/Resources/Localizable.xcstrings")
    let d = (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    return d?["strings"] as? [String: Any] ?? [:]
  }()

  /// The Russian the string catalog has for [key].
  nonisolated static func russian(_ key: String) -> String? {
    ((((catalog[key] as? [String: Any])?["localizations"] as? [String: Any])?["ru"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
  }

  /// The buttons' titles in Russian (tests have no localized bundle: the panel takes them through the environment).
  nonisolated static func russianTitles(_ a: LiveQuickAction) -> (String, String?) {
    (russian(a.title) ?? a.title, a.detail.map { russian($0) ?? $0 })
  }
}

/// A transport that never connects: a controller that looks connected in pictures, for the snapshot samples.
struct IdleLiveTransport: LiveTransport {
  func connect() async throws -> LiveConnection { throw URLError(.notConnectedToInternet) }
}
