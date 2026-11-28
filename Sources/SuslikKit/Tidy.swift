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
  // feature: chats.folders.tidy.background
  /// Its newest combine while it runs, for a while after it is done ("Combined into …", the group shown as it was when
  /// Combine was pressed) and once it failed (the group as it is now, with why and Retry); nil when none.
  public var job: TidyJob?

  public init(id: Int64, folderIds: [Int64], headline: String, about: String = "", title: String, reason: String, score: Double = 0, chats: [TidyChat],
              job: TidyJob? = nil) {
    self.id = id; self.folderIds = folderIds; self.chatIds = chats.map(\.id); self.headline = headline; self.about = about
    self.title = title; self.reason = reason; self.score = score; self.chats = chats; self.job = job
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
    job = try? c.decodeIfPresent(TidyJob.self, forKey: .job)
  }

  /// The chats ticked as the server offers them.
  public var initiallyChecked: Set<Int64> { Set(chats.filter { $0.checked && $0.selectable }.map(\.id)) }

  /// Waiting for the owner: no combine of it under way or just done (a failed one can be tried again).
  public var waiting: Bool { job.map { $0.state == .failed } ?? true }

  /// The usable chats of [checked], in the group's order.
  public func picked(_ checked: Set<Int64>) -> [TidyChat] { chats.filter { checked.contains($0.id) && $0.selectable } }
}

// feature: chats.folders.tidy.background
/// One group's combine on the server (`tidy_jobs`): queued, running its steps (the digests, the automations, the
/// originals archived), done (Undo with `combine`) or failed (nothing lost; Retry). `text` is the server's line for it.
public struct TidyJob: Codable, Hashable, Sendable, Identifiable {
  public enum State: String, Codable, Sendable { case queued, running, done, failed }
  public var id: Int64
  public var groupId: Int64 = 0
  public var state: State = .queued
  /// "queued", "summarising", "automations", "archiving", "done".
  public var step: String = ""
  /// "Summarising 3 chats…", "Combined into “Cabin trip”", "Couldn’t combine: …. Nothing was lost: …".
  public var text: String = ""
  /// The new chat (0 until it exists, or after a failure removed it).
  public var chatId: Int64 = 0
  public var title: String = ""
  public var chatIds: [Int64] = []
  public var combineId: Int64 = 0
  /// Once done: what Undo undoes.
  public var combine: TidyCombine?
  public var error: String = ""
  /// "Retry" once failed.
  public var retryLabel: String = ""
  public var createdAt: TimeInterval = 0
  public var updatedAt: TimeInterval = 0

  public init(id: Int64, groupId: Int64, state: State, step: String = "", text: String, chatId: Int64 = 0, title: String = "",
              chatIds: [Int64] = [], combine: TidyCombine? = nil, error: String = "", retryLabel: String = "",
              createdAt: TimeInterval = 0, updatedAt: TimeInterval = 0) {
    self.id = id; self.groupId = groupId; self.state = state; self.step = step; self.text = text; self.chatId = chatId
    self.title = title; self.chatIds = chatIds; self.combineId = combine?.id ?? 0; self.combine = combine; self.error = error
    self.retryLabel = retryLabel; self.createdAt = createdAt; self.updatedAt = updatedAt
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    groupId = (try? c.decode(Int64.self, forKey: .groupId)) ?? 0
    // A state this app does not know yet: still under way (the next view says more).
    state = State(rawValue: (try? c.decode(String.self, forKey: .state)) ?? "") ?? .running
    step = (try? c.decode(String.self, forKey: .step)) ?? ""
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    chatId = (try? c.decode(Int64.self, forKey: .chatId)) ?? 0
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    chatIds = (try? c.decode([Int64].self, forKey: .chatIds)) ?? []
    combineId = (try? c.decode(Int64.self, forKey: .combineId)) ?? 0
    combine = try? c.decodeIfPresent(TidyCombine.self, forKey: .combine)
    error = (try? c.decode(String.self, forKey: .error)) ?? ""
    retryLabel = (try? c.decode(String.self, forKey: .retryLabel)) ?? ""
    createdAt = (try? c.decode(TimeInterval.self, forKey: .createdAt)) ?? 0
    updatedAt = (try? c.decode(TimeInterval.self, forKey: .updatedAt)) ?? 0
  }

  /// Queued or running: the row says so with a spinner, and the app keeps asking how it goes.
  public var isActive: Bool { state == .queued || state == .running }

