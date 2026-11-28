import Foundation

// feature: chats.folders.tidy
// Tidy up (gateway docs/API.md "Tidy up: similar chats", src/tidy.js): chats in a folder about one matter ("These 4
// chats are all about the Golvik trip"), combined into one chat when the owner says so. The server works out the groups
// in the background and words everything shown (headlines, reasons, what holds a chat back, the questions to confirm,
// the undo question); the apps keep its last answer (offline first) and only render and send.

/// One chat of a group, as the server sees it now: free to combine (`ok`), combined once the owner confirms (`ask`: a
/// pinned chat, an automation that moves), or held back (`blocked`: a live call, background work running).
public struct TidyChat: Codable, Hashable, Sendable, Identifiable {
  public enum State: String, Codable, Sendable { case ok, ask, blocked }
  public var id: Int64
  public var title: String = ""
  public var updatedAt: TimeInterval = 0
  /// "2 days ago", the server's words.
  public var when: String = ""
  public var state: State = .ok
  /// Why it is held back or what combining does to it ("Pinned: it will be unpinned and archived"); empty when nothing.
  public var note: String = ""
  /// What the owner agrees to by combining it (`ask`): sent back with the combine.
  public var confirm: [String] = []
  /// Ticked at first (a held-back chat never is).
  public var checked: Bool = true

  public init(id: Int64, title: String, updatedAt: TimeInterval = 0, when: String = "", state: State = .ok, note: String = "",
              confirm: [String] = [], checked: Bool = true) {
    self.id = id; self.title = title; self.updatedAt = updatedAt; self.when = when; self.state = state; self.note = note
    self.confirm = confirm; self.checked = checked
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    updatedAt = (try? c.decode(TimeInterval.self, forKey: .updatedAt)) ?? 0
    when = (try? c.decode(String.self, forKey: .when)) ?? ""
    checked = (try? c.decode(Bool.self, forKey: .checked)) ?? true
    // A state this app does not know yet: held back unless the server ticks it.
    let raw = (try? c.decode(String.self, forKey: .state)) ?? "ok"
    state = State(rawValue: raw) ?? (checked ? .ok : .blocked)
    note = (try? c.decode(String.self, forKey: .note)) ?? ""
    confirm = (try? c.decode([String].self, forKey: .confirm)) ?? []
  }

  /// Whether the owner can tick it.
  public var selectable: Bool { state != .blocked }
}

/// A group of chats about one matter, offered in each folder of `folderIds`.
public struct TidyGroup: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  /// The folders holding two or more of its chats: the group is offered there.
  public var folderIds: [Int64] = []
  public var chatIds: [Int64] = []
  /// "These 4 chats are all about the Golvik trip"
  public var headline: String = ""
  public var about: String = ""
  /// The combined chat's name.
  public var title: String = ""
  /// One line: why they belong together.
  public var reason: String = ""
  public var score: Double = 0
  public var chats: [TidyChat] = []

  public init(id: Int64, folderIds: [Int64], headline: String, about: String = "", title: String, reason: String, score: Double = 0, chats: [TidyChat]) {
    self.id = id; self.folderIds = folderIds; self.chatIds = chats.map(\.id); self.headline = headline; self.about = about
    self.title = title; self.reason = reason; self.score = score; self.chats = chats
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    folderIds = (try? c.decode([Int64].self, forKey: .folderIds)) ?? []
    chats = (try? c.decode([TidyChat].self, forKey: .chats)) ?? []
    chatIds = (try? c.decode([Int64].self, forKey: .chatIds)) ?? chats.map(\.id)
    headline = (try? c.decode(String.self, forKey: .headline)) ?? ""
    about = (try? c.decode(String.self, forKey: .about)) ?? ""
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    score = (try? c.decode(Double.self, forKey: .score)) ?? 0
  }

  /// The chats ticked as the server offers them.
  public var initiallyChecked: Set<Int64> { Set(chats.filter { $0.checked && $0.selectable }.map(\.id)) }
}

