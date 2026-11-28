import Foundation

// feature: chats.new_thread
// "Continue in New Chat" on a message (gateway docs/API.md "New threads: continue in a new chat", src/new-thread.js):
// that message and what follows it continue in a new chat. The server makes the chat (the source chat's folders, a
// digest as its first bot message, linked back), adds "→ Continued in …" to the source chat (a normal `message` event)
// and lists the automations bound to the source chat. Movable ones move only when the owner says yes; the others stay.
// It needs the server: offline the apps say so and never queue it.

/// An automation (an OpenClaw cron job) that reports to the source chat. `movable`: it can report to the new chat
/// instead, once the owner says so; else it stays with the old chat.
public struct ThreadAutomation: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var name: String = ""
  public var movable = false

  public init(id: String, name: String, movable: Bool) { self.id = id; self.name = name; self.movable = movable }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    // The gateway's job ids are strings; a number is read as one.
    if let s = try? c.decode(String.self, forKey: .id) { id = s } else { id = String(try c.decode(Int64.self, forKey: .id)) }
    name = (try? c.decode(String.self, forKey: .name)) ?? ""
    movable = (try? c.decode(Bool.self, forKey: .movable)) ?? false
  }
}

/// POST /api/v1/chats/:id/continue: from [fromMessageId] on, the app's language for the digest, and a key made once
/// per click (also the Idempotency-Key header: a click sent twice makes one chat).
public struct ContinueRequest: Sendable, Equatable {
  public var chatId: Int64
  public var fromMessageId: Int64
  public var lang: String
  public var clientKey: String

  public init(chatId: Int64, fromMessageId: Int64, lang: String = TidyCombineRequest.appLanguage, clientKey: String = UUID().uuidString) {
    self.chatId = chatId; self.fromMessageId = fromMessageId; self.lang = lang; self.clientKey = clientKey
  }

  public var path: String { "api/v1/chats/\(chatId)/continue" }
  public var json: [String: Any] { ["fromMessageId": fromMessageId, "lang": lang, "clientKey": clientKey] }
}

/// What the server answers a continue with: the new chat (to open), the chat it continues, and the automations bound to
/// that chat. `reused`: the same key again, the same chat.
public struct ContinueResult: Sendable, Equatable {
  public var chat: Chat
  public var sourceChatId: Int64
  public var continueId: Int64
  public var automations: [ThreadAutomation]
  public var reused: Bool

  public init(chat: Chat, sourceChatId: Int64, continueId: Int64, automations: [ThreadAutomation], reused: Bool = false) {
    self.chat = chat; self.sourceChatId = sourceChatId; self.continueId = continueId; self.automations = automations; self.reused = reused
  }

  /// The answer's JSON; throws when it has no chat.
  public static func decode(_ data: Data) throws -> ContinueResult {
    struct Wire: Decodable {
      var chat: Chat
      var sourceChatId: Int64?
      var continueId: Int64?
      var automations: [ThreadAutomation]?
      var reused: Bool?
    }
    let w = try JSONDecoder().decode(Wire.self, from: data)
    return ContinueResult(chat: w.chat, sourceChatId: w.sourceChatId ?? w.chat.sourceChatIds.first ?? 0, continueId: w.continueId ?? 0,
                          automations: w.automations ?? [], reused: w.reused ?? false)
  }
}

/// POST /api/v1/chats/:id/continue/automations: the ones moved, the new chat as it is now, and what still reports to
/// the old chat.
public struct MovedAutomations: Sendable, Equatable {
  public var moved: [ThreadAutomation]
  public var chat: Chat?
  public var automations: [ThreadAutomation]

  public init(moved: [ThreadAutomation], chat: Chat?, automations: [ThreadAutomation]) {
    self.moved = moved; self.chat = chat; self.automations = automations
  }

  public static func decode(_ data: Data) throws -> MovedAutomations {
    struct Wire: Decodable {
      var moved: [ThreadAutomation]?
      var chat: Chat?
      var automations: [ThreadAutomation]?
      init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        moved = try? c.decode([ThreadAutomation].self, forKey: .moved)
        chat = try? c.decode(Chat.self, forKey: .chat)
        automations = try? c.decode([ThreadAutomation].self, forKey: .automations)
      }
      enum CodingKeys: String, CodingKey { case moved, chat, automations }
    }
    let w = try JSONDecoder().decode(Wire.self, from: data)
    return MovedAutomations(moved: w.moved ?? [], chat: w.chat, automations: w.automations ?? [])
  }
}

/// What a new chat still has to settle about the old chat's automations: the movable ones, asked one at a time (never
/// moved without his click), and the ones that stay, said once in a short note.
public struct NewThreadPlan: Sendable, Equatable {
  /// The new chat, and the chat it continues.
  public var chatId: Int64
  public var sourceChatId: Int64
  /// Movable automations not answered yet, in the server's order.
  public var asks: [ThreadAutomation]
  /// Automations that report to the old chat in a way that can't be moved.
  public var staying: [ThreadAutomation]

  public init(_ r: ContinueResult) {
    chatId = r.chat.id
    sourceChatId = r.sourceChatId
    asks = r.automations.filter(\.movable)
    staying = r.automations.filter { !$0.movable }
  }