  /// What an older server's answer means (it combined before answering): this group's combine, done.
  public static func done(_ r: TidyCombineResult, group: TidyGroup) -> TidyJob {
    TidyJob(id: -r.combine.id, groupId: group.id, state: .done, step: "done",
            text: String(localized: "Combined into “\(r.chat.displayTitle)”"), chatId: r.chat.id, title: r.chat.displayTitle,
            chatIds: r.combine.sourceIds, combine: r.combine, createdAt: r.combine.createdAt, updatedAt: r.combine.createdAt)
  }
}

/// The small indicator while the sheet is closed ("Combining 2 groups… · 1 done", "Combined 3 groups", "1 group couldn’t
/// be combined"), in the server's words; the view has none when there is nothing to say.
public struct TidyActivity: Codable, Hashable, Sendable {
  public var active: Int = 0
  public var failed: Int = 0
  public var done: Int = 0
  public var text: String = ""

  public init(active: Int, failed: Int, done: Int, text: String) {
    self.active = active; self.failed = failed; self.done = done; self.text = text
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    active = (try? c.decode(Int.self, forKey: .active)) ?? 0
    failed = (try? c.decode(Int.self, forKey: .failed)) ?? 0
    done = (try? c.decode(Int.self, forKey: .done)) ?? 0
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
  }

  /// Only finished combines to tell about: the indicator says it for a few seconds, then goes.
  public var doneOnly: Bool { active == 0 && failed == 0 && done > 0 }
}

/// On a chat a combine is still making (Chat.combining): its job, "summarising" or "finishing", and the list's words.
public struct ChatCombining: Codable, Hashable, Sendable {
  public var jobId: Int64 = 0
  public var state: String = ""
  /// "summarising…"
  public var text: String = ""

  public init(jobId: Int64, state: String, text: String) { self.jobId = jobId; self.state = state; self.text = text }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    jobId = (try? c.decode(Int64.self, forKey: .jobId)) ?? 0
    state = (try? c.decode(String.self, forKey: .state)) ?? ""
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
  }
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
  // feature: chats.folders.tidy.background
  /// Every combine the sheet shows: under way, failed, or done a moment ago.
  public var jobs: [TidyJob] = []
  /// What the indicator says while the sheet is closed; nil when nothing.
  public var activity: TidyActivity?

  public init(groups: [TidyGroup] = [], recent: [TidyCombine] = [], computedAt: TimeInterval = 0, computing: Bool = false,
              jobs: [TidyJob] = [], activity: TidyActivity? = nil) {
    self.groups = groups; self.recent = recent; self.computedAt = computedAt; self.computing = computing
    self.jobs = jobs; self.activity = activity
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    groups = (try? c.decode([TidyGroup].self, forKey: .groups)) ?? []
    recent = (try? c.decode([TidyCombine].self, forKey: .recent)) ?? []
    computedAt = (try? c.decode(TimeInterval.self, forKey: .computedAt)) ?? 0
    computing = (try? c.decode(Bool.self, forKey: .computing)) ?? false
    jobs = (try? c.decode([TidyJob].self, forKey: .jobs)) ?? []
    activity = try? c.decodeIfPresent(TidyActivity.self, forKey: .activity)
  }

  /// A combine still queued or running, in the jobs or on a group.
  public var hasActiveJob: Bool { jobs.contains(where: \.isActive) || groups.contains { $0.job?.isActive == true } }

  /// The view with [job] as its group's newest (an answer that brought the job but not the view).
  public func with(_ job: TidyJob) -> TidyView {
    var v = self
    if let i = v.groups.firstIndex(where: { $0.id == job.groupId }) { v.groups[i].job = job }
    if let i = v.jobs.firstIndex(where: { $0.id == job.id }) { v.jobs[i] = job } else { v.jobs.append(job) }
    return v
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
  /// The group the chat is in (Combine all asks about several at once); 0 from an older server.
  public var groupId: Int64 = 0
  /// "Golvik hotel: Pinned: it will be unpinned and archived"
  public var text: String = ""
  public init(token: String, chatId: Int64, groupId: Int64 = 0, text: String) {
    self.token = token; self.chatId = chatId; self.groupId = groupId; self.text = text
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    token = try c.decode(String.self, forKey: .token)
    chatId = (try? c.decode(Int64.self, forKey: .chatId)) ?? 0
    groupId = (try? c.decode(Int64.self, forKey: .groupId)) ?? 0
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
  }
}

