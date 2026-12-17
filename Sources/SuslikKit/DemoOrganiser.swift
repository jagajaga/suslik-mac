import Foundation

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
  /// The preview is Tidy Chats Now's (feature: chats.tidy_now).
  var manual = false
  /// His level (feature: chats.auto_archive_level): the demo starts at Normal, so a Tidy offers a reference chat too.
  var level = "normal"
  /// The run of his last approval: what Undo after a Tidy puts back.
  var jobRun: Int64?
  /// His approval while it is archived in the background, a chat at a time (as the gateway's job).
  var job: Job?
  /// Tests and captures: the preview has a folder part too (offerFolders).
  var folders = false
  /// The run that tidied them.
  var foldersRun: Int64?
  static let foldersDone = "10 folders are now 4"
  static let folderPart = OrganiserFolders(
    before: 10, after: 4, text: "10 folders become 4",
    detail: "Each chat goes in one folder, its best one; chats you filed stay. 2 open folder questions close.",
    rows: [
      OrganiserFolder(id: 1, title: "Travel", emoji: "🧳", chats: 24, was: "Trips", from: ["Golvik", "Flights and hotels"]),
      OrganiserFolder(id: 2, title: "Suppliers", emoji: "📦", chats: 11, from: ["Invoices"]),
      OrganiserFolder(id: 3, title: "Cabin", emoji: "🏡", chats: 9, yours: true),
      OrganiserFolder(id: 4, title: "Work", emoji: "💼", chats: 17, from: ["Meetings", "Follow-ups", "Quarterly planning"]),
    ])
  /// Captures: the job waits here (after the chats archived so far) until it is let go.
  var hold = false
  /// Tests and captures: the job stops after its first chat on a failure, as the gateway's does (Try again carries on).
  var failAfterFirst = false
  struct Job {
    var count: Int
    var left: [OrganiserItem]
    var archived: [Int64] = []
    var run: Int64
    /// Why it stopped; nil while it runs.
    var failed: String?
    var done: Int { count - left.count }
  }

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

  /// The levels as the gateway words them (src/archive-rules.js LEVEL_TEXT).
  static let levels: [OrganiserLevel] = [
    OrganiserLevel(id: "gentle", title: "Gentle", detail: "Only chats that are clearly done; Suslik asks the model about the rest"),
    OrganiserLevel(id: "normal", title: "Normal", detail: "Also feeds after a week unopened and chats that went quiet for their rhythm"),
    OrganiserLevel(id: "aggressive", title: "Aggressive", detail: "Keeps only what you used in the last 7 days, pinned, kept, or waiting for you"),
  ]

  /// What a Tidy at [level] offers of the demo's chats (the gateway's planRules, in a few lines): at Gentle the clearly
  /// done ones; from Normal also a chat gone quiet for its rhythm and one he keeps to look things up in (a Tidy he asks
  /// for may offer it, marked Reference). Never an archived chat, one kept visible or one the folder demo offers a folder
  /// for. Riskiest first: the reference chat, then the most recently used.
  func tidyPicks(chats: [Chat]) -> [OrganiserItem] {
    var picks: [(Int64, String, String, String, Bool)] = [
      (102, "Trip is over", "event", "model", false),
      (105, "Answered; nothing open", "question", "oneOff", false),
      (110, "Sample is done; nothing due", "project", "faded", false),
    ]
    if level != "gentle" {
      picks.append((108, "Quiet for 7 days; it is usually busier", "chat", "quiet", false))
      picks.append((104, "Not opened for a week; you come back to it now and then", "reference", "faded", true))
    }
    let items = picks.compactMap { id, reason, kind, code, reference -> OrganiserItem? in
      guard let c = chats.first(where: { $0.id == id }), !c.archived, !keep.contains(id) else { return nil }
      return OrganiserItem(chatId: id, title: c.displayTitle, reason: reason, kind: kind, lastOpened: c.updatedAt, code: code, reference: reference)
    }
    return items.sorted { a, b in a.reference != b.reference ? a.reference : a.lastOpened > b.lastOpened }
  }

  /// As the gateway (src/organiser.js held): the chats it is putting away, in its preview or archived by it. The demo's
  /// folder suggestions leave these out, so a chat is never offered for archiving and for a folder at once.
  func held(chats: [Chat]) -> Set<Int64> {
    var ids = Set(preview?.map(\.chatId) ?? [])
    ids.formUnion(job?.left.map(\.chatId) ?? [])
    for c in chats where c.archived && reasons[c.id] != nil { ids.insert(c.id) }
    return ids
  }

  static func clip(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n - 1)) + "…" : s }

  func view(chats: [Chat]) -> OrganiserView {
    let live = preview?.filter { i in chats.contains { $0.id == i.chatId && !$0.archived } }
    let count = live?.count ?? 0
    var note: OrganiserNote?
    if approved, job == nil, let last = runs.last {
      let names = last.chatIds.compactMap { id in chats.first { $0.id == id } }.map { Self.clip($0.displayTitle, 24) }
      let tidied = foldersRun == last.run
      let archived = "Archived \(names.prefix(2).joined(separator: ", "))\(names.count > 2 ? " + \(names.count - 2)" : "")"
      if tidied, names.isEmpty {
        note = OrganiserNote(run: last.run, at: last.at, count: 0, text: Self.foldersDone, detail: "Each chat is in one folder now.")
      } else {
        note = OrganiserNote(run: last.run, at: last.at, count: names.count, text: tidied ? "\(archived); \(Self.foldersDone)" : archived,
                             detail: "They're in Archive, each with the reason.")
      }
    }
    return OrganiserView(
      enabled: enabled, approved: approved,
      preview: live.map {
        let title = count == 0 && folders ? "Tidy your folders?" : "Archive \(EnglishCount.of(count, "chat"))?"
        return OrganiserPreview(count: count, text: count == 0 && folders ? "Suslik can tidy your folders: \(Self.folderPart.text)" : manual ? title : "Suslik can archive \(EnglishCount.of(count, "chat")) you haven't needed",
                                items: $0, manual: manual, title: title, folders: folders ? Self.folderPart : nil)
      },
      note: note,
      archiving: job.map { j in
        var a = OrganiserArchiving.running(j.count); a.done = j.done; a.archived = j.archived.count
        if let why = j.failed { a.failed = true; a.reason = why; a.text = "Archived \(a.archived) of \(EnglishCount.of(j.count, "chat")): \(why)" }
        return a
      },
      today: OrganiserToday(archived: runs.reduce(0) { $0 + $1.chatIds.count }),
      reasons: reasons, keepVisible: keep, level: level, levels: Self.levels, undoRun: job?.run ?? jobRun)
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

  /// As the gateway: the approval is recorded and answered at once; the chats are archived after it (runOrganiserJob).
  public func approveOrganiser(exclude: [Int64], folders: Bool?) async throws -> OrganiserView {
    organiserApproves += 1
    organiserExcludes.append(exclude)
    organiserFolderSays.append(folders)
    while organiserAnswerHeld { try? await Task.sleep(for: .milliseconds(5)) }
    try requireOrganiser()
    if organiserDemo.job?.failed != nil { // Try again: the job carries on with the chats still to archive
      organiserDemo.job?.failed = nil
      organiserDemo.failAfterFirst = false
      let v = organiserView
      emit(.organiser(v))
      Task { await self.runOrganiserJob() }
      return v
    }
    guard organiserDemo.job == nil else { return organiserView } // pressed again while it runs
    guard let items = organiserDemo.preview else { return organiserView }
    let excluded = Set(exclude)
    for id in exclude where !organiserDemo.keep.contains(id) { organiserDemo.keep.append(id) }
    let left = items.filter { !excluded.contains($0.chatId) }
    if left.isEmpty, organiserDemo.folders, folders == true { // only the folders: done at once
      organiserDemo.runs.append((organiserDemo.nextRun, Date().timeIntervalSince1970, []))
    } else {
      organiserDemo.job = DemoOrganiser.Job(count: left.count, left: left, run: organiserDemo.nextRun)
    }
    if let folders { // not said (an app that does not show them): they stay offered
      if folders, organiserDemo.folders { organiserDemo.foldersRun = organiserDemo.nextRun }
      organiserDemo.folders = false
    }
    organiserDemo.jobRun = organiserDemo.nextRun
    organiserDemo.nextRun += 1
    organiserDemo.preview = nil
    organiserDemo.manual = false
    organiserDemo.approved = true
    let v = organiserView
    emit(.organiser(v))
    emitFolders()  // what it holds back changed, and with it the folder suggestions shown
    Task { await self.runOrganiserJob() }
    return v
  }

  /// Tests: approve answers only once let go (false), as a server slow to answer.
  public func holdOrganiserAnswer(_ on: Bool) { organiserAnswerHeld = on }

  /// Tests and captures: the preview has a folder part, beside its chats or alone.
  public func offerFolders(only: Bool = false) {
    organiserDemo.folders = true
    if only { organiserDemo.preview = [] }
    emit(.organiser(organiserView))
  }

  /// Captures: the demo's archiving waits (true) after the chats archived so far, or goes on (false).
  public func holdOrganiser(_ on: Bool) { organiserDemo.hold = on }

  /// Tests and captures: the next job stops after its first chat with "the server is busy right now".
  public func failOrganiser(_ on: Bool) { organiserDemo.failAfterFirst = on }

  /// The chats of the approval archived one by one (about a second each in the apps' demo), each leaving the list as
  /// it goes, then the note with Undo.
  func runOrganiserJob() async {
    guard !organiserJobRunning else { return }
    organiserJobRunning = true
    defer { organiserJobRunning = false }
    while var job = organiserDemo.job {
      if wordDelay > 0 { try? await Task.sleep(for: .seconds(wordDelay * 20)) }
      while organiserDemo.hold { try? await Task.sleep(for: .milliseconds(100)) }
      // Undo stopped it meanwhile (feature: chats.tidy_now): nothing more is archived.
      guard let now = organiserDemo.job, now.run == job.run, now.failed == nil else { return }
      job = now
      if organiserDemo.failAfterFirst, !job.archived.isEmpty, !job.left.isEmpty {
        job.failed = "the server is busy right now"
        organiserDemo.job = job
        emit(.organiser(organiserView))
        return
      }
      guard let it = job.left.first else {
        organiserDemo.job = nil
        if !job.archived.isEmpty { organiserDemo.runs.append((job.run, Date().timeIntervalSince1970, job.archived)) }
        emit(.organiser(organiserView))
        emitFolders()
        return
      }
      job.left.removeFirst()
      if let i = chatList.firstIndex(where: { $0.id == it.chatId }), !chatList[i].archived {
        chatList[i].archived = true
        organiserDemo.reasons[it.chatId] = it.reason
        job.archived.append(it.chatId)
        emit(.chat(chatList[i]))
      }
      organiserDemo.job = job
      emit(.organiser(organiserView))
    }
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

  /// As the gateway's POST /organiser/tidy: a fresh preview at his level (nil: nothing to tidy); nothing archived yet.
  /// Takes a moment, as the server does, so the sheet's "Looking…" shows.
  public func tidyOrganiser() async throws -> OrganiserView {
    organiserTidies += 1
    try requireOrganiser()
    if wordDelay > 0 { try? await Task.sleep(for: .seconds(wordDelay * 20)) }
    while organiserTidyHeld { try? await Task.sleep(for: .milliseconds(20)) }
    let picks = organiserDemo.tidyPicks(chats: chatList)
    organiserDemo.preview = picks.isEmpty ? nil : picks
    organiserDemo.manual = !picks.isEmpty
    let v = organiserView
    emit(.organiser(v))
    emitFolders()
    return v
  }

  /// As the gateway's POST /organiser/undo {job: true}: his last approval's chats back, its archiving stopped if it
  /// still runs; never another run.
  public func undoOrganiserJob() async throws -> OrganiserView {
    organiserJobUndos += 1
    try requireOrganiser()
    if let job = organiserDemo.job {
      organiserDemo.job = nil
      put(back: job.archived)
    } else if let run = organiserDemo.jobRun, let k = organiserDemo.runs.firstIndex(where: { $0.run == run }) {
      put(back: organiserDemo.runs[k].chatIds)
      organiserDemo.runs.remove(at: k)
    }
    organiserDemo.jobRun = nil
    let v = organiserView
    emit(.organiser(v))
    emitFolders()
    return v
  }

  private func put(back ids: [Int64]) {
    for id in ids {
      organiserDemo.reasons[id] = nil
      guard let i = chatList.firstIndex(where: { $0.id == id }) else { continue }
      chatList[i].archived = false
      emit(.chat(chatList[i]))
    }
  }

  /// As the gateway's PUT /organiser/level: 400 for a level it does not know.
  public func setOrganiserLevel(_ level: String) async throws -> OrganiserView {
    organiserLevelSets.append(level)
    try requireOrganiser()
    guard DemoOrganiser.levels.contains(where: { $0.id == level }) else { throw GatewayError(status: 400, message: "Unknown level") }
    organiserDemo.level = level
    let v = organiserView
    emit(.organiser(v))
    return v
  }

  /// Tests and captures: Tidy answers only once let go (false).
  public func holdOrganiserTidy(_ on: Bool) { organiserTidyHeld = on }

  public func keepVisible(chatId: Int64, on: Bool) async throws {
    try requireOrganiser()
    guard chatList.contains(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    organiserDemo.keep.removeAll { $0 == chatId }
    if on { organiserDemo.keep.append(chatId) }
    emit(.organiser(organiserView))
  }
}
