import Foundation
import Observation

/// The app's state: chats, folders, messages of opened chats, the bot's thinking steps, the live connection.
/// One per signed-in account; the views observe it.
@MainActor @Observable
public final class Store {
  public internal(set) var chats: [Chat] = []
  /// Archived chats, newest first (the Archive place); `chats` holds the others.
  public internal(set) var archived: [Chat] = []
  public internal(set) var folders: [Folder] = []
  /// The AI's pending folder suggestions (accept or dismiss).
  public internal(set) var suggestions: [FolderSuggestion] = []
  /// The row selected on the Suggestions page (a `SuggestionItem` id): its chat is on screen with the decision bar.
  public var reviewSelection: String?
  /// The rows selected together on the Suggestions page when there are several (⌘-click, ⇧-click, ⌘A); empty while
  /// one row is selected (`reviewSelection`). Set with `pick`.
  public internal(set) var reviewChosen: Set<String> = []
  /// Decisions on several rows the server has not answered yet: folders arriving meanwhile keep them applied.
  @ObservationIgnored var pendingReview: [(item: SuggestionItem, action: SuggestionBatchAction)] = []
  /// The last Find Similar (after New Folder… on the Suggestions page), shown above the list while it runs.
  public internal(set) var similarSearch: SimilarSearch?
  /// A folder change the server turned down (shown once, then cleared by the view).
  public var folderError: String?
  /// The last Re-sort chats with AI (FoldersRebuild.swift; feature: chats.folders.rebuild).
  public internal(set) var foldersRebuild: FoldersRebuild?
  /// Tidy up's groups of similar chats and the combines that can be undone, as the server last said (kept on disk with
  /// `useTidyCache`: a folder's Tidy up row shows offline too). feature: chats.folders.tidy
  public internal(set) var tidy = TidyView()
  @ObservationIgnored var tidyURL: URL?
  /// The combine just made here: its new chat says "Combined 3 chats into …" with Undo until he closes it.
  public internal(set) var tidyJustCombined: TidyCombine?
  /// Groups whose Combine (or Combine all, or Retry) is on its way to the server: their rows say "Combining…" at once.
  public internal(set) var tidyStarting: Set<Int64> = []
  /// A "Combined 3 groups" indicator that has been shown long enough.
  public internal(set) var tidyDoneHidden = false
  @ObservationIgnored var tidyDoneTask: Task<Void, Never>?
  /// How long (seconds) "Combined 3 groups" alone stays (tests shorten it).
  @ObservationIgnored var tidyDoneAfter: Double = 6
  /// When the tidy view was last fresh (an answer or a live event): the poll asks again only after its interval.
  @ObservationIgnored var tidyFreshAt = Date()
  @ObservationIgnored private var tidyPollTask: Task<Void, Never>?
  /// The chat organiser's view as the server last said (Organiser.swift): the card above All Chats, the Archive's
  /// reasons, Keep Visible.
  public internal(set) var organiser = OrganiserView()
  /// "Not now" on the preview's card (until the app starts again).
  public internal(set) var organiserPreviewHidden = false
  /// The run whose note he closed.
  public internal(set) var organiserNoteHidden: Int64?
  /// "Archive N" is with the server now (Organiser.swift approveOrganiser): a second press sends nothing.
  public internal(set) var organiserApproving = false
  /// The organiser's archiving shown at once (ArchiveHold.swift): its chats held archived, or back after Undo.
  @ObservationIgnored var archiveHold = ArchiveHold()
  /// Its "2 chats couldn't be archived…" in `lastError`: a chat list that loads does not clear it (✕ does).
  @ObservationIgnored var archiveHoldNotice: String?
  /// That request, until the server has it: Undo after a Tidy waits for it (Organiser.swift undoTidy).
  @ObservationIgnored var organiserApproveTask: Task<Void, Never>?
  /// Tidy Chats Now's sheet: looking, the chats to review, nothing to tidy, or why it could not; nil when closed.
  public internal(set) var tidyNow: TidyNowState?
  /// "Archived N chats" with Undo, for a few seconds after a Tidy's Archive; nil when gone.
  public internal(set) var tidyNowUndo: TidyNowUndo?
  @ObservationIgnored var tidyNowUndoNumber = 0
  /// Why the auto-archive level he picked could not be set (shown under the choice until the next pick).
  public internal(set) var organiserLevelProblem: String?
  /// Chats whose "Continue in New Chat" is with the server now (the chat shows its progress).
  public internal(set) var newThreadStarting: Set<Int64> = []
  /// New chats with automations of the old chat still to ask about or to mention, by new chat (NewThread.swift).
  public internal(set) var newThreadPlans: [Int64: NewThreadPlan] = [:]
  /// What a continue could not do, shown once in its chat.
  public internal(set) var newThreadProblem: NewThreadProblem?
  public internal(set) var messages: [Int64: [Message]] = [:]
  public internal(set) var hasOlder: [Int64: Bool] = [:]
  public private(set) var activities: [Int64: Activity] = [:]
  /// Background work by id (the chats' tasks and their helpers), from the live stream and the gateway's snapshots.
  public private(set) var background: [String: BackgroundWork] = [:]
  public private(set) var typing: Set<Int64> = []
  public private(set) var live = false
  public private(set) var botConnected = true
  public internal(set) var lastError: String?
  public internal(set) var favourites: [Favourite] = []
  /// Cards being answered right now (their buttons show progress and do not take a second tap).
  public private(set) var answering: Set<String> = []
  /// Chats whose earlier page is being fetched (scrolling to the top asks once).
  public internal(set) var loadingOlder: Set<Int64> = []
  /// What is typed but not sent, per chat (kept across chat switches and restarts; the same on every device: DraftSync).
  @ObservationIgnored public var drafts = Drafts(url: nil) { didSet { hookDrafts() } }
  /// When each chat's draft last changed and whether the server has it (DraftSync.swift).
  @ObservationIgnored public var draftClock = DraftClock(url: nil)
  /// Bumped when another device's draft replaced a chat's draft here: an open composer shows it.
  public internal(set) var draftArrivals: [Int64: Int] = [:]
  @ObservationIgnored var draftTimers: [Int64: Task<Void, Never>] = [:]
  /// The chat whose composer has the keyboard, and when he last typed in each chat's composer.
  @ObservationIgnored public internal(set) var composerFocus: Int64?
  @ObservationIgnored var lastLocalEdit: [Int64: Date] = [:]
  /// How the typing pause before a draft goes out is waited ([draftDelay]; cancelled by the next key). Tests see it.
  @ObservationIgnored var draftPause: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
  /// Pins and stars made here that the server has not taken yet (PinsSync.swift).
  @ObservationIgnored public var changes = PendingChanges(url: nil)
  public let session: Session

  @ObservationIgnored public let backend: Backend
  @ObservationIgnored public let outbox: Outbox
  /// Files this Mac sent, server id → the path on this Mac: a sent picture is drawn from here at once while the
  /// server's copy loads (PictureSource), so the bubble does not go blank when the server confirms it. This run only.
  /// A composer's copy has moved to the downloads by then (ComposerFiles.settle): its decoded picture is still kept
  /// under this path, and the file is the server's copy already on this Mac.
  @ObservationIgnored public private(set) var sentFrom: [String: String] = [:]
  /// Where files put in a composer are copied to (ComposerFiles; tests use their own folder).
  @ObservationIgnored public var composerFiles = ComposerFiles.standard
  @ObservationIgnored private var eventsTask: Task<Void, Never>?
  @ObservationIgnored private var outboxTask: Task<Void, Never>?
  @ObservationIgnored private var started = false
  /// This Mac's local tools (LocalToolsBridge): the live stream's hello and its end (`.status(connected: false)`), and
  /// the gateway's `mcp.*` messages. Each comes with this store and the connection it came on (its end too; nil when
  /// that connection was gone before its first event).
  @ObservationIgnored public var onLocalTools: ((LiveEvent, Store, UUID?) -> Void)?
  /// Called for every finished bot reply, with whether its chat is the one on screen (notifications decide).
  @ObservationIgnored public var onBotReply: ((Chat, Message, Bool) -> Void)?
  @ObservationIgnored public var visibleChatId: Int64?
  /// Whether the app is the one in front (set by the app): a reply in the chat on screen is read only then.
  @ObservationIgnored public var appActive = true
  /// A chat was read (here or elsewhere): its notifications are cleared.
  @ObservationIgnored public var onChatRead: ((Int64) -> Void)?
  /// A new inbox item (its id), for the system notification (onInbox is the Inbox section's).
  @ObservationIgnored public var onInboxNotify: ((String) -> Void)?
  /// Called with the id of every new inbox item from the live stream (the Inbox fetches it).
  @ObservationIgnored public var onInbox: ((String) -> Void)?