/// A chat that cannot be combined now (a 409's `blocked`).
public struct TidyBlocked: Codable, Hashable, Sendable {
  public var chatId: Int64
  public var note: String = ""
  public init(chatId: Int64, note: String) { self.chatId = chatId; self.note = note }
}

/// POST /api/v1/tidy/groups/:id/combine: the ticked chats, the folder it was opened in (the new chat goes there), what
/// the owner agreed to, and a key made once per tap (also the Idempotency-Key header: a tap sent twice makes one chat).
public struct TidyCombineRequest: Sendable, Equatable {
  public var groupId: Int64
  public var chatIds: [Int64]
  public var folderId: Int64?
  public var confirm: [String]
  public var clientKey: String

  public init(groupId: Int64, chatIds: [Int64], folderId: Int64?, confirm: [String], clientKey: String) {
    self.groupId = groupId; self.chatIds = chatIds; self.folderId = folderId; self.confirm = confirm; self.clientKey = clientKey
  }

  /// The request for [group] with [checked] ticked: its chats in the group's order (held-back ones never), the tokens of
  /// the ticked chats the owner [confirmed], each once.
  public static func make(_ group: TidyGroup, checked: Set<Int64>, folderId: Int64?, confirmed: Set<String>,
                          clientKey: String = UUID().uuidString) -> TidyCombineRequest {
    let picked = group.chats.filter { checked.contains($0.id) && $0.selectable }
    var seen = Set<String>()
    let tokens = picked.flatMap(\.confirm).filter { confirmed.contains($0) && seen.insert($0).inserted }
    return TidyCombineRequest(groupId: group.id, chatIds: picked.map(\.id), folderId: folderId, confirm: tokens, clientKey: clientKey)
  }

  public var path: String { "api/v1/tidy/groups/\(groupId)/combine" }

  /// The body. `background`: the server answers at once with the job (feature: chats.folders.tidy.background); an older
  /// one ignores it and answers once it is done.
  public var json: [String: Any] {
    var body: [String: Any] = ["chatIds": chatIds, "confirm": confirm, "clientKey": clientKey, "background": true]
    if let folderId { body["folderId"] = folderId }
    return body
  }
}

// feature: chats.folders.tidy.combine_all
/// POST /api/v1/tidy/combine-all: every group listed that waits for him, each with its ticks (a group with fewer than two
/// ticked is left out), the folder, what he agreed to (for all of them) and one key per tap.
public struct TidyCombineAllRequest: Sendable, Equatable {
  public struct Part: Sendable, Equatable {
    public var id: Int64
    public var chatIds: [Int64]
    public init(id: Int64, chatIds: [Int64]) { self.id = id; self.chatIds = chatIds }
  }
  public var groups: [Part]
  public var folderId: Int64?
  public var confirm: [String]
  public var clientKey: String

  public init(groups: [Part], folderId: Int64?, confirm: [String], clientKey: String) {
    self.groups = groups; self.folderId = folderId; self.confirm = confirm; self.clientKey = clientKey
  }

  /// The request for [groups] as ticked ([checked] by group, else the server's ticks): the ones waiting for him (none
  /// under way or just done) with two or more usable chats ticked, in the list's order; the ticked chats' tokens he
  /// [confirmed], each once.
  public static func make(_ groups: [TidyGroup], checked: [Int64: Set<Int64>], folderId: Int64?, confirmed: Set<String>,
                          clientKey: String = UUID().uuidString) -> TidyCombineAllRequest {
    var seen = Set<String>()
    var parts: [Part] = []
    var tokens: [String] = []
    for g in groups where g.waiting {
      let picked = g.picked(checked[g.id] ?? g.initiallyChecked)
      guard picked.count >= 2 else { continue }
      parts.append(Part(id: g.id, chatIds: picked.map(\.id)))
      tokens += picked.flatMap(\.confirm).filter { confirmed.contains($0) && seen.insert($0).inserted }
    }
    return TidyCombineAllRequest(groups: parts, folderId: folderId, confirm: tokens, clientKey: clientKey)
  }

  public var chatCount: Int { groups.reduce(0) { $0 + $1.chatIds.count } }

  /// "Combine All · 3 groups, 8 chats": what the button will touch; "Combine All" when nothing is ticked enough.
  public var label: String {
    guard !groups.isEmpty else { return String(localized: "Combine All") }
    let g = String(localized: "\(groups.count) groups"), c = String(localized: "\(chatCount) chats")
    return String(localized: "Combine All · \(g), \(c)")
  }

