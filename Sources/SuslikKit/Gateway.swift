import Foundation
import AVFoundation
import ImageIO
import Synchronization

public struct GatewayError: Error, LocalizedError, Sendable, Equatable {
  public var status: Int
  public var message: String
  /// The error answer's JSON, for the few calls that read more than its `error` (Graphs: a 409's `candidates`).
  public var body: Data?
  /// The `Retry-After` header of the answer, in seconds, when it had one.
  public var retryAfter: Int?
  /// No answer within the request's time limit (`GatewayClient.Timeouts`): "The server didn't answer in 15 s."
  public var timedOut = false
  /// With no answer (status 0): the URLError's code, which tells "never left this Mac" (no network, no such host) from
  /// "may have reached the server" (timed out, connection lost). nil: an answer, or a failure that was not a URLError.
  public var urlCode: URLError.Code?
  public init(status: Int, message: String, body: Data? = nil, retryAfter: Int? = nil, timedOut: Bool = false, urlCode: URLError.Code? = nil) {
    self.status = status; self.message = message; self.body = body; self.retryAfter = retryAfter; self.timedOut = timedOut; self.urlCode = urlCode
  }
  public var errorDescription: String? { message }
  /// No answer at all (offline, DNS, timeout): the outbox keeps the message and retries.
  public var isNetwork: Bool { status == 0 }
  /// The gateway answered, and only its front desk (circles) is not running (503 `desk_down`): the rest of the server is there.
  public var deskDown: Bool {
    status == 503 && ((try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any])?["code"] as? String == "desk_down"
  }

  /// The request got no answer in [seconds] (the contract's wording, both apps).
  public static func timedOut(after seconds: Double) -> GatewayError {
    GatewayError(status: 0, message: String(localized: "The server didn't answer in \(Int(seconds.rounded())) s."), timedOut: true, urlCode: .timedOut)
  }
}