  /// Finished thinking runs per reply ("Thought for 23 s ›"), kept on disk when given a file.
  @ObservationIgnored public let finishedRuns: FinishedRuns
  /// Bumped whenever [finishedRuns] changes, so the views that read it redraw.
  public private(set) var runsVersion = 0
  /// The largest file the server takes, once a 413 has said it (bytes); checked before uploading the next ones.
  public private(set) var maxUploadBytes: Int64?

  /// How fresh the chats are (the chat list's and a chat's indicator): kept ones until the server's list comes.
  public let chatsFreshness = Freshness()
  /// Where the chats are kept between launches (StoreCache.swift), and what was kept there.
  @ObservationIgnored var keptURL: URL?
  @ObservationIgnored var keptMessages: [Int64: [Message]] = [:]
  @ObservationIgnored var keptOlder: [Int64: Bool] = [:]
  /// Chats whose kept messages are still on disk, read when they open.
  @ObservationIgnored var keptOnDisk: Set<Int64> = []
  @ObservationIgnored var keptAt: Date?
  /// When the server last gave the chat list (what is kept is as of then).
  @ObservationIgnored var lastConfirmed: Date?
  @ObservationIgnored var keepTask: Task<Void, Never>?
  @ObservationIgnored var keepDelay: Duration = .seconds(2)
  /// Changes made offline, waiting for the server (ActionQueue.swift); the app gives it the account's file.
  @ObservationIgnored public var actions = ActionQueue(url: nil)
  /// Memory sources as last read and the changes made to them, waiting for the server (MemorySourceQueue.swift): the
  /// app makes it with the session, in the account's folder, talking to this store's server only. feature: memory.sources
  @ObservationIgnored public var memorySources: MemorySourceCache?
  /// Memory ▸ Contours for this account (ContoursModel.swift): its changes wait in the account's folder when the app
  /// gave it one (`useContours`), in memory otherwise (the demo, tests).
  public var contours: ContoursModel {
    if let c = contoursModel { return c }
    let c = ContoursModel(backend: backend)
    c.signing = circles
    contoursModel = c
    return c
  }
  @ObservationIgnored private var contoursModel: ContoursModel?
  /// Contours' changes kept in [url] (nil: in memory only), sent to this store's server only.
  public func useContours(url: URL?) {
    contoursModel?.queue.close()
    contoursModel = ContoursModel(backend: backend, queue: ContourQueue(url: url))
    contoursModel?.signing = circles
  }
  /// Circles for this account (CirclesModel.swift): Asks, the trust circles, the people who can ask, the approving
  /// devices. Its signed changes wait in the account's folder when the app gave it one (`useCircles`).
  public var circles: CirclesModel {
    if let c = circlesModel { return c }
    let c = CirclesModel(backend: backend, device: ApproverDevice(service: "circles-memory", demo: backend is DemoBackend))
    c.readContours = { [weak self] in await self?.contours.load() }
    c.accountName = session.ownerName
    circlesModel = c
    return c
  }
  @ObservationIgnored private var circlesModel: CirclesModel?
  /// Circles kept in [dir] (the account's folder; nil: in memory only), its keys in this app's keychain service.
  public func useCircles(dir: URL?, keychain: String) {
    circlesModel?.queue.close()
    circlesModel?.narrowings.close()
    let demo = backend is DemoBackend
    let device = ApproverDevice(service: keychain, demo: demo)
    // the demo asking for Touch ID or Face ID before each signature, as a real device does: cancelling is tried by hand
    if demo, ProcessInfo.processInfo.arguments.contains(where: { $0.hasSuffix("-circles-prompt") }) {
      device.demoPrompt = { try await ApproverDevice.confirm($0) }
    }
    let confirmed: @Sendable (String, Data) async -> DirectAnswer = { _, _ in .confirmed }
    useCircles(dir: dir, device: device, direct: demo ? confirmed : CirclesDirect.post)
  }

  /// The same with the approving device and the direct path given.
  func useCircles(dir: URL?, device: ApproverDevice, direct: @escaping @Sendable (String, Data) async -> DirectAnswer) {
    let m = CirclesModel(backend: backend, device: device, files: dir)
    m.direct = direct
    m.readContours = { [weak self] in await self?.contours.load() }
    m.accountName = session.ownerName
    circlesModel = m
    contoursModel?.signing = m
  }
  @ObservationIgnored var flushingActions = false
  /// A waiting change the server refused (the Inbox puts its items back).
  @ObservationIgnored public var onActionRefused: ((QueuedAction, GatewayError) -> Void)?

  /// The message shown is read (the notice's close button, or its time is up).
  public func clearError() { lastError = nil; archiveHoldNotice = nil }

  /// This store, as no other one ever is (an `ObjectIdentifier` can be reused once a store is freed): the main window's
  /// identity and the account a request to open something was made in. feature: deeplinks
  public let instance = UUID()

  public init(session: Session, backend: Backend, outbox: Outbox, finishedRuns: FinishedRuns = FinishedRuns(url: nil)) {
    self.session = session
    self.backend = backend
    self.outbox = outbox
    self.finishedRuns = finishedRuns
    hookDrafts()
    // "Offline" only when the server is not answering this app: not while the live stream is up or requests succeed.
    chatsFreshness.serverAnswers = { [weak self] in self.map { $0.live || $0.backend.answeredLately } ?? false }
  }

  /// The steps the bot went through for a reply, if this Mac saw them.
  public func finishedRun(chatId: Int64, messageId: Int64) -> FinishedRun? {
    _ = runsVersion
    return finishedRuns.run(chatId: chatId, messageId: messageId)
  }

  /// "thinking…": the bot is on steps, not yet writing the reply.
  public func isThinking(_ chatId: Int64) -> Bool {
    guard let a = activities[chatId] else { return false }
    return a.active && a.phase == "working"
  }

  // MARK: lifecycle

  public func start() {
    guard !started else { return }
    started = true
    Task { await refresh() }
    eventsTask = Task { await runEvents() }
    outboxTask = Task { await runOutbox() }
    tidyPollTask = Task { await runTidyPoll() }
    reviveTask = Task { await runRevive() }
  }

  public func stop() {
    eventsTask?.cancel(); outboxTask?.cancel(); tidyPollTask?.cancel(); reviveTask?.cancel(); started = false
    keepTask?.cancel(); keepTask = nil
    keepNow()
  }

  public func refresh() async {
    // The indicator's Retry: this again. feature: offline.cache
    chatsFreshness.onRetry { [weak self] in await self?.refresh() }
    await chatsFreshness.refresh { try await refreshChats() }
    // The server found away just now: the folders as kept, not a second wait (GatewayClient.awayNow).
    if let v = try? await CacheRead.$mode.withValue(.fallBack, operation: { try await backend.folders() }) { apply(.folders(v)) }
    // Not a second wait when the server was found away just now: the kept view stays (tidy.json) until it answers.
    if (backend as? GatewayClient)?.awayNow == nil { await loadTidy(); await loadOrganiser() }
  }

