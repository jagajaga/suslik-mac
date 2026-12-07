import Foundation

// feature: settings.backups
/// The copies of his backup (docs/API.md `Copy`, `CopyLogin` and "/api/v1/connect/backup/copies", jagajaga/suslik): each
/// is one of his add-ons, made with the reviewed `backup-copy` recipe. In `GET /api/v1/connect` a copy is there twice:
/// its add-on row (`more.connectors`, `addon.recipe == "backup-copy"`) and its setup (`backup.copies`), joined by id.
/// The add-on's sheet draws the setup (sign in, turn on, Copy now) from the `Copy`; Settings ▸ Backups lists the copies
/// and offers "Add a copy", which proposes one as an add-on.
///
/// The sign-in is the copying tool's own (rclone's OAuth): its consent page sends the browser to
/// `http://localhost:53682/?state=…&code=…`. This device catches that one request (CopyCatcher, bound on both loopback
/// addresses before the page opens) and hands the address to the server; the code is never logged.
public struct BackupCopy: Hashable, Sendable, Identifiable {
  public enum State: String, Sendable, CaseIterable {
    case needsSignin = "needs_signin", signingIn = "signing_in", checking, ready, refused, on, failed, paused
  }

  /// The sign-in's page and what may be pasted instead of the catch.
  public struct Login: Hashable, Sendable {
    public var url: URL
    public var detail: String
    /// The paste field's label ("The address your browser shows after you allow it").
    public var inputLabel: String?
  }

  public var id: String
  public var kind: String
  /// "Dropbox", "Google Drive".
  public var title: String
  /// "Second copy: Dropbox": its place in the list.
  public var label: String
  /// "Dropbox ▸ Suslik backup copy".
  public var place: String
  /// The account it signed in to, in full (his own).
  public var account: String?
  public var madeBy: String
  /// nil: a state this app does not know (drawn as its sentence only).
  public var state: State?
  /// The state in one plain sentence, shown whole.
  public var detail: String
  public var lastRun: Extension.AtOk?
  public var lastOk: TimeInterval?
  /// A copy running now, since when.
  public var running: TimeInterval?
  /// No Copy now before this (one an hour).
  public var copyNowAfter: TimeInterval?
  public var login: Login?
  /// `ready`: what `backup.copy.on` signs.
  public var head: String?
  /// What the copying tool gets at the place: said before the sign-in starts.
  public var grant: String?
  public var actions: [String]
  public var signed: [String]

  public init(id: String, kind: String, title: String, label: String, place: String, account: String? = nil, madeBy: String = "app",
              state: State?, detail: String, lastRun: Extension.AtOk? = nil, lastOk: TimeInterval? = nil, running: TimeInterval? = nil,
              copyNowAfter: TimeInterval? = nil, login: Login? = nil, head: String? = nil, grant: String? = nil, actions: [String] = [],
              signed: [String] = []) {
    self.id = id; self.kind = kind; self.title = title; self.label = label; self.place = place; self.account = account; self.madeBy = madeBy
    self.state = state; self.detail = detail; self.lastRun = lastRun; self.lastOk = lastOk; self.running = running; self.copyNowAfter = copyNowAfter
    self.login = login; self.head = head; self.grant = grant; self.actions = actions; self.signed = signed
  }

  /// One `Copy`; nil when it is not one (no id of a copy).
  init?(_ j: J) {
    guard let id = j["id"].str, Self.validId(id) else { return nil }
    let l = j["signin"]["login"]
    let login = l["url"].str.flatMap(URL.init(string:)).flatMap { u -> Login? in
      u.scheme?.lowercased() == "https" ? Login(url: u, detail: l["detail"].string, inputLabel: l["input"]["label"].str) : nil
    }
    let r = j["lastRun"]
    self.init(id: id, kind: j["kind"].string, title: j["title"].str ?? id, label: j["label"].str ?? j["title"].str ?? id, place: j["place"].string,
              account: j["account"].str, madeBy: j["madeBy"].string, state: State(rawValue: j["state"].string), detail: j["detail"].string,
              lastRun: r["at"].double.map { Extension.AtOk(at: $0, ok: r["ok"].bool ?? false) }, lastOk: j["lastOk"].double,
              running: j["running"].v is [String: Any] ? (j["running"]["since"].double ?? 0) : nil, copyNowAfter: j["copyNowAfter"].double,
              login: login, head: j["head"].str, grant: j["grant"].str, actions: j["actions"].strings, signed: j["signed"].strings)
  }