  public var path: String { "api/v1/tidy/combine-all" }

  public var json: [String: Any] {
    var body: [String: Any] = ["groups": groups.map { ["id": $0.id, "chatIds": $0.chatIds] as [String: Any] }, "confirm": confirm, "clientKey": clientKey]
    if let folderId { body["folderId"] = folderId }
    return body
  }

  /// One group's own combine, as an older server (no combine-all) is asked one group after another.
  public func single(_ part: Part, index: Int) -> TidyCombineRequest {
    TidyCombineRequest(groupId: part.id, chatIds: part.chatIds, folderId: folderId, confirm: confirm, clientKey: "\(clientKey):\(index)")
  }
}

/// What the server answers a combine with: the combine (for Undo) and the new chat, to open.
public struct TidyCombineResult: Sendable, Equatable {
  public var combine: TidyCombine
  public var chat: Chat
  public init(combine: TidyCombine, chat: Chat) { self.combine = combine; self.chat = chat }
}

// feature: chats.folders.tidy.background
/// A combine (or a Retry) answered: the job and the view at once (`background`), or, from an older server that waited
/// until it was done, the combine and its new chat.
public struct TidyStart: Sendable, Equatable {
  public var job: TidyJob?
  public var view: TidyView?
  public var done: TidyCombineResult?

  public init(job: TidyJob? = nil, view: TidyView? = nil, done: TidyCombineResult? = nil) { self.job = job; self.view = view; self.done = done }

  /// The answer's JSON: `{job, view}`, `{combine, chat}` (an older server), or both (the same tap again, already done).
  public static func decode(_ data: Data) throws -> TidyStart {
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    let job: TidyJob? = TidyJSON.sub(obj, "job"), view: TidyView? = TidyJSON.sub(obj, "view")
    var done: TidyCombineResult?
    if let c: TidyCombine = TidyJSON.sub(obj, "combine"), let chat: Chat = TidyJSON.sub(obj, "chat") { done = TidyCombineResult(combine: c, chat: chat) }
    guard job != nil || done != nil else { throw GatewayError(status: 0, message: String(localized: "The server's answer could not be read.")) }
    return TidyStart(job: job, view: view, done: done)
  }
}

// feature: chats.folders.tidy.combine_all
/// Combine all answered: one job per group, the groups skipped (decided meanwhile on another device), the view.
public struct TidyAllStart: Sendable, Equatable {
  public struct Skipped: Codable, Sendable, Equatable {
    public var groupId: Int64
    public var error: String
    public init(groupId: Int64, error: String) { self.groupId = groupId; self.error = error }
    public init(from d: Decoder) throws {
      let c = try d.container(keyedBy: CodingKeys.self)
      groupId = (try? c.decode(Int64.self, forKey: .groupId)) ?? 0
      error = (try? c.decode(String.self, forKey: .error)) ?? ""
    }
  }
  public var jobs: [TidyJob]
  public var skipped: [Skipped]
  public var view: TidyView?

  public init(jobs: [TidyJob], skipped: [Skipped] = [], view: TidyView? = nil) { self.jobs = jobs; self.skipped = skipped; self.view = view }

  public static func decode(_ data: Data) throws -> TidyAllStart {
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    return TidyAllStart(jobs: TidyJSON.sub(obj, "jobs") ?? [], skipped: TidyJSON.sub(obj, "skipped") ?? [], view: TidyJSON.sub(obj, "view"))
  }
}

enum TidyJSON {
  /// [obj][key] decoded as T; nil when missing or not one.
  static func sub<T: Decodable>(_ obj: [String: Any], _ key: String) -> T? {
    guard let v = obj[key], !(v is NSNull), let d = try? JSONSerialization.data(withJSONObject: v, options: .fragmentsAllowed) else { return nil }
    return try? JSONDecoder().decode(T.self, from: d)
  }
}

/// Why the server refused a combine (409): something to confirm first (with its line over the list, Combine all's "2
/// chats need your OK before 3 groups are combined:"), or chats that are held back.
public enum TidyRefusal: Sendable, Equatable {
  case confirm([TidyConfirm], text: String)
  case blocked([TidyBlocked])

