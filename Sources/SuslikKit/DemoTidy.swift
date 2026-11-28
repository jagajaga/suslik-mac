import Foundation

// feature: chats.folders.tidy
// feature: chats.tidy.hint
/// The demo's Tidy up (the gateway's src/tidy.js, in memory): a 🧳 Trips folder whose four Golvik chats are one group
/// (one pinned, so asked about; one with background work, so held back), a 💶 Finance folder with a group of two, a
/// combine that can still be undone, and a new chat that starts what "Golvik hotel" covers (its continue hint). Combine,
/// Not these, Undo and the hint work as on the server; the wording is the server's.
public struct DemoTidy {
  var groups: [TidyGroup] = []
  var recent: [TidyCombine] = []
  /// Groups combined here, by combine: Undo offers them again.
  var combinedGroups: [Int64: TidyGroup] = [:]
  /// Pinned chats a combine unpinned, by combine (Undo pins them again).
  var unpinned: [Int64: [Int64]] = [:]
  /// Combines by the tap's key (a tap sent twice makes one chat).
  var byKey: [String: Int64] = [:]
  var nextCombineId: Int64 = 2
  var computedAt: TimeInterval = 0

  var view: TidyView { TidyView(groups: groups, recent: recent, computedAt: computedAt, computing: false) }

  /// The folders the demo's Tidy up lives in.
  public static let tripsFolder: Int64 = 5
  public static let workFolder: Int64 = 6
  /// The new chat with the continue hint, and the chat it points to.
  public static let hintChat: Int64 = 129
  public static let hotelChat: Int64 = 121

  /// "2 days ago", as the server says it.
  static func ago(_ seconds: TimeInterval) -> String {
    let d = max(0, seconds)
    if d < 3600 { return "just now" }
    if d < 86_400 { return EnglishCount.of(Int((d / 3600).rounded()), "hour") + " ago" }
    return EnglishCount.of(Int((d / 86_400).rounded()), "day") + " ago"
  }

