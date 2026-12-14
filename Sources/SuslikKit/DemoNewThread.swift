import Foundation

/// The demo's "Continue in New Chat" (the gateway's src/new-thread.js, in memory): the new chat starts with a digest
/// (the "Trip to Golvik" chat has one written out, as the server's model would; any other chat gets the server's plain
/// digest, the owner's own first and last questions), joins the source chat's folders, links back, and the source chat
/// gets "→ Continued in …". "Trip to Golvik" has two automations: a price check that can move, and a morning forecast
/// that reports there in a way that can't.
public struct DemoNewThread: Sendable {
  /// Automations by the chat they report to.
  var automations: [Int64: [ThreadAutomation]] = [DemoNewThread.tripChat: [
    ThreadAutomation(id: "job-price", name: "Harbour Lofts price check", movable: true),
    ThreadAutomation(id: "job-weather", name: "Golvik forecast at 7:00", movable: false),
  ]]
  /// Continues made, by the click's key (a click sent twice makes one chat): (source chat, new chat, continue id).
  var byKey: [String: (source: Int64, chat: Int64, id: Int64)] = [:]
  /// New chat → the chat it continues.
  var sourceOf: [Int64: Int64] = [:]
  var nextId: Int64 = 1

  /// The chat the captures continue.
  public static let tripChat: Int64 = 102
  /// Its first message (the owner's question): where the captures continue from.
  public static let tripMessage: Int64 = 1

  /// The server's labels (src/chat-merge.js L_CONTINUE): the digest is the server's text.
  static let labels = (from: "Continued from", decided: "Decided", open: "Open", files: "Files", tail: "Carry on here.", to: "Continued in")
}

extension DemoBackend {
  public func continueChat(_ r: ContinueRequest) async throws -> ContinueResult {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard let si = chatList.firstIndex(where: { $0.id == r.chatId }) else {
      throw GatewayError(status: 404, message: "This conversation is not a Suslik chat, so it cannot be continued in a new chat from here.")
    }
    if let prior = threadDemo.byKey[r.clientKey], let chat = chatList.first(where: { $0.id == prior.chat }) {
      return ContinueResult(chat: chat, sourceChatId: prior.source, continueId: prior.id, automations: threadDemo.automations[prior.source] ?? [], reused: true)
    }
    let all = msgs[r.chatId] ?? []
    guard r.fromMessageId == 0 || all.contains(where: { $0.id == r.fromMessageId }) else { throw GatewayError(status: 404, message: "Message not found") }
    let part = all.filter { $0.id >= r.fromMessageId && !$0.streaming && (!$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !$0.attachments.isEmpty) }
    guard !part.isEmpty else { throw GatewayError(status: 409, message: "There is nothing in this chat to continue yet.") }
    // The server's digest model takes a moment: the app's progress shows meanwhile (not in the tests).
    if wordDelay > 0 { try? await Task.sleep(nanoseconds: 1_600_000_000) }

    let source = chatList[si]
    let L = DemoNewThread.labels
    let (title, summary, decided, open) = Self.digest(source: source, part: part)
    var files: [String] = []
    for m in part { for a in m.attachments where !files.contains(a.name) { files.append(a.name) } }
    var lines = ["\(L.from) **[\(source.displayTitle)](suslik://chat/\(source.id))**", "", summary]
    if !decided.isEmpty { lines.append("\(L.decided): \(decided.joined(separator: "; "))") }
    if !open.isEmpty { lines.append("\(L.open): \(open.joined(separator: "; "))") }
    if !files.isEmpty { lines.append("\(L.files): \(files.joined(separator: ", "))") }
    lines += ["", L.tail]

    nextChatId += 1
    let now = Date().timeIntervalSince1970
    let first = Message(id: 1, chatId: nextChatId, role: "assistant", text: lines.joined(separator: "\n"), date: now)
    var avatar = source.avatar
    avatar.fileId = nil
    var chat = Chat(id: nextChatId, title: title, updatedAt: now, lastMessage: first, avatar: avatar)
    chat.sourceChatIds = [source.id]
    chat.lastReadId = first.id
    msgs[chat.id] = [first]
    chatList.insert(chat, at: 0)
    for i in folderList.indices where folderList[i].chatIds.contains(source.id) { folderList[i].chatIds.append(chat.id) }

    // The source chat's pointer to the new one.
    let lineId = (all.map(\.id).max() ?? 0) + 1
    let line = Message(id: lineId, chatId: source.id, role: "assistant", text: "→ \(L.to) [\(title)](suslik://chat/\(chat.id))", date: now)
    msgs[source.id, default: []].append(line)
    // Found again: the new chat went in at the top, so the source chat moved down one.
    guard let at = chatList.firstIndex(where: { $0.id == source.id }) else { throw GatewayError(status: 404, message: "Chat not found") }
    chatList[at].lastMessage = line
    chatList[at].updatedAt = now

    let id = threadDemo.nextId
    threadDemo.nextId += 1
    if !r.clientKey.isEmpty { threadDemo.byKey[r.clientKey] = (source.id, chat.id, id) }
    threadDemo.sourceOf[chat.id] = source.id
    emit(.chat(chat))
    emit(.message(line))
    emit(.chat(chatList[at]))
    emitFolders()
    return ContinueResult(chat: chat, sourceChatId: source.id, continueId: id, automations: threadDemo.automations[source.id] ?? [])
  }

