import Foundation

// feature: chats.folders.suggestions
/// The demo's chat organiser (the gateway's src/organiser.js, in memory): a first run's preview of three of the demo's
/// chats with the server's kind of reasons, the archived Book club with its reason, approve (minus the unticked, which
/// become Keep visible), a note with Undo for the run, and Keep visible. The wording is the server's.
public struct DemoOrganiser {
  var enabled = false
  var approved = false
  var preview: [OrganiserItem]?
  /// The runs not undone, newest last: their chats and when.
  var runs: [(run: Int64, at: TimeInterval, chatIds: [Int64])] = []
  var reasons: [Int64: String] = [:]
  var keep: [Int64] = []
  var nextRun: Int64 = 1

  static func seed(chats: [Chat], now: TimeInterval = 0) -> DemoOrganiser {
    var o = DemoOrganiser()
    o.enabled = true
    // Never a chat the folder demo offers a folder for (the gateway's rule, src/organiser.js held): the Golvik trip's
    // Trips suggestion waits, unshown, while the trip is here; the Supplier shortlist is offered a Suppliers folder.
    let picks: [(Int64, String, String)] = [
      (102, "Trip is over", "event"),
      (105, "Answered; nothing open", "question"),
      (110, "Sample is done; nothing due", "project"),
    ]
    o.preview = picks.compactMap { id, reason, kind in
      chats.first { $0.id == id }.map { OrganiserItem(chatId: id, title: $0.displayTitle, reason: reason, kind: kind, lastOpened: $0.updatedAt) }
    }
    // Book club is the one Suslik archived; the others in Archive (Tidy up's combined sources) were not its doing.
    for c in chats where c.archived && c.id == bookClub { o.reasons[c.id] = "Book chosen; nothing open" }
    return o
  }

  static let bookClub: Int64 = 106

  /// As the gateway (src/organiser.js held): the chats it is putting away, in its preview or archived by it. The demo's
  /// folder suggestions leave these out, so a chat is never offered for archiving and for a folder at once.
  func held(chats: [Chat]) -> Set<Int64> {
    var ids = Set(preview?.map(\.chatId) ?? [])
    for c in chats where c.archived && reasons[c.id] != nil { ids.insert(c.id) }
    return ids
  }

  static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

  func view(chats: [Chat]) -> OrganiserView {
    let live = preview?.filter { i in chats.contains { $0.id == i.chatId && !$0.archived } }
    let count = live?.count ?? 0
    var note: OrganiserNote?
    if approved, let last = runs.last {
      let names = last.chatIds.compactMap { id in chats.first { $0.id == id } }.map { Self.clip($0.displayTitle, 24) }
      note = OrganiserNote(run: last.run, at: last.at, count: names.count,
                           text: "Archived \(names.prefix(2).joined(separator: ", "))\(names.count > 2 ? " + \(names.count - 2)" : "")")
    }
    return OrganiserView(
      enabled: enabled, approved: approved,
      preview: live.map { OrganiserPreview(count: count, text: "Suslik can archive \(EnglishCount.of(count, "chat")) you haven't needed", items: $0) },
      note: note, today: OrganiserToday(archived: runs.reduce(0) { $0 + $1.chatIds.count }),
      reasons: reasons, keepVisible: keep)
  }
}

extension DemoBackend {
  var organiserView: OrganiserView { organiserDemo.view(chats: chatList) }

  private func requireOrganiser() throws {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard organiserDemo.enabled else { throw GatewayError(status: 501, message: "The organiser is not enabled on this server") }
  }

  public func organiser() async throws -> OrganiserView {
    try requireOrganiser()
    return organiserView
  }

  public func approveOrganiser(exclude: [Int64]) async throws -> OrganiserView {
    try requireOrganiser()
    let items = organiserDemo.preview ?? []
    let excluded = Set(exclude)
    var done: [Int64] = []
    for it in items where !excluded.contains(it.chatId) {
      guard let i = chatList.firstIndex(where: { $0.id == it.chatId }), !chatList[i].archived else { continue }
      chatList[i].archived = true
      organiserDemo.reasons[it.chatId] = it.reason
      done.append(it.chatId)
      emit(.chat(chatList[i]))
    }
    for id in exclude where !organiserDemo.keep.contains(id) { organiserDemo.keep.append(id) }
    if !done.isEmpty {
      organiserDemo.runs.append((organiserDemo.nextRun, Date().timeIntervalSince1970, done))
      organiserDemo.nextRun += 1
    }
    organiserDemo.preview = nil
    organiserDemo.approved = true
    let v = organiserView
    emit(.organiser(v))
    emitFolders()  // what it holds back changed, and with it the folder suggestions shown
    return v
  }

  public func undoOrganiser(run: Int64) async throws -> OrganiserView {
    try requireOrganiser()
    if let k = organiserDemo.runs.firstIndex(where: { $0.run == run }) {
      for id in organiserDemo.runs[k].chatIds {
        organiserDemo.reasons[id] = nil
        guard let i = chatList.firstIndex(where: { $0.id == id }) else { continue }
        chatList[i].archived = false
        emit(.chat(chatList[i]))
      }
      organiserDemo.runs.remove(at: k)
    }
    let v = organiserView
    emit(.organiser(v))
    emitFolders()
    return v
  }

  public func keepVisible(chatId: Int64, on: Bool) async throws {
    try requireOrganiser()
    guard chatList.contains(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    organiserDemo.keep.removeAll { $0 == chatId }
    if on { organiserDemo.keep.append(chatId) }
    emit(.organiser(organiserView))
  }
}