  /// The chats, their messages, the two folders and the view, as of [t] (seconds since 1970).
  static func seed(now t: TimeInterval) -> (chats: [Chat], messages: [Int64: [Message]], folders: [Folder], state: DemoTidy) {
    func av(_ e: String, _ c: String, _ col: String) -> Avatar { Avatar(emoji: e, category: c, color: col) }
    func me(_ id: Int64, _ chat: Int64, _ text: String, _ ago: Double) -> Message {
      var m = Message(id: id, chatId: chat, role: "user", text: text, date: t - ago, clientId: "demo-\(chat)-\(id)")
      m.delivery = "sent"
      return m
    }
    func bot(_ id: Int64, _ chat: Int64, _ text: String, _ ago: Double) -> Message {
      Message(id: id, chatId: chat, role: "assistant", text: text, date: t - ago)
    }
    let day = 86_400.0
    var messages: [Int64: [Message]] = [:]
    var chats: [Chat] = []
    func add(_ id: Int64, _ title: String, _ avatar: Avatar, _ list: [Message]) {
      messages[id] = list
      chats.append(Chat(id: id, title: title, updatedAt: list.last?.date ?? t, lastMessage: list.last, avatar: avatar))
    }
    add(120, "Flights to Golvik", av("✈️", "travel", "#21A0A0"), [
      me(1, 120, "Find flights from Oslo to Golvik on 3 March, back on the 6th.", 2 * day + 7_400),
      bot(2, 120, "Northair at 08:10 is the best fit: 55 min, €89 return with a bag. Skyway at 09:30 is €104. Shall I hold the Northair seats?", 2 * day + 7_200),
    ])
    add(121, "Golvik hotel", av("🏨", "travel", "#3E7BFA"), [
      me(1, 121, "A hotel in Golvik for 3–6 March, near the harbour, for two.", 2 * day + 600),
      bot(2, 121, "Harbour Lofts has a double for the three nights at €630, breakfast included, 4 min from the funicular. Booked on your card ending 4417.", 2 * day),
    ])
    add(122, "Dinner in Golvik", av("🍽️", "travel", "#E07A5F"), [
      me(1, 122, "Book dinner for two on the 4th, somewhere with fish, around 19:30.", 3 * day + 300),
      bot(2, 122, "Looking at Fjordvik Kitchen and Lindholm Grill; I'm checking their tables for the 4th in the background and will write when one is held.", 3 * day),
    ])
    add(123, "Golvik weather", av("🌦️", "travel", "#6C8EBF"), [
      me(1, 123, "What will the weather be in Golvik 3–6 March?", 4 * day + 200),
      bot(2, 123, "Mild and changeable: 14–18 °C, showers likely on two of the four days. Pack a rain jacket.", 4 * day),
    ])
    add(124, "Acme invoice #2291", av("🧾", "work", "#5B8DEF"), [
      me(1, 124, "Acme sent invoice #2291 for €49. What is it for?", 5 * day + 400),
      bot(2, 124, "It's the monthly fee for the Smart plan, October. It was taken from the main account on the 3rd.", 5 * day),
    ])
    add(125, "Was the Acme fee taken twice?", av("💶", "work", "#4F9D69"), [
      me(1, 125, "I see two €49 payments to Acme this month. Was the fee taken twice?", 6 * day + 300),
      bot(2, 125, "Only once: the second €49 is invoice #2291's refund being reversed. Nothing to do.", 6 * day),
    ])
    add(126, "Car insurance renewal", av("🚗", "personal", "#F2A541"), [
      bot(1, 126, """
        I combined 2 chats into this one. The originals are archived and linked below.

        **[Insurance quotes](suslik://chat/127)**
        Three quotes for the renewal; Fennel Mutual is €612 a year, €80 less than now.

        **[Car insurance documents](suslik://chat/128)**
        The current policy ends on 30 June; the green card is in the glovebox.

        Carry on here.
        """, day),
    ])
    add(127, "Insurance quotes", av("📄", "personal", "#7D5BA6"), [
      me(1, 127, "Get me three quotes for the car insurance renewal.", 9 * day),
      bot(2, 127, "Fennel Mutual €612, Harbour Direct €655, your current insurer €692 a year.", 9 * day - 60),
    ])
    add(128, "Car insurance documents", av("📁", "personal", "#7A8B99"), [
      me(1, 128, "When does the current car insurance end?", 11 * day),
      bot(2, 128, "On 30 June. The green card is in the glovebox; the PDF is in your mail from 1 July last year.", 11 * day - 60),
    ])
    add(129, "Hotel check-in time", av("💬", "other", "#5FB8A0"), [
      me(1, 129, "What time can we check in at the hotel in Golvik on the 3rd?", 320),
      bot(2, 129, "Check-in at Harbour Lofts starts at 15:00; they keep bags from 10:00 if you arrive early.", 300),
    ])
    for i in chats.indices {
      switch chats[i].id {
      case 121: chats[i].pinned = true; chats[i].pinOrder = 2
      case 122: chats[i].backgroundRunning = 1
      case 127, 128: chats[i].archived = true
      case hintChat:
        chats[i].continueHint = ContinueHint(chatId: hotelChat, title: "Golvik hotel",
                                             text: "This looks like “Golvik hotel” from \(ago(2 * day)). Continue there?",
                                             continueLabel: "Continue there", dismissLabel: "Not now")
      default: break
      }
    }
    let folders = [
      Folder(id: tripsFolder, title: "Trips", emoji: "🧳", position: 4, chatIds: [120, 121, 122, 123, hintChat]),
      Folder(id: workFolder, title: "Finance", emoji: "💶", position: 5, chatIds: [124, 125, 126]),
    ]
    func row(_ id: Int64, state: TidyChat.State = .ok, note: String = "", confirm: [String] = []) -> TidyChat {
      let c = chats.first { $0.id == id }!
      return TidyChat(id: id, title: c.title, updatedAt: c.updatedAt, when: ago(t - c.updatedAt), state: state, note: note, confirm: confirm,
                      checked: state != .blocked)
    }
    var state = DemoTidy()
    state.computedAt = t - 1_800
    state.groups = [
      TidyGroup(id: 1, folderIds: [tripsFolder], headline: "These 4 chats are all about the Golvik trip", about: "the Golvik trip",
                title: "Golvik trip", reason: "All plan the same 3–6 March trip: flights, hotel, dinner", score: 0.86,
                chats: [row(120), row(121, state: .ask, note: "Pinned: it will be unpinned and archived", confirm: ["pinned:121"]),
                        row(122, state: .blocked, note: "A background task is running here"), row(123)]),
      TidyGroup(id: 2, folderIds: [workFolder], headline: "These 2 chats are all about the Acme invoice", about: "the Acme invoice",
                title: "Acme invoice", reason: "Both about invoice #2291 and its €49 fee", score: 0.83, chats: [row(124), row(125)]),
    ]
    state.recent = [combine(id: 1, chatId: 126, title: "Car insurance renewal", sources: [127, 128], moved: false, at: t - day)]
    return (chats, messages, folders, state)
  }