  /// The question on screen now (nil once every movable one is answered).
  public var question: ThreadAutomation? { asks.first }

  /// Nothing to ask and nothing to say.
  public var isEmpty: Bool { asks.isEmpty && staying.isEmpty }

  /// "Automation “Price check” reports to the old chat. Move it to the new chat?"
  public static func question(_ a: ThreadAutomation) -> String {
    String(localized: "Automation “\(a.name)” reports to the old chat. Move it to the new chat?")
  }

  /// The short note for the ones that stay; nil when none does.
  public var stayNote: String? {
    guard let first = staying.first else { return nil }
    if staying.count == 1 { return String(localized: "Automation “\(first.name)” stays with the old chat.") }
    let names = staying.map { String(localized: "“\($0.name)”") }.formatted(.list(type: .and))
    return String(localized: "Automations \(names) stay with the old chat.")
  }

  /// [id] answered (moved, kept, or refused by the server): the next question comes.
  public mutating func answered(_ id: String) { asks.removeAll { $0.id == id } }
}

/// A sentence to show in a chat (the continue was refused, or not sent).
public struct NewThreadProblem: Sendable, Equatable {
  public var chatId: Int64
  public var text: String
  public init(chatId: Int64, text: String) { self.chatId = chatId; self.text = text }
}

/// The action needs the server: offline it says so, in the app's own words (the server says nothing then).
public enum NewThreadOffline {
  public static var message: String { String(localized: "Needs a connection to the server") }

  /// Refused before anything is sent while the app has no live connection (never queued).
  public static func refusal(live: Bool) -> String? { live ? nil : message }

  /// The sentence for [e]: the offline one when no answer came (offline, or the time limit), else the server's words.
  public static func words(_ e: Error) -> String {
    if let g = e as? GatewayError { return g.isNetwork ? message : g.message }
    if e is URLError { return message }
    return e.localizedDescription
  }
}

extension Store {
  // MARK: Continue in New Chat (feature: chats.new_thread)

  /// "Continue in New Chat" on [m]: the new chat's id, to open, or nil with what to show in [m]'s chat
  /// (`newThreadProblem`). Offline it is refused before anything is sent. While it runs the chat shows its progress
  /// (`newThreadStarting`); a second click meanwhile does nothing.
  public func startNewThread(from m: Message, clientKey: String = UUID().uuidString) async -> Int64? {
    let source = m.chatId
    guard m.id > 0, !newThreadStarting.contains(source) else { return nil }
    if let refusal = NewThreadOffline.refusal(live: live) {
      newThreadProblem = NewThreadProblem(chatId: source, text: refusal)
      return nil
    }
    newThreadStarting.insert(source)
    defer { newThreadStarting.remove(source) }
    do {
      let r = try await backend.continueChat(ContinueRequest(chatId: source, fromMessageId: m.id, clientKey: clientKey))
      startedLocally(r)
      return r.chat.id
    } catch {
      newThreadProblem = NewThreadProblem(chatId: source, text: NewThreadOffline.words(error))
      return nil
    }
  }

  /// The lists as the server's events will have them: the new chat listed, in every folder the source chat is in;
  /// its automations to ask about.
  func startedLocally(_ r: ContinueResult) {
    apply(.chat(r.chat))
    for i in folders.indices where folders[i].chatIds.contains(r.sourceChatId) && !folders[i].chatIds.contains(r.chat.id) {
      folders[i].chatIds.append(r.chat.id)
    }
    let plan = NewThreadPlan(r)
    newThreadPlans[r.chat.id] = plan.isEmpty ? nil : plan
  }

  /// Move: [a] reports to the new chat [chatId] from now on. nil when done, else what to show (the server's words, or
  /// the offline sentence). Either way the question is answered.
  public func moveThreadAutomation(_ a: ThreadAutomation, chatId: Int64) async -> String? {
    guard let plan = newThreadPlans[chatId] else { return nil }
    defer { answerThreadAutomation(a.id, chatId: chatId) }
    if let refusal = NewThreadOffline.refusal(live: live) { return refusal }
    do {
      let done = try await backend.moveThreadAutomations(sourceChatId: plan.sourceChatId, chatId: chatId, jobIds: [a.id])
      if let c = done.chat { apply(.chat(c)) }
      return nil
    } catch {
      return NewThreadOffline.words(error)
    }
  }

  /// Keep Here: [a] stays with the old chat; nothing is sent.
  public func keepThreadAutomation(_ a: ThreadAutomation, chatId: Int64) { answerThreadAutomation(a.id, chatId: chatId) }

  private func answerThreadAutomation(_ id: String, chatId: Int64) {
    guard var plan = newThreadPlans[chatId] else { return }
    plan.answered(id)
    newThreadPlans[chatId] = plan.isEmpty ? nil : plan
  }

  /// The note about the automations that stay, closed.
  public func forgetNewThreadNote(chatId: Int64) {
    guard var plan = newThreadPlans[chatId] else { return }
    plan.staying = []
    newThreadPlans[chatId] = plan.isEmpty ? nil : plan
  }

  /// The problem shown, dismissed.
  public func clearNewThreadProblem() { newThreadProblem = nil }
}