  public static func parse(_ d: Data) throws -> BackupCopy {
    guard let c = BackupCopy(try J.parse(d)) else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return c
  }

  /// `my-copy-<kind>[-n]`, as the server makes them (an id goes into a path only when it is one).
  public static func validId(_ id: String) -> Bool { id.range(of: "^my-copy-[a-z]+(-[2-9])?$", options: .regularExpression) != nil }

  public func can(_ action: String) -> Bool { actions.contains(action) }
}

/// One kind of place a copy can go to (`copyKinds`): Dropbox, Google Drive.
public struct CopyKind: Hashable, Sendable, Identifiable {
  public var kind: String
  public var title: String
  public var id: String { kind }
  public init(kind: String, title: String) { self.kind = kind; self.title = title }
}

/// The recipe of the add-ons that are copies.
public enum CopyRecipe {
  public static let name = "backup-copy"
  /// The folder a new copy goes to in the place.
  public static let folder = "Suslik backup copy"

  /// "Add a copy": the add-on's description for [kind] (docs: connectors.md "Recipes"), with the first id of
  /// `my-copy-<kind>`, `-2` … `-4` that none of [taken] has; nil when all four are taken (or the kind is not a word).
  public static func proposal(_ kind: CopyKind, taken: Set<String>) -> (id: String, definition: [String: Any])? {
    guard kind.kind.range(of: "^[a-z]+$", options: .regularExpression) != nil else { return nil }
    let base = "my-copy-" + kind.kind
    guard let id = ([base] + (2...4).map { "\(base)-\($0)" }).first(where: { !taken.contains($0) }) else { return nil }
    let def: [String: Any] = [
      "id": id, "version": 1, "title": "Copy of my backups in \(kind.title)",
      "blurb": "Copies the encrypted backup to \(kind.title) after every nightly backup.",
      "addon": ["recipe": name, "with": ["kind": kind.kind, "folder": folder], "schedule": ["after": "backup"],
                "outputs": [["backupCopy": [String: Any]()]]] as [String: Any],
    ]
    return (id, def)
  }
}

extension Extensions.BackupSummary {
  /// `copies`, `canAddCopy` and `copyKinds` of GET /api/v1/connect's `backup`; nil copies: an older server (no section).
  static func copies(_ b: J) -> (copies: [BackupCopy]?, canAdd: Bool, kinds: [CopyKind]) {
    let copies: [BackupCopy]? = b["copies"].v is [Any] ? b["copies"].array.compactMap(BackupCopy.init) : nil
    let kinds = b["copyKinds"].array.compactMap { k in k["kind"].str.map { CopyKind(kind: $0, title: k["title"].str ?? $0) } }
    return (copies, b["canAddCopy"].bool ?? false, kinds)
  }
}

public extension MoreConnector {
  /// One of his add-ons that is a copy of his backup.
  var isBackupCopy: Bool { addon?.recipe == CopyRecipe.name }
}

public extension Connections {
  /// The `Copy` of the add-on [id] (from `backup.copies`); nil when the server sends none.
  func backupCopy(_ id: String) -> BackupCopy? { extensions?.backup?.copies?.first { $0.id == id } }
}

// MARK: - The routes

public extension SectionsBackend {
  private static func copyPath(_ id: String, _ rest: String = "") throws -> String {
    guard BackupCopy.validId(id) else { throw GatewayError(status: 400, message: "That is not a copy of your backup.") }
    return "api/v1/connect/backup/copies/\(id)" + rest
  }

  func backupCopy(_ id: String) async throws -> BackupCopy {
    try BackupCopy.parse(try await sectionsData("GET", try Self.copyPath(id), query: [], body: nil))
  }

  /// Starts the sign-in: the answer's `signin.login.url` is the page to open (after the catch listens).
  func startCopySignIn(_ id: String) async throws -> BackupCopy {
    try BackupCopy.parse(try await sectionsData("POST", try Self.copyPath(id, "/signin"), query: [], body: JSONBody.data([:])))
  }