  /// The server's chat list in place of the one held (what changed here meanwhile kept).
  func refreshChats() async throws {
    do {
      let before = readState()
      var list = try await backend.chats()
      // What was read or became unread here while the list was on its way is newer than the list: kept. (A chat opened
      // while the app was starting had its unread count put back by the start's own list; a reply that came in
      // meanwhile lost its unread mark. Seen on GitHub's slower Macs: ReadWhenSeenTests.)
      let now = readState()
      for i in list.indices {
        guard let held = now[list[i].id], held != before[list[i].id] else { continue }
        list[i].unreadCount = held.unread; list[i].markedUnread = held.marked; list[i].lastReadId = max(list[i].lastReadId, held.lastRead)
      }
      // A chat made here stays until its first message: the server lists only chats with messages.
      let listed = Set(list.map(\.id))
      list += chats.filter { localNew.contains($0.id) && !listed.contains($0.id) }
      localNew.formIntersection(chats.map(\.id))
      localNew.subtract(listed)
      place(list.map { heldFromServer($0, actions.applied(to: withPendingPin($0))) })
      // The organiser's job has ended: this list settles its hold.
      if archiveHold.isSettling { releaseHold(archiveHold.settled()) } else { releaseHoldIfConfirmed() }
      lastConfirmed = Date()
      if lastError != archiveHoldNotice { lastError = nil } // the organiser's "couldn't be archived" stays until read
    } catch {
      // Offline with chats to show: the indicator says so; no error on top of it.
      let g = error as? GatewayError
      if !(g?.isNetwork ?? false) || (chats.isEmpty && archived.isEmpty) { lastError = PlainReason.of(error) }
      throw error
    }
  }

  private func sorted(_ list: [Chat]) -> [Chat] {
    list.filter { !$0.archived }.sorted { a, b in
      if a.pinned != b.pinned { return a.pinned }
      if a.pinned, a.pinRank != b.pinRank { return a.pinRank < b.pinRank }
      return a.updatedAt > b.updatedAt
    }
  }

  /// [list] (every chat, archived or not) into `chats` and `archived`.
  private struct ReadState: Equatable { var unread: Int; var marked: Bool; var lastRead: Int64 }

  /// Each chat's unread count, unread mark and last read message as this Mac holds them.
  private func readState() -> [Int64: ReadState] {
    var out: [Int64: ReadState] = [:]
    for c in chats + archived { out[c.id] = ReadState(unread: c.unreadCount, marked: c.markedUnread, lastRead: c.lastReadId) }
    return out
  }

  func place(_ list: [Chat]) {
    chats = sorted(list)
    archived = list.filter(\.archived).sorted { $0.updatedAt > $1.updatedAt }
  }

  /// New chats made on this Mac that the server does not list yet (it lists a chat from its first message on).
  @ObservationIgnored var localNew: Set<Int64> = []

  @ObservationIgnored private var reviveTask: Task<Void, Never>?

  /// The chat list said offline (or not updated) while the server answers again: asked for again at once, then less
  /// often while it still fails (ChatsRevive). Before, only the live stream's next hello or Retry asked again: the
  /// owner's Mac woke with the list's request on a connection that had died in its sleep, the list failed, the live
  /// stream came straight back, and "Offline · updated 54 min ago" stayed while every other request succeeded
  /// (2026-12-07).
  func runRevive() async {
    var revive = ChatsRevive()
    while !Task.isCancelled {
      try? await Task.sleep(for: .seconds(1))
      let f = chatsFreshness
      let stuck = (f.state == .offline || f.state == .failed) && !f.loading && f.hasData
      guard revive.due(stuck: stuck, serverAnswers: live || backend.answeredLately, now: Date()) else { continue }
      await refresh()
      revive.tried(fresh: chatsFreshness.state == .fresh, now: Date())
    }
  }

  /// The live stream, reconnecting with backoff; every (re)connect catches up the chats it holds.
  private func runEvents() async {
    var delay: UInt64 = 1
    while !Task.isCancelled {
      // This stream's connection, read before anything else can happen: at its end the backend no longer has it.
      let events = backend.events()
      let connection = backend.liveConnection
      do {
        for try await ev in events {
          // This Mac's local tools hear their calls at once (not after a catch-up).
          switch ev {
          case .mcpHello, .mcpCall, .mcpCancel: onLocalTools?(ev, self, connection); continue
          default: break
          }
          if case .hello = ev { live = true; delay = 1; onLocalTools?(ev, self, connection); await catchUp() }
          apply(ev)
        }
      } catch {}
      live = false
      onLocalTools?(.status(connected: false), self, connection)
      // Not back within a few seconds: the chats say they are as of the moment it dropped.
      let dropped = Date()
      Task { [weak self] in
        try? await Task.sleep(for: .seconds(5))
        guard let self, !self.live else { return }
        self.chatsFreshness.unreachable(since: dropped)
      }
      try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
      delay = min(delay * 2, 30)
    }
  }

  /// The Mac woke up or the app came to the front: a live stream that no longer answers is replaced now, not at the
  /// next heartbeat (GatewayClient.Heartbeat).
  public func checkLive() {
    guard started else { return }
    Task { await backend.checkLive() }
  }

  /// Replies a catch-up fetched already finished, whose live event (held back while the catch-up ran) has not come
  /// yet: that event still makes them read or unread. Without it a reply finished during a catch-up was neither (the
  /// chat on screen kept its unread count, a chat in the background got none): on GitHub's slower Macs every time,
  /// since the catch-up also loads background work (ReadWhenSeenTests).
  @ObservationIgnored var unannounced: Set<Int64> = []

  func noteFinished(_ incoming: [Message], held: [Message]) {
    for m in incoming where m.fromBot && !m.streaming && m.id > 0 {
      if held.first(where: { $0.id == m.id }).map(\.streaming) ?? true { unannounced.insert(m.id) }
    }
  }

  private func catchUp() async {
    // Pins and stars made while offline first, so the lists fetched next already have them; then the other changes.
    await sendPendingChanges()
    await flushActions()
    circlesModel?.sendWaiting(again: true)
    // Drafts changed while offline too (the `drafts` snapshot that follows `hello` merges the rest).
    await sendPendingDrafts()
    await refresh()
    await loadFavourites()
    await loadBackground()
    // The open chat's newest messages again: one can change after a newer one exists (files added to an earlier reply).
    if let open = visibleChatId { await recheck(open, catchingUp: true) }
    for chatId in messages.keys {
      let held = messages[chatId] ?? []
      var after = Merge.cursor(held)
      for _ in 0..<10 {
        guard let page = try? await backend.messages(chatId: chatId, after: after, limit: 100) else { break }
        noteFinished(page.messages, held: messages[chatId] ?? [])
        messages[chatId] = Merge.apply(page.messages, to: messages[chatId] ?? [])
        guard page.hasMore, let last = page.messages.last else { break }
        after = last.id
      }
    }
  }

