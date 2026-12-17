import Foundation

// The chat organiser (gateway src/organiser.js, GET /api/v1/organiser): keeps the chat list to what he uses by
// archiving the rest, reversibly and with a reason. Its first run is only a preview ("Suslik can archive 54 chats you
// haven't needed"): nothing is archived until he approves it here, minus the chats he unticks (those become Keep
// visible). Later runs leave a note ("Archived Old trip, Tax 2024 + 6") with Undo for the run. The server words
// everything shown; the apps keep its last view and only render and send.

/// A chat the preview would archive, and why.
public struct OrganiserItem: Codable, Hashable, Sendable, Identifiable {
  public var chatId: Int64
  public var title: String = ""
  /// "Trip is over", the server's words.
  public var reason: String = ""
  /// The kind of chat the server judged it as (question, project, series…).
  public var kind: String = ""
  /// When he last opened or wrote in it (unix seconds; 0: never).
  public var lastOpened: TimeInterval = 0
  /// The reason's kind (feed, muted, oneOff, faded, quiet, series, model); "" from an older server.
  public var code: String = ""
  /// A chat he keeps to look things up in (only a Tidy Chats Now offers one): the sheet marks it "Reference".
  public var reference = false
  public var id: Int64 { chatId }

  public init(chatId: Int64, title: String, reason: String, kind: String = "", lastOpened: TimeInterval = 0, code: String = "",
              reference: Bool = false) {
    self.chatId = chatId; self.title = title; self.reason = reason; self.kind = kind; self.lastOpened = lastOpened
    self.code = code; self.reference = reference
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
    lastOpened = (try? c.decode(TimeInterval.self, forKey: .lastOpened)) ?? 0
    code = (try? c.decode(String.self, forKey: .code)) ?? ""
    reference = (try? c.decode(Bool.self, forKey: .reference)) ?? false
  }
}

/// A folder as it would be after the preview's folder part.
public struct OrganiserFolder: Codable, Hashable, Sendable, Identifiable {
  /// A folder merged into it.
  public struct Merged: Codable, Hashable, Sendable {
    public var title: String
    public init(title: String) { self.title = title }
  }
  public var id: Int64
  public var title: String = ""
  public var emoji: String = ""
  /// How many chats would be in it.
  public var chats: Int = 0
  /// One he made or named: never merged, renamed or deleted.
  public var yours = false
  /// Its title now when that changes; "" when not.
  public var was: String = ""
  public var from: [Merged] = []

  public init(id: Int64, title: String, emoji: String = "", chats: Int = 0, yours: Bool = false, was: String = "", from: [String] = []) {
    self.id = id; self.title = title; self.emoji = emoji; self.chats = chats; self.yours = yours; self.was = was; self.from = from.map(Merged.init)
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(Int64.self, forKey: .id)
    title = try c.decode(String.self, forKey: .title)
    emoji = (try? c.decode(String.self, forKey: .emoji)) ?? ""
    chats = (try? c.decode(Int.self, forKey: .chats)) ?? 0
    yours = (try? c.decode(Bool.self, forKey: .yours)) ?? false
    was = (try? c.decode(String.self, forKey: .was)) ?? ""
    from = (try? c.decode([Merged].self, forKey: .from)) ?? []
  }

  /// "🧳 Travel"
  public var name: String { emoji.isEmpty ? title : "\(emoji) \(title)" }
  /// The row's second line: "24 chats · was Trips · with Flights, Hotels"; "9 chats · yours, stays as it is".
  public var line: String {
    var parts = [EnglishCount.of(chats, "chat")]
    if yours { parts.append("yours, stays as it is") }
    if !was.isEmpty { parts.append("was \(was)") }
    if !from.isEmpty { parts.append("with \(from.map(\.title).joined(separator: ", "))") }
    return parts.joined(separator: " · ")
  }
}

/// The preview's folder part: his folders as approving would leave them, only when he says so (approve's `folders`).
public struct OrganiserFolders: Codable, Hashable, Sendable {
  public var before: Int = 0
  public var after: Int = 0
  /// "19 folders become 8"
  public var text: String = ""
  /// What happens to the chats.
  public var detail: String = ""
  public var rows: [OrganiserFolder] = []