  /// The address the browser was sent to (caught here, or pasted): the server finishes the sign-in with it.
  func sendCopySignIn(_ id: String, redirect: String) async throws -> BackupCopy {
    try BackupCopy.parse(try await sectionsData("POST", try Self.copyPath(id, "/signin/input"), query: [],
                                                body: JSONBody.data(["values": ["redirect": redirect]])))
  }

  func cancelCopySignIn(_ id: String) async throws -> BackupCopy {
    try BackupCopy.parse(try await sectionsData("DELETE", try Self.copyPath(id, "/signin"), query: [], body: nil))
  }

  /// Resume (unsigned, from paused only).
  func resumeCopy(_ id: String) async throws -> BackupCopy {
    try BackupCopy.parse(try await sectionsData("PUT", try Self.copyPath(id), query: [], body: JSONBody.data(["on": true])))
  }

  /// Copy now: 202; 409 off | running, 429 too_soon (thrown).
  func copyNow(_ id: String) async throws {
    _ = try await sectionsData("POST", try Self.copyPath(id, "/now"), query: [], body: JSONBody.data([:]))
  }

  /// His own proposal of a connector or add-on: the id of the proposal, for its approval sheet.
  func proposeConnector(_ definition: [String: Any]) async throws -> String {
    let j = try J.parse(try await sectionsData("POST", "api/v1/connect/proposals", query: [], body: JSONBody.data(["definition": definition])))
    guard let id = j["id"].str else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return id
  }
}

// MARK: - Its signed changes

public extension ConnectorChanges {
  /// Turn on: the copy as he checked it (`head`) starts copying; nil when it is not ready.
  static func copyOn(_ c: BackupCopy) -> SecretChange? {
    guard c.state == .ready, let head = c.head else { return nil }
    return SecretChange("backup.copy.on", ["id": c.id, "head": head], reason: String(localized: "turn on the copy of your backups in \(c.title)"))
  }

  /// Pause: signed, because it lowers protection (the add-on's unsigned pause is refused for a copy).
  static func copyPause(_ id: String, title: String) -> SecretChange {
    SecretChange("backup.copy.pause", ["id": id], reason: String(localized: "pause the copy of your backups in \(title)"))
  }
}

// MARK: - What the sheet says

/// A copy's part of its add-on's sheet, worked out from the `Copy` alone (pure: the tests read every state).
public struct CopyPart: Equatable, Sendable {
  public enum Tone: Sendable { case plain, quiet, warn, bad }
  public enum Action: Equatable, Sendable {
    /// "Sign in to Dropbox", or "Sign in again" after a refusal.
    case signIn(String)
    case cancelSignIn
    case turnOn
    case copyNow
  }

  public var place: String
  public var account: String?
  public var detail: String
  public var tone: Tone
  /// "Copied · 04:52 · 5 h ago", "Failed · …", "No copy yet"; nil before it is on.
  public var lastCopy: String?
  /// What the copying tool gets: before the sign-in starts.
  public var grant: String?
  /// Checking or signing in: a progress line with the sentence.
  public var progress: Bool
  public var actions: [Action]
  /// Copy now can't start yet (a copy runs, or one an hour): why.
  public var copyNowWhy: String?
  /// The paste field is offered ("Didn't come back?"): signing in, with an input, where pasting is possible.
  public var paste: String?