/// What Undo asks, in the server's words.
public struct TidyUndo: Codable, Hashable, Sendable {
  public var question: String = ""
  public var text: String = ""
  public var removeLabel: String = ""
  public var keepLabel: String = ""

  public init(question: String, text: String, removeLabel: String, keepLabel: String) {
    self.question = question; self.text = text; self.removeLabel = removeLabel; self.keepLabel = keepLabel
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    question = (try? c.decode(String.self, forKey: .question)) ?? ""
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    removeLabel = (try? c.decode(String.self, forKey: .removeLabel)) ?? ""
    keepLabel = (try? c.decode(String.self, forKey: .keepLabel)) ?? ""
  }
}

/// Chats combined into one, which can be undone for a while ("Combined 3 chats into “Golvik trip”").
public struct TidyCombine: Codable, Hashable, Sendable, Identifiable {
  public var id: Int64
  /// The new chat.
  public var chatId: Int64 = 0
  public var title: String = ""
  /// The chats it was made from (archived until Undo).
  public var sourceIds: [Int64] = []
  public var text: String = ""
  public var undo = TidyUndo(question: "", text: "", removeLabel: "", keepLabel: "")
  public var createdAt: TimeInterval = 0

  public init(id: Int64, chatId: Int64, title: String, sourceIds: [Int64], text: String, undo: TidyUndo, createdAt: TimeInterval = 0) {
    self.id = id; self.chatId = chatId; self.title = title; self.sourceIds = sourceIds; self.text = text; self.undo = undo
    self.createdAt = createdAt
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    chatId = (try? c.decode(Int64.self, forKey: .chatId)) ?? 0
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    sourceIds = (try? c.decode([Int64].self, forKey: .sourceIds)) ?? []
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    undo = (try? c.decode(TidyUndo.self, forKey: .undo)) ?? TidyUndo(question: "", text: "", removeLabel: "", keepLabel: "")
    createdAt = (try? c.decode(TimeInterval.self, forKey: .createdAt)) ?? 0
  }
}

/// GET /api/v1/tidy and the live `tidy` event: every group waiting for the owner, and the combines he can still undo.
public struct TidyView: Codable, Hashable, Sendable {
  public var groups: [TidyGroup] = []
  public var recent: [TidyCombine] = []
  public var computedAt: TimeInterval = 0
  public var computing = false

  public init(groups: [TidyGroup] = [], recent: [TidyCombine] = [], computedAt: TimeInterval = 0, computing: Bool = false) {
    self.groups = groups; self.recent = recent; self.computedAt = computedAt; self.computing = computing
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    groups = (try? c.decode([TidyGroup].self, forKey: .groups)) ?? []
    recent = (try? c.decode([TidyCombine].self, forKey: .recent)) ?? []
    computedAt = (try? c.decode(TimeInterval.self, forKey: .computedAt)) ?? 0
    computing = (try? c.decode(Bool.self, forKey: .computing)) ?? false
  }

  /// The groups offered in a folder: those whose `folderIds` name it. None outside a folder (All Chats, Archive).
  public func groups(in folderId: Int64?) -> [TidyGroup] {
    guard let folderId else { return [] }
    return groups.filter { $0.folderIds.contains(folderId) }
  }

  /// The view as the event or the answer carries it; nil when it is not one.
  public static func decode(_ data: Data) -> TidyView? { try? JSONDecoder().decode(TidyView.self, from: data) }
}

// feature: chats.tidy.hint
/// "This looks like “Golvik hotel” from 2 days ago. Continue there?" on a new chat whose first message matches a
/// recent one (Chat.continueHint).
public struct ContinueHint: Codable, Hashable, Sendable {
  /// The earlier chat.
  public var chatId: Int64
  public var title: String = ""
  public var text: String = ""
  public var continueLabel: String = ""
  public var dismissLabel: String = ""