  public func moveThreadAutomations(sourceChatId: Int64, chatId: Int64, jobIds: [String]) async throws -> MovedAutomations {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard threadDemo.sourceOf[chatId] == sourceChatId else { throw GatewayError(status: 404, message: "That chat was not continued from this one") }
    let want = jobIds.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    guard !want.isEmpty else { throw GatewayError(status: 400, message: "jobIds required") }
    let bound = threadDemo.automations[sourceChatId] ?? []
    let pick = bound.filter { want.contains($0.id) }
    if let fixed = pick.first(where: { !$0.movable }) {
      throw GatewayError(status: 409, message: "Automation “\(fixed.name)” reports to this chat in a way that can’t be moved.")
    }
    guard pick.count == want.count else { throw GatewayError(status: 409, message: "That automation is not bound to this chat (any more).") }
    threadDemo.automations[sourceChatId] = bound.filter { !want.contains($0.id) }
    threadDemo.automations[chatId, default: []] += pick
    return MovedAutomations(moved: pick, chat: chatList.first { $0.id == chatId }, automations: threadDemo.automations[sourceChatId] ?? [])
  }

  /// The new chat's name and digest: written out for "Trip to Golvik" (as the server's model would), else the server's
  /// plain digest (the owner's first question, his last one still open) named after the source chat.
  static func digest(source: Chat, part: [Message]) -> (title: String, summary: String, decided: [String], open: [String]) {
    if source.id == DemoNewThread.tripChat {
      return ("Harbour Lofts booking",
              "A hotel in Golvik near the harbour for next weekend. Harbour Lofts fits best: rooftop sauna, 4 min from the funicular, €210 a night.",
              ["Harbour Lofts over the other two options"],
              ["Book it for Sat–Mon, or look at the other two first"])
    }
    let own = part.filter { !$0.fromBot && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    let first = own.first?.text ?? part.first { !$0.text.isEmpty }?.text ?? ""
    let last = own.count > 1 ? own.last?.text ?? "" : ""
    return (source.displayTitle, Markdown.preview(first, limit: 240), [], last.isEmpty ? [] : [Markdown.preview(last, limit: 200)])
  }
}

// MARK: - "Add your add-on" (the gateway's POST /api/v1/addons/chat; feature: addons.create_chat)

extension DemoBackend {
  /// The demo server's add-on chat: its name and its greeting (the server's words; the app never writes them).
  static let addonChatTitle = "New add-on"
  static let addonGreeting = "Hey! Describe what you want, and I'll make it an add-on: maybe a new connection, maybe a new function."

  /// A new chat, greeted, as the gateway makes it: `{"chatId": "<id>"}`. Each call is a new chat.
  func addonChat() throws -> Data {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    nextChatId += 1
    let now = Date().timeIntervalSince1970
    let first = Message(id: 1, chatId: nextChatId, role: "assistant", text: Self.addonGreeting, date: now)
    var chat = Chat(id: nextChatId, title: Self.addonChatTitle, updatedAt: now, lastMessage: first,
                    avatar: Avatar(emoji: "🧩", category: "other", color: "#5FB8A0"))
    chat.lastReadId = first.id
    msgs[chat.id] = [first]
    chatList.insert(chat, at: 0)
    emit(.chat(chat))
    emit(.message(first))
    return Data(#"{"chatId":"\#(chat.id)"}"#.utf8)
  }
}