  public func apply(_ ev: LiveEvent) {
    switch ev {
    case .hello(let c):
      botConnected = c
      // A (re)connected socket: the server sends the turns at work right after its hello, so a turn held from before
      // (a gateway restart forgets it, and its end never comes) stops saying "thinking…" or "typing…" (owner,
      // 2026-12-01: chats last active days ago said "thinking…" after the server restarted).
      activities = activities.filter { !$0.value.active }
      typing.removeAll()
    case .status(let c): botConnected = c
    case .chat(var chat):
      // Read here or on another device: its notifications go.
      if let held = self.chat(chat.id), chat.lastReadId > held.lastReadId {
        onChatRead?(chat.id)
      }
      // The chat on screen while he uses the app: an unread count from the server is a reply he is reading now (its
      // "read" may still be on its way): read, and the server is told (owner: the menu bar kept "1").
      if chat.id == visibleChatId, appActive, chat.unreadCount > 0, let last = chat.lastMessage?.id, last > 0 {
        chat.unreadCount = 0
        Task { await perform(.markRead(chatId: chat.id, messageId: last)) }
      }
      var list = (chats + archived).filter { $0.id != chat.id }
      list.append(heldFromServer(chat, actions.applied(to: withPendingPin(chat))))
      place(list)
      releaseHoldIfConfirmed()
    case .chatDeleted(let id):
      chats.removeAll { $0.id == id }; archived.removeAll { $0.id == id }; messages[id] = nil
      forgetDraft(id)
      favourites.removeAll { $0.chatId == id }
      background = background.filter { $0.value.chatId != id }
      finishedRuns.forget(chatId: id)
    case .message(let m):
      if let cid = m.clientId { sent(clientId: cid, m) }
      // A reply that a catch-up fetched finished before its own event came is still news here (once).
      let caughtUp = unannounced.remove(m.id) != nil
      let wasStreaming = (messages[m.chatId]?.first(where: { $0.id == m.id })?.streaming ?? true) || caughtUp
      if messages[m.chatId] != nil { messages[m.chatId] = Merge.apply([m], to: messages[m.chatId] ?? []) }
      if let i = chats.firstIndex(where: { $0.id == m.chatId }) {
        var c = chats[i]
        if c.lastMessage == nil || (c.lastMessage?.id ?? 0) <= m.id { c.lastMessage = m }
        c.updatedAt = max(c.updatedAt, m.date)
        // Never one he has read already, whatever the app holds of it: an edit is not news (a combine's new chat comes
        // read up to its first message, which later gets its digests in place: an unread "1" and a notification here
        // while its messages were not loaded).
        if m.fromBot, !m.streaming, wasStreaming, m.id > c.lastReadId {
          // Read only when he can see it: the chat on screen in the app he is using. Then the server is told too, or
          // its unread count comes back with the next refresh (owner: the menu bar kept "1").
          let shown = visibleChatId == m.chatId && appActive
          if shown { Task { await perform(.markRead(chatId: m.chatId, messageId: m.id)) } } else { c.unreadCount += 1 }
          onBotReply?(c, m, shown)
        }
        chats[i] = c
        chats = sorted(chats)
      } else if let i = archived.firstIndex(where: { $0.id == m.chatId }) {
        if (archived[i].lastMessage?.id ?? 0) <= m.id { archived[i].lastMessage = m }
        archived[i].updatedAt = max(archived[i].updatedAt, m.date)
      }
    case .messagesDeleted(let chatId, let ids):
      messages[chatId]?.removeAll { ids.contains($0.id) }
      if favourites.contains(where: { $0.chatId == chatId && ids.contains($0.message.id) }) {
        favourites.removeAll { $0.chatId == chatId && ids.contains($0.message.id) }
      }
    case .typing(let chatId, let active):
      if active { typing.insert(chatId) } else { typing.remove(chatId) }
    case .activity(let a):
      activities[a.chatId] = a.active || a.phase != "done" ? a : (a.thoughtMs != nil ? a : nil)
      if let run = FinishedRun(a), finishedRuns.add(run) { runsVersion += 1 }
    case .background(let w):
      if background[w.id] != w { background[w.id] = w }
    case .folders(let v):
      folders = v.folders.sorted { $0.position < $1.position }
      suggestions = v.suggestions
      for p in pendingReview { applyLocally(p.item, p.action) }
      noteFoldersRebuild(v)
    case .inbox(let id): onInbox?(id); onInboxNotify?(id)
    case .draft(let d): applyRemoteDraft(d)
    case .drafts(let list): applyDraftSnapshot(list)
    case .tidy(let v): setTidy(v)
    case .organiser(let v): setOrganiser(v)
    case .pins(let order): applyPins(order)
    case .favourite(let f): applyFavourite(f)
    case .unknown, .mcpHello, .mcpCall, .mcpCancel: break
    }
  }

  // MARK: chats

  public func chat(_ id: Int64) -> Chat? { chats.first { $0.id == id } ?? archived.first { $0.id == id } }

  /// A chat the server just made (feature: addons.create_chat): the list is read again when the live event has not
  /// brought it yet, so the chat opens with its row and messages.
  public func knowChat(_ id: Int64) async {
    if chat(id) == nil { try? await refreshChats() }
  }

  public func chats(inFolder folderId: Int64?) -> [Chat] {
    guard let folderId, let f = folders.first(where: { $0.id == folderId }) else { return chats }
    let ids = Set(f.chatIds)
    return chats.filter { ids.contains($0.id) }
  }

  /// Chats with something unread (the Dock badge and the menu bar).
  public var unreadChats: [Chat] { chats.filter { $0.unreadCount > 0 || $0.markedUnread } }

  public func unread(inFolder folderId: Int64?) -> Int {
    chats(inFolder: folderId).reduce(0) { $0 + ($1.unreadCount > 0 || $1.markedUnread ? 1 : 0) }
  }

  /// [markRead] false: a preview (Suggestions): the messages load, but nothing is marked read and replies arriving in it
  /// stay unread (owner: never mark read what he has not read).
  /// [shownUpTo]: opened at an older message (a search hit, Show in Chat): read only as far as that message, the rest
  /// when he scrolls down to it (ChatView calls this again without it). feature: search.universal
  public func open(_ chatId: Int64, markRead: Bool = true, shownUpTo: Int64? = nil) async {
    if let shown = shownUpTo, markRead {
      _ = takeKept(chatId)
      if messages[chatId] == nil {
        do {
          let page = try await backend.messages(chatId: chatId, before: nil, limit: 50)
          messages[chatId] = Merge.apply(page.messages, to: messages[chatId] ?? [])
          hasOlder[chatId] = page.hasMore
        } catch { lastError = PlainReason.of(error) }
      }
      let last = messages[chatId]?.last(where: { $0.id > 0 })?.id ?? 0
      if shown < last {
        if let held = chat(chatId), shown > held.lastReadId {
          await perform(.markRead(chatId: chatId, messageId: shown))
          let left = messages[chatId]?.filter { $0.id > shown && $0.fromBot && !$0.streaming }.count ?? 0
          for i in chats.indices where chats[i].id == chatId { chats[i].lastReadId = shown; chats[i].unreadCount = min(chats[i].unreadCount, left) }
          for i in archived.indices where archived[i].id == chatId { archived[i].lastReadId = shown; archived[i].unreadCount = min(archived[i].unreadCount, left) }
        }
        return
      }
    }
    if markRead { visibleChatId = chatId }
    // Kept from the last run: shown now, then caught up (recheck) like a chat opened before.
    _ = takeKept(chatId)
    if messages[chatId] == nil {
      do {
        let page = try await backend.messages(chatId: chatId, before: nil, limit: 50)
        messages[chatId] = Merge.apply(page.messages, to: messages[chatId] ?? [])
        hasOlder[chatId] = page.hasMore
      } catch { lastError = PlainReason.of(error) }
    } else {
      await recheck(chatId)
    }
    // Its background tasks, finished ones of any age too (their rows stay in the conversation).
    Task { await loadBackground(chatId: chatId) }
    if markRead, let last = messages[chatId]?.last(where: { $0.id > 0 }) {
      await perform(.markRead(chatId: chatId, messageId: last.id))
      if let i = chats.firstIndex(where: { $0.id == chatId }) { chats[i].unreadCount = 0; chats[i].markedUnread = false }
      if let i = archived.firstIndex(where: { $0.id == chatId }) { archived[i].unreadCount = 0; archived[i].markedUnread = false }
      onChatRead?(chatId)
    }
  }

  // MARK: background work (feature: chat.background_work)

  /// Everything running, and what finished in the last day (on start and every reconnect).
  public func loadBackground() async {
    guard let list = try? await backend.backgroundWork() else { return }
    merge(list)
  }

  /// A chat's tasks of any age (when it opens).
  public func loadBackground(chatId: Int64) async {
    guard let list = try? await backend.backgroundWork(chatId: chatId) else { return }
    merge(list)
  }

  func merge(_ list: [BackgroundWork]) {
    var next = background
    for w in list { next[w.id] = w }
    if next != background { background = next }
  }

  /// The chat's tasks (not their helpers), oldest first.
  public func backgroundTasks(_ chatId: Int64) -> [BackgroundWork] {
    background.values.filter { $0.chatId == chatId && $0.isTask }.sorted { ($0.startedAt, $0.id) < ($1.startedAt, $1.id) }
  }

  /// The tasks still at work: their cards at the end of the chat.
  public func runningBackground(_ chatId: Int64) -> [BackgroundWork] { backgroundTasks(chatId).filter(\.isRunning) }

  /// "working in background…" in the chat list: what this Mac has seen of its tasks, else the chat's own count.
  public func isWorkingInBackground(_ chatId: Int64) -> Bool {
    let tasks = backgroundTasks(chatId)
    if !tasks.isEmpty { return tasks.contains(where: \.isRunning) }
    return (chat(chatId)?.backgroundRunning ?? 0) > 0
  }

  /// The chat window's subtitle while a task runs: "working · 6 min" (since the earliest one started).
  public func backgroundSubtitle(_ chatId: Int64, now: Double = Date().timeIntervalSince1970 * 1000) -> String? {
    guard let first = runningBackground(chatId).first else { return nil }
    return String(localized: "working · \(BackgroundWork.duration(seconds: first.elapsed(now: now)))")
  }

  /// Stop: nil when the gateway took it (the task's event then says it stopped), else why not.
  public func cancelBackground(_ id: String) async -> String? {
    do {
      let w = try await backend.cancelBackground(id: id)
      merge([w])
      return nil
    } catch { return PlainReason.of(error) }
  }