  public init(chatId: Int64, title: String, text: String, continueLabel: String, dismissLabel: String) {
    self.chatId = chatId; self.title = title; self.text = text; self.continueLabel = continueLabel; self.dismissLabel = dismissLabel
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    continueLabel = (try? c.decode(String.self, forKey: .continueLabel)) ?? ""
    dismissLabel = (try? c.decode(String.self, forKey: .dismissLabel)) ?? ""
  }
}

/// Something the owner has to agree to before combining (a 409's `confirm`).
public struct TidyConfirm: Codable, Hashable, Sendable {
  public var token: String
  public var chatId: Int64 = 0
  /// "Golvik hotel: Pinned: it will be unpinned and archived"
  public var text: String = ""
  public init(token: String, chatId: Int64, text: String) { self.token = token; self.chatId = chatId; self.text = text }
}

/// A chat that cannot be combined now (a 409's `blocked`).
public struct TidyBlocked: Codable, Hashable, Sendable {
  public var chatId: Int64
  public var note: String = ""
  public init(chatId: Int64, note: String) { self.chatId = chatId; self.note = note }
}

/// POST /api/v1/tidy/groups/:id/combine: the ticked chats, the folder it was opened in (the new chat goes there), what
/// the owner agreed to, the app's language for the digests, and a key made once per tap (also the Idempotency-Key
/// header: a tap sent twice makes one chat).
public struct TidyCombineRequest: Sendable, Equatable {
  public var groupId: Int64
  public var chatIds: [Int64]
  public var folderId: Int64?
  public var confirm: [String]
  public var lang: String
  public var clientKey: String

  public init(groupId: Int64, chatIds: [Int64], folderId: Int64?, confirm: [String], lang: String, clientKey: String) {
    self.groupId = groupId; self.chatIds = chatIds; self.folderId = folderId; self.confirm = confirm; self.lang = lang
    self.clientKey = clientKey
  }

  /// The request for [group] with [checked] ticked: its chats in the group's order (held-back ones never), the tokens of
  /// the ticked chats the owner [confirmed], each once.
  public static func make(_ group: TidyGroup, checked: Set<Int64>, folderId: Int64?, confirmed: Set<String>,
                          lang: String = TidyCombineRequest.appLanguage, clientKey: String = UUID().uuidString) -> TidyCombineRequest {
    let picked = group.chats.filter { checked.contains($0.id) && $0.selectable }
    var seen = Set<String>()
    let tokens = picked.flatMap(\.confirm).filter { confirmed.contains($0) && seen.insert($0).inserted }
    return TidyCombineRequest(groupId: group.id, chatIds: picked.map(\.id), folderId: folderId, confirm: tokens, lang: lang, clientKey: clientKey)
  }

  /// "ru" when the app speaks Russian, else "en" (the digests' language).
  public static var appLanguage: String {
    let lang = Bundle.main.preferredLocalizations.first ?? Locale.current.language.languageCode?.identifier ?? "en"
    return lang.hasPrefix("ru") ? "ru" : "en"
  }

  public var path: String { "api/v1/tidy/groups/\(groupId)/combine" }

  public var json: [String: Any] {
    var body: [String: Any] = ["chatIds": chatIds, "confirm": confirm, "lang": lang, "clientKey": clientKey]
    if let folderId { body["folderId"] = folderId }
    return body
  }
}

/// What the server answers a combine with: the combine (for Undo) and the new chat, to open.
public struct TidyCombineResult: Sendable, Equatable {
  public var combine: TidyCombine
  public var chat: Chat
  public init(combine: TidyCombine, chat: Chat) { self.combine = combine; self.chat = chat }
}

/// Why the server refused a combine (409): something to confirm first, or chats that are held back.
public enum TidyRefusal: Sendable, Equatable {
  case confirm([TidyConfirm])
  case blocked([TidyBlocked])