  public init?(_ e: GatewayError) {
    guard e.status == 409, let body = e.body,
          let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
    if let c: [TidyConfirm] = TidyJSON.sub(obj, "confirm"), !c.isEmpty { self = .confirm(c, text: obj["text"] as? String ?? "") }
    else if let b: [TidyBlocked] = TidyJSON.sub(obj, "blocked"), !b.isEmpty { self = .blocked(b) }
    else { return nil }
  }
}

/// "Before combining": what the owner is asked before a combine goes (one question for every group of Combine all),
/// and the tokens Combine then sends.
public struct TidyAsk: Sendable, Equatable {
  /// The server's line over the list ("2 chats need your OK before 3 groups are combined:"); empty when asked here.
  public var intro: String
  /// One per group: "Golvik hotel: Pinned: it will be unpinned and archived", under the group's headline when the
  /// question is about more than one group.
  public var lines: [String]
  public var tokens: Set<String>

  public init(intro: String = "", lines: [String], tokens: Set<String>) { self.intro = intro; self.lines = lines; self.tokens = tokens }

  /// The alert's text.
  public var message: String { ([intro] + lines).filter { !$0.isEmpty }.joined(separator: "\n\n") }

  /// What to ask before sending: every ticked chat that asks (pinned, an automation that moves) in [picked] (each group
  /// with its ticks); nil when none does.
  public static func before(_ picked: [(group: TidyGroup, checked: Set<Int64>)]) -> TidyAsk? {
    var lines: [String] = []
    var tokens = Set<String>()
    let several = picked.filter { $0.group.picked($0.checked).count >= 2 }.count > 1
    for (g, on) in picked {
      let asks = g.picked(on).filter { !$0.confirm.isEmpty }
      guard !asks.isEmpty else { continue }
      tokens.formUnion(asks.flatMap(\.confirm))
      let chats = asks.map { $0.note.isEmpty ? $0.title : "\($0.title): \($0.note)" }
      lines.append(several ? TidyAsk.under(g.headline, chats) : chats.joined(separator: "\n"))
    }
    return lines.isEmpty ? nil : TidyAsk(lines: lines, tokens: tokens)
  }

  /// What the server asks (409): its items under their groups' headlines when they are of several groups, with what he
  /// [agreed] to already kept.
  public static func refused(_ list: [TidyConfirm], intro: String, groups: [TidyGroup], agreed: Set<String>) -> TidyAsk {
    var order: [Int64] = []
    var byGroup: [Int64: [String]] = [:]
    for c in list {
      if byGroup[c.groupId] == nil { order.append(c.groupId) }
      if !(byGroup[c.groupId]?.contains(c.text) ?? false) { byGroup[c.groupId, default: []].append(c.text) }
    }
    let several = order.count > 1
    let lines = order.map { id -> String in
      let chats = byGroup[id] ?? []
      guard several, let g = groups.first(where: { $0.id == id }) else { return chats.joined(separator: "\n") }
      return TidyAsk.under(g.headline, chats)
    }
    return TidyAsk(intro: intro, lines: lines, tokens: agreed.union(list.map(\.token)))
  }

  /// A group's headline over its chats, one bullet each (an alert's text has no other way to set them apart).
  static func under(_ headline: String, _ chats: [String]) -> String {
    "\(headline):\n" + chats.map { "• \($0)" }.joined(separator: "\n")
  }
}

/// How a combine went, for the screen: under way (the rows say how it goes), more to confirm, or a sentence to show.
public enum TidyOutcome: Sendable, Equatable {
  case started
  case confirm(TidyAsk)
  case failed(String)
}

// feature: chats.folders.tidy.background
/// When to ask GET /api/v1/tidy again: while a combine is under way, every 3 s if the live connection is down (its
/// events are how progress comes), every 15 s as a safety net while it is up; never when nothing runs.
public enum TidyPoll {
  public static let whileDown: Double = 3
  public static let whileLive: Double = 15

  public static func interval(_ view: TidyView, live: Bool) -> Double? {
    guard view.hasActiveJob else { return nil }
    return live ? whileLive : whileDown
  }

  /// Whether to ask now: [since] seconds after the view was last fresh (an answer or a live event).
  public static func due(_ view: TidyView, live: Bool, since: Double) -> Bool {
    guard let every = interval(view, live: live) else { return false }
    return since >= every
  }
}