  public init(before: Int, after: Int, text: String, detail: String = "", rows: [OrganiserFolder]) {
    self.before = before; self.after = after; self.text = text; self.detail = detail; self.rows = rows
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    rows = try c.decode([OrganiserFolder].self, forKey: .rows)
    before = (try? c.decode(Int.self, forKey: .before)) ?? 0
    after = (try? c.decode(Int.self, forKey: .after)) ?? rows.count
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
  }

  /// "19 folders become 8", as the line beside the switch.
  public var line: String { text.prefix(1).uppercased() + text.dropFirst() }
}

/// What the organiser would archive, until he approves it: the first run's list, a raised level's, or the one Tidy
/// Chats Now asked for (manual).
public struct OrganiserPreview: Codable, Hashable, Sendable {
  public var count: Int = 0
  /// "Suslik can archive 54 chats you haven't needed"
  public var text: String = ""
  public var items: [OrganiserItem] = []
  /// Tidy Chats Now made it (feature: chats.tidy_now).
  public var manual = false
  /// "Archive 5 chats?", the sheet's title; "" from an older server.
  public var title: String = ""
  /// What it would do to his folders; nil when nothing (and from an older server).
  public var folders: OrganiserFolders?

  public init(count: Int, text: String, items: [OrganiserItem], manual: Bool = false, title: String = "", folders: OrganiserFolders? = nil) {
    self.count = count; self.text = text; self.items = items; self.manual = manual; self.title = title; self.folders = folders
  }

  /// Nothing in it to approve.
  public var isEmpty: Bool { items.isEmpty && folders == nil }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    items = (try? c.decode([OrganiserItem].self, forKey: .items)) ?? []
    count = (try? c.decode(Int.self, forKey: .count)) ?? items.count
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    manual = (try? c.decode(Bool.self, forKey: .manual)) ?? false
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    folders = (try? c.decodeIfPresent(OrganiserFolders.self, forKey: .folders)).flatMap { $0 }.flatMap { $0.rows.isEmpty ? nil : $0 }
  }
}

/// One of the levels Settings ▸ Chats ▸ Auto-archive offers, in the server's words ("Gentle", "Only chats that are
/// clearly done; …").
public struct OrganiserLevel: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var title: String = ""
  public var detail: String = ""

  public init(id: String, title: String, detail: String) { self.id = id; self.title = title; self.detail = detail }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    title = (try? c.decode(String.self, forKey: .title)) ?? id
    detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
  }
}

/// What the last run archived (within a day), with Undo for the whole run.
public struct OrganiserNote: Codable, Hashable, Sendable {
  /// The run's id: what Undo sends back.
  public var run: Int64
  public var at: TimeInterval = 0
  public var count: Int = 0
  /// "Archived Old trip, Tax 2024 + 6"
  public var text: String = ""
  /// "They're in Archive, each with the reason."; "" from an older server.
  public var detail: String = ""

  public init(run: Int64, at: TimeInterval = 0, count: Int, text: String, detail: String = "") {
    self.run = run; self.at = at; self.count = count; self.text = text; self.detail = detail
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    run = try c.decode(Int64.self, forKey: .run)
    at = (try? c.decode(TimeInterval.self, forKey: .at)) ?? 0
    count = (try? c.decode(Int.self, forKey: .count)) ?? 0
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
    detail = (try? c.decode(String.self, forKey: .detail)) ?? ""
  }
}

/// His approved archiving while the server carries it out in the background ("Archiving 12 chats…"), or stopped half
/// way by a failure ("Archived 2 of 12 chats: …", failed): Archive again carries on.
public struct OrganiserArchiving: Codable, Hashable, Sendable {
  public var count: Int = 0
  /// Chats gone through so far, and of them archived.
  public var done: Int = 0
  public var archived: Int = 0
  public var failed = false
  /// Why it stopped (failed only).
  public var reason: String = ""
  /// The server's line: "Archiving 12 chats…".
  public var text: String = ""

  public init(count: Int, done: Int = 0, archived: Int = 0, failed: Bool = false, reason: String = "", text: String) {
    self.count = count; self.done = done; self.archived = archived; self.failed = failed; self.reason = reason; self.text = text
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    count = (try? c.decode(Int.self, forKey: .count)) ?? 0
    done = (try? c.decode(Int.self, forKey: .done)) ?? 0
    archived = (try? c.decode(Int.self, forKey: .archived)) ?? 0
    failed = (try? c.decode(Bool.self, forKey: .failed)) ?? false
    reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
  }

