import Foundation

// feature: chats.folders.tidy
// feature: chats.tidy.hint
// feature: chats.folders.tidy.background
/// The demo's Tidy up (the gateway's src/tidy.js, in memory): a 🧳 Trips folder with three groups (the four Golvik
/// chats, one pinned, so asked about, one with background work, so held back; the cabin weekend, whose booking chat has
/// an automation that moves; the passport renewal, whose first combine fails so Retry can be seen), a 💶 Finance folder
/// with a group of two, a combine that can still be undone, and a new chat that starts what "Golvik hotel" covers (its
/// continue hint). Combine runs as the server's background jobs do, one at a time with real pauses (none in tests):
/// queued, summarising, archiving, done; the new chat is listed at once, "summarising…". Combine all, Retry, Not
/// these, Undo and the hint work as on the server; the wording is the server's.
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
  /// The combines run here (the server's tidy_jobs), shown until dismissed; by the tap's key; waiting their turn.
  var jobs: [TidyJob] = []
  var jobByKey: [String: Int64] = [:]
  var queue: [Int64] = []
  var running = false
  var nextJobId: Int64 = 1
  /// What each job combines: the group as it was when Combine was pressed, the ticked chats, the folder.
  var plans: [Int64: (group: TidyGroup, chats: [TidyChat], folderId: Int64?)] = [:]
  /// Groups whose next combine fails (once): the passport renewal's.
  var failOnce: Set<Int64> = [4]
  /// Seconds per step, times this (0 in tests: the steps follow one another at once).
  var pace: Double = 1
  /// As a server from before background combines: the answer waits for the combine, no jobs, no Combine all.
  var legacy = false
  /// The jobs wait their turn until let go (tests look at a combine before it runs).
  var hold = false

  /// How long a finished combine stays in its group's place, and how long the indicator counts it (the server's).
  static let doneShown: TimeInterval = 600
  static let doneCounted: TimeInterval = 60

  /// The view as of now: done combines stay in their place for a while (and out of Recent meanwhile).
  var view: TidyView {
    let now = Date().timeIntervalSince1970
    let shownGroups = legacy ? groups.map { var g = $0; g.job = nil; return g }
      : groups.filter { g in !(g.job?.state == .done && (g.job?.updatedAt ?? 0) < now - Self.doneShown) }
    let inPlace = Set(shownGroups.compactMap { $0.job?.state == .done ? $0.job?.combineId : nil })
    let shown = jobs.filter { $0.state != .done || $0.updatedAt >= now - Self.doneShown }
    return TidyView(groups: shownGroups, recent: recent.filter { !inPlace.contains($0.id) }, computedAt: computedAt, computing: false,
                    jobs: legacy ? [] : shown, activity: legacy ? nil : Self.activity(shown, now: now))
  }

  /// The server's words for the indicator (tidy.js activity).
  static func activity(_ shown: [TidyJob], now: TimeInterval) -> TidyActivity? {
    let active = shown.filter(\.isActive).count
    let failed = shown.filter { $0.state == .failed }.count
    let done = shown.filter { $0.state == .done && $0.updatedAt >= now - doneCounted }.count
    guard active + failed + done > 0 else { return nil }
    var parts: [String] = []
    if active > 0 { parts.append("Combining \(EnglishCount.of(active, "group"))…") }
    if done > 0 && active > 0 { parts.append("\(done) done") }
    if active == 0 && done > 0 { parts.append("Combined \(EnglishCount.of(done, "group"))") }
    if failed > 0 { parts.append("\(EnglishCount.of(failed, "group")) couldn’t be combined") }
    return TidyActivity(active: active, failed: failed, done: done, text: parts.joined(separator: " · "))
  }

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
    add(130, "Cabin booking", av("🛶", "travel", "#2E8B57"), [
      me(1, 130, "Book the lake cabin for the 16–18 May weekend, for four.", 7 * day + 900),
      bot(2, 130, "Held the Pinewood cabin for 16–18 May: €420 for the two nights. The deposit is due by Friday; I'll remind you on Thursday.", 7 * day),
    ])
    add(131, "Cabin packing list", av("🎒", "travel", "#C9732E"), [
      me(1, 131, "What should we pack for the cabin weekend?", 6 * day + 500),
      bot(2, 131, "Bedding is provided. Bring towels, a torch, board games and food for two dinners; the nearest shop closes at 18:00.", 6 * day),
    ])
    add(132, "Passport photos", av("📸", "personal", "#8E6CC3"), [
      me(1, 132, "Where can I get passport photos taken this week?", 8 * day + 400),
      bot(2, 132, "The booth at the station takes ones that pass for €8; the print shop on Mill Street does them in 10 minutes for €12.", 8 * day),
    ])
    add(133, "Passport appointment", av("🛂", "personal", "#4A7FB5"), [
      me(1, 133, "Book a passport renewal appointment before the trip.", 8 * day - 3_000),
      bot(2, 133, "The earliest slot is Tuesday at 09:40. Bring the old passport, two photos and €75.", 8 * day - 3_200),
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
      Folder(id: tripsFolder, title: "Trips", emoji: "🧳", position: 4, chatIds: [120, 121, 122, 123, 130, 131, 132, 133, hintChat]),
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
      TidyGroup(id: 3, folderIds: [tripsFolder], headline: "These 2 chats are all about the cabin weekend", about: "the cabin weekend",
                title: "Cabin weekend", reason: "Both plan the same 16–18 May stay at the lake cabin", score: 0.81,
                chats: [row(130, state: .ask, note: "Automation “Cabin deposit reminder” will move to the new chat", confirm: ["automation:130"]), row(131)]),
      TidyGroup(id: 4, folderIds: [tripsFolder], headline: "These 2 chats are all about the passport renewal", about: "the passport renewal",
                title: "Passport renewal", reason: "Both get the passport renewed before the trip", score: 0.78, chats: [row(132), row(133)]),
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

  /// As a server from before background combines (the apps' older-server path): no jobs, no Combine all.
  public func setTidyLegacy(_ on: Bool) { tidyDemo.legacy = on }

  /// Combines wait their turn ([on]) or go (tests look at one before it runs).
  public func holdTidyJobs(_ on: Bool) {
    tidyDemo.hold = on
    if !on { Task { await runQueue() } }
  }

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

  private func refuse(_ message: String, _ extra: [String: Any]) -> GatewayError {
    var body = extra; body["error"] = message
    return GatewayError(status: 409, message: message, body: try? JSONSerialization.data(withJSONObject: body))
  }

  /// What combining [chatIds] of [group] needs (the server's checkGroup): the chats, those held back and what is still
  /// to confirm. Throws for what no confirmation fixes.
  private func check(_ group: TidyGroup, chatIds: [Int64], agreed: Set<String>) throws -> (rows: [TidyChat], blocked: [TidyChat], missing: [[String: Any]]) {
    let ids = chatIds.reduce(into: [Int64]()) { if !$0.contains($1) { $0.append($1) } }
    guard ids.allSatisfy({ id in group.chats.contains { $0.id == id } }) else {
      throw GatewayError(status: 400, message: "Only chats of this suggestion can be combined")
    }
    guard ids.count >= 2 else { throw GatewayError(status: 400, message: "Pick two or more chats to combine") }
    let rows = ids.compactMap { id in group.chats.first { $0.id == id } }
    let missing = rows.flatMap { c in
      c.confirm.filter { !agreed.contains($0) }.map { ["token": $0, "chatId": c.id, "groupId": group.id, "text": "\(c.title): \(c.note)"] as [String: Any] }
    }
    return (rows, rows.filter { $0.state == .blocked }, missing)
  }

  private func blockedError(_ blocked: [(TidyChat, Int64)]) -> GatewayError {
    let b = blocked[0].0
    return refuse("“\(b.title)” can’t be combined now: \(b.note.prefix(1).lowercased() + b.note.dropFirst()). Uncheck it.",
                  ["blocked": blocked.map { ["chatId": $0.0.id, "groupId": $0.1, "note": $0.0.note] as [String: Any] }])
  }

  public func combineTidy(_ r: TidyCombineRequest) async throws -> TidyStart {
    try offlineCheck()
    if let id = tidyDemo.jobByKey[r.clientKey], let job = tidyDemo.jobs.first(where: { $0.id == id }) {
      return TidyStart(job: job, view: tidyDemo.view)
    }
    if tidyDemo.legacy, let id = tidyDemo.byKey[r.clientKey], let c = tidyDemo.recent.first(where: { $0.id == id }),
       let chat = chatList.first(where: { $0.id == c.chatId }) {
      return TidyStart(done: TidyCombineResult(combine: c, chat: chat))
    }
    guard let group = tidyDemo.groups.first(where: { $0.id == r.groupId }) else { throw GatewayError(status: 404, message: "Suggestion not found") }
    if let job = group.job, job.isActive { return TidyStart(job: job, view: tidyDemo.view) }
    let checked = try check(group, chatIds: r.chatIds, agreed: Set(r.confirm))
    if !checked.blocked.isEmpty { throw blockedError(checked.blocked.map { ($0, group.id) }) }
    if !checked.missing.isEmpty { throw refuse("Confirm first", ["title": "Before combining", "confirm": checked.missing]) }
    let job = enqueue(group, chats: checked.rows, folderId: r.folderId, clientKey: r.clientKey)
    if tidyDemo.legacy {
      // The older server answered only once it was done, and listed no jobs.
      await runQueue()
      guard let done = tidyDemo.jobs.first(where: { $0.id == job.id }), let c = done.combine,
            let chat = chatList.first(where: { $0.id == c.chatId }) else {
        throw GatewayError(status: 502, message: tidyDemo.jobs.first { $0.id == job.id }?.error ?? "Combining failed")
      }
      tidyDemo.groups.removeAll { $0.id == group.id }
      tidyDemo.jobs.removeAll { $0.id == job.id }
      if !r.clientKey.isEmpty { tidyDemo.byKey[r.clientKey] = c.id }
      emitTidy()
      return TidyStart(done: TidyCombineResult(combine: c, chat: chat))
    }
    return TidyStart(job: tidyDemo.jobs.first { $0.id == job.id }, view: tidyDemo.view)
  }

  // feature: chats.folders.tidy.combine_all
  public func combineAllTidy(_ r: TidyCombineAllRequest) async throws -> TidyAllStart {
    try offlineCheck()
    if tidyDemo.legacy { throw GatewayError(status: 404, message: "Route POST:/api/v1/tidy/combine-all not found") }
    guard !r.groups.isEmpty else { throw GatewayError(status: 400, message: "Nothing to combine") }
    // The same tap again: its jobs, nothing new.
    let keyed = Set(tidyDemo.jobByKey.filter { $0.key.hasPrefix("\(r.clientKey):") }.values)
    if !r.clientKey.isEmpty, !keyed.isEmpty { return TidyAllStart(jobs: tidyDemo.jobs.filter { keyed.contains($0.id) }, view: tidyDemo.view) }
    var checks: [(TidyGroup, [TidyChat])] = []
    var skipped: [TidyAllStart.Skipped] = []
    var already: [TidyJob] = []
    var blocked: [(TidyChat, Int64)] = []
    var missing: [[String: Any]] = []
    for part in r.groups {
      guard let g = tidyDemo.groups.first(where: { $0.id == part.id }) else {
        skipped.append(.init(groupId: part.id, error: "Suggestion not found")); continue
      }
      if let job = g.job, job.isActive { already.append(job); continue }
      do {
        let c = try check(g, chatIds: part.chatIds, agreed: Set(r.confirm))
        blocked += c.blocked.map { ($0, g.id) }
        missing += c.missing
        checks.append((g, c.rows))
      } catch let e as GatewayError {
        skipped.append(.init(groupId: part.id, error: e.message))
      }
    }
    if !blocked.isEmpty { throw blockedError(blocked) }
    if !missing.isEmpty {
      let chats = Set(missing.compactMap { $0["chatId"] as? Int64 }).count
      let text = EnglishCount.of(chats, "chat needs", "chats need") + " your OK before " + EnglishCount.of(checks.count, "group is", "groups are") + " combined:"
      throw refuse("Confirm first", ["title": "Before combining", "text": text, "confirm": missing])
    }
    if checks.isEmpty && already.isEmpty { throw refuse(skipped.first?.error ?? "Nothing to combine", [:]) }
    let made = checks.enumerated().map { i, c in enqueue(c.0, chats: c.1, folderId: r.folderId, clientKey: r.clientKey.isEmpty ? "" : "\(r.clientKey):\(i)") }
    let ids = Set(made.map(\.id))
    return TidyAllStart(jobs: already + tidyDemo.jobs.filter { ids.contains($0.id) }, skipped: skipped, view: tidyDemo.view)
  }

  // feature: chats.folders.tidy.background
  public func retryTidyJob(id: Int64) async throws -> TidyStart {
    try offlineCheck()
    guard let job = tidyDemo.jobs.first(where: { $0.id == id }), let plan = tidyDemo.plans[id] else { throw GatewayError(status: 404, message: "Nothing to retry") }
    guard job.state == .failed else { return TidyStart(job: job, view: tidyDemo.view) }
    guard let gi = tidyDemo.groups.firstIndex(where: { $0.id == job.groupId }) else { throw GatewayError(status: 409, message: "This suggestion was turned down") }
    var again = job
    again.state = .queued; again.step = "queued"; again.text = "Combining…"; again.error = ""; again.retryLabel = ""
    again.updatedAt = Date().timeIntervalSince1970
    again.chatId = makeChat(for: id, group: plan.group, chats: plan.chats, folderId: plan.folderId)
    save(again)
    tidyDemo.groups[gi].job = again
    tidyDemo.queue.append(id)
    emitTidy()
    Task { await runQueue() }
    return TidyStart(job: again, view: tidyDemo.view)
  }

  public func dismissTidyJob(id: Int64) async throws -> TidyView {
    try offlineCheck()
    guard let job = tidyDemo.jobs.first(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Nothing here") }
    if job.isActive { throw GatewayError(status: 409, message: "Still combining") }
    tidyDemo.jobs.removeAll { $0.id == id }
    for i in tidyDemo.groups.indices where tidyDemo.groups[i].job?.id == id { tidyDemo.groups[i].job = nil }
    emitTidy()
    return tidyDemo.view
  }

  /// One job for [group]: its new chat now (in the list at once, "summarising…"), the rest in its turn.
  private func enqueue(_ group: TidyGroup, chats: [TidyChat], folderId: Int64?, clientKey: String) -> TidyJob {
    let id = tidyDemo.nextJobId
    tidyDemo.nextJobId += 1
    let now = Date().timeIntervalSince1970
    var snapshot = group
    snapshot.job = nil
    tidyDemo.plans[id] = (snapshot, chats, folderId)
    var job = TidyJob(id: id, groupId: group.id, state: .queued, step: "queued", text: "Combining…", title: group.title,
                      chatIds: chats.map(\.id), createdAt: now, updatedAt: now)
    job.chatId = makeChat(for: id, group: group, chats: chats, folderId: folderId)
    tidyDemo.jobs.append(job)
    if !clientKey.isEmpty { tidyDemo.jobByKey[clientKey] = id }
    if let i = tidyDemo.groups.firstIndex(where: { $0.id == group.id }) { tidyDemo.groups[i].job = job }
    tidyDemo.queue.append(id)
    emitTidy()
    if !tidyDemo.legacy { Task { await runQueue() } }
    return job
  }

  /// The new chat, as the server makes it first: named, in its folders, its first message the owner's own questions
  /// with links (the digest replaces it once written).
  private func makeChat(for jobId: Int64, group: TidyGroup, chats: [TidyChat], folderId: Int64?) -> Int64 {
    nextChatId += 1
    let now = Date().timeIntervalSince1970
    let asked = chats.map { c in
      let first = (msgs[c.id] ?? []).first { !$0.fromBot }?.text ?? ""
      return "**[\(c.title)](suslik://chat/\(c.id))**\nYou asked: \(Markdown.preview(first, limit: 140))"
    }
    let first = Message(id: 1, chatId: nextChatId, role: "assistant",
                        text: "Combining \(EnglishCount.of(chats.count, "chat")) into this one; a summary of each follows in a moment.\n\n"
                          + asked.joined(separator: "\n\n"), date: now)
    let firstAvatar = chatList.first { $0.id == chats.first?.id }?.avatar ?? Avatar(emoji: "🧩", category: "other", color: "#8E7CC3")
    var chat = Chat(id: nextChatId, title: group.title, updatedAt: now, lastMessage: first, avatar: firstAvatar)
    chat.avatar.fileId = nil
    chat.combining = ChatCombining(jobId: jobId, state: "summarising", text: "summarising…")
    // Read up to its first message, as the gateway makes it: the new chat is not unread, nor when the digests come in.
    chat.lastReadId = first.id
    msgs[chat.id] = [first]
    chatList.insert(chat, at: 0)
    let ids = chats.map(\.id)
    for i in folderList.indices where folderList[i].id == folderId || ids.allSatisfy(folderList[i].chatIds.contains) {
      if !folderList[i].chatIds.contains(chat.id) { folderList[i].chatIds.append(chat.id) }
    }
    emit(.chat(chat))
    emitFolders()
    return chat.id
  }

  private func save(_ job: TidyJob) {
    if let i = tidyDemo.jobs.firstIndex(where: { $0.id == job.id }) { tidyDemo.jobs[i] = job }
    for i in tidyDemo.groups.indices where tidyDemo.groups[i].job?.id == job.id || (tidyDemo.groups[i].id == job.groupId && tidyDemo.groups[i].job == nil) {
      tidyDemo.groups[i].job = job
    }
  }

  /// The jobs, one at a time, as the server runs them.
  private func runQueue() async {
    guard !tidyDemo.running, !tidyDemo.hold else { return }
    tidyDemo.running = true
    while !tidyDemo.queue.isEmpty {
      let id = tidyDemo.queue.removeFirst()
      await run(id)
    }
    tidyDemo.running = false
  }

  private func pause(_ seconds: Double) async {
    let s = seconds * tidyDemo.pace
    if s > 0 { try? await Task.sleep(for: .seconds(s)) } else { await Task.yield() }
  }

  /// One job's steps: the digests (a couple of seconds), the originals archived, done (or, once for the passport
  /// renewal, failed with everything put back).
  private func run(_ id: Int64) async {
    guard var job = tidyDemo.jobs.first(where: { $0.id == id }), let plan = tidyDemo.plans[id] else { return }
    await pause(0.8)
    job.state = .running; job.step = "summarising"; job.text = "Summarising \(EnglishCount.of(plan.chats.count, "chat"))…"
    job.updatedAt = Date().timeIntervalSince1970
    save(job); emitTidy()
    await pause(2.6)
    if tidyDemo.failOnce.remove(job.groupId) != nil {
      job.state = .failed; job.error = "The summary took too long"; job.retryLabel = "Retry"
      job.text = "Couldn’t combine: \(job.error). Nothing was lost: the chats are as they were."
      job.updatedAt = Date().timeIntervalSince1970
      if let i = chatList.firstIndex(where: { $0.id == job.chatId }) {
        chatList.remove(at: i); msgs[job.chatId] = nil
        for f in folderList.indices { folderList[f].chatIds.removeAll { $0 == job.chatId } }
        emit(.chatDeleted(job.chatId)); emitFolders()
      }
      job.chatId = 0
      save(job); emitTidy()
      return
    }
    job.step = "archiving"; job.text = "Archiving the originals…"; job.updatedAt = Date().timeIntervalSince1970
    if let i = chatList.firstIndex(where: { $0.id == job.chatId }) {
      chatList[i].combining = ChatCombining(jobId: id, state: "finishing", text: "finishing…")
      emit(.chat(chatList[i]))
    }
    save(job); emitTidy()
    // The digest in place of the plain first message (the server's is its model's; the demo's is each chat's last answer),
    // as the gateway sends it: the same message changed (event `message`), its chat's event only once the job is done.
    let digest = plan.chats.map { c in
      let last = (msgs[c.id] ?? []).last { $0.fromBot }?.text ?? ""
      return "**[\(c.title)](suslik://chat/\(c.id))**\n\(Markdown.preview(last, limit: 140))"
    }
    if var first = msgs[job.chatId]?.first {
      first.text = "I combined \(EnglishCount.of(plan.chats.count, "chat")) into this one. The originals are archived and linked below.\n\n"
        + digest.joined(separator: "\n\n") + "\n\nCarry on here."
      msgs[job.chatId] = [first] + (msgs[job.chatId] ?? []).dropFirst()
      if let i = chatList.firstIndex(where: { $0.id == job.chatId }) { chatList[i].lastMessage = msgs[job.chatId]?.last }
      emit(.message(first))
    }
    await pause(0.9)
    let now = Date().timeIntervalSince1970
    var pins: [Int64] = []
    for c in plan.chats {
      guard let i = chatList.firstIndex(where: { $0.id == c.id }) else { continue }
      if chatList[i].pinned { pins.append(c.id) }
      chatList[i].archived = true; chatList[i].pinned = false; chatList[i].pinOrder = 0
      emit(.chat(chatList[i]))
    }
    let c = DemoTidy.combine(id: tidyDemo.nextCombineId, chatId: job.chatId, title: plan.group.title, sources: plan.chats.map(\.id),
                             moved: plan.chats.contains { $0.confirm.contains { $0.hasPrefix("automation:") } }, at: now)
    tidyDemo.nextCombineId += 1
    tidyDemo.combinedGroups[c.id] = plan.group
    tidyDemo.unpinned[c.id] = pins
    tidyDemo.recent.insert(c, at: 0)
    if let i = chatList.firstIndex(where: { $0.id == job.chatId }) {
      chatList[i].lastMessage = msgs[job.chatId]?.last
      chatList[i].combining = nil
      emit(.chat(chatList[i]))
    }
    job.state = .done; job.step = "done"; job.text = "Combined into “\(plan.group.title)”"
    job.combineId = c.id; job.combine = c; job.updatedAt = now
    save(job); emitTidy()
  }

  public func dismissTidy(groupId: Int64) async throws -> TidyView {
    try offlineCheck()
    guard tidyDemo.groups.contains(where: { $0.id == groupId }) || tidyDemo.combinedGroups.values.contains(where: { $0.id == groupId }) else {
      throw GatewayError(status: 404, message: "Suggestion not found")
    }
    if tidyDemo.groups.first(where: { $0.id == groupId })?.job?.isActive == true { throw GatewayError(status: 409, message: "These chats are being combined right now") }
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
    // Its job leaves the sheet, and the suggestion comes back as it was: he may want it another way.
    tidyDemo.jobs.removeAll { $0.combineId == combineId }
    if let g = tidyDemo.combinedGroups.removeValue(forKey: combineId) {
      tidyDemo.groups.removeAll { $0.id == g.id }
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