  /// "Mark as Read" from a notification: read up to [messageId] (or the chat's last message) without opening it.
  public func markRead(chatId: Int64, upTo messageId: Int64? = nil) async {
    guard let id = messageId ?? chat(chatId)?.lastMessage?.id ?? messages[chatId]?.last(where: { $0.id > 0 })?.id else { return }
    // Offline it is read here now and sent when the server is back (feature: offline.cache).
    guard await perform(.markRead(chatId: chatId, messageId: id)) else { return }
    if let i = chats.firstIndex(where: { $0.id == chatId }) { chats[i].unreadCount = 0; chats[i].markedUnread = false }
    onChatRead?(chatId)
  }

  public func loadOlder(_ chatId: Int64) async {
    guard hasOlder[chatId] == true, !loadingOlder.contains(chatId), let first = messages[chatId]?.first(where: { $0.id > 0 }) else { return }
    loadingOlder.insert(chatId); defer { loadingOlder.remove(chatId) }
    if let page = try? await backend.messages(chatId: chatId, before: first.id, limit: 50) {
      messages[chatId] = Merge.apply(page.messages, to: messages[chatId] ?? [])
      hasOlder[chatId] = page.hasMore
    }
  }

  /// What a chat shows: the server's messages plus the ones still waiting in the outbox.
  public func timeline(_ chatId: Int64) -> [Message] {
    let held = messages[chatId] ?? []
    let heldIds = Set(held.compactMap(\.clientId))
    let waiting = outbox.pending(chatId: chatId).filter { !heldIds.contains($0.clientId) }.map(\.localMessage)
    return held + waiting
  }

  /// Files (and text) shared into Suslik from elsewhere (the Dock icon, Open With, Services), waiting in the composer of
  /// the chat they opened, unsent: the owner adds his words and sends (owner: share files into a new chat).
  public var incoming: [Int64: (files: [URL], text: String)] = [:]

  /// A new chat with [files] and [text] put in its composer. The files are copied first (ComposerFiles, off the main
  /// thread): a screenshot's thumbnail or another app's temporary file can be gone by the time he presses Send.
  public func shareIntoNewChat(files: [URL], text: String = "") async -> Chat? {
    let copies = composerFiles
    let kept = await Task.detached(priority: .userInitiated) { files.map(copies.copyOrKeep) }.value
    guard let c = await newChat() else { kept.forEach { composerFiles.release($0.path) }; return nil }
    incoming[c.id] = (kept, text)
    return c
  }

  /// "Ask Суслик" / "Discuss in a Chat" about meetings (Mac and iPhone): a new chat that has read them (the same
  /// meetings twice give the same chat), in the list at once. The chat's id.
  public func discuss(meetings ids: [String]) async throws -> Int64 {
    let c = try await backend.discuss(recordingIds: ids, clientKey: "meetings-" + ids.sorted().joined(separator: "-").prefix(50))
    apply(.chat(c))
    return c.id
  }

  /// A person page's "Chat About This Person": a chat that has read their meetings (the same meetings twice give the
  /// same chat), or a new chat when there are none. The chat's id; nil when none could be started.
  public func chatAbout(personId: String, meetings: [String]) async throws -> Int64? {
    guard !meetings.isEmpty else { return await newChat()?.id }
    let c = try await backend.discuss(recordingIds: meetings, clientKey: "person:\(personId):\(meetings.count)")
    apply(.chat(c))
    return c.id
  }

  /// [folderId]: started from that folder's list: the chat goes into it, and the server matches its first message
  /// against the folder's recent chats (feature: chats.tidy.hint).
  public func newChat(folderId: Int64? = nil) async -> Chat? {
    let folder = folderId.flatMap { id in folders.first { $0.id == id && id > 0 } }
    // One empty new chat at a time (as Messages keeps one "New Message"): an untouched one is reused (in that folder).
    if let empty = chats.first(where: { localNew.contains($0.id) && (messages[$0.id]?.isEmpty ?? true) && outbox.pending(chatId: $0.id).isEmpty
                                        && incoming[$0.id] == nil && drafts[$0.id] == nil && (folder?.chatIds.contains($0.id) ?? true) }) {
      return empty
    }
    do {
      let c = try await backend.createChat(title: nil, folderId: folder?.id)
      localNew.insert(c.id)
      apply(.chat(c))
      messages[c.id] = []
      if let folder, let i = folders.firstIndex(where: { $0.id == folder.id }), !folders[i].chatIds.contains(c.id) { folders[i].chatIds.append(c.id) }
      return c
    } catch { lastError = PlainReason.of(error); return nil }
  }

  // MARK: folders (optimistic: the sidebar changes at once, and goes back to the server's state if it says no)

  /// The folders a chat is in (a chat may be in several).
  public func folders(containing chatId: Int64) -> [Folder] { folders.filter { $0.chatIds.contains(chatId) } }

  /// Suggestions about one folder (chats to add to it, merging it or into it), for the banner in its list.
  public func suggestions(about folderId: Int64) -> [FolderSuggestion] {
    suggestions.filter { $0.folderIds.contains(folderId) }
  }

  @ObservationIgnored private var nextLocalFolderId: Int64 = -1

  /// Makes the local change, then the server call; if the call fails, the server's folders replace the guess.
  func optimistically(_ change: () -> Void, _ call: () async throws -> Void) async -> Bool {
    let before = (folders, suggestions)
    change()
    do { try await call(); return true } catch {
      folderError = PlainReason.of(error)
      if let v = try? await backend.folders() { apply(.folders(v)) } else { (folders, suggestions) = before }
      return false
    }
  }

  private func replace(_ f: Folder) {
    if let i = folders.firstIndex(where: { $0.id == f.id }) { folders[i] = f }
  }

  /// A new folder at the end of the list (with these chats in it); the server's copy replaces the placeholder.
  @discardableResult
  public func createFolder(title: String, emoji: String, chatIds: [Int64] = []) async -> Folder? {
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    let localId = nextLocalFolderId
    nextLocalFolderId -= 1
    var made: Folder?
    _ = await optimistically({
      folders.append(Folder(id: localId, title: t, emoji: emoji.isEmpty ? "📁" : emoji,
                            position: (folders.map(\.position).max() ?? -1) + 1, chatIds: chatIds))
    }, {
      let f = try await backend.createFolder(title: t, emoji: emoji, chatIds: chatIds)
      made = f
      folders.removeAll { $0.id == localId || $0.id == f.id }
      folders.append(f)
      folders.sort { $0.position < $1.position }
    })
    return made
  }

  public func updateFolder(_ id: Int64, title: String? = nil, emoji: String? = nil) async {
    let t = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let t, t.isEmpty { return }
    _ = await optimistically({
      guard let i = folders.firstIndex(where: { $0.id == id }) else { return }
      if let t { folders[i].title = t }
      if let emoji, !emoji.isEmpty { folders[i].emoji = emoji }
    }, { replace(try await backend.updateFolder(id: id, title: t, emoji: emoji)) })
  }

  public func deleteFolder(_ id: Int64) async {
    _ = await optimistically({
      folders.removeAll { $0.id == id }
      suggestions.removeAll { $0.folderIds.contains(id) }
    }, { try await backend.deleteFolder(id: id) })
  }

  /// Dragging folders in the sidebar (List.onMove offsets).
  public func moveFolders(from source: IndexSet, to destination: Int) async {
    var order = folders
    let moving = source.sorted().map { order[$0] }
    for i in source.sorted(by: >) { order.remove(at: i) }
    let at = destination - source.filter { $0 < destination }.count
    order.insert(contentsOf: moving, at: max(0, min(at, order.count)))
    await reorderFolders(order.map(\.id))
  }

  public func reorderFolders(_ ids: [Int64]) async {
    _ = await optimistically({
      let pos = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
      for i in folders.indices { folders[i].position = pos[folders[i].id] ?? (ids.count + i) }
      folders.sort { $0.position < $1.position }
    }, { _ = try await backend.reorderFolders(ids: ids.filter { $0 > 0 }) })
  }