/// Everything the app asks the server for. `GatewayClient` talks to suslik-gateway; `DemoBackend` is the
/// in-process demo used by `--demo` launches, screenshots and UI tests.
public protocol Backend: SectionsBackend, AccountBackend {
  func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session
  func chats() async throws -> [Chat]
  /// The folders and the AI's pending suggestions about them.
  func folders() async throws -> FolderView
  func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder
  /// A nil title or emoji stays as it is.
  func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder
  func deleteFolder(id: Int64) async throws
  /// The folders in this order (ids left out keep their order after these).
  func reorderFolders(ids: [Int64]) async throws -> FolderView
  func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder
  func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder
  /// Accepts or dismisses a suggestion; a dismissed one never comes back.
  func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView
  /// Accepts or dismisses one chat of an "add" suggestion (nil: all of it); a dismissed chat is never suggested for
  /// that folder again.
  func decideSuggestion(id: Int64, accept: Bool, chatId: Int64?) async throws -> FolderView
  /// Find Similar: asks the server which other chats belong in this folder; they come back (and stay) as pending
  /// "add" suggestions for it.
  func similarChats(folderId: Int64) async throws -> [FolderSuggestion]
  /// Re-sort chats with AI (POST /api/v1/folders/rebuild): the server sorts every chat into folders again in the
  /// background and suggests the moves; the view at once (`building` while it sorts). FoldersRebuild.swift.
  func rebuildFolders() async throws -> FolderView
  func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool)
  func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool)
  /// [prompt]: what the bot gets instead of [text] (comments on selected text); the bubble shows [text].
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message
  /// The same with the @-mentions in [text] (backends without them drop the mentions).
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention]) async throws -> Message
  /// The same, saying when the composer was emptied by it (ms): the chat's draft as of then goes on every device
  /// (DraftSync.swift; backends without drafts ignore it).
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention], draftAt: Int64) async throws -> Message
  func createChat(title: String?) async throws -> Chat
  /// The same, started from a folder's list (POST /api/v1/chats {folderId}): the chat goes into that folder and its first
  /// message is matched against the folder's recent chats (feature: chats.tidy.hint).
  func createChat(title: String?, folderId: Int64?) async throws -> Chat
  /// Tidy up: the groups of similar chats and the combines that can be undone (GET /api/v1/tidy).
  func tidy() async throws -> TidyView
  /// Combine (POST /api/v1/tidy/groups/:id/combine, `background`): the job at once; an older server answers with the
  /// combine once done. 409 with `confirm` or `blocked` when the owner must agree first or a chat is held back
  /// (TidyRefusal reads which).
  func combineTidy(_ request: TidyCombineRequest) async throws -> TidyStart
  /// Combine all (POST /api/v1/tidy/combine-all): a job per group; one 409 for every group. 404 on an older server.
  func combineAllTidy(_ request: TidyCombineAllRequest) async throws -> TidyAllStart
  /// A failed combine again (POST /api/v1/tidy/jobs/:id/retry): the job and the view.
  func retryTidyJob(id: Int64) async throws -> TidyStart
  /// A failed combine's message closed (POST /api/v1/tidy/jobs/:id/dismiss): the view.
  func dismissTidyJob(id: Int64) async throws -> TidyView
  /// "Not these" (POST /api/v1/tidy/groups/:id/dismiss): remembered; the view after it.
  func dismissTidy(groupId: Int64) async throws -> TidyView
  /// Undo (POST /api/v1/tidy/combines/:id/undo): the chats come back, the new one goes unless [keepNew].
  func undoTidy(combineId: Int64, keepNew: Bool) async throws -> TidyView
  /// The chat organiser (Organiser.swift): its preview, the last run's note, reasons and Keep visible (GET
  /// /api/v1/organiser). 501 when the server has none.
  func organiser() async throws -> OrganiserView
  /// "Archive N": the preview archived, minus [exclude] (those become Keep visible).
  func approveOrganiser(exclude: [Int64]) async throws -> OrganiserView
  /// Undo on the note: the run's chats come back.
  func undoOrganiser(run: Int64) async throws -> OrganiserView
  /// Keep Visible on or off: a chat kept visible is never archived by the organiser.
  func keepVisible(chatId: Int64, on: Bool) async throws
  /// Tidy Chats Now (POST /api/v1/organiser/tidy): the view with a fresh preview at his level (none: nothing to tidy).
  func tidyOrganiser() async throws -> OrganiserView
  /// Undo after a Tidy's Archive (POST /api/v1/organiser/undo {job: true}): his last approval's chats come back, and
  /// its archiving stops if it still runs.
  func undoOrganiserJob() async throws -> OrganiserView
  /// Settings ▸ Chats ▸ Auto-archive (PUT /api/v1/organiser/level).
  func setOrganiserLevel(_ level: String) async throws -> OrganiserView
  /// A chat's continue hint answered: Continue there → the earlier chat (to open); Not now → the chat without it.
  func continueHint(chatId: Int64) async throws -> Chat
  func dismissHint(chatId: Int64) async throws -> Chat
  /// PATCH /api/v1/chats/:id (rename, archive, pin, mute, mark unread); the chat as it is now.
  func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat
  func deleteChat(chatId: Int64) async throws
  /// Messages whose text contains [query], newest first; in one chat when [chatId] is given.
  func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message]
  /// The ids actually deleted.
  func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64]
  func markRead(chatId: Int64, messageId: Int64) async throws
  func upload(fileURL: URL, mimeType: String) async throws -> Attachment
  func fileData(fileId: String) async throws -> Data
  /// Answers a card; returns it frozen with the answer and the owner's answer message.
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message)
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message
  /// The same as of [at] (ms, when it was made here): the server keeps the newest change (PinsSync.swift).
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool, at: Int64) async throws -> Message
  /// Pins (to the top) or unpins as of [at] (ms); the pinned chats in order, or nil when the backend has no order.
  func setPin(chatId: Int64, pinned: Bool, at: Int64) async throws -> [Int64]?
  /// The pinned chats among [chatIds] on top in that order, as of [at] (ms; PUT /api/v1/pins); the pinned chats in
  /// order, or nil when the backend has no order. PinOrder.swift.
  func reorderPins(chatIds: [Int64], at: Int64) async throws -> [Int64]?
  func favourites(limit: Int) async throws -> [Favourite]
  /// Unsent drafts (DraftSync.swift): every chat's (GET /api/v1/drafts), set one as of [at] (PUT), clear one (DELETE);
  /// each answers with the draft that holds on the server after it.
  func drafts() async throws -> [RemoteDraft]
  func putDraft(chatId: Int64, _ draft: DraftBody, at: Int64) async throws -> RemoteDraft
  func clearDraft(chatId: Int64, at: Int64) async throws -> RemoteDraft
  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?)
  /// "Chat about these": a new chat with the chosen chats' conversations as its context.
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat
  /// "Continue in New Chat" (POST /api/v1/chats/:id/continue): the new chat, linked back, and the source chat's
  /// automations. 404 unknown chat or message, 409 nothing to continue.
  func continueChat(_ request: ContinueRequest) async throws -> ContinueResult
  /// The owner said yes to moving [jobIds] from [sourceChatId] to the chat continued from it (POST
  /// /api/v1/chats/:id/continue/automations); 409/503 with the server's words.
  func moveThreadAutomations(sourceChatId: Int64, chatId: Int64, jobIds: [String]) async throws -> MovedAutomations
  func dossier(pid: String) async throws -> PersonDossier
  func meeting(id: String) async throws -> MeetingDetail
  /// Read aloud (POST /api/v1/tts, owner only): the reply's speech as MP3. Throws when the server refuses (not the owner,
  /// over the day's limit, no key): the app then speaks with the Mac's own voice.
  func speech(chatId: Int64, messageId: Int64) async throws -> Data
  /// A widget's HTML document (GET /api/v1/chats/:id/widgets/:widgetId).
  func widgetDocument(chatId: Int64, widgetId: String) async throws -> String
  /// A widget's result the owner confirmed, sent to the chat as his message (POST .../widgets/:widgetId/result).
  func sendWidgetResult(chatId: Int64, widgetId: String, text: String, clientId: String) async throws -> Message
  /// Background work running now or finished in the last day, every chat (GET /api/v1/background).
  func backgroundWork() async throws -> [BackgroundWork]
  /// A chat's newest background tasks of any age (GET /api/v1/chats/:id/background).
  func backgroundWork(chatId: Int64) async throws -> [BackgroundWork]
  /// Stop a running task and its helpers (POST /api/v1/background/:id/cancel).
  func cancelBackground(id: String) async throws -> BackgroundWork
  /// Live events until the stream ends or fails; the caller reconnects.
  func events() -> AsyncThrowingStream<LiveEvent, Error>
  /// Checks the live stream now (the Mac woke up, the app came to the front): a stream that no longer answers ends.
  func checkLive() async
  /// The live stream's connection, by an id of its own; nil when none is open. A new connection has a new id.
  var liveConnection: UUID? { get }
  /// One message to the server on that connection (this Mac's local tools); false when it is not the open one.
  func sendLive(_ message: [String: Any], on connection: UUID) -> Bool
  /// Whether the server answered this app within the last moments (any request, a live event or the live stream's
  /// pong): it is reachable, whatever one request found. feature: offline.cache
  var answeredLately: Bool { get }
}

public extension Backend {
  func checkLive() async {}
  var liveConnection: UUID? { nil }
  var answeredLately: Bool { false }
  func sendLive(_ message: [String: Any], on connection: UUID) -> Bool { false }

  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention]) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt)
  }

  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention], draftAt: Int64) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt, mentions: mentions)
  }
}

public final class GatewayClient: Backend, IdentityBackend, @unchecked Sendable {
  public let base: URL
  let token: String?
  let session: URLSession
  let heartbeat: Heartbeat
  /// The live stream's socket while it is open (checkLive pings it), and its connection's id.
  private let liveSocket = Mutex<(id: UUID, task: URLSessionWebSocketTask)?>(nil)