  /// The line the app shows from his tap until the server's answer, in the server's words.
  public static func running(_ n: Int) -> OrganiserArchiving {
    OrganiserArchiving(count: n, text: "Archiving \(EnglishCount.of(n, "chat"))…")
  }
}

/// What the organiser did today.
public struct OrganiserToday: Codable, Hashable, Sendable {
  public var archived: Int = 0
  public var filed: Int = 0
  public var suggests: Int = 0
  public init(archived: Int = 0, filed: Int = 0, suggests: Int = 0) { self.archived = archived; self.filed = filed; self.suggests = suggests }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    archived = (try? c.decode(Int.self, forKey: .archived)) ?? 0
    filed = (try? c.decode(Int.self, forKey: .filed)) ?? 0
    suggests = (try? c.decode(Int.self, forKey: .suggests)) ?? 0
  }
}

/// GET /api/v1/organiser and the live "organiser" event. A missing or malformed part is empty: an older server (or
/// one without the organiser) shows nothing.
public struct OrganiserView: Codable, Hashable, Sendable {
  public var enabled = false
  public var approved = false
  public var preview: OrganiserPreview?
  public var note: OrganiserNote?
  /// His approval being archived in the background, or stopped by a failure; nil when there is none.
  public var archiving: OrganiserArchiving?
  public var today = OrganiserToday()
  /// Why each archived chat was archived, by chat id.
  public var reasons: [Int64: String] = [:]
  /// Chats he asked to keep in the list: the organiser never archives them.
  public var keepVisible: [Int64] = []
  /// How boldly it archives ("gentle", "normal", "aggressive"); "" from an older server. feature: chats.auto_archive_level
  public var level: String = ""
  /// The levels to choose from, in order and in the server's words; none from an older server (no setting shown).
  public var levels: [OrganiserLevel] = []
  /// The run of his last approval (what Undo after a Tidy puts back); nil when there is none.
  public var undoRun: Int64?

  public init(enabled: Bool = false, approved: Bool = false, preview: OrganiserPreview? = nil, note: OrganiserNote? = nil,
              archiving: OrganiserArchiving? = nil, today: OrganiserToday = OrganiserToday(), reasons: [Int64: String] = [:],
              keepVisible: [Int64] = [], level: String = "", levels: [OrganiserLevel] = [], undoRun: Int64? = nil) {
    self.enabled = enabled; self.approved = approved; self.preview = preview; self.note = note; self.archiving = archiving; self.today = today
    self.reasons = reasons; self.keepVisible = keepVisible; self.level = level; self.levels = levels; self.undoRun = undoRun
  }

  enum CodingKeys: String, CodingKey { case enabled, approved, preview, note, archiving, today, reasons, keepVisible, level, levels, undoRun }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
    approved = (try? c.decode(Bool.self, forKey: .approved)) ?? false
    preview = try? c.decodeIfPresent(OrganiserPreview.self, forKey: .preview)
    note = try? c.decodeIfPresent(OrganiserNote.self, forKey: .note)
    archiving = try? c.decodeIfPresent(OrganiserArchiving.self, forKey: .archiving)
    today = (try? c.decode(OrganiserToday.self, forKey: .today)) ?? OrganiserToday()
    // JSON object keys are strings: {"101": "Trip is over"}.
    let raw = (try? c.decode([String: String].self, forKey: .reasons)) ?? [:]
    reasons = Dictionary(raw.compactMap { k, v in Int64(k).map { ($0, v) } }, uniquingKeysWith: { a, _ in a })
    keepVisible = (try? c.decode([Int64].self, forKey: .keepVisible)) ?? []
    level = (try? c.decode(String.self, forKey: .level)) ?? ""
    levels = (try? c.decode([OrganiserLevel].self, forKey: .levels)) ?? []
    undoRun = try? c.decodeIfPresent(Int64.self, forKey: .undoRun)
  }

  public func encode(to e: Encoder) throws {
    var c = e.container(keyedBy: CodingKeys.self)
    try c.encode(enabled, forKey: .enabled)
    try c.encode(approved, forKey: .approved)
    try c.encodeIfPresent(preview, forKey: .preview)
    try c.encodeIfPresent(note, forKey: .note)
    try c.encodeIfPresent(archiving, forKey: .archiving)
    try c.encode(today, forKey: .today)
    try c.encode(Dictionary(uniqueKeysWithValues: reasons.map { (String($0.key), $0.value) }), forKey: .reasons)
    try c.encode(keepVisible, forKey: .keepVisible)
    try c.encode(level, forKey: .level)
    try c.encode(levels, forKey: .levels)
    try c.encodeIfPresent(undoRun, forKey: .undoRun)
  }

  public static func decode(_ data: Data) -> OrganiserView? { try? JSONDecoder().decode(OrganiserView.self, from: data) }
}