  public init?(_ e: GatewayError) {
    guard e.status == 409, let body = e.body,
          let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
    func sub<T: Decodable>(_ key: String, _ t: T.Type) -> T? {
      guard let v = obj[key], let d = try? JSONSerialization.data(withJSONObject: v) else { return nil }
      return try? JSONDecoder().decode(T.self, from: d)
    }
    if let c = sub("confirm", [TidyConfirm].self), !c.isEmpty { self = .confirm(c) }
    else if let b = sub("blocked", [TidyBlocked].self), !b.isEmpty { self = .blocked(b) }
    else { return nil }
  }
}

/// How a combine ended, for the screen: done (open the new chat), more to confirm, or a sentence to show.
public enum TidyOutcome: Sendable, Equatable {
  case combined(TidyCombine, Chat)
  case confirm([TidyConfirm])
  case failed(String)
}

/// What the owner tried while the server could not be reached (the app's own words: the server says nothing then).
public enum TidyOffline {
  case combine, dismiss, undo, hint

  public var message: String {
    switch self {
    case .combine: String(localized: "Combining needs the server, and you're offline. Try again when you're back online.")
    case .dismiss: String(localized: "Turning these down needs the server, and you're offline. Try again when you're back online.")
    case .undo: String(localized: "Undoing needs the server, and you're offline. Try again when you're back online.")
    case .hint: String(localized: "This needs the server, and you're offline. Try again when you're back online.")
    }
  }

  /// The sentence for [e]: the offline one when no answer came (offline, or the time limit), else the server's words.
  public func words(_ e: Error) -> String {
    if let g = e as? GatewayError { return g.isNetwork ? message : g.message }
    if e is URLError { return message }
    return e.localizedDescription
  }
}

extension Store {
  // MARK: Tidy up (feature: chats.folders.tidy)

  /// The groups offered in a folder (the Tidy up row shows only when there is one).
  public func tidyGroups(in folderId: Int64?) -> [TidyGroup] { tidy.groups(in: folderId) }

  /// Keeps the tidy view in [url] (Application Support/Suslik/tidy.json) and shows what is kept there at once; nil:
  /// memory only (demo launches, tests).
  public func useTidyCache(url: URL?) {
    tidyURL = url
    guard let url, let d = try? Data(contentsOf: url), let v = TidyView.decode(d) else { return }
    tidy = v
  }

  /// The server's view replaces the one held, on screen and on disk.
  func setTidy(_ v: TidyView) {
    if tidy != v { tidy = v }
    guard let url = tidyURL else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(v).write(to: url, options: .atomic)
  }

  /// GET /api/v1/tidy in the background (start, every reconnect). Out of reach: what is held stays. A server without
  /// Tidy up (501, 404): nothing to offer.
  public func loadTidy() async {
    do { setTidy(try await backend.tidy()) }
    catch let e as GatewayError where e.status == 501 || e.status == 404 { setTidy(TidyView()) }
    catch {}
  }

  /// Combine: the ticked chats of [group] into one chat in [folderId]. The server asks for confirmation (409) while
  /// anything ticked is unconfirmed; the screen asks the owner and calls this again with what he agreed to.
  public func combine(_ group: TidyGroup, checked: Set<Int64>, folderId: Int64?, confirmed: Set<String>) async -> TidyOutcome {
    let r = TidyCombineRequest.make(group, checked: checked, folderId: folderId, confirmed: confirmed)
    guard r.chatIds.count >= 2 else { return .failed(String(localized: "Pick two or more chats to combine.")) }
    do {
      let done = try await backend.combineTidy(r)
      combinedLocally(done, group: group, folderId: folderId)
      return .combined(done.combine, done.chat)
    } catch let e as GatewayError where TidyRefusal(e) != nil {
      if case .confirm(let list)? = TidyRefusal(e) { return .confirm(list) }
      return .failed(e.message)
    } catch {
      return .failed(TidyOffline.combine.words(error))
    }
  }