  /// When a request last found the server away (no network, no answer in time) and how, until anything answers.
  private let away = Mutex<(at: Date, error: GatewayError)?>(nil)
  /// How long the server counts as away after a request found it so: meanwhile a page's read with a kept answer shows
  /// that at once, as offline, instead of waiting out its own time limit (a dead network made every page opened after
  /// the first wait 10–15 s more, a page that loads in two steps twice). After it, a read asks again.
  public static let awayFor: TimeInterval = 30
  /// The time `awayFor` counts in (tests hold it still: a slow Mac must not end the window under a test).
  let now: @Sendable () -> Date

  /// Why the server counts as away now (nil: it answered last, or not for `awayFor`).
  public var awayNow: GatewayError? {
    away.withLock { a in a.flatMap { now().timeIntervalSince($0.at) < Self.awayFor ? $0.error : nil } }
  }

  /// The server answered (anything at all, the live stream too): it is not away.
  func answered() {
    away.withLock { $0 = nil }
    let at = now()
    heardAt.withLock { $0 = at }
  }
  /// When the server last answered anything (nil: not yet).
  private let heardAt = Mutex<Date?>(nil)
  /// How long an answer counts as "the server answers now" (`answeredLately`): a little over the live stream's ping.
  public static let answeredFor: TimeInterval = 30

  public var answeredLately: Bool {
    heardAt.withLock { at in at.map { now().timeIntervalSince($0) < Self.answeredFor } ?? false }
  }

  /// How the live stream finds out it is dead. A connection the server dropped while the Mac slept, or that a router
  /// forgot, gives no error and no close: the socket just never hears another event, and the app only listens. So
  /// the stream pings the server [every] seconds and ends when a pong takes longer than [timeout]; the store then
  /// reconnects. Without it the owner's Mac sat on such a socket for hours: no "Thinking…", no "typing…", replies
  /// only when he opened the chat again (the gateway had no socket of his at all).
  public struct Heartbeat: Sendable {
    public var every: Double
    public var timeout: Double
    public init(every: Double, timeout: Double) { self.every = every; self.timeout = timeout }
    public static let standard = Heartbeat(every: 15, timeout: 10)
  }

  /// How long a request may take in all (the contract's numbers, the same in both apps). A read on screen gives up after
  /// [read] seconds (and after [connect] without a byte), a change after [mutation]; uploads, downloads, read-aloud and
  /// the live stream have their own limits (per chunk, per file, the heartbeat). Never an endless spinner.
  public struct Timeouts: Sendable {
    public var read: Double
    public var connect: Double
    public var mutation: Double
    /// A file's download, a chunk's upload, read-aloud's speech.
    public var transfer: Double
    public init(read: Double, connect: Double, mutation: Double, transfer: Double) {
      self.read = read; self.connect = connect; self.mutation = mutation; self.transfer = transfer
    }
    public static let standard = Timeouts(read: 15, connect: 10, mutation: 30, transfer: 120)
  }

  /// The time limits of the requests from now on (a test lengthens them once the server was found away).
  public var timeouts: Timeouts {
    get { limits.withLock { $0 } }
    set { limits.withLock { $0 = newValue } }
  }
  private let limits: Mutex<Timeouts>
  /// Where GET answers are kept (with their ETags) for the next launch and for reading offline; nil keeps nothing.
  public let cache: ResponseCache?

  /// [protocols]: URLProtocol classes tried first (tests stub the network with them).
  public init(server: String, token: String?, heartbeat: Heartbeat = .standard, protocols: [AnyClass] = [], cache: ResponseCache? = nil,
              timeouts: Timeouts = .standard, now: @escaping @Sendable () -> Date = { Date() }) {
    base = URL(string: server.hasSuffix("/") ? String(server.dropLast()) : server)!
    self.now = now
    self.token = token
    self.heartbeat = heartbeat
    self.cache = cache
    limits = Mutex(timeouts)
    let cfg = URLSessionConfiguration.default
    cfg.timeoutIntervalForRequest = timeouts.mutation
    cfg.waitsForConnectivity = false
    if !protocols.isEmpty { cfg.protocolClasses = protocols + (cfg.protocolClasses ?? []) }
    // Answers kept here, never by URLSession: its own cache answered a page offline with an old copy as if it were the
    // server's (no indicator, and kept again as fresh).
    if cache != nil { cfg.urlCache = nil; cfg.requestCachePolicy = .reloadIgnoringLocalCacheData }
    session = URLSession(configuration: cfg)
  }

  func request(_ path: String, method: String = "GET", query: [URLQueryItem] = [], json: Any? = nil) throws -> URLRequest {
    var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
    if !query.isEmpty { comps.queryItems = query }
    var r = URLRequest(url: comps.url!)
    r.httpMethod = method
    if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let json {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.httpBody = try JSONSerialization.data(withJSONObject: json)
    }
    return r
  }