  /// Puts chats in a folder (a drop on its row, or the Folders menu). Chats already in it stay as they are.
  public func add(_ chatIds: [Int64], to folderId: Int64) async {
    guard let f = folders.first(where: { $0.id == folderId }) else { return }
    let new = chatIds.filter { !f.chatIds.contains($0) }
    guard !new.isEmpty, folderId > 0 else { return }
    _ = await optimistically({
      if let i = folders.firstIndex(where: { $0.id == folderId }) { folders[i].chatIds += new }
    }, {
      var last: Folder?
      for c in new { last = try await backend.addChat(c, toFolder: folderId) }
      if let last { replace(last) }
    })
  }

  public func remove(_ chatId: Int64, from folderId: Int64) async {
    guard folders.first(where: { $0.id == folderId })?.chatIds.contains(chatId) == true, folderId > 0 else { return }
    _ = await optimistically({
      if let i = folders.firstIndex(where: { $0.id == folderId }) { folders[i].chatIds.removeAll { $0 == chatId } }
    }, { replace(try await backend.removeChat(chatId, fromFolder: folderId)) })
  }

  /// The checkmark in a chat's Folders menu.
  public func toggle(_ chatId: Int64, in folderId: Int64) async {
    if folders.first(where: { $0.id == folderId })?.chatIds.contains(chatId) == true { await remove(chatId, from: folderId) }
    else { await add([chatId], to: folderId) }
  }

  /// Accepts or dismisses a suggestion: it leaves the list at once; an accepted "add" or "merge" shows in the
  /// folders at once too (a new folder appears when the server has made it).
  public func decide(_ suggestion: FolderSuggestion, accept: Bool) async {
    _ = await optimistically({ decideLocally(suggestion, accept: accept) },
                             { apply(.folders(try await backend.decideSuggestion(id: suggestion.id, accept: accept))) })
  }

  /// The local half of `decide`: what the lists look like once the server agrees.
  func decideLocally(_ suggestion: FolderSuggestion, accept: Bool) {
    suggestions.removeAll { $0.id == suggestion.id }
    guard accept else { return }
    switch suggestion.kind {
    case .add:
      if let i = folders.firstIndex(where: { $0.id == suggestion.folderId }) {
        folders[i].chatIds += suggestion.chatIds.filter { !folders[i].chatIds.contains($0) }
      }
    case .merge:
      guard let from = folders.first(where: { $0.id == suggestion.fromId }),
            let i = folders.firstIndex(where: { $0.id == suggestion.intoId }) else { return }
      folders[i].chatIds += from.chatIds.filter { !folders[i].chatIds.contains($0) }
      folders.removeAll { $0.id == from.id }
      suggestions.removeAll { $0.folderIds.contains(from.id) }
    case .create, .other: break
    }
  }

  // MARK: sending

  // MARK: comments on selected text

  /// Pending comments per chat, oldest first: part of the chat's draft (DraftSync.swift), the same on every device, and
  /// kept on this Mac too (useComments) so they survive a restart offline.
  public internal(set) var comments: [Int64: [TextComment]] = [:]
  @ObservationIgnored private var commentsURL: URL?
  /// When the comments file was last written before this launch (ms): the time of comments kept from before sync.
  @ObservationIgnored public private(set) var commentsSavedAt: Int64?

  /// The app's file of pending comments (Application Support/Suslik/comments.json); without one they stay in memory (demo
  /// launches and tests never touch the owner's file).
  public func useComments(url: URL?) {
    commentsURL = url
    guard let url, let d = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([TextComment].self, from: d) else { return }
    comments = Dictionary(grouping: list, by: \.chatId)
    let date = try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    commentsSavedAt = date.map { Int64($0.timeIntervalSince1970 * 1000) }
  }

  func saveComments() {
    guard let url = commentsURL else { return }
    let all = comments.values.flatMap { $0 }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? JSONEncoder().encode(all).write(to: url, options: .atomic)
  }

  public func addComment(_ c: TextComment) { comments[c.chatId, default: []].append(c); saveComments(); draftEdited(c.chatId, now: true) }

  public func updateComment(_ c: TextComment) {
    guard let i = comments[c.chatId]?.firstIndex(where: { $0.id == c.id }) else { return }
    comments[c.chatId]?[i] = c; saveComments(); draftEdited(c.chatId, now: true)
  }

  public func removeComment(_ c: TextComment) {
    comments[c.chatId]?.removeAll { $0.id == c.id }
    if comments[c.chatId]?.isEmpty == true { comments[c.chatId] = nil }
    saveComments(); draftEdited(c.chatId, now: true)
  }

  public func send(chatId: Int64, text: String, files: [URL] = [], replyTo: ReplyTo? = nil, mentions: [Mention] = []) {
    var (trimmed, said) = MentionText.trimmed(text, mentions: mentions)
    // Pending comments go with this send: one numbered message, a structured prompt for the bot (the composer text is
    // the overall note).
    var prompt: String?
    if let pending = comments[chatId], !pending.isEmpty {
      prompt = TextComment.prompt(pending, note: trimmed)
      let note = trimmed
      trimmed = TextComment.displayText(pending, note: trimmed)
      said = MentionText.moved(said, note: note, into: trimmed)
      comments[chatId] = nil; saveComments()
    }
    // The gateway clears the chat's draft as of this send (draftAt) on every device. A text sent empties the draft here
    // too (whoever sent it), so the words just sent are never offered back as a newer draft; a voice note or files alone
    // leave the typed text. What the composer holds after it follows after the typing pause.
    if !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { drafts.set(ChatDraft(), for: chatId) }
    draftEdited(chatId)
    guard !trimmed.isEmpty || !files.isEmpty else { return }
    // Up to 20 files go with the words; the rest wait as a failed message whose Resend sends them as the next one.
    let first = Array(files.prefix(PendingSend.maxFiles)), rest = Array(files.dropFirst(PendingSend.maxFiles))
    var p = PendingSend(chatId: chatId, text: trimmed, replyTo: replyTo, prompt: prompt)
    p.mentions = said.isEmpty ? nil : said
    p.uploads = first.map(\.path)
    p.failed = tooLarge(first)
    outbox.add(p)
    if !rest.isEmpty {
      var extra = PendingSend(chatId: chatId, text: "", createdAt: p.createdAt + 0.001)
      extra.uploads = rest.map(\.path)
      extra.failed = Store.tooMany(rest.count)
      outbox.add(extra)
    }
    messages[chatId] = messages[chatId] ?? []
    Task { await flushOutbox() }
  }

  /// "3 files didn't fit: a message holds up to 20. Resend to send them as the next one" (Android SusEngine.tooMany).
  nonisolated static func tooMany(_ n: Int) -> String {
    String(localized: "\(n) files didn't fit: a message holds up to \(PendingSend.maxFiles). Resend to send them as the next one")
  }

  /// The first file larger than the server takes (known after its first 413), as the failure to show; nil when all fit.
  private func tooLarge(_ files: [URL]) -> String? {
    guard let max = maxUploadBytes else { return nil }
    for f in files {
      let size = (try? FileManager.default.attributesOfItem(atPath: f.path)[.size] as? NSNumber)?.int64Value ?? 0
      if size > max { return "\(f.lastPathComponent) is larger than \(ByteCountFormatter.string(fromByteCount: max, countStyle: .file)) and can't be sent" }
    }
    return nil
  }

  /// "File is larger than 4096 MB" → the limit in bytes.
  nonisolated static func limit(from message: String) -> Int64? {
    guard let r = message.range(of: "larger than (\\d+) ?([MG])B", options: .regularExpression) else { return nil }
    let parts = message[r].split(separator: " ")
    let digits = parts.dropFirst(2).first.map { $0.filter(\.isNumber) } ?? ""
    guard let n = Int64(digits) else { return nil }
    return message[r].contains("GB") ? n << 30 : n << 20
  }