  /// A combine in the server's words.
  static func combine(id: Int64, chatId: Int64, title: String, sources: [Int64], moved: Bool, at: TimeInterval) -> TidyCombine {
    let chats = EnglishCount.of(sources.count, "chat")
    return TidyCombine(id: id, chatId: chatId, title: title, sourceIds: sources, text: "Combined \(chats) into “\(title)”",
                       undo: TidyUndo(question: "Undo combining?",
                                      text: "The \(chats) come back from the archive\(moved ? " and the automations move back" : ""). What about the new chat?",
                                      removeLabel: "Remove the new chat", keepLabel: "Keep it too"),
                       createdAt: at)
  }
}

extension DemoBackend {
  private func offlineCheck() throws {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
  }

  private func emitTidy() { emit(.tidy(tidyDemo.view)) }

  private func index(_ chatId: Int64) throws -> Int {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    return i
  }

  public func createChat(title: String?, folderId: Int64?) async throws -> Chat {
    let c = try await createChat(title: title)
    if let folderId, let i = folderList.firstIndex(where: { $0.id == folderId }) {
      folderList[i].chatIds.append(c.id)
      emitFolders()
    }
    return c
  }

  public func tidy() async throws -> TidyView {
    try offlineCheck()
    return tidyDemo.view
  }

  public func combineTidy(_ r: TidyCombineRequest) async throws -> TidyCombineResult {
    try offlineCheck()
    if let id = tidyDemo.byKey[r.clientKey], let c = tidyDemo.recent.first(where: { $0.id == id }), let chat = chatList.first(where: { $0.id == c.chatId }) {
      return TidyCombineResult(combine: c, chat: chat)
    }
    guard let group = tidyDemo.groups.first(where: { $0.id == r.groupId }) else { throw GatewayError(status: 404, message: "Suggestion not found") }
    let ids = r.chatIds.reduce(into: [Int64]()) { if !$0.contains($1) { $0.append($1) } }
    guard ids.allSatisfy({ id in group.chats.contains { $0.id == id } }) else {
      throw GatewayError(status: 400, message: "Only chats of this suggestion can be combined")
    }
    guard ids.count >= 2 else { throw GatewayError(status: 400, message: "Pick two or more chats to combine") }
    let rows = ids.compactMap { id in group.chats.first { $0.id == id } }
    func refuse(_ message: String, _ extra: [String: Any]) -> GatewayError {
      var body = extra; body["error"] = message
      return GatewayError(status: 409, message: message, body: try? JSONSerialization.data(withJSONObject: body))
    }
    let blocked = rows.filter { $0.state == .blocked }
    if let b = blocked.first {
      throw refuse("“\(b.title)” can’t be combined now: \(b.note.prefix(1).lowercased() + b.note.dropFirst()). Uncheck it.",
                   ["blocked": blocked.map { ["chatId": $0.id, "note": $0.note] as [String: Any] }])
    }
    let agreed = Set(r.confirm)
    let missing = rows.flatMap { c in c.confirm.filter { !agreed.contains($0) }.map { ["token": $0, "chatId": c.id, "text": "\(c.title): \(c.note)"] as [String: Any] } }
    if !missing.isEmpty { throw refuse("Confirm first", ["confirm": missing]) }

    // One new chat whose first message is a digest per chat with a link to it, in the server's words (chat-merge.js
    // buildDigestContext; the server's digest is written by its model, the demo's is the chat's last answer).
    nextChatId += 1
    let now = Date().timeIntervalSince1970
    let digest = rows.map { c in
      let last = (msgs[c.id] ?? []).last { $0.fromBot }?.text ?? ""
      return "**[\(c.title)](suslik://chat/\(c.id))**\n\(Markdown.preview(last, limit: 140))"
    }
    let first = Message(id: 1, chatId: nextChatId, role: "assistant",
                        text: "I combined \(EnglishCount.of(rows.count, "chat")) into this one. The originals are archived and linked below.\n\n"
                          + digest.joined(separator: "\n\n") + "\n\nCarry on here.", date: now)
    let firstAvatar = chatList.first { $0.id == ids[0] }?.avatar ?? Avatar(emoji: "🧩", category: "other", color: "#8E7CC3")
    var chat = Chat(id: nextChatId, title: group.title, updatedAt: now, lastMessage: first, avatar: firstAvatar)
    chat.avatar.fileId = nil
    msgs[chat.id] = [first]
    chatList.insert(chat, at: 0)
    if let f = r.folderId, let i = folderList.firstIndex(where: { $0.id == f }) { folderList[i].chatIds.append(chat.id) }
    var pins: [Int64] = []
    for id in ids {
      let i = try index(id)
      if chatList[i].pinned { pins.append(id) }
      chatList[i].archived = true; chatList[i].pinned = false; chatList[i].pinOrder = 0
      emit(.chat(chatList[i]))
    }
    let c = DemoTidy.combine(id: tidyDemo.nextCombineId, chatId: chat.id, title: group.title, sources: ids, moved: false, at: now)
    tidyDemo.nextCombineId += 1
    tidyDemo.combinedGroups[c.id] = group
    tidyDemo.unpinned[c.id] = pins
    if !r.clientKey.isEmpty { tidyDemo.byKey[r.clientKey] = c.id }
    tidyDemo.groups.removeAll { $0.id == group.id }
    tidyDemo.recent.insert(c, at: 0)
    emit(.chat(chat))
    emitFolders()
    emitTidy()
    return TidyCombineResult(combine: c, chat: chat)
  }