  public init(_ c: BackupCopy, canPaste: Bool, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) {
    place = c.place
    account = c.account
    detail = c.detail
    lastCopy = nil
    grant = nil
    progress = false
    actions = []
    copyNowWhy = nil
    paste = nil
    switch c.state {
    case .needsSignin?:
      tone = .warn
      grant = c.grant
      if c.can("signin") { actions = [.signIn(String(localized: "Sign in to \(c.title)"))] }
    case .signingIn?:
      tone = .quiet
      progress = true
      actions = [.cancelSignIn]
      if canPaste { paste = c.login?.inputLabel }
    case .checking?:
      tone = .quiet
      progress = true
    case .ready?:
      tone = .plain
      if c.can("on"), c.head != nil { actions = [.turnOn] }
    case .refused?:
      tone = .bad
      if c.can("signin") { actions = [.signIn(String(localized: "Sign in again"))] }
    case .on?, .failed?:
      tone = c.state == .failed ? .bad : .plain
      lastCopy = Self.last(c, now: now, calendar: calendar, locale: locale)
      if c.can("now") {
        actions = [.copyNow]
        if c.running != nil {
          copyNowWhy = String(localized: "A copy is running now.")
        } else if let after = c.copyNowAfter, after > now.timeIntervalSince1970 {
          copyNowWhy = Self.tryAgain(Date(timeIntervalSince1970: after), calendar: calendar, locale: locale)
        }
      }
    case .paused?:
      tone = .quiet
      lastCopy = Self.last(c, now: now, calendar: calendar, locale: locale)
    case nil:
      tone = .quiet
    }
  }

  static func last(_ c: BackupCopy, now: Date, calendar: Calendar, locale: Locale) -> String {
    guard let r = c.lastRun else { return String(localized: "No copy yet") }
    let at = When.withAge(Date(timeIntervalSince1970: r.at), now: now, calendar: calendar, locale: locale)
    return r.ok ? String(localized: "Copied · \(at)") : String(localized: "Failed · \(at)")
  }

  /// "Try again after 15:10."
  public static func tryAgain(_ d: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    String(localized: "Try again after \(When.time(d, calendar: calendar, locale: locale)).")
  }

  /// The badge of a copy's sheet and row.
  public static func badge(_ c: BackupCopy) -> (text: String, tone: Tone) {
    switch c.state {
    case .needsSignin?: (String(localized: "Waiting for you"), .warn)
    case .signingIn?: (String(localized: "Signing in"), .warn)
    case .checking?: (String(localized: "Checking"), .quiet)
    case .ready?: (String(localized: "Ready to turn on"), .warn)
    case .refused?: (String(localized: "Refused"), .bad)
    case .on?: (String(localized: "On"), .plain)
    case .failed?: (String(localized: "Failed"), .bad)
    case .paused?: (String(localized: "Paused"), .quiet)
    case nil: (String(localized: "Unavailable"), .quiet)
    }
  }

  /// Under Remove: what stays in the place.
  public static func removeNote(_ title: String) -> String {
    String(localized: "The copy already in \(title) stays there; delete it there if you want it gone.")
  }

  /// The catch could not listen: another program holds the port.
  public static let portBusy = String(localized: "Another app on this device is using the port the sign-in needs. Sign in from your other device.")
}

/// What Copy now says after it was pressed: started, or why not.
public enum CopyNowAnswer {
  public static let started = String(localized: "Copy started. The result shows here when it's done.")
  public static let running = String(localized: "A backup or another copy is running now. Try again when it's done.")

  public static func refusal(_ e: Error, after: TimeInterval?, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                             locale: Locale = .autoupdatingCurrent) -> String {
    guard let g = e as? GatewayError else { return PlainReason.of(e) }
    let body = g.body.flatMap { try? J.parse($0) }
    switch (g.status, body?["code"].str ?? "") {
    case (409, "running"): return running
    case (429, _):
      // The copy's own `copyNowAfter` first (the page's time), else the answer's wait.
      let until = after.flatMap { $0 > now.timeIntervalSince1970 ? Date(timeIntervalSince1970: $0) : nil }
        ?? (body?["retryAfterSec"].int ?? g.retryAfter).map { now.addingTimeInterval(TimeInterval($0)) } ?? now.addingTimeInterval(3600)
      return CopyPart.tryAgain(until, calendar: calendar, locale: locale)
    default: return PlainReason.of(e)
    }
  }
}

/// Settings ▸ Backups' line of one copy: its label, its state in a few words, and the sentence when it went wrong.
public extension BackupPage {
  /// One copy's row of the Copies section.
  struct CopyRow: Equatable, Sendable, Identifiable {
    public var id: String
    public var line: Line
  }