  /// Uploads what is left of [p]'s files, saving each id as it comes. Throws the failure to show, or a network error.
  private func uploadFiles(_ p: inout PendingSend) async throws {
    while let path = p.uploads?.first {
      let url = URL(fileURLWithPath: path)
      guard FileManager.default.fileExists(atPath: path) else {
        throw GatewayError(status: 410, message: "\(url.lastPathComponent) is no longer on this Mac")
      }
      do {
        let a = try await backend.upload(fileURL: url, mimeType: Mime.of(url))
        p.fileIds.append(a.fileId)
        p.uploads?.removeFirst()
        p.uploaded = (p.uploaded ?? [:]).merging([a.fileId: path]) { $1 }
        outbox.update(p)
      } catch let e as GatewayError where e.status == 413 {
        if let max = Store.limit(from: e.message) { maxUploadBytes = max }
        let shown = maxUploadBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        throw GatewayError(status: 413, message: shown.map { "\(url.lastPathComponent) is larger than \($0) and can't be sent" } ?? "\(url.lastPathComponent): \(e.message)")
      } catch let e as GatewayError where !e.isNetwork && e.status < 500 {
        throw GatewayError(status: e.status, message: "\(url.lastPathComponent): \(e.message)")
      }
    }
  }

  /// The server has [m], the outbox's message [clientId]: out of the outbox, its uploaded files remembered by
  /// their server ids, and the composer's copies they were uploaded from become their downloaded copies
  /// (ComposerFiles.settle: the sent bubble and Quick Look read them there, nothing is fetched again).
  private func sent(clientId cid: String, _ m: Message) {
    guard let p = outbox.all.first(where: { $0.clientId == cid }) else { return }
    sentFrom.merge(p.uploaded ?? [:]) { $1 }
    outbox.remove(clientId: cid)
    let stillNeeded = outboxPaths()
    for (fileId, path) in p.uploaded ?? [:] where !stillNeeded.contains(path) {
      let name = m.attachments.first(where: { $0.fileId == fileId })?.name ?? URL(fileURLWithPath: path).lastPathComponent
      composerFiles.settle(path, fileId: fileId, name: name)
    }
  }

  /// Every file on this Mac a waiting send still uploads or draws.
  private func outboxPaths() -> Set<String> {
    Set(outbox.all.flatMap { ($0.uploads ?? []) + Array(($0.uploaded ?? [:]).values) })
  }

  /// Copies of [p]'s files that nothing else refers to: removed (a send taken back or given up).
  private func releaseFiles(of p: PendingSend) {
    let needed = outboxPaths().union(draftPaths())
    for path in (p.uploads ?? []) + Array((p.uploaded ?? [:]).values) where !needed.contains(path) { composerFiles.release(path) }
  }

  /// Every file a composer's draft holds.
  private func draftPaths() -> Set<String> { Set(drafts.all.values.flatMap { $0.files.map(\.path) }) }

  /// He took [file] out of a composer: its copy goes, unless a send or another draft still has it.
  public func releaseComposerFile(_ file: URL) {
    guard !outboxPaths().contains(file.path) else { return }
    composerFiles.release(file.path)
  }

  /// At launch: copies no send and no draft refers to, and older than ComposerFiles.staleAfter, are removed.
  public func sweepComposerFiles() {
    let keep = outboxPaths().union(draftPaths()).union(incoming.values.flatMap { $0.files.map(\.path) })
    let copies = composerFiles
    Task.detached(priority: .utility) { copies.sweep(keeping: keep) }
  }

  private func runOutbox() async {
    // Circles on its own beat: a server that hangs on a message must not hold Stop all back.
    async let circles: Void = runCircles()
    while !Task.isCancelled {
      await flushOutbox()
      if !actions.isEmpty { await flushActions() }
      try? await Task.sleep(nanoseconds: 5_000_000_000)
    }
    await circles
  }

  /// Signed circles changes that wait go out from the first moment of a launch and every few seconds after, so also
  /// when the app is back in front (its loops stand still in the background) and when the network is back.
  private func runCircles() async {
    while !Task.isCancelled {
      circlesModel?.sendWaiting()
      try? await Task.sleep(nanoseconds: 5_000_000_000)
    }
  }

  /// Sends what waits in the outbox. One flush at a time (a send starts one while the 5-second loop may be running
  /// another): two at once uploaded the same file twice, and the second one's ids overwrote the first's, so the sent
  /// message's file was remembered under an id it does not have (and its copy kept under that id).
  public func flushOutbox() async {
    let before = flushing
    let mine = Task { await before?.value; await flushOnce() }
    flushing = mine
    await mine.value
  }

  @ObservationIgnored private var flushing: Task<Void, Never>?

  private func flushOnce() async {
    for var p in outbox.nextPerChat() {
      do {
        try await uploadFiles(&p)
        let m = try await backend.send(chatId: p.chatId, clientId: p.clientId, text: p.text, fileIds: p.fileIds, replyTo: p.replyTo, prompt: p.prompt,
                                       mentions: p.mentions ?? [], draftAt: Int64(p.createdAt * 1000))
        sent(clientId: p.clientId, m)
        apply(.message(m))
      } catch let e as GatewayError where !e.isNetwork && e.status < 500 {
        p.failed = e.message; outbox.update(p); messages[p.chatId] = messages[p.chatId] ?? []
      } catch {
        p.attempts += 1; outbox.update(p)
      }
    }
  }

  // MARK: cards, favourites, forwarding, merging

  public func answer(card: Card, in chatId: Int64, with reply: CardReply) async -> String? {
    if let p = card.problem(with: reply) { return p }
    guard !answering.contains(card.id) else { return nil }
    answering.insert(card.id); defer { answering.remove(card.id) }
    let clientId = "card-\(card.id)-\(UUID().uuidString.prefix(8))"
    do {
      let r = try await backend.answerCard(chatId: chatId, cardId: card.id, clientId: clientId, reply: reply, card: card)
      if let i = messages[chatId]?.firstIndex(where: { $0.card?.id == card.id }) { messages[chatId]?[i].card = r.card }
      apply(.message(r.message))
      return nil
    } catch let e as GatewayError where e.status == 409 {
      // Answered first somewhere else (another device, Telegram): show the card as it is now.
      await reload(chatId)
      return nil
    } catch { return PlainReason.of(error) }
  }

  /// The chat's newest page again, merged over what is held.
  public func reload(_ chatId: Int64) async {
    if let page = try? await backend.messages(chatId: chatId, before: nil, limit: 50) {
      messages[chatId] = Merge.apply(page.messages, to: messages[chatId] ?? [])
    }
  }

  public func loadFavourites() async {
    do { favourites = withPendingStars(try await backend.favourites(limit: 200)) }
    catch { lastError = PlainReason.of(error) }
  }

  /// Sends a copy of a message (its text and files) to other chats, through the outbox like any send.
  public func forward(_ m: Message, to chatIds: [Int64]) {
    for id in chatIds {
      var p = PendingSend(chatId: id, text: m.text, fileIds: m.attachments.filter { !$0.missing }.map(\.fileId), replyTo: nil)
      p.mentions = m.mentions.isEmpty ? nil : m.mentions
      outbox.add(p)
      messages[id] = messages[id] ?? []
    }
    Task { await flushOutbox() }
  }

  /// Forwarded into a chat made for them.
  public func forwardToNewChat(_ list: [Message]) async -> Chat? {
    guard let c = await newChat() else { return nil }
    forward(list, to: [c.id])
    return c
  }

  /// "Chat about these": one new chat that knows the chosen chats. The same choice twice gives the same chat.
  public func merge(_ chatIds: [Int64]) async -> Chat? {
    let key = "merge-" + chatIds.sorted().map(String.init).joined(separator: "-")
    do {
      let c = try await backend.mergeChats(chatIds, clientKey: key)
      apply(.chat(c))
      return c
    } catch { lastError = PlainReason.of(error); return nil }
  }

  /// ↑ in an empty composer: the owner's last message back into the composer. One still waiting in this Mac's
  /// outbox (not yet with the server, or failed) is taken back for real; one the server has is copied (the gateway
  /// has no editing, so the corrected text goes as a new message).
  public func takeBackLast(_ chatId: Int64) -> (text: String, takenBack: Bool)? {
    takeBackLastWithMentions(chatId).map { ($0.text, $0.takenBack) }
  }

  /// The same, with the message's @-mentions (they come back as tokens).
  public func takeBackLastWithMentions(_ chatId: Int64) -> (text: String, mentions: [Mention], takenBack: Bool)? {
    if let p = outbox.pending(chatId: chatId).last {
      outbox.remove(clientId: p.clientId)
      releaseFiles(of: p)
      return (p.text, p.mentions ?? [], true)
    }
    guard let m = messages[chatId]?.last(where: { !$0.fromBot && !$0.text.isEmpty }) else { return nil }
    return (m.text, m.mentions, false)
  }

