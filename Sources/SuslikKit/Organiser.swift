import Foundation

// feature: chats.folders.suggestions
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
  public var id: Int64 { chatId }

  public init(chatId: Int64, title: String, reason: String, kind: String = "", lastOpened: TimeInterval = 0) {
    self.chatId = chatId; self.title = title; self.reason = reason; self.kind = kind; self.lastOpened = lastOpened
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    reason = (try? c.decode(String.self, forKey: .reason)) ?? ""
    kind = (try? c.decode(String.self, forKey: .kind)) ?? ""
    lastOpened = (try? c.decode(TimeInterval.self, forKey: .lastOpened)) ?? 0
  }
}

/// The first run's would-archive list, until he approves it.
public struct OrganiserPreview: Codable, Hashable, Sendable {
  public var count: Int = 0
  /// "Suslik can archive 54 chats you haven't needed"
  public var text: String = ""
  public var items: [OrganiserItem] = []

  public init(count: Int, text: String, items: [OrganiserItem]) { self.count = count; self.text = text; self.items = items }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    items = (try? c.decode([OrganiserItem].self, forKey: .items)) ?? []
    count = (try? c.decode(Int.self, forKey: .count)) ?? items.count
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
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

  public init(run: Int64, at: TimeInterval = 0, count: Int, text: String) { self.run = run; self.at = at; self.count = count; self.text = text }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    run = try c.decode(Int64.self, forKey: .run)
    at = (try? c.decode(TimeInterval.self, forKey: .at)) ?? 0
    count = (try? c.decode(Int.self, forKey: .count)) ?? 0
    text = (try? c.decode(String.self, forKey: .text)) ?? ""
  }
}

/// His approved archiving while the server carries it out in the background ("Archiving 39 chats…"), or stopped half
/// way by a failure ("Archived 2 of 39 chats: …", failed): Archive again carries on.
public struct OrganiserArchiving: Codable, Hashable, Sendable {
  public var count: Int = 0
  /// Chats gone through so far, and of them archived.
  public var done: Int = 0
  public var archived: Int = 0
  public var failed = false
  /// Why it stopped (failed only).
  public var reason: String = ""
  /// The server's line: "Archiving 39 chats…".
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

  public init(enabled: Bool = false, approved: Bool = false, preview: OrganiserPreview? = nil, note: OrganiserNote? = nil,
              archiving: OrganiserArchiving? = nil, today: OrganiserToday = OrganiserToday(), reasons: [Int64: String] = [:],
              keepVisible: [Int64] = []) {
    self.enabled = enabled; self.approved = approved; self.preview = preview; self.note = note; self.archiving = archiving; self.today = today
    self.reasons = reasons; self.keepVisible = keepVisible
  }

  enum CodingKeys: String, CodingKey { case enabled, approved, preview, note, archiving, today, reasons, keepVisible }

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
  }

  public static func decode(_ data: Data) -> OrganiserView? { try? JSONDecoder().decode(OrganiserView.self, from: data) }
}

// MARK: the gateway

extension GatewayClient {
  public func organiser() async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser")))
  }

  public func approveOrganiser(exclude: [Int64]) async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/approve", method: "POST", json: ["exclude": exclude])))
  }

  public func undoOrganiser(run: Int64) async throws -> OrganiserView {
    try JSONDecoder().decode(OrganiserView.self, from: try await call(try request("api/v1/organiser/undo", method: "POST", json: ["run": run])))
  }

  public func keepVisible(chatId: Int64, on: Bool) async throws {
    _ = try await call(try request("api/v1/organiser/keep/\(chatId)", method: on ? "PUT" : "DELETE"))
  }
}

// MARK: the store

extension Store {
  /// The card above All Chats: the preview to review, or the last run's note with Undo; nil when there is nothing to
  /// say (or he closed it).
  public var organiserCard: OrganiserCard? {
    if let a = organiser.archiving { return .archiving(a, note: organiser.note) }
    if let p = organiser.preview, !p.items.isEmpty, !organiserPreviewHidden { return .preview(p) }
    if let n = organiser.note, n.run != organiserNoteHidden { return .note(n) }
    return nil
  }

  /// Why the organiser archived [chatId] (the Archive list says it under the chat).
  public func organiserReason(_ chatId: Int64) -> String? {
    organiser.reasons[chatId].flatMap { $0.isEmpty ? nil : $0 }
  }

  /// Whether he asked the organiser to keep [chatId] in the list.
  public func isKeptVisible(_ chatId: Int64) -> Bool { organiser.keepVisible.contains(chatId) }

  func setOrganiser(_ v: OrganiserView) { if organiser != v { organiser = v } }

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
  /// runs: nothing. After a failure ("Archived 2 of 39 chats: …") it is Try again. When the request fails, the card
  /// is put back as it was and [lastError] says why. Returns the request's task (tests wait on it), nil when nothing
  /// was sent.
  @discardableResult
  public func approveOrganiser(exclude: Set<Int64>) -> Task<Void, Never>? {
    guard !organiserApproving else { return nil }
    let before = organiser
    var v = organiser
    var excluded: [Int64] = []
    if let a = v.archiving {
      guard a.failed else { return nil }
      v.archiving = OrganiserArchiving.running(a.count)
      v.archiving?.done = a.done; v.archiving?.archived = a.archived
    } else {
      guard let p = v.preview, !p.items.isEmpty else { return nil }
      excluded = p.items.map(\.chatId).filter { exclude.contains($0) }
      v.preview = nil
      v.note = nil
      v.approved = true
      for id in excluded where !v.keepVisible.contains(id) { v.keepVisible.append(id) }
      v.archiving = OrganiserArchiving.running(p.items.count - excluded.count)
    }
    let guess = v
    organiserApproving = true
    setOrganiser(guess)
    return Task {
      defer { organiserApproving = false }
      do {
        let answer = try await backend.approveOrganiser(exclude: excluded)
        // A live event already said more (progress, or done): it stays.
        if organiser == guess { setOrganiser(answer) }
      } catch {
        if organiser == guess { setOrganiser(before) }
        lastError = Self.organiserWords(error)
      }
    }
  }

  /// Undo on the note: the run's chats come back to the list.
  public func undoOrganiser() async -> String? {
    guard let n = organiser.note else { return nil }
    let before = organiser
    do {
      setOrganiser(try await backend.undoOrganiser(run: n.run))
      // The note does not say which chats were in the run: the list as the server has it now.
      let back = Set(before.reasons.keys).subtracting(organiser.reasons.keys)
      if !back.isEmpty {
        place((chats + archived).map { c in
          guard back.contains(c.id) else { return c }
          var a = c; a.archived = false; return a
        })
      }
      return nil
    } catch {
      return Self.organiserWords(error)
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

/// What the organiser's card above All Chats shows.
public enum OrganiserCard: Equatable, Sendable {
  case preview(OrganiserPreview)
  case note(OrganiserNote)
  /// "Archiving 39 chats…" while the server archives them; after a failure its words, with the note's run for Undo.
  case archiving(OrganiserArchiving, note: OrganiserNote?)
}