  /// What the lists look like once the server has combined: the new chat in the folder, the sources archived, the
  /// group gone and the combine on top of Recent (the server's events say the same a moment later).
  func combinedLocally(_ done: TidyCombineResult, group: TidyGroup, folderId: Int64?) {
    apply(.chat(done.chat))
    if let folderId, let i = folders.firstIndex(where: { $0.id == folderId }), !folders[i].chatIds.contains(done.chat.id) {
      folders[i].chatIds.append(done.chat.id)
    }
    let gone = Set(done.combine.sourceIds)
    var list = (chats + archived).map { c -> Chat in
      guard gone.contains(c.id) else { return c }
      var a = c; a.archived = true; a.pinned = false; a.pinOrder = 0; return a
    }
    if !list.contains(where: { $0.id == done.chat.id }) { list.append(done.chat) }
    place(list)
    var v = tidy
    v.groups.removeAll { $0.id == group.id }
    v.recent.removeAll { $0.id == done.combine.id }
    v.recent.insert(done.combine, at: 0)
    setTidy(v)
    tidyJustCombined = done.combine
  }

  /// "Not these": the group goes at once and is remembered by the server. Returns what to show when it could not be.
  public func dismissTidy(_ group: TidyGroup) async -> String? {
    let before = tidy
    var v = tidy
    v.groups.removeAll { $0.id == group.id }
    setTidy(v)
    do {
      setTidy(try await backend.dismissTidy(groupId: group.id))
      return nil
    } catch {
      setTidy(before)
      return TidyOffline.dismiss.words(error)
    }
  }

  /// Undo: the chats come back, the new one is removed unless [keepNew]. Returns what to show when it could not be.
  public func undoTidy(_ combine: TidyCombine, keepNew: Bool) async -> String? {
    do {
      let v = try await backend.undoTidy(combineId: combine.id, keepNew: keepNew)
      let back = Set(combine.sourceIds)
      var list = (chats + archived).map { c -> Chat in
        guard back.contains(c.id) else { return c }
        var a = c; a.archived = false; return a
      }
      if !keepNew { list.removeAll { $0.id == combine.chatId } }
      place(list)
      if !keepNew { for i in folders.indices { folders[i].chatIds.removeAll { $0 == combine.chatId } } }
      if tidyJustCombined?.id == combine.id { tidyJustCombined = nil }
      setTidy(v)
      return nil
    } catch {
      return TidyOffline.undo.words(error)
    }
  }

  /// "Combined 3 chats into …" closed.
  public func forgetJustCombined() { tidyJustCombined = nil }

  // MARK: the continue hint (feature: chats.tidy.hint)

  /// "Continue there": what he wrote here goes to the earlier chat, this one is archived. The earlier chat (to open), or
  /// what to show.
  public func continueHint(chatId: Int64) async -> Result<Chat, TidyFailure> {
    do {
      let target = try await backend.continueHint(chatId: chatId)
      apply(.chat(target))
      if var c = chat(chatId) {
        c.continueHint = nil; c.archived = true; c.pinned = false
        apply(.chat(c))
      }
      return .success(target)
    } catch {
      return .failure(TidyFailure(TidyOffline.hint.words(error)))
    }
  }

  /// "Not now": the hint goes at once; back with what to show when the server could not be told.
  public func dismissHint(chatId: Int64) async -> String? {
    guard let held = chat(chatId) else { return nil }
    var c = held; c.continueHint = nil
    apply(.chat(c))
    do {
      apply(.chat(try await backend.dismissHint(chatId: chatId)))
      return nil
    } catch {
      if var now = chat(chatId), now.continueHint == nil { now.continueHint = held.continueHint; apply(.chat(now)) }
      return TidyOffline.hint.words(error)
    }
  }
}

/// A sentence to show (a refused or unsent tidy action).
public struct TidyFailure: Error, Equatable, Sendable {
  public var message: String
  public init(_ message: String) { self.message = message }
}
