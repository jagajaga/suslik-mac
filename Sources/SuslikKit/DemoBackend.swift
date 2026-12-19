import Foundation
import CoreGraphics
import Synchronization
import ImageIO
import UniformTypeIdentifiers

/// An in-process stand-in for the gateway (`--demo` launches, screenshots, UI tests): a few chats and folders,
/// replies that stream word by word with thinking steps, like the Android app's FakeBackend.
public actor DemoBackend: Backend {
  var chatList: [Chat]
  var folderList: [Folder]
  /// Results opened from the demo's search (`POST /api/v1/find/opened`): ranked higher next time.
  var findOpened: [String: Int] = [:]
  /// The AI's pending suggestions (one of each kind), decided like the gateway's.
  private var suggestionList: [FolderSuggestion] = []
  private var nextFolderId: Int64 = 10
  var msgs: [Int64: [Message]]
  var nextChatId: Int64 = 200
  private var starredAt: [Int64: TimeInterval] = [:]
  /// When each chat's pin and each message's star last changed (ms): the newest change wins, as on the gateway.
  private var pinChangedAt: [Int64: Int64] = [:]
  private var starChangedAt: [Int64: Int64] = [:]
  /// Pins and stars fail as if the server could not be reached (tests of the waiting changes).
  /// Drafts per chat, the newest change winning, as the gateway keeps them (feature: chats.sync.drafts).
  private var draftList: [Int64: RemoteDraft] = [:]
  public private(set) var unreachable = false
  public func setUnreachable(_ on: Bool) { unreachable = on }
  /// The connection gone altogether (feature: chats.new_thread's offline capture): unreachable, and the live stream
  /// drops and cannot be opened again until it is back, so the app's own connection state says offline.
  public private(set) var offline = false
  public func setOffline(_ on: Bool) {
    offline = on
    unreachable = on
    guard on else { return }
    for c in listeners.values { c.finish(throwing: GatewayError(status: 0, message: "The server cannot be reached")) }
    listeners = [:]
  }
  /// The next send refused as the gateway refuses one for good (a 4xx with this reason): the message fails, with Resend
  /// and Delete (the captures' failed message, feature: chat.outbox).
  public private(set) var refuseNextSend: String?
  public func refuseNextSend(_ reason: String?) { refuseNextSend = reason }
  private var merged: [String: Int64] = [:]
  /// Files uploaded here (as the gateway keeps them: name, type, pixel size, the bytes).
  private var uploadedFiles: [String: (attachment: Attachment, data: Data)] = [:]
  /// The stand-in for the other sections' routes (Inbox, Meetings, People, Notes, skills): DemoSections.swift.
  let sections = DemoSections()
  /// Demo uploads wait here while it is true (pictures of an upload in progress). feature: meetings.upload
  public nonisolated let uploadsHeld = Mutex(false)
  /// Devices, passkeys, server settings and the inbox of the demo account (DemoAccount.swift).
  var account = DemoAccount()
  private var listeners: [UUID: AsyncThrowingStream<LiveEvent, Error>.Continuation] = [:]
  /// Background work (feature: chat.background_work): a running task, a finished and a failed one in chat 111.
  var backgroundList: [BackgroundWork] = []
  /// Tidy up's groups, combines and hint (DemoTidy.swift); empty unless the demo is made with `tidy`.
  var tidyDemo = DemoTidy()
  /// The chat organiser's preview, runs, reasons and Keep visible (DemoOrganiser.swift); off unless made with `organiser`.
  var organiserDemo = DemoOrganiser()
  /// The organiser's archiving is running here (DemoOrganiser.swift runOrganiserJob).
  var organiserJobRunning = false
  /// Tests: approve's answer waits while this is true; how many times approve was asked.
  var organiserAnswerHeld = false
  public internal(set) var organiserApproves = 0
  /// Tidy Chats Now's requests, Undo {job} requests and the levels set, as the tests count them.
  public internal(set) var organiserTidies = 0
  /// What each approval left out (the chats he kept).
  public internal(set) var organiserExcludes: [[Int64]] = []
  public internal(set) var organiserJobUndos = 0
  public internal(set) var organiserLevelSets: [String] = []
  var organiserTidyHeld = false
  /// Continue in New Chat: the automations bound to the chats, and the chats continued (DemoNewThread.swift).
  var threadDemo = DemoNewThread()
  /// Reply speed (seconds per streamed word); 0 for tests.
  let wordDelay: Double
  /// The keyboard layouts the demo's search reads a wrong-layout query through (DemoFind): US and Russian unless a
  /// test names its own.
  private let keyboardLayouts: KeyboardLayouts?
  var keyboard: KeyboardLayouts { keyboardLayouts ?? .demo }

  /// [benchMessages] > 0: also the scroll benchmark's chat, that long, first in the list (DemoBench.swift).
  /// [tidy]: also Tidy up's folders, chats, groups and continue hint (DemoTidy.swift): the apps' demo launches have them;
  /// the tests that count the demo's chats and folders do not. [memoryImport]: the memory import's state from the start
  /// (the iPhone's `-memory-import` captures).
  /// [organiser]: also the chat organiser's preview of a few of the demo's chats (DemoOrganiser.swift).
  public init(wordDelay: Double = 0.06, now: Date = Date(), benchMessages: Int = 0, keyboard: KeyboardLayouts? = nil, tidy: Bool = false,
              organiser: Bool = false, memoryImport: MemoryImport.Demo? = nil, circlesLang: String? = nil, recoverable: Bool = false,
              contourNamesSigned: Bool? = nil, circlesNeedsSigned: Bool? = nil, circlesBehind: Bool? = nil) {
    self.wordDelay = wordDelay
    keyboardLayouts = keyboard
    let t = now.timeIntervalSince1970
    func bot(_ id: Int64, _ chat: Int64, _ text: String, _ ago: Double) -> Message {
      Message(id: id, chatId: chat, role: "assistant", text: text, date: t - ago)
    }
    func me(_ id: Int64, _ chat: Int64, _ text: String, _ ago: Double) -> Message {
      var m = Message(id: id, chatId: chat, role: "user", text: text, date: t - ago, clientId: "demo-\(chat)-\(id)")
      m.delivery = "sent"
      return m
    }
    let chatA: [Message] = [
      me(1, 101, "Summarise where we are with the items.", 3_900),
      bot(2, 101, """
        ## Where it stands

        - **Team:** [Marcus Fairweather](suslik://person/p_marcus) and Jan are in; Tobias is thinking about it.
        - **Scope:** item 1 and item 2 first; item 3 waits until the numbers from the sample are in, some time next month.
        - **Next:** a short sample with real numbers first, then the full plan with the dates for each part.

        Next step, as agreed on the [kick-off call](suslik://meeting/rec_kickoff): a one-page plan for the sample. Want me to draft it?
        """, 3_840),
      me(3, 101, "Yes, and keep it short.", 600),
      bot(4, 101, """
        Here is the outline:

        1. Pick the items we use most.
        2. Try each one on a sample, write down the numbers.
        3. Publish what worked and what did not.

        ```python
        def scale(values: list[float], factor: float) -> list[float]:
            return [v * factor for v in values if v is not None]
        ```
        """, 540),
    ]
    var tripReply = bot(2, 102, "I found three options. **Harbour Lofts** is the best fit: rooftop sauna, 4 min from the funicular, €210 a night. Want me to book it?", 89_400)
    tripReply.card = Card(id: "c_trip", kind: "buttons", title: "Book Harbour Lofts, Sat–Mon?", options: [
      CardOption(id: "book", label: "Book it", style: "primary"),
      CardOption(id: "others", label: "Show the other two"),
      CardOption(id: "site", label: "Open the site", url: "https://hotel.example/harbour-lofts"),
    ])
    // Sizes left out on purpose, as the bot's own files arrive: the chat learns the shape from the picture itself. The
    // tall plan has a band at its top and bottom edges, so a cropped picture shows in the screenshots.
    tripReply.attachments = [Attachment(fileId: "demo-photo", name: "harbour-lofts.png", mimeType: "image/png", size: 48_200, width: 0, height: 0),
                             Attachment(fileId: "demo-plan", name: "golvik-plan.png", mimeType: "image/png", size: 30_000, width: 0, height: 0)]
    var tripMe = me(1, 102, "Find me a hotel in Golvik near the harbour for next weekend.", 90_000)
    tripMe.attachments = [Attachment(fileId: "demo-itinerary", name: "itinerary.md", mimeType: "text/markdown", size: 1_240)]
    let trip: [Message] = [tripMe, tripReply]
    var mailCard = bot(1, 103, "40 new emails since Friday. I ticked 31 that look like newsletters, promos and notifications. Untick anything you want to keep, then archive.", 260_000)
    mailCard.card = Card(id: "c_mail", kind: "checklist", title: "Archive these emails?", items: [
      CardItem(id: "m1", label: "Weekly digest — Hacker Newsletter", detail: "newsletter@hn.io", meta: "Fri", checked: true),
      CardItem(id: "m2", label: "Your order has shipped", detail: "orders@amazon.de", meta: "Sat", checked: true),
      CardItem(id: "m3", label: "Re: item 1", detail: "jan@example.com", meta: "Sat", checked: false),
      CardItem(id: "m4", label: "50% off this weekend only", detail: "promo@booking.com", meta: "Sun", checked: true),
      CardItem(id: "m5", label: "Security alert: new sign-in", detail: "no-reply@accounts.google.com", meta: "Sun", checked: false),
    ], submit: "Archive")
    let learned = bot(2, 103, "💾 Learned: updated `gmail-bulk-triage` (Substack newsletters are archived too). Say \"undo\" to revert this skill change.", 250_000)
    let mail: [Message] = [mailCard, learned]
    var plan = bot(1, 105, "Your week has two free mornings. Shall I block them for deep work?", 500_000)
    plan.card = Card(id: "c_plan", kind: "buttons", title: "Block Tue and Thu 9–12?", options: [
      CardOption(id: "yes", label: "Yes", style: "primary"), CardOption(id: "no", label: "No"),
    ])
    plan.card?.state = "answered"
    plan.card?.answer = CardAnswer(action: "option", option: "yes", summary: "Yes", at: (t - 499_000) * 1000)
    let planYes = me(2, 105, "Yes", 499_000)
    var fund = bot(1, 104, "Here is the list as a spreadsheet: 14 rows, sorted by fit.", 400_000)
    fund.attachments = [Attachment(fileId: "demo-list", name: "list-1.csv", mimeType: "text/csv", size: 2_310)]
    fund.favourite = true
    let budget = DemoBackend.budgetChat(t)
    msgs = [101: chatA, 102: trip, 103: mail, 104: [fund], 105: [plan, planYes], 110: budget]
    msgs[101]?[1].favourite = true
    func av(_ e: String, _ c: String, _ col: String) -> Avatar { Avatar(emoji: e, category: c, color: col) }
    chatList = [
      Chat(id: 101, title: "Chat A, items and notes", updatedAt: t - 540, unreadCount: 1, lastMessage: chatA.last, avatar: av("💬", "research", "#3E7BFA")),
      Chat(id: 102, title: "Trip to Golvik", updatedAt: t - 89_400, lastMessage: trip.last,
           avatar: Avatar(emoji: "✈️", category: "travel", color: "#21A0A0", fileId: "demo-photo", version: 1)),
      Chat(id: 103, title: "Mail triage", updatedAt: t - 260_000, unreadCount: 2, lastMessage: mail.last, avatar: av("✉️", "mail", "#5B8DEF")),
      Chat(id: 104, title: "Chat B", updatedAt: t - 400_000, lastMessage: fund, avatar: av("📋", "other", "#F2A541")),
      Chat(id: 105, title: "Week plan", updatedAt: t - 499_000, lastMessage: planYes, avatar: av("🗓️", "personal", "#E07A5F")),
      Chat(id: 110, title: "Sample budget", updatedAt: t - 600_000, lastMessage: budget.last, avatar: av("📊", "research", "#6C8EBF")),
    ]
    chatList[0].meetingIds = ["rec_kickoff", "rec_coffee"]
    chatList[0].pinned = true
    chatList[0].pinOrder = 1
    chatList[0].lastReadId = 3
    // A Telegram chat with unread replies over two days (the "New Messages" line, day separators).
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now).map { Calendar.current.date(bySettingHour: 9, minute: 5, second: 0, of: $0) ?? $0 }
    let y = t - (yesterday?.timeIntervalSince1970 ?? t - 86_400)
    // Seconds since midnight (the "this morning" messages stay within today, also just after midnight).
    let today = max(1, t - Calendar.current.startOfDay(for: now).timeIntervalSince1970)
    let digest: [Message] = [
      me(1, 107, "Every morning, the three things that matter in my inbox and calendar.", y + 600),
      bot(2, 107, "Will do. Yesterday: the sample plan is due Friday, Jan replied about item 1, and form 1 closes on the 30th.", y),
      bot(3, 107, "This morning: **Marcus** sent list 1, the Golvik booking is confirmed, and you have two free mornings.", min(2_400, today * 0.6)),
      bot(4, 107, "Also: the invoice from the coworking is overdue by three days. Want me to pay it from the usual card?", min(1_800, today * 0.3)),
    ]
    msgs[107] = digest
    var tg = Chat(id: 107, title: "Morning digest", updatedAt: digest[3].date, unreadCount: 2, lastMessage: digest.last,
                  avatar: av("☀️", "personal", "#E9B949"), origin: "telegram")
    tg.lastReadId = 2
    chatList.insert(tg, at: 1)
    if benchMessages > 0 {
      let bench = DemoBackend.benchChat(count: benchMessages, now: t)
      msgs[DemoBackend.benchChatId] = bench
      chatList.insert(Chat(id: DemoBackend.benchChatId, title: "Scroll benchmark", updatedAt: t, lastMessage: bench.last,
                           avatar: av("⏱️", "other", "#888888")), at: 0)
    }
    // An archived chat (the Archive place).
    let club: [Message] = [
      me(1, 106, "What did we decide for the next book club?", 1_300_000),
      bot(2, 106, "**Piranesi** by Susanna Clarke, on the 12th at Anna's.", 1_299_900),
    ]
    msgs[106] = club
    var archivedChat = Chat(id: 106, title: "Book club", updatedAt: t - 1_299_900, lastMessage: club.last, avatar: av("📚", "personal", "#7D5BA6"))
    archivedChat.archived = true
    chatList.append(archivedChat)
    // A chat about two others ("Chat about these"): its bar lists where it came from.
    let mergedFirst = bot(1, 108, "I have read [Chat A, items and notes](suslik://chat/101) and [Chat B](suslik://chat/104). What would you like to know?", 600_000)
    var both = Chat(id: 108, title: "Chat A + Chat B", updatedAt: t - 600_000, lastMessage: mergedFirst, avatar: av("🧩", "other", "#8E7CC3"))
    both.sourceChatIds = [101, 104]
    chatList.append(both)
    msgs[108] = [mergedFirst]
    // A reply that links the assistant's own workspace (feature: notes): a document, the same one linked the way the bot
    // once wrote it (a note link into its workspace, as older replies have it), a CSV log, a file, and one that is gone.
    let intros: [Message] = [
      me(1, 109, "Who do we both know at the suppliers on Marcus's list?", 700_000),
      bot(2, 109, """
        Three suppliers on Marcus's list have someone you both know; **Northwind Paper** is the warmest, through Marcus himself.

        Every call so far is logged in [supplier-calls.csv](suslik://workspace/research/supplier-calls.csv), one row per call.

        - The whole [mutual connections report](suslik://workspace/research/supplier-intros-2030-05-14.md)
        - The same report as older replies linked it: [mutual connections report](suslik://note/../../../home/node/.openclaw/workspace/research/supplier-intros-2030-05-14.md)
        - The [price sheet](suslik://workspace/research/price-sheet.pdf) from Clara
        - Last week's [first draft](suslik://workspace/research/supplier-intros-2030-05-07.md), removed since
        """, 699_000),
    ]
    msgs[109] = intros
    chatList.append(Chat(id: 109, title: "Supplier shortlist", updatedAt: t - 699_000, lastMessage: intros.last, avatar: av("🤝", "research", "#4F9D69")))
    folderList = [
      Folder(id: 1, title: "Folder 1", emoji: "📁", position: 0, chatIds: [101]),
      Folder(id: 2, title: "Folder 2", emoji: "🗂️", position: 1, chatIds: [104, 101]),
      Folder(id: 3, title: "Mail", emoji: "✉️", position: 2, chatIds: [103]),
      Folder(id: 4, title: "Personal", emoji: "🎲", position: 3, chatIds: [105]),
    ]
    // What the gateway would suggest on these chats and folders (src/folders.js), each with its reason: a folder for the
    // supplier chats, which no folder covers; the Golvik trip into Trips (never a new "Travel" next to it); Folder 1
    // into Folder 2, which already holds its only chat; one folder per chat for the rest.
    suggestionList = [
      FolderSuggestion(id: 1, kind: .create, title: "Suppliers", emoji: "🤝", chatIds: [104, 109]),
      FolderSuggestion(id: 2, kind: .add, folderId: DemoTidy.tripsFolder, chatIds: [102], why: "The Golvik trip, like your other Golvik chats"),
      FolderSuggestion(id: 3, kind: .merge, fromId: 1, intoId: 2),
      FolderSuggestion(id: 4, kind: .add, folderId: 4, chatIds: [107], why: "Your morning digest, a personal routine"),
      FolderSuggestion(id: 5, kind: .add, folderId: 2, chatIds: [108], why: "Chat A and Chat B together, both in Folder 2"),
    ]
    // A long task the bot runs in the background (feature: chat.background_work).
    let deck: [Message] = [
      me(1, 111, "Collect the material from my meetings with Vexley. Use Fable 5.2 with high thinking, only for this.", 1_500),
      bot(2, 111, "Started on Fable 5.2 with high thinking: it reads your April meetings and checks every quote against the transcripts. I'll send the file and a short summary when it's done.", 1_440),
    ]
    msgs[111] = deck
    var deckChat = Chat(id: 111, title: "Vexley notes", updatedAt: t - 1_440, lastMessage: deck.last, avatar: av("📈", "other", "#4F9D69"))
    deckChat.backgroundRunning = 1
    chatList.insert(deckChat, at: min(2, chatList.count))
    let ms = t * 1000
    backgroundList = [
      BackgroundWork(id: "bg_demo_first", chatId: 111, title: "Vexley meeting notes", status: "failed", startedAt: ms - 1_480_000,
                     endedAt: ms - 1_470_000, modelLabel: "Fable 5.2", thinking: "medium",
                     error: "LLM request rejected: this model needs a newer Claude Code"),
      BackgroundWork(id: "bg_demo_deck", chatId: 111, title: "Vexley meeting notes", startedAt: ms - 372_000, modelLabel: "Fable 5.2",
                     thinking: "high", step: BackgroundStep(id: "s14", kind: "note", label: "Reading “2026-04-09 Vexley”", helper: "Read April meetings"),
                     stepCount: 14, steps: [
                       BackgroundStep(id: "s1", kind: "thinking", label: "Thinking", summary: "You want quotes from the April meetings", status: "done"),
                       BackgroundStep(id: "s2", kind: "memory", label: "Searching memory for “Vexley”", status: "done"),
                       BackgroundStep(id: "s3", kind: "agent", label: "Starting a helper: Read April meetings", status: "done"),
                       BackgroundStep(id: "s9", kind: "note", label: "Reading “2026-04-02 Vexley intro”", helper: "Read April meetings", status: "done"),
                       BackgroundStep(id: "s14", kind: "note", label: "Reading “2026-04-09 Vexley”", helper: "Read April meetings"),
                     ]),
      BackgroundWork(id: "bg_demo_october", chatId: 111, title: "October notes check", status: "done", startedAt: ms - 1_430_000,
                     endedAt: ms - 350_000, modelLabel: "Opus 5.5", thinking: "medium", stepCount: 9,
                     steps: [BackgroundStep(id: "s1", kind: "note", label: "Reading “October notes”", status: "done"),
                             BackgroundStep(id: "s2", kind: "note", label: "Writing “October notes summary”", status: "done")],
                     result: BackgroundResult(summary: "Checked all 18 pages: three numbers are out of date and the contacts page misses Jan.",
                                              files: [BackgroundFile(name: "October notes summary.md")])),
    ]
    if tidy {
      let seeded = DemoTidy.seed(now: t)
      chatList += seeded.chats
      for (id, list) in seeded.messages { msgs[id] = list }
      folderList += seeded.folders
      tidyDemo = seeded.state
      // Combines take a few seconds a step in the apps' demo; in tests the steps follow one another at once.
      tidyDemo.pace = wordDelay > 0 ? 1 : 0
    }
    // Without Tidy up's Trips folder there is nowhere sensible for the Golvik trip: no suggestion for it.
    let folderIds = Set(folderList.map(\.id))
    suggestionList.removeAll { s in s.kind == .add && !folderIds.contains(s.folderId ?? 0) }
    let (cl, fl) = (chatList, folderList)
    suggestionList = suggestionList.map { Self.describe($0, chats: cl, folders: fl) }
    if let memoryImport { account.memoryImport = memoryImport }
    // circles' owner in another language than the device's (desk-core's owner_lang)
    if contourNamesSigned != nil || circlesNeedsSigned != nil || circlesBehind != nil || circlesLang != nil || recoverable {
      account.circles = DemoCircles(lang: circlesLang ?? DemoCircles.deviceLang, recoverable: recoverable,
                                    namesSigned: contourNamesSigned ?? !DemoCircles.started(with: "-circles-names"),
                                    needsSigned: circlesNeedsSigned ?? !DemoCircles.started(with: "-circles-needs"),
                                    behind: circlesBehind ?? DemoCircles.started(with: "-circles-behind"))
    }
    // his own contours' names are his words too, in his circles' language whether a test chose it or the device did
    // ("Затрагивает: Здоровье", never "Health" in a Russian line)
    account.contours.name(in: account.circles.lang)
    if organiser {
      organiserDemo = DemoOrganiser.seed(chats: chatList, now: t)
      // The organiser would file the morning digest into Personal by itself once he trusts it.
      if let k = suggestionList.firstIndex(where: { $0.id == 4 }) { suggestionList[k].wouldFile = true }
    }
  }

  public func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session {
    guard username == "demo", password == "demo" else { throw GatewayError(status: 401, message: "Wrong name, password or code") }
    return Session(server: "demo", token: "demo", ownerName: "Alex", botName: "Суслик")
  }

  public func chats() async throws -> [Chat] {
    if chatsUnreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    return chatList
  }
  /// Only the chat list gets no answer (a connection that died while the Mac slept, the rest answering): tests of the
  /// offline indicator. feature: offline.cache
  public private(set) var chatsUnreachable = false
  public func setChatsUnreachable(_ on: Bool) { chatsUnreachable = on }

  public func backgroundWork() async throws -> [BackgroundWork] { backgroundList }
  public func backgroundWork(chatId: Int64) async throws -> [BackgroundWork] { backgroundList.filter { $0.chatId == chatId } }
  public func cancelBackground(id: String) async throws -> BackgroundWork {
    guard let i = backgroundList.firstIndex(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "No such background task") }
    backgroundList[i].status = "cancelled"
    backgroundList[i].endedAt = Date().timeIntervalSince1970 * 1000
    backgroundList[i].canCancel = false
    backgroundList[i].step = nil
    let w = backgroundList[i]
    emit(.background(w))
    if let c = chatList.firstIndex(where: { $0.id == w.chatId }) {
      chatList[c].backgroundRunning = backgroundList.filter { $0.chatId == w.chatId && $0.isRunning && $0.isTask }.count
      emit(.chat(chatList[c]))
    }
    return w
  }
  public func folders() async throws -> FolderView { folderView }

  // MARK: folders (the gateway's src/folders.js, in memory)

  private var folderView: FolderView {
    let held = organiserHeld
    let live = suggestionList.compactMap { s -> FolderSuggestion? in
      // As the gateway: a merge of folders that no longer share most of their chats is not offered.
      if s.kind == .merge {
        guard let why = Self.mergeWhy(s.fromId, s.intoId, folderList) else { return nil }
        var m = s
        m.why = why
        return m
      }
      // As the gateway: a chat the organiser is putting away waits here, unshown, until he keeps it.
      guard s.chatIds.contains(where: held.contains) else { return s }
      var v = s
      v.chatIds.removeAll { held.contains($0) }
      if v.chatIds.isEmpty { return nil }
      if v.kind == .create && v.why == Self.createWhy(s.chatIds.count) { v.why = "" }
      return Self.describe(v, chats: chatList, folders: folderList)
    }
    return FolderView(folders: folderList.sorted { $0.position < $1.position }, suggestions: live, building: foldersBuilding)
  }

  /// Re-sort chats with AI (POST /api/v1/folders/rebuild) is sorting (feature: chats.folders.rebuild).
  private var foldersBuilding = false
  /// Tests and captures: the sort waits while this is true.
  private var rebuildHeld = false
  public func holdFoldersRebuild(_ on: Bool) { rebuildHeld = on }

  /// As the gateway: the answer at once, `building`; then, a moment later, the chats in no folder suggested for the
  /// first folder (the gateway asks a model) and `folders` says it is done.
  public func rebuildFolders() async throws -> FolderView {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard !foldersBuilding else { return folderView }
    foldersBuilding = true
    emitFolders()
    let answer = folderView
    Task { await self.finishRebuild() }
    return answer
  }

  private func finishRebuild() async {
    try? await Task.sleep(nanoseconds: UInt64(max(wordDelay * 20, 0.05) * 1e9))
    while rebuildHeld { try? await Task.sleep(nanoseconds: 50_000_000) }
    let filed = Set(folderList.flatMap(\.chatIds)), pending = Set(suggestionList.flatMap(\.chatIds)), held = organiserHeld
    let loose = chatList.filter { !$0.archived && !filed.contains($0.id) && !pending.contains($0.id) && !held.contains($0.id) }
      .sorted { $0.updatedAt > $1.updatedAt }.prefix(3)
    if let f = folderList.sorted(by: { $0.position < $1.position }).first(where: { $0.id > 0 }), !loose.isEmpty {
      nextSuggestionId += 1
      suggestionList.append(Self.describe(FolderSuggestion(id: nextSuggestionId, kind: .add, folderId: f.id, chatIds: loose.map(\.id),
                                                           why: "Sorted again: these chats were in no folder"),
                                          chats: chatList, folders: folderList))
    }
    foldersBuilding = false
    emitFolders()
  }

  /// The chats the demo organiser is putting away (DemoOrganiser.held); none when it is off.
  var organiserHeld: Set<Int64> { organiserDemo.enabled ? organiserDemo.held(chats: chatList) : [] }

  /// The gateway's merge rule (src/folders.js MERGE_OVERLAP): 60% of the folder that goes is in the other already;
  /// the reason says how much. nil: no merge.
  static func mergeWhy(_ fromId: Int64?, _ intoId: Int64?, _ folders: [Folder]) -> String? {
    guard let a = folders.first(where: { $0.id == fromId }), let b = folders.first(where: { $0.id == intoId }) else { return nil }
    let shared = a.chatIds.filter { b.chatIds.contains($0) }.count
    guard shared > 0, Double(shared) >= 0.6 * Double(a.chatIds.count) else { return nil }
    if shared == a.chatIds.count { return a.chatIds.count == 1 ? "Its only chat is already in \(b.title)" : "All \(shared) of its chats are already in \(b.title)" }
    return "Most of \(a.title)'s chats are already in \(b.title)"
  }

  func emitFolders() { emit(.folders(folderView)) }

  private func folderIndex(_ id: Int64) throws -> Int {
    guard let i = folderList.firstIndex(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Folder not found") }
    return i
  }

  private func requireChat(_ id: Int64) throws {
    guard chatList.contains(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Chat not found") }
  }

  /// One emoji (the first), as the gateway keeps it.
  private static func oneEmoji(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces).first.map(String.init) ?? "" }

  public func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { throw GatewayError(status: 400, message: "A folder needs a title") }
    let f = Folder(id: nextFolderId, title: t, emoji: Self.oneEmoji(emoji).isEmpty ? "📁" : Self.oneEmoji(emoji),
                   position: (folderList.map(\.position).max() ?? -1) + 1, chatIds: chatIds.filter { id in chatList.contains { $0.id == id } })
    nextFolderId += 1
    folderList.append(f)
    emitFolders()
    return f
  }

  public func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder {
    let i = try folderIndex(id)
    if let title {
      let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !t.isEmpty else { throw GatewayError(status: 400, message: "A folder needs a title") }
      folderList[i].title = t
    }
    if let emoji, !Self.oneEmoji(emoji).isEmpty { folderList[i].emoji = Self.oneEmoji(emoji) }
    suggestionList = suggestionList.map { Self.describe($0, chats: chatList, folders: folderList) }
    emitFolders()
    return folderList[i]
  }

  public func deleteFolder(id: Int64) async throws {
    folderList.remove(at: try folderIndex(id))
    suggestionList.removeAll { $0.folderIds.contains(id) }
    emitFolders()
  }

  public func reorderFolders(ids: [Int64]) async throws -> FolderView {
    let order = ids.filter { id in folderList.contains { $0.id == id } }
    let rest = folderList.sorted { $0.position < $1.position }.map(\.id).filter { !order.contains($0) }
    for (pos, id) in (order + rest).enumerated() { folderList[try folderIndex(id)].position = pos }
    emitFolders()
    return folderView
  }

  public func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder {
    let i = try folderIndex(folderId)
    try requireChat(chatId)
    if !folderList[i].chatIds.contains(chatId) { folderList[i].chatIds.append(chatId) }
    emitFolders()
    return folderList[i]
  }

  public func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder {
    let i = try folderIndex(folderId)
    try requireChat(chatId)
    folderList[i].chatIds.removeAll { $0 == chatId }
    emitFolders()
    return folderList[i]
  }

  private var nextSuggestionId: Int64 = 100
  /// Chats the owner said no to for a folder (never offered for it again, as on the gateway).
  private var declined: Set<[Int64]> = []

  public func decideSuggestion(id: Int64, accept: Bool, chatId: Int64?) async throws -> FolderView {
    guard let chatId else { return try await decideSuggestion(id: id, accept: accept) }
    guard let k = suggestionList.firstIndex(where: { $0.id == id }), suggestionList[k].kind == .add,
          suggestionList[k].chatIds.contains(chatId) else { throw GatewayError(status: 404, message: "Suggestion not found") }
    let i = try folderIndex(suggestionList[k].folderId ?? 0)
    if accept { if !folderList[i].chatIds.contains(chatId) { folderList[i].chatIds.append(chatId) } }
    else { declined.insert([folderList[i].id, chatId]) }
    suggestionList[k].chatIds.removeAll { $0 == chatId }
    if suggestionList[k].chatIds.isEmpty { suggestionList.remove(at: k) }
    else { suggestionList[k] = Self.describe(suggestionList[k], chats: chatList, folders: folderList) }
    emitFolders()
    return folderView
  }

  /// Find Similar, the demo's way: chats sharing words with the folder's name and its chats (the gateway asks a model),
  /// else the two latest chats outside it; each a one-chat "add" suggestion, as the gateway stores them.
  /// Tests: a suggestion as an older gateway made them (an "add" about several chats, no reason).
  func addSuggestion(_ s: FolderSuggestion) {
    suggestionList.append(Self.describe(s, chats: chatList, folders: folderList))
  }

  public func similarChats(folderId: Int64) async throws -> [FolderSuggestion] {
    let f = folderList[try folderIndex(folderId)]
    func words(_ t: String) -> Set<String> { Set(t.lowercased().split { !$0.isLetter }.map(String.init).filter { $0.count > 3 }) }
    let inside = chatList.filter { f.chatIds.contains($0.id) }
    let key = inside.reduce(words(f.title)) { $0.union(words($1.title)) }
    let pending = Set(suggestionList.filter { $0.kind == .add && $0.folderId == folderId }.flatMap(\.chatIds))
    let held = organiserHeld
    let others = chatList.filter { c in
      !c.archived && !f.chatIds.contains(c.id) && !declined.contains([folderId, c.id]) && !pending.contains(c.id) && !held.contains(c.id)
    }
    func text(_ c: Chat) -> String { ([c.title] + (msgs[c.id] ?? []).map(\.text)).joined(separator: " ") }
    var hits = others.filter { !words(text($0)).isDisjoint(with: key) }
    if hits.isEmpty { hits = Array(others.sorted { $0.updatedAt > $1.updatedAt }.prefix(2)) }
    let made = hits.prefix(5).map { c -> FolderSuggestion in
      nextSuggestionId += 1
      return Self.describe(FolderSuggestion(id: nextSuggestionId, kind: .add, folderId: folderId, chatIds: [c.id], source: "similar"),
                           chats: chatList, folders: folderList)
    }
    suggestionList += made
    emitFolders()
    return made
  }

  public func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView {
    guard var s = suggestionList.first(where: { $0.id == id }) else { throw GatewayError(status: 404, message: "Suggestion not found") }
    suggestionList.removeAll { $0.id == id }
    // He decides what he was shown: a chat the organiser holds back was not on it (as the gateway).
    let held = organiserHeld
    s.chatIds.removeAll { held.contains($0) }
    if !accept, s.kind == .add, let f = s.folderId { for c in s.chatIds { declined.insert([f, c]) } }
    if accept {
      switch s.kind {
      case .create: _ = try await createFolder(title: s.title, emoji: s.emoji, chatIds: s.chatIds)
      case .add:
        let i = try folderIndex(s.folderId ?? 0)
        for c in s.chatIds where !folderList[i].chatIds.contains(c) { folderList[i].chatIds.append(c) }
      case .merge:
        let from = try folderIndex(s.fromId ?? 0), into = try folderIndex(s.intoId ?? 0)
        for c in folderList[from].chatIds where !folderList[into].chatIds.contains(c) { folderList[into].chatIds.append(c) }
        let gone = folderList.remove(at: from).id
        suggestionList.removeAll { $0.folderIds.contains(gone) }
      case .other: break
      }
    }
    emitFolders()
    return folderView
  }

  /// A new folder's reason when the gateway kept none (src/folders.js createWhy).
  static func createWhy(_ n: Int) -> String { "\(n) chat\(n == 1 ? "" : "s") on this, and no folder covers it" }

  /// The suggestion with its chats' titles and the one-line text, worded as the gateway words it.
  private static func describe(_ s: FolderSuggestion, chats: [Chat], folders: [Folder]) -> FolderSuggestion {
    var s = s
    s.chatTitles = s.chatIds.compactMap { id in chats.first { $0.id == id }?.displayTitle }
    func name(_ id: Int64?) -> String { folders.first { $0.id == id }.map { "\($0.emoji) \($0.title)" } ?? "?" }
    let n = s.chatIds.count
    switch s.kind {
    case .create:
      s.text = "New folder \"\(s.emoji) \(s.title)\" with \(n) chat\(n == 1 ? "" : "s")"
      if s.why.isEmpty { s.why = createWhy(n) }
    case .add:
      s.text = "Add \(n) to \"\(name(s.folderId))\""
      if s.why.isEmpty { s.why = "Like the chats in \(folders.first { $0.id == s.folderId }?.title ?? "this folder")" }
    case .merge: s.text = "Merge \"\(name(s.fromId))\" into \"\(name(s.intoId))\""
    case .other: break
    }
    return s
  }

  public func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) {
    let all = (msgs[chatId] ?? []).filter { before == nil || $0.id < before! }
    return (Array(all.suffix(limit)), all.count > limit)
  }

  public func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) {
    let all = (msgs[chatId] ?? []).filter { $0.id > after }
    return (Array(all.prefix(limit)), all.count > limit)
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt, mentions: [])
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention]) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt, mentions: mentions, draftAt: 0)
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention], draftAt: Int64) async throws -> Message {
    if let existing = msgs[chatId]?.first(where: { $0.clientId == clientId }) { return existing }
    if let reason = refuseNextSend { refuseNextSend = nil; throw GatewayError(status: 422, message: reason) }
    // As the gateway: a text sent clears the chat's draft as of the send on every device.
    if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let d = draftList[chatId], !d.empty {
      _ = writeDraft(RemoteDraft(chatId: chatId, updatedAt: min(draftAt > 0 ? draftAt : DemoBackend.nowMs, DemoBackend.nowMs), device: "Demo"))
    }
    let id = (msgs[chatId]?.last?.id ?? 0) + 1
    var m = Message(id: id, chatId: chatId, role: "user", text: text, date: Date().timeIntervalSince1970, clientId: clientId,
                    attachments: fileIds.map { uploadedFiles[$0]?.attachment ?? Attachment(fileId: $0, name: $0) }, delivery: "sent", replyTo: replyTo)
    m.delivery = "sent"
    // As the gateway stores them: valid ranges only, each with its link.
    m.mentions = MentionText.valid(mentions, in: text).map { var x = $0; x.deepLink = MentionRef.deepLink(ref: x.ref, t: x.t); return x }
    msgs[chatId, default: []].append(m)
    touch(chatId, m)
    Task { await reply(chatId: chatId, to: text) }
    return m
  }

  public func createChat(title: String?) async throws -> Chat {
    nextChatId += 1
    let c = Chat(id: nextChatId, title: title ?? "", updatedAt: Date().timeIntervalSince1970, avatar: Avatar(emoji: "💬", category: "other", color: "#5FB8A0"))
    chatList.insert(c, at: 0)
    msgs[c.id] = []
    return c
  }

  public func markRead(chatId: Int64, messageId: Int64) async throws {
    if let i = chatList.firstIndex(where: { $0.id == chatId }) {
      chatList[i].unreadCount = 0; chatList[i].markedUnread = false
      chatList[i].lastReadId = max(chatList[i].lastReadId, messageId)
      emit(.chat(chatList[i]))  // as the gateway tells every device
    }
  }

  public func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    chatList[i] = patch.applied(to: chatList[i])
    emit(.chat(chatList[i]))
    return chatList[i]
  }

  public func deleteChat(chatId: Int64) async throws {
    guard chatList.contains(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    chatList.removeAll { $0.id == chatId }
    msgs[chatId] = nil
    draftList[chatId] = nil
    emit(.chatDeleted(chatId))
  }

  public func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return [] }
    let all = chatList.filter { chatId == nil || $0.id == chatId }.flatMap { msgs[$0.id] ?? [] }
    return Array(all.filter { Search.matches($0.text, q) }.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(limit))
  }

  public func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] {
    let gone = (msgs[chatId] ?? []).map(\.id).filter { ids.contains($0) }
    msgs[chatId]?.removeAll { gone.contains($0.id) }
    if !gone.isEmpty {
      emit(.messagesDeleted(chatId: chatId, ids: gone))
      if let i = chatList.firstIndex(where: { $0.id == chatId }) {
        chatList[i].lastMessage = msgs[chatId]?.last
        emit(.chat(chatList[i]))
      }
    }
    return gone
  }

  public func upload(fileURL: URL, mimeType: String) async throws -> Attachment {
    let data = try Data(contentsOf: fileURL)
    let meta = FileMeta.of(fileURL, mimeType: mimeType)
    let a = Attachment(fileId: "demo-\(UUID().uuidString.prefix(8))", name: fileURL.lastPathComponent, mimeType: mimeType,
                       size: Int64(data.count), width: meta.width, height: meta.height)
    uploadedFiles[a.fileId] = (a, data)
    return a
  }

  public func fileData(fileId: String) async throws -> Data { uploadedFiles[fileId]?.data ?? DemoFiles.data(fileId) }

  public func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) {
    guard let i = msgs[chatId]?.firstIndex(where: { $0.card?.id == cardId }), var c = msgs[chatId]?[i].card else {
      throw GatewayError(status: 404, message: "No such card")
    }
    if let existing = msgs[chatId]?.first(where: { $0.clientId == clientId }) { return (c, existing) }
    guard c.isOpen else { throw GatewayError(status: 409, message: "Already answered") }
    if let p = c.problem(with: reply) { throw GatewayError(status: 400, message: p) }
    let summary = reply.summary(for: c)
    c.state = "answered"
    c.answer = CardAnswer(action: reply.action, option: reply.option, selected: reply.selected, values: reply.values, summary: summary,
                          at: Date().timeIntervalSince1970)
    msgs[chatId]?[i].card = c
    emit(.message(msgs[chatId]![i]))
    let id = (msgs[chatId]?.last?.id ?? 0) + 1
    let m = Message(id: id, chatId: chatId, role: "user", text: summary, date: Date().timeIntervalSince1970, clientId: clientId, delivery: "sent")
    msgs[chatId, default: []].append(m)
    touch(chatId, m)
    Task { await self.reply(chatId: chatId, to: summary) }
    return (c, m)
  }

  public func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message {
    try await setFavourite(chatId: chatId, messageId: messageId, on: on, at: Int64(Date().timeIntervalSince1970 * 1000))
  }

  /// As the gateway: the newest change of a star wins; every device hears `message` and `favourite`.
  public func setFavourite(chatId: Int64, messageId: Int64, on: Bool, at: Int64) async throws -> Message {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard let i = msgs[chatId]?.firstIndex(where: { $0.id == messageId }) else { throw GatewayError(status: 404, message: "No such message") }
    let key = chatId * 100_000 + messageId
    guard at >= starChangedAt[key, default: 0] else { return msgs[chatId]![i] }
    starChangedAt[key] = at
    guard msgs[chatId]![i].favourite != on else { return msgs[chatId]![i] }
    msgs[chatId]?[i].favourite = on
    starredAt[key] = on ? TimeInterval(at / 1000) : nil
    let m = msgs[chatId]![i]
    emit(.message(m))
    let title = chatList.first { $0.id == chatId }?.displayTitle ?? ""
    emit(.favourite(FavouriteChange(chatId: chatId, messageId: messageId, favourite: on,
                                    entry: on ? Favourite(chatId: chatId, chatTitle: title, favouritedAt: TimeInterval(at / 1000), message: m) : nil)))
    return m
  }

  /// As the gateway: a new pin on top, the newest change of a chat wins; every device hears `chat` and `pins`.
  public func setPin(chatId: Int64, pinned: Bool, at: Int64) async throws -> [Int64]? {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    var order = chatList.filter(\.pinned).sorted { ($0.pinRank.0, $0.pinRank.1, -$0.updatedAt) < ($1.pinRank.0, $1.pinRank.1, -$1.updatedAt) }.map(\.id)
    guard at >= pinChangedAt[chatId, default: 0] else { return order }
    pinChangedAt[chatId] = at
    guard chatList[i].pinned != pinned else { return order }
    order.removeAll { $0 == chatId }
    if pinned { order.insert(chatId, at: 0) }
    for j in chatList.indices {
      let rank = order.firstIndex(of: chatList[j].id).map { $0 + 1 } ?? 0
      guard chatList[j].pinned != (rank > 0) || chatList[j].pinOrder != rank else { continue }
      chatList[j].pinned = rank > 0
      chatList[j].pinOrder = rank
      emit(.chat(chatList[j]))
    }
    emit(.pins(order))
    return order
  }

  /// As the gateway's PUT /api/v1/pins: the pinned chats among [chatIds] on top in that order (PinOrder.merge); never
  /// pins or unpins; every device hears `chat` and `pins` (feature: chats.pins.reorder).
  public func reorderPins(chatIds: [Int64], at: Int64) async throws -> [Int64]? {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    let now = chatList.filter(\.pinned).sorted { ($0.pinRank.0, $0.pinRank.1, -$0.updatedAt) < ($1.pinRank.0, $1.pinRank.1, -$1.updatedAt) }.map(\.id)
    let order = PinOrder.merge(chatIds, into: now)
    guard order != now else { return order }
    for j in chatList.indices {
      guard let rank = order.firstIndex(of: chatList[j].id).map({ $0 + 1 }), chatList[j].pinOrder != rank else { continue }
      chatList[j].pinOrder = rank
      emit(.chat(chatList[j]))
    }
    emit(.pins(order))
    return order
  }

  public func drafts() async throws -> [RemoteDraft] {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    return draftList.values.sorted { $0.updatedAt > $1.updatedAt }
  }

  public func putDraft(chatId: Int64, _ draft: DraftBody, at: Int64) async throws -> RemoteDraft {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard chatList.contains(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    return writeDraft(RemoteDraft(chatId: chatId, text: draft.text, mentions: MentionText.valid(draft.mentions, in: draft.text),
                                  replyTo: draft.replyTo, comments: draft.comments, updatedAt: min(at, DemoBackend.nowMs), device: "Demo"))
  }

  public func clearDraft(chatId: Int64, at: Int64) async throws -> RemoteDraft {
    if unreachable { throw GatewayError(status: 0, message: "The server cannot be reached") }
    guard chatList.contains(where: { $0.id == chatId }) else { throw GatewayError(status: 404, message: "Chat not found") }
    return writeDraft(RemoteDraft(chatId: chatId, updatedAt: min(at, DemoBackend.nowMs), device: "Demo"))
  }

  /// As the gateway: an older change loses (the draft that holds comes back); a change tells every device.
  private func writeDraft(_ d: RemoteDraft) -> RemoteDraft {
    if let held = draftList[d.chatId], d.updatedAt < held.updatedAt { return held }
    var next = d
    if next.empty { next.text = ""; next.mentions = []; next.replyTo = nil; next.comments = [] }
    let same = draftList[d.chatId].map { $0.empty == next.empty && $0.text == next.text && $0.replyTo == next.replyTo && $0.comments == next.comments } ?? next.empty
    draftList[d.chatId] = next
    if !same { emit(.draft(next)) }
    return next
  }

  static var nowMs: Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

  /// A draft typed on another device (tests).
  public func otherDeviceDraft(_ d: RemoteDraft) -> RemoteDraft { writeDraft(d) }

  public func favourites(limit: Int) async throws -> [Favourite] {
    var out: [Favourite] = []
    for c in chatList { for m in msgs[c.id] ?? [] where m.favourite {
      out.append(Favourite(chatId: c.id, chatTitle: c.displayTitle, favouritedAt: starredAt[c.id * 100_000 + m.id] ?? m.date, message: m))
    } }
    return Array(out.sorted { $0.favouritedAt > $1.favouritedAt }.prefix(limit))
  }

  public func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) {
    var out: [FileItem] = []
    for c in chatList where chatId == nil || c.id == chatId { for m in msgs[c.id] ?? [] { for a in m.attachments {
      let k = a.mimeType.hasPrefix("image/") ? "photo" : a.mimeType.hasPrefix("video/") ? "video" : a.mimeType.hasPrefix("audio/") ? "audio" : "document"
      guard kind == .all || kind.rawValue == k, query.isEmpty || a.name.localizedCaseInsensitiveContains(query) else { continue }
      var f = FileItem(fileId: a.fileId, name: a.name, mimeType: a.mimeType, size: a.size, kind: k, chatId: c.id, chatTitle: c.displayTitle,
                       messageId: m.id, date: m.date, from: m.fromBot ? "bot" : "owner")
      f.width = a.width; f.height = a.height
      out.append(f)
    } } }
    return (Array(out.sorted { $0.date > $1.date }.prefix(limit)), nil)
  }

  public func dossier(pid: String) async throws -> PersonDossier {
    guard pid == "p_marcus" else { return PersonDossier(pid: pid, name: pid, status: "empty", dossier: nil) }
    return PersonDossier(
      pid: pid, name: "Marcus Fairweather", status: "ready",
      contacts: [.init(kind: "email", value: "marcus@example.com"), .init(kind: "telegram", value: "@mfairweather", label: "Telegram")],
      counts: ["meetings": 3, "notes": 2, "chats": 1],
      dossier: .init(
        summary: "Marcus Fairweather: two meetings, two notes and one chat with you.",
        facts: [.init(text: "Fact 1 from note 1", sources: ["S1"]),
                .init(text: "Fact 2 from meeting 1", sources: ["S2"])],
        topics: [.init(text: "Topic 1", sources: ["S2"])],
        threads: [.init(text: "Send him note 2", sources: ["S2"], who: "you"),
                  .init(text: "He shares list 1", sources: ["S2"], who: "them")],
        lastContact: .init(date: "2026-11-06", kind: "meeting", about: "Kick-off call")),
      sources: [.init(id: "S1", kind: "note", title: "People/Marcus Fairweather", date: nil),
                .init(id: "S2", kind: "meeting", title: "Kick-off meeting", date: "2026-11-06")])
  }

  public func meeting(id: String) async throws -> MeetingDetail {
    let start = Calendar.current.date(byAdding: .day, value: -5, to: Date()).map { Calendar.current.date(bySettingHour: 15, minute: 0, second: 0, of: $0) ?? $0 }
    return MeetingDetail(
      id: id, title: "Kick-off meeting", start: start, duration: 47 * 60,
      description: "Meeting 1: who is in, item 1, and the dates.",
      keyPoints: ["Point 1", "Point 2"],
      decisions: ["Decision 1", "Alex drafts a one-page plan"],
      actions: [.init(task: "Item 1", owner: "Alex", due: "Fri"), .init(task: "Item 2", owner: "Marcus", due: "Mon")],
      speakers: [.init(speaker: 0, label: "Alex", person: "owner", named: true, owner: true),
                 .init(speaker: 1, label: "Marcus Fairweather", person: "p_marcus", named: true, owner: false),
                 .init(speaker: 2, label: "Jan", person: nil, named: true, owner: false)],
      place: "Zoom", talk: [0: 1_150, 1: 1_020, 2: 510])
  }

  public func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat {
    if let id = merged[clientKey], let c = chatList.first(where: { $0.id == id }) { return c }
    let titles = chatIds.compactMap { id in chatList.first { $0.id == id }?.displayTitle }
    nextChatId += 1
    var c = Chat(id: nextChatId, title: titles.count > 2 ? "\(titles[0]) + \(titles[1]) + \(titles.count - 2) more" : titles.joined(separator: " + "),
                 updatedAt: Date().timeIntervalSince1970, avatar: Avatar(emoji: "🧩", category: "other", color: "#8E7CC3"))
    c.sourceChatIds = chatIds
    let links = zip(chatIds, titles).map { "[\($1)](suslik://chat/\($0))" }.joined(separator: ", ")
    let first = Message(id: 1, chatId: c.id, role: "assistant", text: "I have read \(links). What would you like to know?", date: c.updatedAt)
    c.lastMessage = first
    msgs[c.id] = [first]
    chatList.insert(c, at: 0)
    merged[clientKey] = c.id
    emit(.chat(c))
    return c
  }

  public func speech(chatId: Int64, messageId: Int64) async throws -> Data {
    // As for anyone but the owner on the real server: the Mac reads with its own voice.
    throw GatewayError(status: 403, message: "Read aloud with the server's voice is for the owner")
  }

  public func widgetDocument(chatId: Int64, widgetId: String) async throws -> String {
    guard widgetId == "w_split" else { throw GatewayError(status: 404, message: "No such widget") }
    return DemoBackend.splitWidget
  }

  public func sendWidgetResult(chatId: Int64, widgetId: String, text: String, clientId: String) async throws -> Message {
    if let existing = msgs[chatId]?.first(where: { $0.clientId == clientId }) { return existing }
    let id = (msgs[chatId]?.last?.id ?? 0) + 1
    let m = Message(id: id, chatId: chatId, role: "user", text: text, date: Date().timeIntervalSince1970, clientId: clientId, delivery: "sent")
    msgs[chatId, default: []].append(m)
    touch(chatId, m)
    Task { await reply(chatId: chatId, to: text) }
    return m
  }

  /// A new chat with the bot's first message already in it (the demo's inbox items and meeting discussions).
  func seed(title: String, text: String, meetingIds: [String] = []) -> Chat {
    nextChatId += 1
    let m = Message(id: 1, chatId: nextChatId, role: "assistant", text: text, date: Date().timeIntervalSince1970)
    var c = Chat(id: nextChatId, title: title, updatedAt: m.date, lastMessage: m, avatar: Avatar(emoji: meetingIds.isEmpty ? "🔔" : "🎙", category: "other", color: "#5B8DEF"))
    c.meetingIds = meetingIds
    msgs[c.id] = [m]
    chatList.insert(c, at: 0)
    emit(.chat(c))
    return c
  }

  /// Every message with this text, newest first (GET /api/v1/search).
  func search(_ q: String, limit: Int) -> [Message] {
    guard !q.isEmpty else { return [] }
    return msgs.values.flatMap { $0 }.filter { $0.text.localizedCaseInsensitiveContains(q) }.sorted { $0.date > $1.date }.prefix(limit).map { $0 }
  }

  public nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> {
    AsyncThrowingStream { cont in
      let id = UUID()
      Task { await self.add(id, cont) }
      cont.onTermination = { _ in Task { await self.remove(id) } }
    }
  }

  private func add(_ id: UUID, _ c: AsyncThrowingStream<LiveEvent, Error>.Continuation) {
    if offline { c.finish(throwing: GatewayError(status: 0, message: "The server cannot be reached")); return }
    listeners[id] = c
    c.yield(.hello(connected: true))
    c.yield(.drafts(draftList.values.sorted { $0.updatedAt > $1.updatedAt }))
    // A turn that finished before the app connected: its steps stay above the reply ("Thought for 14 s ›").
    for a in DemoBackend.finishedTurns(now: Date().timeIntervalSince1970) { c.yield(.activity(a)) }
  }

  private func remove(_ id: UUID) { listeners[id] = nil }
  func emit(_ e: LiveEvent) { for c in listeners.values { c.yield(e) } }

  private func touch(_ chatId: Int64, _ m: Message) {
    guard let i = chatList.firstIndex(where: { $0.id == chatId }) else { return }
    chatList[i].lastMessage = m
    chatList[i].updatedAt = m.date
    // As the gateway counts: a finished bot reply past the read mark is unread until the app marks it read.
    if m.fromBot, !m.streaming, m.id > chatList[i].lastReadId { chatList[i].unreadCount += 1 }
    emit(.chat(chatList[i]))
  }

  /// A demo answer: two thinking steps, then the text streamed word by word.
  private func reply(chatId: Int64, to text: String) async {
    let start = Date().timeIntervalSince1970 * 1000
    let run = UUID().uuidString
    var steps = [ActivityStep(id: "1", kind: "memory", label: "Searching memory for “\(text.prefix(24))”", summary: nil, status: "running")]
    emit(.typing(chatId: chatId, active: true))
    emit(.activity(Activity(chatId: chatId, runId: run, phase: "working", active: true, startedAt: start, steps: steps)))
    try? await Task.sleep(nanoseconds: UInt64(wordDelay * 12 * 1e9))
    steps[0].status = "done"
    steps.append(ActivityStep(id: "2", kind: "thinking", label: "Thinking", summary: "Putting the answer together.", status: "running"))
    emit(.activity(Activity(chatId: chatId, runId: run, phase: "working", active: true, startedAt: start, steps: steps)))
    try? await Task.sleep(nanoseconds: UInt64(wordDelay * 10 * 1e9))
    steps[1].status = "done"
    let answer = "You wrote: **\(text)**. This is the demo server — on the real one the bot answers here, and the reply streams in as it is written."
    let id = (msgs[chatId]?.last?.id ?? 0) + 1
    var m = Message(id: id, chatId: chatId, role: "assistant", text: "", date: Date().timeIntervalSince1970, streaming: true)
    var a = Activity(chatId: chatId, runId: run, phase: "answering", active: true, startedAt: start, steps: steps)
    a.messageId = id
    emit(.activity(a))
    var shown: [Substring] = []
    for w in answer.split(separator: " ") {
      shown.append(w)
      m.text = shown.joined(separator: " ")
      emit(.message(m))
      if wordDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(wordDelay * 1e9)) }
    }
    m.streaming = false
    msgs[chatId, default: []].append(m)
    emit(.message(m))
    touch(chatId, m)
    a.phase = "done"; a.active = false; a.thoughtMs = Date().timeIntervalSince1970 * 1000 - start
    emit(.activity(a))
    emit(.typing(chatId: chatId, active: false))
  }
}