// MARK: the gateway

extension GatewayClient {
  public func organiser() async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser")))
  }

  public func approveOrganiser(exclude: [Int64], folders: Bool?) async throws -> OrganiserView {
    var body: [String: Any] = ["exclude": exclude]
    if let folders { body["folders"] = folders } // only when the preview showed them
    return try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/approve", method: "POST", json: body)))
  }

  public func undoOrganiser(run: Int64) async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/undo", method: "POST", json: ["run": run])))
  }

  public func keepVisible(chatId: Int64, on: Bool) async throws {
    _ = try await call(try request("api/v1/organiser/keep/\(chatId)", method: on ? "PUT" : "DELETE"))
  }

  public func tidyOrganiser() async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/tidy", method: "POST", json: [String: Int]())))
  }

  public func undoOrganiserJob() async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/undo", method: "POST", json: ["job": true])))
  }

  public func setOrganiserLevel(_ level: String) async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/level", method: "PUT", json: ["level": level])))
  }
}

// MARK: the store

extension Store {
  /// The card above All Chats: the preview to review, or the last run's note with Undo; nil when there is nothing to
  /// say (or he closed it).
  public var organiserCard: OrganiserCard? {
    if let a = organiser.archiving { return .archiving(a, note: organiser.note) }
    if let p = organiser.preview, !p.isEmpty, !organiserPreviewHidden { return .preview(p) }
    if let n = organiser.note, n.run != organiserNoteHidden { return .note(n) }
    return nil
  }