/// The Mac sheet's scrolling part, as tall as its content up to [limit]. Where it is cut, it never ends on Recent's
/// header with nothing under it: a cut inside [keep] (the header down to the end of its first row, in the content's
/// coordinates) moves up to just above the header, so the header comes into view with its row.
public enum TidyFold {
  public static let least: CGFloat = 120

  /// The scrolling part's limit in a window [window] tall: the sheet (its title, Combine All, Done) and the margins
  /// macOS leaves around it fit in the window; 520 when the window is not known.
  public static func limit(window: CGFloat?) -> CGFloat {
    guard let window, window > 0 else { return 520 }
    return min(max(window - 240, 200), 600)
  }

  public static func height(content: CGFloat, limit: CGFloat, keep: ClosedRange<CGFloat>?) -> CGFloat {
    let h = min(max(content, least), limit)
    guard content > h, let keep, h > keep.lowerBound, h < keep.upperBound else { return h }
    return max(keep.lowerBound, least)
  }
}

/// The Tidy up row above a list (Store.tidyEntry): the folder's groups waiting for him, what the combines under way
/// say, and the folder whose sheet it opens.
public struct TidyEntryState: Equatable, Sendable {
  public var waiting: [TidyGroup]
  public var activity: TidyActivity?
  public var folderId: Int64
  public init(waiting: [TidyGroup], activity: TidyActivity?, folderId: Int64) { self.waiting = waiting; self.activity = activity; self.folderId = folderId }
}

/// What the owner tried while the server could not be reached (the app's own words: the server says nothing then).
public enum TidyOffline {
  case combine, dismiss, undo, hint, retry