  /// Sends [r] and returns the answer's body; any status but 2xx (and a 304 for a kept answer) throws.
  /// [limit]: the request's own time limit in all (seconds); nil: `timeouts.read` for a GET, `timeouts.mutation` else.
  /// A GET's answer is kept in `cache` with its ETag and asked for again with If-None-Match (CacheRead says how a read
  /// uses what is kept: `cacheOnly` never touches the network, `fallBack` answers from it when the server is away).
  /// [idle]: seconds without a byte before giving up, for a call whose server stays silent until it is done.
  func call(_ r: URLRequest, limit: Double? = nil, idle: Double? = nil) async throws -> Data {
    var r = r
    let method = r.httpMethod ?? "GET"
    let read = method == "GET" || method == "HEAD"
    let total = limit ?? (read ? timeouts.read : timeouts.mutation)
    // Seconds without a byte before giving up: connecting included, so a dead address fails at [connect].
    r.timeoutInterval = idle.map { min(total, $0) }
      ?? (limit != nil ? min(total, max(timeouts.mutation, timeouts.connect)) : read ? timeouts.connect : timeouts.mutation)
    // A change sent again after no answer carries the same key: the gateway does it once (ActionQueue).
    if !read, let k = Idempotency.key { r.setValue(k, forHTTPHeaderField: "Idempotency-Key") }
    let key: String?
    if method == "GET", let cache, let k = keepKey(r) {
      // A route not to keep: a copy an older build kept of it goes.
      if k.refused { cache.remove(k.key); key = nil } else { key = k.key }
    } else {
      key = nil
    }
    let kept = key.flatMap { cache?.answer($0) }
    let mode = CacheRead.mode
    if mode == .cacheOnly {
      guard let kept else { throw CacheRead.notKept }
      CacheRead.log?.used(kept, because: nil)
      return kept.body
    }
    // One read of this load already found the server away: the rest answer from what is kept at once, not each after
    // its own time limit (a page of three reads took three times 15 s to say it is offline).
    if mode == .fallBack, CacheRead.log?.failure != nil, let kept {
      CacheRead.log?.used(kept, because: nil)
      return kept.body
    }
    // Another request found the server away a moment ago: what is kept, at once, as offline (Retry asks anyway).
    if mode == .fallBack, !CacheRead.asked, let kept, let e = awayNow {
      CacheRead.log?.used(kept, because: e)
      return kept.body
    }
    if let etag = kept?.etag {
      r.setValue(etag, forHTTPHeaderField: "If-None-Match")
      // Our own copy decides, not URLSession's (it would turn the 304 back into a 200 of its copy).
      r.cachePolicy = .reloadIgnoringLocalCacheData
    }
    let (data, resp): (Data, URLResponse)
    do { (data, resp) = try await answer(to: r, within: total) }
    catch let e as GatewayError {
      // Away, unless it was this request that was stopped (a page closed, a newer load).
      if !Task.isCancelled { away.withLock { $0 = (now(), e) } }
      if mode == .fallBack, let kept { CacheRead.log?.used(kept, because: e); return kept.body }
      throw e
    }
    let http = resp as? HTTPURLResponse
    let code = http?.statusCode ?? 0
    // A change answered from the gateway's kept answers (idempotency.js): said to whoever sent it (Idempotency.answer).
    if !read, Idempotency.key != nil, http?.value(forHTTPHeaderField: "Idempotent-Replayed")?.lowercased() == "true" { Idempotency.answer?.markReplayed() }
    // one part of the server that is down (its front desk) is not the server away: its own words, and the rest goes on
    let said = GatewayError(status: code, message: (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String ?? "", body: data)
    let part = said.deskDown ? said : nil
    if [502, 503, 504].contains(code), part == nil { away.withLock { $0 = (now(), GatewayError(status: code, message: PlainReason.status(code))) } } else { answered() }
    // The gateway's proxy says it is down (a restart, a deploy): as good as no answer, for a read that may fall back.
    if mode == .fallBack, [502, 503, 504].contains(code), let kept {
      CacheRead.log?.used(kept, because: part ?? GatewayError(status: code, message: PlainReason.status(code)))
      return kept.body
    }
    if code == 304, let key, let kept {
      cache?.confirm(key)
      return kept.body
    }
    guard (200..<300).contains(code) else {
      let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
      let retry = http?.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
      throw GatewayError(status: code, message: msg ?? PlainReason.status(code), body: data.isEmpty ? nil : data, retryAfter: retry)
    }
    // `no-store` (the server's secret-bearing routes): used, never kept, and what was kept for it goes.
    if let key, ResponseCache.noStore(http?.value(forHTTPHeaderField: "Cache-Control")) {
      cache?.remove(key)
    } else if let key, code == 200 {
      cache?.put(key, body: data, etag: http?.value(forHTTPHeaderField: "ETag"))
    }
    return data
  }

  /// The cache key of a GET to the gateway's API (nil for another host), and whether it is one not to keep
  /// (`refused`: secrets, sign-ins, files).
  private func keepKey(_ r: URLRequest) -> (key: String, refused: Bool)? {
    guard let url = r.url, url.absoluteString.hasPrefix(base.absoluteString + "/") else { return nil }
    let path = String(url.absoluteString.dropFirst(base.absoluteString.count + 1)).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
    let key = ResponseCache.key(path: path, query: URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery)
    return (key, !ResponseCache.mayKeep(path: path))
  }

  /// The answer to [r], or a GatewayError: no answer (status 0), or none within [seconds] in all (`timedOut`).
  private func answer(to r: URLRequest, within seconds: Double) async throws -> (Data, URLResponse) {
    let session = session
    do {
      return try await withThrowingTaskGroup(of: (Data, URLResponse).self) { g in
        g.addTask { try await session.data(for: r) }
        g.addTask {
          try await Task.sleep(for: .seconds(seconds))
          throw GatewayError.timedOut(after: seconds)
        }
        defer { g.cancelAll() }
        guard let first = try await g.next() else { throw GatewayError.timedOut(after: seconds) }
        return first
      }
    } catch let e as GatewayError {
      throw e
    } catch let e as URLError where e.code == .timedOut {
      throw GatewayError.timedOut(after: seconds)
    } catch let e as URLError {
      throw GatewayError(status: 0, message: PlainReason.of(e), urlCode: e.code)
    } catch {
      throw GatewayError(status: 0, message: PlainReason.of(error))
    }
  }

  func decode<T: Decodable>(_ t: T.Type, _ data: Data, key: String? = nil) throws -> T {
    if let key {
      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
      let sub = try JSONSerialization.data(withJSONObject: obj[key] ?? [])
      return try JSONDecoder().decode(T.self, from: sub)
    }
    return try JSONDecoder().decode(T.self, from: data)
  }

  public func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session {
    let data = try await call(try request("api/v1/auth/login", method: "POST", json: [
      "username": username.trimmingCharacters(in: .whitespaces), "password": password,
      "totp": totp.replacingOccurrences(of: " ", with: ""), "deviceName": deviceName,
    ]))
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    guard let t = obj["token"] as? String else { throw GatewayError(status: 500, message: String(localized: "No token in the answer")) }
    let owner = (obj["owner"] as? [String: Any])?["name"] as? String ?? ""
    let bot = (obj["bot"] as? [String: Any])?["name"] as? String ?? "Суслик"
    return Session(server: base.absoluteString, token: t, ownerName: owner, botName: bot)
  }

  /// GET /api/v1/me: who this device is signed in as (whose this Mac's local tools are, ToolAccount).
  public func me() async throws -> AccountIdentity {
    guard let id = AccountIdentity.parse(try await call(try request("api/v1/me"))) else {
      throw GatewayError(status: 500, message: String(localized: "The server didn't say who is signed in."))
    }
    return id
  }

  public func chats() async throws -> [Chat] { try decode([Chat].self, try await call(try request("api/v1/chats")), key: "chats") }

  private func view(_ data: Data) throws -> FolderView {
    FolderView.decode(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
  }

  public func folders() async throws -> FolderView {
    do { return try view(try await call(try request("api/v1/folders"))) }
    catch let e as GatewayError where e.status == 501 || e.status == 404 { return FolderView(folders: []) }
  }

  public func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder {
    try decode(Folder.self, try await call(try request("api/v1/folders", method: "POST",
                                                       json: ["title": title, "emoji": emoji, "chatIds": chatIds])))
  }

  public func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder {
    var body: [String: Any] = [:]
    if let title { body["title"] = title }
    if let emoji { body["emoji"] = emoji }
    return try decode(Folder.self, try await call(try request("api/v1/folders/\(id)", method: "PATCH", json: body)))
  }

  public func deleteFolder(id: Int64) async throws {
    _ = try await call(try request("api/v1/folders/\(id)", method: "DELETE"))
  }

  public func reorderFolders(ids: [Int64]) async throws -> FolderView {
    try view(try await call(try request("api/v1/folders/order", method: "POST", json: ["ids": ids])))
  }

  public func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder {
    try decode(Folder.self, try await call(try request("api/v1/folders/\(folderId)/chats/\(chatId)", method: "PUT")))
  }

  public func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder {
    try decode(Folder.self, try await call(try request("api/v1/folders/\(folderId)/chats/\(chatId)", method: "DELETE")))
  }

  public func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView {
    try await decideSuggestion(id: id, accept: accept, chatId: nil)
  }

  public func decideSuggestion(id: Int64, accept: Bool, chatId: Int64?) async throws -> FolderView {
    let body: [String: Any] = chatId.map { ["chatId": $0] } ?? [:]
    return try view(try await call(try request("api/v1/folders/suggestions/\(id)/\(accept ? "accept" : "dismiss")", method: "POST", json: body)))
  }

  public func similarChats(folderId: Int64) async throws -> [FolderSuggestion] {
    try decode([FolderSuggestion].self, try await call(try request("api/v1/folders/\(folderId)/similar", method: "POST", json: [String: Any]())), key: "suggestions")
  }

  private func page(_ data: Data) throws -> ([Message], Bool) {
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    let msgs: [Message] = try decode([Message].self, data, key: "messages")
    return (msgs, obj["hasMore"] as? Bool ?? false)
  }

  public func backgroundWork() async throws -> [BackgroundWork] {
    try decode([BackgroundWork].self, try await call(try request("api/v1/background")), key: "items")
  }

  public func backgroundWork(chatId: Int64) async throws -> [BackgroundWork] {
    try decode([BackgroundWork].self, try await call(try request("api/v1/chats/\(chatId)/background")), key: "items")
  }

  public func cancelBackground(id: String) async throws -> BackgroundWork {
    try decode(BackgroundWork.self, try await call(try request("api/v1/background/\(id)/cancel", method: "POST", json: [String: Any]())), key: "item")
  }

  public func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) {
    var q = [URLQueryItem(name: "limit", value: String(limit))]
    if let before { q.append(URLQueryItem(name: "before", value: String(before))) }
    let (m, more) = try page(try await call(try request("api/v1/chats/\(chatId)/messages", query: q)))
    return (m.map { var x = $0; x.chatId = chatId; return x }, more)
  }

  public func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) {
    let q = [URLQueryItem(name: "after", value: String(after)), URLQueryItem(name: "limit", value: String(limit))]
    let (m, more) = try page(try await call(try request("api/v1/chats/\(chatId)/messages", query: q)))
    return (m.map { var x = $0; x.chatId = chatId; return x }, more)
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt, mentions: [])
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention]) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: prompt, mentions: mentions, draftAt: 0)
  }

  public func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?, mentions: [Mention], draftAt: Int64) async throws -> Message {
    var body: [String: Any] = ["clientId": clientId, "text": text, "attachments": fileIds]
    if draftAt > 0 { body["draftAt"] = draftAt }
    let ok = MentionText.valid(mentions, in: text)
    if !ok.isEmpty { body["mentions"] = ok.map(\.sendJSON) }
    if let prompt, !prompt.isEmpty { body["prompt"] = prompt }
    if let replyTo {
      var r: [String: Any] = ["messageId": replyTo.messageId]
      if let q = replyTo.quote, !q.isEmpty { r["quote"] = q }
      body["replyTo"] = r
    }
    var m = try decode(Message.self, try await call(try request("api/v1/chats/\(chatId)/messages", method: "POST", json: body)))
    m.chatId = chatId
    return m
  }

  public func createChat(title: String?) async throws -> Chat { try await createChat(title: title, folderId: nil) }

  public func createChat(title: String?, folderId: Int64?) async throws -> Chat {
    var body: [String: Any] = [:]
    if let title { body["title"] = title }
    if let folderId { body["folderId"] = folderId }
    return try decode(Chat.self, try await call(try request("api/v1/chats", method: "POST", json: body)))
  }

  public func tidy() async throws -> TidyView {
    try JSONDecoder().decode(TidyView.self, from: try await call(try request("api/v1/tidy")))
  }

  /// The request a combine sends: its body, and the tap's key as the Idempotency-Key header too.
  func combineRequest(_ r: TidyCombineRequest) throws -> URLRequest {
    var req = try request(r.path, method: "POST", json: r.json)
    req.setValue(r.clientKey, forHTTPHeaderField: "Idempotency-Key")
    return req
  }

  public func combineTidy(_ r: TidyCombineRequest) async throws -> TidyStart {
    // A server that does not run it in the background writes the digests before it answers (a few seconds per chat):
    // the transfer limit, not a change's.
    try TidyStart.decode(try await call(try combineRequest(r), limit: timeouts.transfer))
  }

  /// The request Combine all sends: its body, and the tap's key as the Idempotency-Key header too.
  func combineAllRequest(_ r: TidyCombineAllRequest) throws -> URLRequest {
    var req = try request(r.path, method: "POST", json: r.json)
    req.setValue(r.clientKey, forHTTPHeaderField: "Idempotency-Key")
    return req
  }

  public func combineAllTidy(_ r: TidyCombineAllRequest) async throws -> TidyAllStart {
    try TidyAllStart.decode(try await call(try combineAllRequest(r)))
  }

  public func retryTidyJob(id: Int64) async throws -> TidyStart {
    try TidyStart.decode(try await call(try request("api/v1/tidy/jobs/\(id)/retry", method: "POST", json: [String: Any]())))
  }

  public func dismissTidyJob(id: Int64) async throws -> TidyView {
    try JSONDecoder().decode(TidyView.self, from: try await call(try request("api/v1/tidy/jobs/\(id)/dismiss", method: "POST", json: [String: Any]())))
  }

  public func dismissTidy(groupId: Int64) async throws -> TidyView {
    try JSONDecoder().decode(TidyView.self, from: try await call(try request("api/v1/tidy/groups/\(groupId)/dismiss", method: "POST", json: [String: Any]())))
  }

  public func undoTidy(combineId: Int64, keepNew: Bool) async throws -> TidyView {
    try JSONDecoder().decode(TidyView.self, from: try await call(try request("api/v1/tidy/combines/\(combineId)/undo", method: "POST", json: ["keepNew": keepNew])))
  }

  public func continueHint(chatId: Int64) async throws -> Chat {
    try decode(Chat.self, try await call(try request("api/v1/tidy/hints/\(chatId)/continue", method: "POST",
                                                     json: ["clientId": "hint-\(chatId)-\(UUID().uuidString.prefix(8))"])), key: "chat")
  }

  public func dismissHint(chatId: Int64) async throws -> Chat {
    try decode(Chat.self, try await call(try request("api/v1/tidy/hints/\(chatId)/dismiss", method: "POST", json: [String: Any]())))
  }

  public func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat {
    try decode(Chat.self, try await call(try request("api/v1/chats/\(chatId)", method: "PATCH", json: patch.json)))
  }

  public func deleteChat(chatId: Int64) async throws {
    _ = try await call(try request("api/v1/chats/\(chatId)", method: "DELETE"))
  }

  public func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] {
    var q = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "limit", value: String(limit))]
    if let chatId { q.append(URLQueryItem(name: "chatId", value: String(chatId))) }
    return try Search.parse(try await call(try request("api/v1/search", query: q)))
  }

  public func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] {
    let data = try await call(try request("api/v1/chats/\(chatId)/messages/delete", method: "POST", json: ["messageIds": ids]))
    return ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["deleted"] as? [NSNumber])?.map(\.int64Value) ?? []
  }

  public func markRead(chatId: Int64, messageId: Int64) async throws {
    _ = try await call(try request("api/v1/chats/\(chatId)/read", method: "POST", json: ["messageId": messageId]))
  }

  /// Resumable upload (POST /api/v1/uploads, then PATCH chunks with Upload-Offset), as the Android app does.
  public func upload(fileURL: URL, mimeType: String) async throws -> Attachment {
    let data = try Data(contentsOf: fileURL)
    // A picture's size and a recording's length go with it, so other devices lay the message out before downloading.
    let meta = FileMeta.of(fileURL, mimeType: mimeType)
    let created = try await call(try request("api/v1/uploads", method: "POST", json: [
      "name": fileURL.lastPathComponent, "mimeType": mimeType, "size": data.count, "width": meta.width, "height": meta.height,
      "duration": meta.duration,
    ]))
    let obj = try JSONSerialization.jsonObject(with: created) as? [String: Any] ?? [:]
    guard let id = obj["fileId"] as? String else { throw GatewayError(status: 500, message: "No file id") }
    let chunk = 4 << 20
    var offset = 0
    while offset < data.count {
      let end = min(offset + chunk, data.count)
      var r = try request("api/v1/uploads/\(id)", method: "PATCH")
      r.setValue(String(offset), forHTTPHeaderField: "Upload-Offset")
      r.setValue("application/offset+octet-stream", forHTTPHeaderField: "Content-Type")
      r.httpBody = data.subdata(in: offset..<end)
      let st = try JSONSerialization.jsonObject(with: try await call(r, limit: timeouts.transfer)) as? [String: Any] ?? [:]
      offset = (st["offset"] as? NSNumber)?.intValue ?? end
    }
    var a = Attachment(fileId: id, name: obj["name"] as? String ?? fileURL.lastPathComponent, mimeType: mimeType, size: Int64(data.count),
                       width: meta.width, height: meta.height)
    a.duration = meta.duration
    return a
  }

  public func fileData(fileId: String) async throws -> Data { try await call(try request("api/v1/files/\(fileId)"), limit: timeouts.transfer) }

  public func speech(chatId: Int64, messageId: Int64) async throws -> Data {
    try await call(try request("api/v1/tts", method: "POST", json: ["chatId": chatId, "messageId": messageId]), limit: timeouts.transfer)
  }

  public func widgetDocument(chatId: Int64, widgetId: String) async throws -> String {
    let id = widgetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? widgetId
    let obj = try JSONSerialization.jsonObject(with: try await call(try request("api/v1/chats/\(chatId)/widgets/\(id)"))) as? [String: Any]
    guard let html = obj?["html"] as? String else { throw GatewayError(status: 500, message: "No document in the answer") }
    return html
  }

  public func sendWidgetResult(chatId: Int64, widgetId: String, text: String, clientId: String) async throws -> Message {
    let id = widgetId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? widgetId
    let data = try await call(try request("api/v1/chats/\(chatId)/widgets/\(id)/result", method: "POST", json: ["text": text, "clientId": clientId]))
    var m = try decode(Message.self, data, key: "message")
    m.chatId = chatId
    return m
  }

  public func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) {
    var body = reply.json(for: card)
    body["clientId"] = clientId
    let data = try await call(try request("api/v1/chats/\(chatId)/cards/\(cardId)/answer", method: "POST", json: body))
    var m = try decode(Message.self, data, key: "message")
    m.chatId = chatId
    return (try decode(Card.self, data, key: "card"), m)
  }

  public func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message {
    let data = try await call(try request("api/v1/chats/\(chatId)/messages/\(messageId)/favourite", method: on ? "POST" : "DELETE"))
    var m = try decode(Message.self, data, key: "message")
    m.chatId = chatId
    return m
  }

  public func setFavourite(chatId: Int64, messageId: Int64, on: Bool, at: Int64) async throws -> Message {
    let path = "api/v1/chats/\(chatId)/messages/\(messageId)/favourite"
    let r = on ? try request(path, method: "POST", json: ["at": at]) : try request(path, method: "DELETE", query: [URLQueryItem(name: "at", value: String(at))])
    var m = try decode(Message.self, try await call(r), key: "message")
    m.chatId = chatId
    return m
  }

  public func setPin(chatId: Int64, pinned: Bool, at: Int64) async throws -> [Int64]? {
    let data = try await call(try request("api/v1/pins/\(chatId)", method: "PUT", json: ["pinned": pinned, "at": at] as [String: Any]))
    return try decode([Int64].self, data, key: "chatIds")
  }

  public func drafts() async throws -> [RemoteDraft] {
    try decode([RemoteDraft].self, try await call(try request("api/v1/drafts")), key: "drafts")
  }

  public func putDraft(chatId: Int64, _ draft: DraftBody, at: Int64) async throws -> RemoteDraft {
    var json = draft.json
    json["at"] = at
    return try decode(RemoteDraft.self, try await call(try request("api/v1/drafts/\(chatId)", method: "PUT", json: json)), key: "draft")
  }

  public func clearDraft(chatId: Int64, at: Int64) async throws -> RemoteDraft {
    try decode(RemoteDraft.self, try await call(try request("api/v1/drafts/\(chatId)", method: "DELETE", query: [URLQueryItem(name: "at", value: String(at))])), key: "draft")
  }

  public func favourites(limit: Int) async throws -> [Favourite] {
    try decode([Favourite].self, try await call(try request("api/v1/favourites", query: [URLQueryItem(name: "limit", value: String(limit))])),
               key: "favourites")
  }

  public func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) {
    var q = [URLQueryItem(name: "limit", value: String(limit))]
    if kind != .all { q.append(URLQueryItem(name: "kind", value: kind.rawValue)) }
    let trimmed = query.trimmingCharacters(in: .whitespaces)
    if !trimmed.isEmpty { q.append(URLQueryItem(name: "q", value: trimmed)) }
    if let chatId { q.append(URLQueryItem(name: "chatId", value: String(chatId))) }
    if let before { q.append(URLQueryItem(name: "before", value: before)) }
    let data = try await call(try request("api/v1/files", query: q))
    let next = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["next"] as? String
    return (try decode([FileItem].self, data, key: "files"), next)
  }

  public func dossier(pid: String) async throws -> PersonDossier {
    try decode(PersonDossier.self, try await call(try request("api/v1/people/\(pid)/dossier")))
  }

  public func meeting(id: String) async throws -> MeetingDetail {
    try MeetingDetail.parse(try await call(try request("api/v1/meetings/v1/recordings/\(id)/detail")))
  }

  public func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat {
    try decode(Chat.self, try await call(try request("api/v1/chats/merge", method: "POST",
                                                     json: ["chatIds": chatIds, "clientKey": clientKey])))
  }

  /// The request a continue sends: its body, and the click's key as the Idempotency-Key header too.
  func continueRequest(_ r: ContinueRequest) throws -> URLRequest {
    var req = try request(r.path, method: "POST", json: r.json)
    req.setValue(r.clientKey, forHTTPHeaderField: "Idempotency-Key")
    return req
  }

  public func continueChat(_ r: ContinueRequest) async throws -> ContinueResult {
    // The digest is written before it answers (the naming model, a few seconds): the transfer limit, not a change's.
    try ContinueResult.decode(try await call(try continueRequest(r), limit: timeouts.transfer))
  }

  public func moveThreadAutomations(sourceChatId: Int64, chatId: Int64, jobIds: [String]) async throws -> MovedAutomations {
    try MovedAutomations.decode(try await call(try request("api/v1/chats/\(sourceChatId)/continue/automations", method: "POST",
                                                           json: ["chatId": chatId, "jobIds": jobIds])))
  }

  public func events() -> AsyncThrowingStream<LiveEvent, Error> {
    let req: URLRequest
    do {
      var http = try request("api/v1/events")
      var comps = URLComponents(url: http.url!, resolvingAgainstBaseURL: false)!
      comps.scheme = comps.scheme == "http" ? "ws" : "wss"
      http.url = comps.url
      req = http
    } catch { return AsyncThrowingStream { $0.finish(throwing: error) } }
    let task = session.webSocketTask(with: req)
    let heartbeat = heartbeat
    let heard: @Sendable () -> Void = { [weak self] in self?.answered() }
    return AsyncThrowingStream { cont in
      task.resume()
      liveSocket.withLock { $0 = (UUID(), task) }
      @Sendable func receive() {
        task.receive { result in
          switch result {
          case .failure(let e): cont.finish(throwing: e)
          case .success(let msg):
            heard()
            let data: Data? = switch msg {
            case .string(let s): s.data(using: .utf8)
            case .data(let d): d
            @unknown default: nil
            }
            if let data, let ev = LiveEvent.decode(data) { cont.yield(ev) }
            receive()
          }
        }
      }
      let beat = Task {
        while !Task.isCancelled {
          try? await Task.sleep(for: .seconds(heartbeat.every))
          if Task.isCancelled { return }
          if await !Self.answers(task, within: heartbeat.timeout) {
            task.cancel(with: .goingAway, reason: nil)
            cont.finish(throwing: URLError(.timedOut))
            return
          }
          // The pong is an answer too: a quiet live stream still says the server is there.
          heard()
        }
      }
      cont.onTermination = { [weak self] _ in
        beat.cancel()
        task.cancel(with: .goingAway, reason: nil)
        self?.liveSocket.withLock { if $0?.task === task { $0 = nil } }
      }
      // Last: a socket that fails at once is let go of above.
      receive()
    }
  }

  /// Whether a socket in this state may be open, or still become so: just resumed, it may not say `running` yet.
  /// Only `sendLive` says whether a message can go out.
  static func mayBeOpen(_ s: URLSessionTask.State) -> Bool { s == .running || s == .suspended }

  public var liveConnection: UUID? {
    liveSocket.withLock { live in
      guard let live, Self.mayBeOpen(live.task.state) else { return nil }
      return live.id
    }
  }

  public func sendLive(_ message: [String: Any], on connection: UUID) -> Bool {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.withoutEscapingSlashes]) else { return false }
    let text = String(decoding: data, as: UTF8.self)
    // Looked at and sent under one lock: no other socket can take its place in between.
    return liveSocket.withLock { live in
      guard let live, live.id == connection, live.task.state == .running else { return false }
      live.task.send(.string(text)) { _ in }
      return true
    }
  }

  public func checkLive() async {
    guard let task = liveSocket.withLock({ $0?.task }) else { return }
    // Ending the socket fails its pending receive: the stream ends and the store reconnects.
    if await !Self.answers(task, within: heartbeat.timeout) { task.cancel(with: .goingAway, reason: nil) }
  }

  /// Whether the server answers a ping on [task] within [seconds].
  static func answers(_ task: URLSessionWebSocketTask, within seconds: Double) async -> Bool {
    await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
      let once = ResumeOnce(c)
      task.sendPing { error in once.resume(error == nil) }
      DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(false) }
    }
  }
}