  /// Why the organiser archived [chatId] (the Archive list says it under the chat).
  public func organiserReason(_ chatId: Int64) -> String? {
    organiser.reasons[chatId].flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Whether he asked the organiser to keep [chatId] in the list.
  public func isKeptVisible(_ chatId: Int64) -> Bool { organiser.keepVisible.contains(chatId) }

  func setOrganiser(_ v: OrganiserView) {
    if organiser != v { organiser = v }
    // The job has ended: the chat list once more (one on its way may be from before), and with it the hold ends.
    if archiveHold.active, archiveHold.onView(v) {
      Task { try? await refreshChats() } // out of reach: held until a list comes (refreshChats settles it)
    }
  }

  /// A chat as the server says it ([server]) and as shown so far ([shown]): the server's word is noted for the hold,
  /// and the hold laid over it (a list fetched before the job got to the chat does not bring it back).
  func heldFromServer(_ server: Chat, _ shown: Chat) -> Chat {
    guard archiveHold.active else { return shown }
    archiveHold.seen(server.id, archived: server.archived)
    return archiveHold.applied(to: shown)
  }

  func releaseHoldIfConfirmed() { if archiveHold.active { releaseHold(archiveHold.onConfirmed()) } }

  /// The held chats moved on screen now (Archive, Try again, Undo).
  private func showHold() { place((chats + archived).map { archiveHold.applied(to: $0) }) }

  /// The hold ends: each chat goes to the server's word on it (a chat it never archived comes back to the list), and
  /// the chats that came back are named with why.
  func releaseHold(_ r: ArchiveHold.Release?) {
    guard let r else { return }
    let ids = Set(r.archived.keys).union(r.back)
    if !ids.isEmpty {
      place((chats + archived).map { c in
        guard ids.contains(c.id) else { return c }
        let to = r.archived[c.id] ?? (r.back.contains(c.id) ? false : c.archived)
        guard to != c.archived else { return c }
        var n = c; n.archived = to; return actions.applied(to: n)
      })
    }
    if let text = ArchiveHold.backText(r) { lastError = text; archiveHoldNotice = text }
    // After Undo or a failed request: what the server holds (a settled hold has just fetched it).
    if r.reason == nil { Task { await refresh() } }
  }

  /// GET /api/v1/organiser in the background (start, every reconnect). Out of reach: what is held stays. A server
  /// without the organiser (501, 404): nothing to show.
  public func loadOrganiser() async {
    do { setOrganiser(try await backend.organiser()) }
    catch let e as GatewayError where e.status == 501 || e.status == 404 { setOrganiser(OrganiserView()) }
    catch {}
  }

  /// "Archive N": the preview minus [exclude] (those become Keep visible). Nothing waits for the server: the card says
  /// "Archiving N chats…" at once and the request goes in the background; the server archives the chats after its
  /// answer, each leaving the list by its own chat event, and then sends the note with Undo. Pressed again while it
  /// runs: nothing. After a failure ("Archived 2 of 12 chats: …") it is Try again. When the request fails, the card
  /// is put back as it was and [lastError] says why. Returns the request's task (tests wait on it), nil when nothing
  /// was sent. [folders]: the preview's folder part, on or off; with no chat to archive only that goes, and the note
  /// with Undo is the answer.
  @discardableResult
  public func approveOrganiser(exclude: Set<Int64>, folders: Bool = false) -> Task<Void, Never>? {
    guard !organiserApproving else { return nil }
    let before = organiser
    var v = organiser
    var excluded: [Int64] = []
    var sayFolders: Bool?
    if let a = v.archiving {
      guard a.failed else { return nil }
      v.archiving = OrganiserArchiving.running(a.count)
      v.archiving?.done = a.done; v.archiving?.archived = a.archived
    } else {
      guard let p = v.preview, !p.isEmpty else { return nil }
      sayFolders = p.folders == nil ? nil : folders
      excluded = p.items.map(\.chatId).filter { exclude.contains($0) }
      // A Tidy's Archive: "Archived N chats" with Undo at once, while the server archives them (feature: chats.tidy_now).
      if p.manual, p.items.count > excluded.count || sayFolders == true {
        tidyNowUndoNumber += 1
        tidyNowUndo = TidyNowUndo(id: tidyNowUndoNumber, count: p.items.count - excluded.count, folders: sayFolders == true)
      }
      v.preview = nil
      v.note = nil
      v.approved = true
      for id in excluded where !v.keepVisible.contains(id) { v.keepVisible.append(id) }
      v.archiving = p.items.count > excluded.count ? OrganiserArchiving.running(p.items.count - excluded.count) : nil
    }
    let guess = v
    organiserApproving = true
    setOrganiser(guess)
    // The chats leave the list for the Archive now; they stay there until the server's job has ended.
    let carryOn = before.archiving != nil // Try again: the same approval goes on, with the chats that came back
    if guess.archiving != nil { archiveHold.archive(carryOn ? [] : (before.preview?.items.map(\.chatId) ?? []).filter { !exclude.contains($0) }, carryOn: carryOn) }
    showHold()
    let undo = tidyNowUndo?.id
    let task = Task {
      defer { organiserApproving = false }
      do {
        let answer = try await backend.approveOrganiser(exclude: excluded, folders: sayFolders)
        archiveHold.accepted()
        // A live event already said more (progress, or done): it stays.
        if organiser == guess { setOrganiser(answer) }
      } catch {
        releaseHold(archiveHold.cancel())
        if organiser == guess { setOrganiser(before) }
        // Nothing was archived: nothing to undo.
        if let undo, tidyNowUndo?.id == undo { tidyNowUndo = nil }
        lastError = Self.organiserWords(error)
      }
    }
    organiserApproveTask = task
    return task
  }

  /// Undo on the note: the run's chats come back to the list.
  public func undoOrganiser() async -> String? {
    guard let n = organiser.note else { return nil }
    let before = organiser
    do {
      setOrganiser(try await backend.undoOrganiser(run: n.run))
      bringBack(since: before)
      return nil
    } catch {
      return Self.organiserWords(error)
    }
  }

  /// The chats an undo put back, in the list at once: the answer does not say which they were, so the ones whose
  /// reason it no longer has (their own chat events follow).
  private func bringBack(since before: OrganiserView) {
    let back = Set(before.reasons.keys).subtracting(organiser.reasons.keys)
    if !back.isEmpty {
      place((chats + archived).map { c in
        guard back.contains(c.id) else { return c }
        var a = c; a.archived = false; return a
      })
    }
  }

  // MARK: Tidy Chats Now (feature: chats.tidy_now)

  /// Tidy Chats Now (the chat list's menu, ⇧⌘T on the Mac): the sheet opens at once looking, then shows the chats the
  /// server would archive at his level, or that there is nothing to tidy. Nothing is archived before he approves.
  /// Pressed again while it looks: nothing. Returns the request's task (tests wait on it), nil when nothing was sent.
  @discardableResult
  public func tidyChatsNow() -> Task<Void, Never>? {
    guard tidyNow != .looking else { return nil }
    tidyNow = .looking
    return Task {
      do {
        let v = try await backend.tidyOrganiser()
        setOrganiser(v)
        guard tidyNow == .looking else { return } // closed while it looked
        tidyNow = v.preview?.isEmpty == false ? .review : .nothing
      } catch {
        guard tidyNow == .looking else { return }
        tidyNow = .failed(Self.organiserWords(error))
      }
    }
  }

  /// The Tidy sheet closed (Cancel, OK, Archive).
  public func closeTidyNow() { tidyNow = nil }

  /// Undo on "Archived N chats": his last approval's chats come back, its archiving stopped if it still runs. Waits
  /// for the approval to reach the server first, so it never puts back an earlier run instead.
  public func undoTidyNow() async {
    guard tidyNowUndo != nil else { return }
    tidyNowUndo = nil
    // The chats are back in the list now; they stay so until the server has answered.
    archiveHold.undo()
    showHold()
    await organiserApproveTask?.value
    let before = organiser
    do {
      let answer = try await backend.undoOrganiserJob()
      releaseHold(archiveHold.cancel())
      setOrganiser(answer)
      bringBack(since: before)
    } catch {
      releaseHold(archiveHold.cancel())
      lastError = Self.organiserWords(error)
    }
  }

  /// "Archived N chats" gone (its time is up, or ✕); a newer one stays.
  public func dismissTidyNowUndo(_ id: Int) { if tidyNowUndo?.id == id { tidyNowUndo = nil } }

  // MARK: Auto-archive level (feature: chats.auto_archive_level)

  /// Settings ▸ Chats ▸ Auto-archive: shown picked at once, put back with the reason when the server says no.
  public func setOrganiserLevel(_ level: String) async {
    guard organiser.level != level else { return }
    organiserLevelProblem = nil
    let before = organiser
    var v = organiser
    v.level = level
    setOrganiser(v)
    do { setOrganiser(try await backend.setOrganiserLevel(level)) }
    catch {
      if organiser == v { setOrganiser(before) }
      organiserLevelProblem = Self.organiserWords(error)
    }
  }

  /// Keep Visible on or off for [chatId] (shown at once; put back when the server says no).
  public func setKeepVisible(_ chatId: Int64, _ on: Bool) async {
    let before = organiser
    var v = organiser
    v.keepVisible.removeAll { $0 == chatId }
    if on { v.keepVisible.append(chatId) }
    setOrganiser(v)
    do { try await backend.keepVisible(chatId: chatId, on: on) }
    catch { setOrganiser(before); lastError = Self.organiserWords(error) }
  }

  /// "Not now": the preview's card goes until the app starts again.
  public func hideOrganiserPreview() { organiserPreviewHidden = true }
  /// The note's card closed (it comes back with the next run's note).
  public func hideOrganiserNote() { organiserNoteHidden = organiser.note?.run }

  static func organiserWords(_ error: Error) -> String { TidyOffline.hint.words(error) }
}

/// Where Tidy Chats Now's sheet is.
public enum TidyNowState: Equatable, Sendable {
  /// The server is looking for chats to archive.
  case looking
  /// The preview to review (the store's organiser.preview).
  case review
  /// Nothing to tidy.
  case nothing
  /// It could not look, and why (plain words).
  case failed(String)
}

/// "Archived N chats" with Undo after a Tidy's Archive.
public struct TidyNowUndo: Equatable, Sendable {
  public let id: Int
  public let count: Int
  /// His folders were tidied with it.
  public var folders = false
  /// How long it stays.
  public static let lasts: Duration = .seconds(10)
}

/// What the organiser's card above All Chats shows.
public enum OrganiserCard: Equatable, Sendable {
  case preview(OrganiserPreview)
  case note(OrganiserNote)
  /// "Archiving 12 chats…" while the server archives them; after a failure its words, with the note's run for Undo.
  case archiving(OrganiserArchiving, note: OrganiserNote?)
}