  public var message: String {
    switch self {
    case .combine: String(localized: "Combining needs the server, and you're offline. Try again when you're back online.")
    case .dismiss: String(localized: "Turning these down needs the server, and you're offline. Try again when you're back online.")
    case .undo: String(localized: "Undoing needs the server, and you're offline. Try again when you're back online.")
    case .hint: String(localized: "This needs the server, and you're offline. Try again when you're back online.")
    case .retry: String(localized: "Trying again needs the server, and you're offline. Try again when you're back online.")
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

  /// The groups offered in a folder (the Tidy up row shows only when there is one), those being combined included.
  public func tidyGroups(in folderId: Int64?) -> [TidyGroup] { tidy.groups(in: folderId) }

  /// The groups of a folder that wait for him: none of their combines under way or just done, none being sent now.
  public func tidyWaiting(in folderId: Int64?) -> [TidyGroup] { tidyGroups(in: folderId).filter { $0.waiting && !tidyStarting.contains($0.id) } }

  /// The combines a folder's sheet lists under Recent: those whose new chat is in that folder (or in none this Mac knows).
  public func tidyRecent(in folderId: Int64?) -> [TidyCombine] {
    guard let folderId else { return tidy.recent }
    let here = Set(folders.first { $0.id == folderId }?.chatIds ?? [])
    let anywhere = Set(folders.flatMap(\.chatIds))
    return tidy.recent.filter { here.contains($0.chatId) || !anywhere.contains($0.chatId) }
  }

  // feature: chats.folders.tidy.background
  /// What the small indicator says while the sheet is closed; a "done" with nothing else goes after a few seconds.
  public var tidyActivity: TidyActivity? {
    guard let a = tidy.activity, !a.text.isEmpty else { return nil }
    return a.doneOnly && tidyDoneHidden ? nil : a
  }

  /// The Tidy up row above a list: the folder's groups waiting for him, what the combines under way say, and the folder
  /// whose sheet a tap opens (this one, or where the combines are when it has none). nil: no row.
  public func tidyEntry(in folderId: Int64?) -> TidyEntryState? {
    let waiting = folderId.map { tidyWaiting(in: $0) } ?? []
    let activity = tidyActivity
    var target = folderId
    if waiting.isEmpty {
      guard activity != nil else { return nil }
      let busy = tidy.groups.filter { $0.job != nil || tidyStarting.contains($0.id) }
      if folderId == nil || !busy.contains(where: { $0.folderIds.contains(folderId!) }) { target = busy.first?.folderIds.first }
    }
    guard let target else { return nil }
    return TidyEntryState(waiting: waiting, activity: activity, folderId: target)
  }

  /// "summarising…" under a chat a combine is still making; nil once the view says its job is no longer under way.
  public func combiningText(_ chat: Chat) -> String? {
    guard let c = chat.combining, !c.text.isEmpty else { return nil }
    let job = tidy.jobs.first { $0.id == c.jobId } ?? tidy.groups.compactMap(\.job).first { $0.id == c.jobId }
    if let job, !job.isActive { return nil }
    return c.text
  }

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
    tidyFreshAt = Date()
    // Only "Combined 3 groups" left to say: said for a few seconds, then the indicator goes.
    if v.activity?.doneOnly == true {
      if tidyDoneTask == nil {
        tidyDoneHidden = false
        tidyDoneTask = Task { [weak self] in
          try? await Task.sleep(for: .seconds(self?.tidyDoneAfter ?? 6))
          guard !Task.isCancelled else { return }
          self?.tidyDoneHidden = true
        }
      }
    } else if tidyDoneTask != nil || tidyDoneHidden {
      tidyDoneTask?.cancel(); tidyDoneTask = nil; tidyDoneHidden = false
    }
    guard let url = tidyURL else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(v).write(to: url, options: .atomic)
  }

  /// GET /api/v1/tidy in the background (start, every reconnect, while a combine runs). Out of reach: what is held
  /// stays. A server without Tidy up (501, 404): nothing to offer.
  public func loadTidy() async {
    do { setTidy(try await backend.tidy()) }
    catch let e as GatewayError where e.status == 501 || e.status == 404 { setTidy(TidyView()) }
    catch {}
  }

  /// While a combine runs: the view again every 3 s without the live connection (its events are how progress comes),
  /// every 15 s with it. A combine that finished meanwhile without the live connection: the chats again too.
  func runTidyPoll() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(1))
      guard TidyPoll.due(tidy, live: live, since: Date().timeIntervalSince(tidyFreshAt)) else { continue }
      let before = activeTidyJobs
      await loadTidy()
      tidyFreshAt = Date()
      if !live, !before.isSubset(of: activeTidyJobs) { await refresh() }
    }
  }

  private var activeTidyJobs: Set<Int64> {
    Set(tidy.jobs.filter(\.isActive).map(\.id) + tidy.groups.compactMap(\.job).filter(\.isActive).map(\.id))
  }

  /// The app knows the server is away: a combine is refused at once with the offline sentence, not after a time limit.
  private var tidyKnownOffline: Bool { chatsFreshness.state == .offline }

  /// Combine: the ticked chats of [group] into one chat in [folderId], in the background. The server asks for
  /// confirmation (409) while anything ticked is unconfirmed; the screen asks the owner and calls this again with what he
  /// agreed to. Returns once the server took it (an older server: once it is done); the row says how it goes.
  public func combine(_ group: TidyGroup, checked: Set<Int64>, folderId: Int64?, confirmed: Set<String>) async -> TidyOutcome {
    let r = TidyCombineRequest.make(group, checked: checked, folderId: folderId, confirmed: confirmed)
    guard r.chatIds.count >= 2 else { return .failed(String(localized: "Pick two or more chats to combine.")) }
    if tidyKnownOffline { return .failed(TidyOffline.combine.message) }
    tidyStarting.insert(group.id)
    defer { tidyStarting.remove(group.id) }
    do {
      started(try await backend.combineTidy(r), group: group, folderId: folderId)
      return .started
    } catch {
      return refused(error, groups: [group], agreed: confirmed, offline: .combine)
    }
  }

  // feature: chats.folders.tidy.combine_all
  /// Combine all: every group of [groups] that waits for him, each with its ticks ([checked], else the server's), one
  /// job each; one question for everything to confirm (409). An older server without it: one group after another.
  public func combineAll(_ groups: [TidyGroup], checked: [Int64: Set<Int64>], folderId: Int64?, confirmed: Set<String>) async -> TidyOutcome {
    let r = TidyCombineAllRequest.make(groups, checked: checked, folderId: folderId, confirmed: confirmed)
    guard !r.groups.isEmpty else { return .failed(String(localized: "Pick two or more chats to combine.")) }
    if tidyKnownOffline { return .failed(TidyOffline.combine.message) }
    let ids = Set(r.groups.map(\.id))
    tidyStarting.formUnion(ids)
    defer { tidyStarting.subtract(ids) }
    do {
      let a = try await backend.combineAllTidy(r)
      setTidy(a.view ?? a.jobs.reduce(tidy) { $0.with($1) })
      if !live { Task { await refresh() } }
      if a.jobs.isEmpty, let s = a.skipped.first { return .failed(s.error) }
      return .started
    } catch let e as GatewayError where e.status == 404 {
      return await combineEach(r, groups: groups, agreed: confirmed)
    } catch {
      return refused(error, groups: groups, agreed: confirmed, offline: .combine)
    }
  }

  /// Combine all on a server without it: each group's own combine in turn; what they ask is asked once at the end.
  private func combineEach(_ r: TidyCombineAllRequest, groups: [TidyGroup], agreed: Set<String>) async -> TidyOutcome {
    var asks: [TidyConfirm] = []
    var problems: [String] = []
    for (i, part) in r.groups.enumerated() {
      guard let g = groups.first(where: { $0.id == part.id }) else { continue }
      do {
        started(try await backend.combineTidy(r.single(part, index: i)), group: g, folderId: r.folderId)
      } catch let e as GatewayError where !e.isNetwork {
        if case .confirm(let list, _)? = TidyRefusal(e) {
          asks += list.map { var c = $0; if c.groupId == 0 { c.groupId = g.id }; return c }
        } else {
          problems.append(e.message)
        }
      } catch {
        // No answer: the rest would not get one either.
        return .failed(TidyOffline.combine.words(error))
      }
      tidyStarting.remove(g.id)
    }
    if !asks.isEmpty { return .confirm(TidyAsk.refused(asks, intro: "", groups: groups, agreed: agreed)) }
    return problems.first.map { .failed($0) } ?? .started
  }

  /// Retry: a failed combine again, from the start. A 409 asks as a combine does (the screen then combines afresh).
  public func retryTidy(_ job: TidyJob, folderId: Int64?) async -> TidyOutcome {
    if tidyKnownOffline { return .failed(TidyOffline.retry.message) }
    let group = tidy.groups.first { $0.id == job.groupId }
    tidyStarting.insert(job.groupId)
    defer { tidyStarting.remove(job.groupId) }
    do {
      started(try await backend.retryTidyJob(id: job.id), group: group, folderId: folderId)
      return .started
    } catch {
      return refused(error, groups: group.map { [$0] } ?? [], agreed: [], offline: .retry)
    }
  }

  /// A failed combine's message closed: it goes at once (the group stays as it is). Returns what to show when it could
  /// not be.
  public func dismissTidyJob(_ job: TidyJob) async -> String? {
    let before = tidy
    var v = tidy
    for i in v.groups.indices where v.groups[i].job?.id == job.id { v.groups[i].job = nil }
    v.jobs.removeAll { $0.id == job.id }
    setTidy(v)
    do {
      setTidy(try await backend.dismissTidyJob(id: job.id))
      return nil
    } catch {
      setTidy(before)
      return TidyOffline.hint.words(error)
    }
  }

  /// A refused or unsent combine, for the screen: what to confirm (the server's 409), or what to show.
  private func refused(_ error: Error, groups: [TidyGroup], agreed: Set<String>, offline: TidyOffline) -> TidyOutcome {
    if let g = error as? GatewayError, let why = TidyRefusal(g) {
      if case .confirm(let list, let text) = why { return .confirm(TidyAsk.refused(list, intro: text, groups: groups, agreed: agreed)) }
      return .failed(g.message)
    }
    return .failed(offline.words(error))
  }

  /// A combine the server took: its job (and the view) on screen at once. An older server answers once it is done.
  func started(_ s: TidyStart, group: TidyGroup?, folderId: Int64?) {
    if let done = s.done, s.job == nil, let group {
      combinedLocally(done, group: group, folderId: folderId)
      return
    }
    var v = s.view ?? tidy
    if let job = s.job, !v.jobs.contains(where: { $0.id == job.id }) { v = v.with(job) }
    setTidy(v)
    // The new chat comes by its own event; without the live connection the list is asked for.
    if !live { Task { await refresh() } }
  }

  /// What the lists look like once an older server has combined (it answers only then): the new chat in the folder,
  /// the sources archived, the group in its place as "Combined into …" (the server's events say the rest a moment later).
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
    let job = TidyJob.done(done, group: group)
    if let i = v.groups.firstIndex(where: { $0.id == group.id }) { v.groups[i].job = job } else { var g = group; g.job = job; v.groups.append(g) }
    v.recent.removeAll { $0.id == done.combine.id }
    setTidy(v)
  }

  /// Open on a row "Combined into …": the new chat shows "Combined 3 chats into …" with Undo until he closes it.
  public func showCombined(_ c: TidyCombine) { tidyJustCombined = c }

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
