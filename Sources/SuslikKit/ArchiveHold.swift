import Foundation

// feature: chats.folders.suggestions
/// The organiser's archiving shown at once (owner: "If I tidy or archive chats, I should see that immediately, even if
/// on the server it's working async"). Archive on the review (the daily one and Tidy Chats Now) and Try again take the
/// chats out of the chat list and into the Archive the moment he presses it; the server archives them one by one in
/// the background. Undo puts the approval's chats back at once the same way.
///
/// The held chats are shown as held over every chat list and chat event from the server until the job ends (a list
/// fetched before the server got to a chat must not bring it back). When it ends, the store fetches the chat list once
/// more (`onView` says when); with that list each chat goes to the server's word on it (`settled`): the chats the
/// server did not archive come back, and `Release.back` names them (with the server's reason when its job stopped on
/// a failure).
public struct ArchiveHold: Sendable {
  /// Held chat → archived as shown.
  private var shown: [Int64: Bool] = [:]
  private var order: [Int64] = []
  /// Held chat → archived as the server last said it (absent: not since the hold started).
  private var server: [Int64: Bool] = [:]
  /// The chats of the last approval (what Undo puts back once the hold has ended).
  private var last: [Int64] = []
  /// The chats that came back when the last job stopped (what Try again archives again on screen).
  private var lastBack: [Int64] = []
  /// The server took the approval: its job is under way (an earlier view's "nothing archiving" no longer ends it).
  private var running = false
  private var undoing = false
  /// The job has ended: its reason ("" when it simply ended) until the next chat list settles it; nil otherwise.
  private var settling: String?

  public init() {}

  /// What ending the hold does: each chat's place as the server said it while held, the chats that came back and why.
  public struct Release: Equatable, Sendable {
    /// Held chat → archived, as the server last said it while held (a chat it said nothing of is not here).
    public var archived: [Int64: Bool]
    /// The chats he archived that the server did not (they come back to the list); empty after Undo.
    public var back: [Int64]
    /// The server's reason when its job stopped on a failure; "" when it ended; nil after Undo or a failed request
    /// (the request's own failure says why).
    public var reason: String?
  }

  public var active: Bool { !shown.isEmpty }
  /// Held chats, in the order he archived them.
  public var ids: [Int64] { order }

  /// How [chatId] is shown while held (true: archived), or nil when it is not held.
  public func over(_ chatId: Int64) -> Bool? { shown[chatId] }

  /// [chat] as shown: archived (or back, after Undo) while held.
  public func applied(to chat: Chat) -> Chat {
    guard let held = shown[chat.id], held != chat.archived else { return chat }
    var c = chat
    c.archived = held
    return c
  }

  /// He pressed Archive on [ids] (or Try again: [carryOn], the same approval goes on, so Undo still puts back the
  /// chats archived before it stopped; no [ids]: the chats that came back when it stopped). Returns the held chats.
  @discardableResult
  public mutating func archive(_ ids: [Int64], carryOn: Bool = false) -> [Int64] {
    if !carryOn { last = [] }
    let take = carryOn && ids.isEmpty ? lastBack : ids
    lastBack = []
    undoing = false
    running = false
    settling = nil
    for id in take { hold(id, true); if !last.contains(id) { last.append(id) } }
    return order
  }

  /// He pressed Undo: the approval's chats are back in the list on screen at once, until the undo is answered.
  @discardableResult
  public mutating func undo() -> [Int64] {
    undoing = true
    running = false
    settling = nil
    server = [:] // from now on the server's word is the undo's
    for id in last + order { hold(id, false) }
    return order
  }

  private mutating func hold(_ id: Int64, _ archived: Bool) {
    if shown[id] == nil { order.append(id) }
    shown[id] = archived
  }

  /// The server's own word on a held chat (its chat list or its chat event), before the hold is laid over it.
  public mutating func seen(_ chatId: Int64, archived: Bool) {
    if shown[chatId] != nil { server[chatId] = archived }
  }

  /// The server answered the approval: its job is under way.
  public mutating func accepted() { if active && !undoing { running = true } }

  /// The organiser's view as the server says it now. True when the job has just ended (no archiving any more) or
  /// stopped on a failure: the store fetches the chat list, then calls `settled()`. False while it runs, before the
  /// server has taken the approval (a view from before it, or the failure he is trying again), or when already settling.
  public mutating func onView(_ v: OrganiserView) -> Bool {
    guard active, !undoing, settling == nil else { return false }
    if let a = v.archiving, !a.failed { running = true; return false }
    guard running else { return false }
    settling = v.archiving?.reason ?? ""
    return true
  }

  /// The job has ended and is waiting for a chat list fetched after it.
  public var isSettling: Bool { active && settling != nil }

  /// The chat list fetched after the job ended is in (its words seen): the hold ends with them.
  public mutating func settled() -> Release? {
    guard active, let reason = settling else { return nil }
    return end(reason)
  }

  /// Every held chat archived, as the server says: the job is done for them whatever view comes next.
  public mutating func onConfirmed() -> Release? {
    guard active, !undoing, order.allSatisfy({ server[$0] == true }) else { return nil }
    return end("")
  }

  /// The approve or undo request failed, or the undo was answered: everything held goes to the server's word.
  public mutating func cancel() -> Release? { active ? end(nil) : nil }

  private mutating func end(_ reason: String?) -> Release {
    var archived: [Int64: Bool] = [:]
    var back: [Int64] = []
    for id in order {
      if let said = server[id] { archived[id] = said }
      if !undoing, shown[id] == true, server[id] != true { back.append(id) }
    }
    if !undoing, reason != nil { lastBack = back }
    shown = [:]; order = []; server = [:]
    running = false; undoing = false; settling = nil
    return Release(archived: archived, back: back, reason: reason)
  }

  /// The message when chats came back because the server did not archive them, or nil: the server's reason after a
  /// failure ("2 chats couldn't be archived and are back in your list: the server is busy right now"), else why the
  /// server leaves a chat alone (something in it changed since he looked).
  public static func backText(_ r: Release?) -> String? {
    guard let r, !r.back.isEmpty, let reason = r.reason else { return nil }
    let n = r.back.count
    let chats = n == 1 ? "1 chat couldn't be archived and is back in your list" : "\(n) chats couldn't be archived and are back in your list"
    if reason.isEmpty { return "\(chats): something in \(n == 1 ? "it" : "them") changed since you looked" }
    return "\(chats): \(reason)"
  }
}