  public func retry(clientId: String) {
    if var p = outbox.all.first(where: { $0.clientId == clientId }) {
      p.failed = nil
      // Files past the 20 a message holds stay for the one after.
      if let ups = p.uploads, p.fileIds.count + ups.count > PendingSend.maxFiles {
        let room = max(0, PendingSend.maxFiles - p.fileIds.count)
        p.uploads = Array(ups.prefix(room))
        var extra = PendingSend(chatId: p.chatId, text: "", createdAt: p.createdAt + 0.001)
        extra.uploads = Array(ups.dropFirst(room))
        extra.failed = Store.tooMany(extra.uploads?.count ?? 0)
        outbox.add(extra)
      }
      outbox.update(p)
    }
    Task { await flushOutbox() }
  }

  /// A failed message given up on (its × in the chat).
  public func discard(clientId: String) {
    guard let p = outbox.all.first(where: { $0.clientId == clientId }) else { return }
    outbox.remove(clientId: clientId)
    releaseFiles(of: p)
    messages[p.chatId] = messages[p.chatId] ?? []
  }
}

/// Files: every file in the owner's chats, or one chat's. All of them are loaded (a few hundred), then searched,
/// filtered, sorted and grouped on this Mac (FilesQuery), so each change answers at once; the server's search adds
/// typo, layout and spelling matches and the files' text while he types.
@MainActor @Observable
public final class FilesModel {
  /// The search box: names and chat titles here at once, the server's search (content too) a moment later.
  public var query = "" { didSet { if query != oldValue { hits = nil; refresh() } } }
  public var filters = FileFilters() {
    didSet {
      guard filters != oldValue else { return }
      refresh()
      if filters.types.contains(.transcript), !oldValue.types.contains(.transcript) { Task { await loadTranscripts() } }
    }
  }
  /// The order, kept on this Mac.
  public var sort: FileSort { didSet { defaults.set(sort.stored, forKey: Self.sortKey); refresh() } }
  /// Grid or list, kept on this Mac.
  public var layout: FilesLayout { didSet { defaults.set(layout.rawValue, forKey: Self.layoutKey) } }
  /// The chat whose files these are, for good (the inspector's), else nil.
  public let scope: Int64?
  /// The chat's meetings, whose transcripts its Files show (nil: every meeting's, in the Files place).
  public var meetingIds: [String]?
  /// Every file loaded so far (all pages), newest first as the server sends them.
  public private(set) var all: [FileItem] = []
  /// Meeting transcripts, loaded when the Transcripts filter is on.
  public private(set) var transcripts: [FileItem] = []
  /// What the list shows, in order.
  public private(set) var rows: [FileRow] = []
  public private(set) var loading = false
  /// The server's search is running for the current query.
  public private(set) var searching = false
  public private(set) var error: String?
  /// The server's answer for `query` (nil until it comes): file id → where it matched.
  public private(set) var hits: [String: FileHit]?
  /// How fresh the files are (what this device kept shows first). feature: offline.cache
  public let freshness: Freshness
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var searchGeneration = 0
  @ObservationIgnored private let backend: Backend
  @ObservationIgnored private let defaults: UserDefaults
  @ObservationIgnored public var now: () -> Date = { Date() }
  static let sortKey = "files.sort", layoutKey = "files.layout"

  public init(backend: Backend, chatId: Int64? = nil, defaults: UserDefaults = .standard) {
    self.backend = backend; self.scope = chatId; self.defaults = defaults
    freshness = Freshness(keeps: backend.keepsAnswers)
    sort = FileSort(stored: defaults.string(forKey: Self.sortKey) ?? FileSort.newest.stored)
    layout = FilesLayout(rawValue: defaults.string(forKey: Self.layoutKey) ?? "") ?? .grid
  }

  /// The chat shown: the inspector's for good, else the one picked in the Files place's chat list (a filter).
  public var chatId: Int64? {
    get { scope ?? filters.chatId }
    set { if scope == nil { filters.chatId = newValue } }
  }

  /// The rows under their date headers (one untitled group unless sorted by date).
  public var groups: [FileGroup] { FileGroups.group(rows, sort: sort, now: now()) }

  /// The removable chips for the filters (the inspector's own chat is no filter: it has no chip).
  public func chips(chatTitle: (Int64) -> String?) -> [FileChip] { filters.chips(chatTitle: chatTitle) }

  public func remove(_ chip: FileChip) { filters.remove(chip) }

  /// Every file, a page at a time until the last (the first page shows at once). A reload started later wins.
  public func reload() async {
    generation += 1
    let g = generation
    loading = true
    defer { if g == generation { loading = false } }
    // Every page, as this device kept them at once, then the server's (offline: the kept ones and the indicator).
    let backend = backend, scope = scope
    await freshness.load({
      var list: [FileItem] = [], seen = Set<String>(), before: String?
      for _ in 0..<40 {
        let page = try await backend.files(kind: .all, query: "", chatId: scope, before: before, limit: 500)
        for f in page.files where seen.insert(f.id).inserted { list.append(f) }
        before = page.next
        if before == nil { break }
      }
      return list
    }) { [weak self] list in
      guard let self, g == self.generation else { return }
      self.all = list
      self.refresh()
    }
    guard g == generation else { return }
    error = freshness.problem.map { Freshness.text($0) }
    if freshness.hasData, filters.types.contains(.transcript) { await loadTranscripts() }
  }

  public func loadTranscripts() async {
    guard let list = try? await backend.transcriptFiles(query: "", meetingIds: scope == nil ? nil : meetingIds ?? []) else { return }
    transcripts = list
    refresh()
  }

  /// The server's search for the current query; an answer for an older query is dropped.
  public func search() async {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    searchGeneration += 1
    let g = searchGeneration
    guard !q.isEmpty else { hits = nil; searching = false; return }
    searching = true
    defer { if g == searchGeneration { searching = false } }
    guard let r = try? await backend.find(q, types: ["file"], limit: 50) else { return }
    guard g == searchGeneration, q == query.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
    hits = FileHit.byFile(r)
    refresh()
  }

  /// Applies the query, the filters and the order to what is loaded.
  public func refresh() {
    rows = FilesQuery.rows(all + (filters.types.contains(.transcript) ? transcripts : []), query: query, hits: hits,
                           filters: filters, sort: sort, now: now())
  }

  /// The loaded files as a list of items (for selections), in the shown order.
  public var items: [FileItem] { rows.map(\.item) }
}

public enum Mime {
  public static func of(_ url: URL) -> String {
    switch url.pathExtension.lowercased() {
    case "png": "image/png"
    case "jpg", "jpeg": "image/jpeg"
    case "gif": "image/gif"
    case "heic": "image/heic"
    case "webp": "image/webp"
    case "pdf": "application/pdf"
    case "txt", "md": "text/plain"
    case "csv": "text/csv"
    case "json": "application/json"
    case "zip": "application/zip"
    case "mp4": "video/mp4"
    case "mov": "video/quicktime"
    case "mp3": "audio/mpeg"
    case "m4a": "audio/mp4"
    case "ogg", "oga", "opus": "audio/ogg"
    case "wav": "audio/wav"
    case "caf": "audio/x-caf"
    case "doc": "application/msword"
    case "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
    case "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    default: "application/octet-stream"
    }
  }
}

/// When the chat list that could not update is asked for again: at once once the server answers, then after 5, 10, 20,
/// 40 and at most 60 s while it still fails (a server that answers everything but the list is not asked every second).
struct ChatsRevive: Equatable {
  private(set) var attempts = 0
  private(set) var next: Date = .distantPast

  /// Whether to ask now. [stuck]: the list says offline or not updated; [serverAnswers]: the server answers this app.
  mutating func due(stuck: Bool, serverAnswers: Bool, now: Date) -> Bool {
    guard stuck else { attempts = 0; next = .distantPast; return false }
    return serverAnswers && now >= next
  }

  /// An attempt ended: [fresh] when the list came.
  mutating func tried(fresh: Bool, now: Date) {
    if fresh { attempts = 0; next = .distantPast; return }
    attempts += 1
    next = now.addingTimeInterval(Self.wait(after: attempts))
  }

  static func wait(after attempts: Int) -> TimeInterval { min(60, 5 * pow(2, Double(max(0, attempts - 1)))) }
}