  public func dismissTidy(groupId: Int64) async throws -> TidyView {
    try offlineCheck()
    guard tidyDemo.groups.contains(where: { $0.id == groupId }) || tidyDemo.combinedGroups.values.contains(where: { $0.id == groupId }) else {
      throw GatewayError(status: 404, message: "Suggestion not found")
    }
    tidyDemo.groups.removeAll { $0.id == groupId }
    emitTidy()
    return tidyDemo.view
  }

  public func undoTidy(combineId: Int64, keepNew: Bool) async throws -> TidyView {
    try offlineCheck()
    guard let c = tidyDemo.recent.first(where: { $0.id == combineId }) else { throw GatewayError(status: 404, message: "Nothing to undo") }
    let pins = tidyDemo.unpinned[combineId] ?? []
    for id in c.sourceIds {
      guard let i = chatList.firstIndex(where: { $0.id == id }) else { continue }
      chatList[i].archived = false
      if pins.contains(id) { chatList[i].pinned = true; chatList[i].pinOrder = 2 }
      emit(.chat(chatList[i]))
    }
    if !keepNew, chatList.contains(where: { $0.id == c.chatId }) {
      try await deleteChat(chatId: c.chatId)
      for i in folderList.indices { folderList[i].chatIds.removeAll { $0 == c.chatId } }
      emitFolders()
    }
    tidyDemo.recent.removeAll { $0.id == combineId }
    // The suggestion comes back as it was: he may want it another way.
    if let g = tidyDemo.combinedGroups.removeValue(forKey: combineId) {
      tidyDemo.groups.append(g)
      tidyDemo.groups.sort { $0.score > $1.score }
    }
    emitTidy()
    return tidyDemo.view
  }

  public func continueHint(chatId: Int64) async throws -> Chat {
    try offlineCheck()
    let i = try index(chatId)
    guard let hint = chatList[i].continueHint else { throw GatewayError(status: 404, message: "No hint here") }
    let t = try index(hint.chatId)
    // What he wrote here goes there, as his messages; this chat is archived.
    for m in (msgs[chatId] ?? []) where !m.fromBot {
      let id = (msgs[hint.chatId]?.last?.id ?? 0) + 1
      var copy = Message(id: id, chatId: hint.chatId, role: "user", text: m.text, date: Date().timeIntervalSince1970,
                         clientId: "hint-\(chatId)-\(m.id)", attachments: m.attachments)
      copy.delivery = "sent"
      msgs[hint.chatId, default: []].append(copy)
      chatList[t].lastMessage = copy
      chatList[t].updatedAt = copy.date
    }
    chatList[t].archived = false
    chatList[i].continueHint = nil
    chatList[i].archived = true
    chatList[i].pinned = false
    emit(.chat(chatList[i]))
    emit(.chat(chatList[t]))
    return chatList[t]
  }

  public func dismissHint(chatId: Int64) async throws -> Chat {
    try offlineCheck()
    let i = try index(chatId)
    guard chatList[i].continueHint != nil else { throw GatewayError(status: 404, message: "No hint here") }
    chatList[i].continueHint = nil
    emit(.chat(chatList[i]))
    return chatList[i]
  }
}