/// Contents of the demo's files, so Files, Quick Look and sharing have something real to show.
public enum DemoFiles {
  public static func data(_ fileId: String) -> Data {
    switch fileId {
    case "demo-photo": return picture()
    case "demo-plan": return plan()
    case "demo-voice": return voice()
    case "demo-list": return Data("id,name,value,fit\nItem 1,Group A,9.80,high\nItem 2,Group B,8.40,medium\nItem 3,Group C,6.90,high\n".utf8)
    case "demo-itinerary": return Data("# Golvik\n\n- Sat: arrive 10:40, tram 1, harbour\n- Sun: funicular, fish market\n- Mon: fly back 18:05\n".utf8)
    default: return Data("Demo file \(fileId)\n".utf8)
    }
  }

  /// A tall plan (a diagram as the bot draws them, 900×1400): boxes and arrows, with a red band at the very top and a
  /// blue one at the very bottom, so any cropping is plain in a screenshot.
  static func plan() -> Data {
    let w = 900, h = 1400
    let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: rgb,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
    ctx.setFillColor(CGColor(srgbRed: 0.97, green: 0.97, blue: 0.95, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(srgbRed: 0.85, green: 0.2, blue: 0.2, alpha: 1)); ctx.fill(CGRect(x: 0, y: h - 40, width: w, height: 40))
    ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.35, blue: 0.85, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: 40))
    for row in 0..<4 {
      let y = h - 200 - row * 300
      for col in 0..<3 {
        let x = 60 + col * 280
        ctx.setFillColor(row % 2 == 0 ? CGColor(srgbRed: 0.86, green: 0.94, blue: 0.88, alpha: 1) : CGColor(srgbRed: 0.98, green: 0.92, blue: 0.8, alpha: 1))
        ctx.fill(CGRect(x: x, y: y - 120, width: 220, height: 120))
        ctx.setStrokeColor(CGColor(srgbRed: 0.3, green: 0.5, blue: 0.35, alpha: 1)); ctx.setLineWidth(3)
        ctx.stroke(CGRect(x: x, y: y - 120, width: 220, height: 120))
        if col < 2 {
          ctx.setStrokeColor(CGColor(gray: 0.2, alpha: 1))
          ctx.move(to: CGPoint(x: x + 225, y: y - 60)); ctx.addLine(to: CGPoint(x: x + 275, y: y - 60)); ctx.strokePath()
        }
      }
    }
    guard let img = ctx.makeImage() else { return Data() }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
  }

  /// A small dusk-over-the-river picture (a gradient sky, the sun, rooftops), drawn here so the demo needs no assets.
  static func picture() -> Data {
    let w = 640, h = 400
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
    let sky = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [
      CGColor(srgbRed: 0.98, green: 0.72, blue: 0.45, alpha: 1), CGColor(srgbRed: 0.42, green: 0.55, blue: 0.85, alpha: 1),
    ] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(sky, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: h), options: [])
    ctx.setFillColor(CGColor(srgbRed: 1, green: 0.88, blue: 0.6, alpha: 1))
    ctx.fillEllipse(in: CGRect(x: 420, y: 150, width: 90, height: 90))
    ctx.setFillColor(CGColor(srgbRed: 0.55, green: 0.27, blue: 0.22, alpha: 1))
    var x = 0
    var seed = 7
    while x < w {
      seed = (seed * 73 + 41) % 101
      let bw = 40 + seed % 50, bh = 60 + (seed * 3) % 90
      ctx.fill(CGRect(x: x, y: 0, width: bw - 4, height: bh))
      x += bw
    }
    guard let img = ctx.makeImage() else { return Data() }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, img, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
  }
}