  static func copyLine(_ c: BackupCopy, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> Line {
    func at(_ t: TimeInterval) -> String { When.withAge(Date(timeIntervalSince1970: t), now: now, calendar: calendar, locale: locale) }
    let title = c.label
    if c.running != nil, c.state == .on || c.state == .failed { return Line(title: title, value: String(localized: "Copying now"), tone: .quiet) }
    switch c.state {
    case .on?:
      return Line(title: title, value: c.lastRun.map { String(localized: "Copied · \(at($0.at))") } ?? String(localized: "On · no copy yet"), tone: .good)
    case .failed?:
      return Line(title: title, value: c.lastRun.map { String(localized: "Last copy failed · \(at($0.at))") } ?? String(localized: "Last copy failed"),
                  detail: c.detail.isEmpty ? nil : c.detail, tone: .bad)
    case .paused?: return Line(title: title, value: String(localized: "Paused"))
    case .needsSignin?: return Line(title: title, value: String(localized: "Not on yet: sign in to \(c.title)"), tone: .warn)
    case .signingIn?: return Line(title: title, value: String(localized: "Signing in"), tone: .warn)
    case .checking?: return Line(title: title, value: String(localized: "Checking"))
    case .ready?: return Line(title: title, value: String(localized: "Ready: turn it on"), tone: .warn)
    case .refused?: return Line(title: title, value: String(localized: "Refused"), detail: c.detail.isEmpty ? nil : c.detail, tone: .bad)
    case nil: return Line(title: title, value: c.detail)
    }
  }
}

// MARK: - The catch

/// The request the copying tool's consent page sends the browser to: `GET /?state=…&code=…` (or `?error=…`) at
/// `localhost:53682`. Only one whose `state` is this sign-in's is taken; it becomes the address the server is given,
/// with the host the request came to (`localhost` or `127.0.0.1`, the two the server accepts) and the query as it came.
public enum CopyCatch {
  public static let port: UInt16 = 53682

  /// The address to give the server for the request [head] (its request line and headers), or nil when it is not this
  /// sign-in's redirect (another path, another state, no state, not a GET).
  public static func redirect(_ head: String, expectedState: String?) -> String? {
    guard let expectedState, !expectedState.isEmpty else { return nil }
    let lines = head.components(separatedBy: "\r\n").flatMap { $0.components(separatedBy: "\n") }
    let parts = (lines.first ?? "").split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count >= 2, parts[0] == "GET" else { return nil }
    let target = String(parts[1])
    guard target.hasPrefix("/?"), let comps = URLComponents(string: "http://localhost" + target), comps.path == "/" else { return nil }
    let states = (comps.queryItems ?? []).filter { $0.name == "state" }
    guard states.count == 1, states[0].value == expectedState else { return nil }
    let query = String(target.dropFirst(2))
    let hostLine = lines.dropFirst().first { $0.lowercased().hasPrefix("host:") }
    let host = hostLine.map { $0.dropFirst(5).trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
    let name = host.hasPrefix("127.0.0.1") ? "127.0.0.1" : "localhost"
    return "http://\(name):\(port)/?\(query)"
  }

  /// The `state` of the consent page's address.
  public static func state(of url: URL) -> String? {
    URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
  }

  /// The page the browser shows once the request arrived.
  public static var page: String {
    LoopbackRedirect.page(title: String(localized: "Done. Go back to Suslik."), body: String(localized: "You can close this page."))
  }
}

/// A one-shot listener on port 53682 of both loopback addresses (127.0.0.1 and ::1), bound before the consent page
/// opens: when either can't be had (another program holds the port), `start` throws and nothing is opened. It answers
/// every request (the redirect with the "go back" page, anything else with 404), hands over the first redirect of this
/// sign-in and closes. Never logs a request (it carries the code).
///
/// Plain sockets, not Network's listener: that one can't hold the same port on both loopback addresses at once.
public final class CopyCatcher: @unchecked Sendable {
  public enum Failure: Error { case portBusy }
  private let queue = DispatchQueue(label: "suslik.copy.catch")
  private var sockets: [Int32] = []
  private var sources: [DispatchSourceRead] = []
  private var waiter: CheckedContinuation<String?, Never>?
  private var result: String?
  private var done = false
  private let port: UInt16
  private let expectedState: @Sendable () -> String?

  /// [expectedState] is read when a request arrives (the page's state is known only once the server answered).
  public init(port: UInt16 = CopyCatch.port, expectedState: @escaping @Sendable () -> String?) {
    self.port = port; self.expectedState = expectedState
  }