/// A continuation resumed by whichever comes first (a pong or the deadline), once.
private final class ResumeOnce: Sendable {
  private let c: Mutex<CheckedContinuation<Bool, Never>?>
  init(_ c: CheckedContinuation<Bool, Never>) { self.c = Mutex(c) }
  func resume(_ value: Bool) { c.withLock { $0.take() }?.resume(returning: value) }
}

public extension Backend {
  /// An ordinary message (no prompt for the bot).
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?) async throws -> Message {
    try await send(chatId: chatId, clientId: clientId, text: text, fileIds: fileIds, replyTo: replyTo, prompt: nil)
  }
}

/// What the upload announces besides name and size: a picture's pixel size, a recording's whole seconds.
public struct FileMeta: Equatable, Sendable {
  public var width = 0
  public var height = 0
  public var duration = 0

  public static func of(_ url: URL, mimeType: String) -> FileMeta {
    var m = FileMeta()
    if mimeType.hasPrefix("image/"), let src = CGImageSourceCreateWithURL(url as CFURL, nil),
       let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
      let w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
      let h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
      // EXIF orientations 5-8 are turned a quarter: the picture shows the other way round.
      let turned = ((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
      (m.width, m.height) = turned ? (h, w) : (w, h)
    } else if mimeType == "audio/ogg", let d = try? Data(contentsOf: url), let s = OggOpus.duration(ofOgg: d) {
      m.duration = Int(s.rounded())
    } else if mimeType.hasPrefix("audio/") || mimeType.hasPrefix("video/"), let f = try? AVAudioFile(forReading: url) {
      m.duration = Int((Double(f.length) / f.processingFormat.sampleRate).rounded())
    }
    return m
  }
}

/// Defaults for backends that do not have these (test stubs): "not here", as a server without the feature answers.
public extension Backend {
  func decideSuggestion(id: Int64, accept: Bool, chatId: Int64?) async throws -> FolderView {
    if chatId != nil { throw GatewayError(status: 501, message: "Deciding one chat is not supported here") }
    return try await decideSuggestion(id: id, accept: accept)
  }
  func similarChats(folderId: Int64) async throws -> [FolderSuggestion] { throw GatewayError(status: 501, message: "Find Similar is not enabled") }
  func speech(chatId: Int64, messageId: Int64) async throws -> Data { throw GatewayError(status: 501, message: "Read aloud is not enabled") }
  func backgroundWork() async throws -> [BackgroundWork] { [] }
  func backgroundWork(chatId: Int64) async throws -> [BackgroundWork] { [] }
  func cancelBackground(id: String) async throws -> BackgroundWork { throw GatewayError(status: 501, message: "Background work is not enabled") }
  func widgetDocument(chatId: Int64, widgetId: String) async throws -> String { throw GatewayError(status: 501, message: "Widgets are not enabled") }
  func sendWidgetResult(chatId: Int64, widgetId: String, text: String, clientId: String) async throws -> Message {
    throw GatewayError(status: 501, message: "Widgets are not enabled")
  }
  func createChat(title: String?, folderId: Int64?) async throws -> Chat { try await createChat(title: title) }
  func tidy() async throws -> TidyView { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func combineTidy(_ request: TidyCombineRequest) async throws -> TidyStart { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func combineAllTidy(_ request: TidyCombineAllRequest) async throws -> TidyAllStart { throw GatewayError(status: 404, message: "Not Found") }
  func retryTidyJob(id: Int64) async throws -> TidyStart { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func dismissTidyJob(id: Int64) async throws -> TidyView { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func dismissTidy(groupId: Int64) async throws -> TidyView { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func undoTidy(combineId: Int64, keepNew: Bool) async throws -> TidyView { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func organiser() async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func approveOrganiser(exclude: [Int64]) async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func undoOrganiser(run: Int64) async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func keepVisible(chatId: Int64, on: Bool) async throws { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func tidyOrganiser() async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func undoOrganiserJob() async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func setOrganiserLevel(_ level: String) async throws -> OrganiserView { throw GatewayError(status: 501, message: "The organiser is not enabled") }
  func continueHint(chatId: Int64) async throws -> Chat { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func dismissHint(chatId: Int64) async throws -> Chat { throw GatewayError(status: 501, message: "Tidy up is not enabled") }
  func continueChat(_ request: ContinueRequest) async throws -> ContinueResult {
    throw GatewayError(status: 501, message: "New threads are not enabled on this server")
  }
  func moveThreadAutomations(sourceChatId: Int64, chatId: Int64, jobIds: [String]) async throws -> MovedAutomations {
    throw GatewayError(status: 501, message: "New threads are not enabled on this server")
  }
}