  /// Listens on both addresses; throws `portBusy` when either is taken (both are closed again then).
  public func start() async throws {
    try queue.sync {
      guard !done, sockets.isEmpty else { throw Failure.portBusy }
      for v6 in [false, true] {
        guard let fd = Self.listen(v6: v6, port: port) else {
          finish(nil)
          throw Failure.portBusy
        }
        sockets.append(fd)
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in self?.accept(fd) }
        src.setCancelHandler { close(fd) }
        sources.append(src)
        src.resume()
      }
    }
  }

  /// A listening socket on the loopback address of that family at [port]; nil when it can't be had.
  static func listen(v6: Bool, port: UInt16) -> Int32? {
    let fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    var one: Int32 = 1
    let size = socklen_t(MemoryLayout<Int32>.size)
    // The address this one closed a moment ago may be taken again; one another program listens on may not (that
    // needs SO_REUSEPORT on both).
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, size)
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, size)
    var ok: Int32
    if v6 {
      setsockopt(fd, Int32(IPPROTO_IPV6), IPV6_V6ONLY, &one, size)
      var a = sockaddr_in6()
      a.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
      a.sin6_family = sa_family_t(AF_INET6)
      a.sin6_port = port.bigEndian
      a.sin6_addr = in6addr_loopback
      ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) } }
    } else {
      var a = sockaddr_in()
      a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      a.sin_family = sa_family_t(AF_INET)
      a.sin_port = port.bigEndian
      a.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
      ok = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    }
    guard ok == 0, Darwin.listen(fd, 8) == 0 else { close(fd); return nil }
    _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
    return fd
  }

  /// The address to give the server, once the redirect came; nil when the catch was stopped first.
  public func redirect() async -> String? {
    await withCheckedContinuation { k in
      queue.async {
        if self.done { k.resume(returning: self.result) } else { self.waiter = k }
      }
    }
  }

  public func stop() {
    queue.async { self.finish(nil) }
  }

  /// On the queue: closes both sockets and answers the waiter once.
  private func finish(_ r: String?) {
    for s in sources { s.cancel() }
    sources = []
    sockets = []
    guard !done else { return }
    done = true
    result = r
    if let w = waiter { waiter = nil; w.resume(returning: r) }
  }

  private func accept(_ fd: Int32) {
    let c = Darwin.accept(fd, nil, nil)
    guard c >= 0 else { return }
    // It takes the listener's non-blocking mode: reads here wait (up to the time below).
    _ = fcntl(c, F_SETFL, fcntl(c, F_GETFL) & ~O_NONBLOCK)
    var one: Int32 = 1
    setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    // A request that does not come within 3 s is not the browser's.
    var wait = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let head = Self.readHead(c)
      guard let self else { close(c); return }
      self.queue.async {
        let r = self.done ? nil : CopyCatch.redirect(head, expectedState: self.expectedState())
        Self.answer(c, ok: r != nil)
        if let r { self.finish(r) }
      }
    }
  }

  /// The request line and headers (up to 32 KB): all that matters here.
  static func readHead(_ c: Int32) -> String {
    var got = Data()
    var buf = [UInt8](repeating: 0, count: 4096)
    while got.count < 32_768, got.range(of: Data("\r\n\r\n".utf8)) == nil {
      let n = read(c, &buf, buf.count)
      guard n > 0 else { break }
      got.append(contentsOf: buf[0..<n])
    }
    return String(decoding: got.prefix(32_768), as: UTF8.self)
  }

  static func answer(_ c: Int32, ok: Bool) {
    let body = ok ? CopyCatch.page : "Not found"
    let head = "HTTP/1.1 \(ok ? "200 OK" : "404 Not Found")\r\nContent-Type: \(ok ? "text/html" : "text/plain"); charset=utf-8\r\n"
      + "Content-Length: \(Data(body.utf8).count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
    let d = Data((head + body).utf8)
    d.withUnsafeBytes { p in
      var off = 0
      while off < d.count {
        let n = write(c, p.baseAddress! + off, d.count - off)
        if n <= 0 { break }
        off += n
      }
    }
    close(c)
  }
}
