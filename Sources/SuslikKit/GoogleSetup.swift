import Foundation
import Observation

/// The guided Google setup (docs/API.md "Google setup", jagajaga/suslik): a new owner makes his own Google OAuth
/// client, gives it to his server, links his accounts and checks them, without reading docs. Each step opens the exact
/// Google Cloud page (the server names them, so a page Google moves is fixed on the server), and checks what can be
/// checked before going on: the client with Google itself (on saving), the redirect address, the link, and at the end
/// a live check of every account (its token, each API, a count).
///
/// Two ways through: one account (Google's Personal mode makes project, app and client on one page; only the account
/// that made it can be linked) or several (External: a project, the sign-in screen, publishing, the client).
public struct GoogleSetup: Hashable, Sendable {
  public enum Path: String, Sendable, CaseIterable, Identifiable {
    case personal, external
    public var id: String { rawValue }
  }

  /// A step of a path, as the server names it; `choose` (the path) and `setUpMac` (this Mac's one-time set-up for
  /// signed changes) are this app's own.
  public enum Step: String, Sendable, Hashable {
    case choose, personal, project, consent, publish, client, apis, link, check, setUpMac
    /// Makes the client in Google Cloud and gives it to the server.
    public var givesClient: Bool { self == .personal || self == .client }
  }

  public enum Via: String, Sendable { case server, app }

  public struct RedirectURI: Hashable, Sendable, Identifiable {
    public enum State: String, Sendable { case ok, missing, unknown }
    public var uri: String
    public var required: Bool
    public var state: State
    public var id: String { uri }
    public init(uri: String, required: Bool, state: State) { self.uri = uri; self.required = required; self.state = state }
  }

  public struct Links: Hashable, Sendable {
    public var personal, project, apis, consent, publish, client, clients, permissions: URL?
    public init(personal: URL? = nil, project: URL? = nil, apis: URL? = nil, consent: URL? = nil, publish: URL? = nil, client: URL? = nil,
                clients: URL? = nil, permissions: URL? = nil) {
      self.personal = personal; self.project = project; self.apis = apis; self.consent = consent; self.publish = publish
      self.client = client; self.clients = clients; self.permissions = permissions
    }

    /// The page a step opens.
    public func page(_ step: Step) -> URL? {
      switch step {
      case .personal: personal
      case .project: project
      case .consent: consent
      case .publish: publish
      case .client: client
      case .apis: apis
      default: nil
      }
    }
  }

  public struct Client: Hashable, Sendable {
    public var set: Bool
    /// The project number in the client's ID ("" before).
    public var project: String
    public var type: String
    public var path: Path?
    public init(set: Bool = false, project: String = "", type: String = "", path: Path? = nil) {
      self.set = set; self.project = project; self.type = type; self.path = path
    }
  }

  /// gmail, calendar, contacts: what an account is linked for.
  public enum Part: String, Sendable, CaseIterable, Identifiable, Hashable {
    case gmail, calendar, contacts
    public var id: String { rawValue }
  }

  /// Google Drive (Docs, Sheets, Slides) for an account: full access, or the older read-only grant.
  public enum Drive: String, Sendable, Hashable { case full, read }

  public struct Account: Hashable, Sendable, Identifiable {
    public var label: String
    public var email: String
    /// What Google granted (nil: linked before the server kept it).
    public var parts: [Part]?
    public var actions: Bool
    public var triage: Bool
    /// Google Drive, when granted (nil: not, or a server that does not say).
    public var drive: Drive?
    /// > 0: linked while the app was in Testing; Google ends the link then.
    public var expiresAt: TimeInterval
    public var id: String { label }
    public init(label: String, email: String, parts: [Part]? = nil, actions: Bool = false, triage: Bool = false, drive: Drive? = nil,
                expiresAt: TimeInterval = 0) {
      self.label = label; self.email = email; self.parts = parts; self.actions = actions; self.triage = triage; self.drive = drive
      self.expiresAt = expiresAt
    }
  }

  public struct Check: Hashable, Sendable {
    public struct API: Hashable, Sendable {
      public enum State: String, Sendable { case ok, disabled, noScope = "no_scope", failed, skipped }
      public var state: State
      public var count: Int
      public var message: String
      /// The console page that turns a disabled API on (console.cloud.google.com only).
      public var fixUrl: URL?
      public init(state: State, count: Int = 0, message: String = "", fixUrl: URL? = nil) {
        self.state = state; self.count = count; self.message = message; self.fixUrl = fixUrl
      }
    }
    public struct Row: Hashable, Sendable, Identifiable {
      public var label: String
      public var email: String
      public var tokenOK: Bool
      public var tokenMessage: String
      public var apis: [Part: API]
      public var id: String { label }
      public init(label: String, email: String, tokenOK: Bool, tokenMessage: String = "", apis: [Part: API] = [:]) {
        self.label = label; self.email = email; self.tokenOK = tokenOK; self.tokenMessage = tokenMessage; self.apis = apis
      }
    }
    public var at: TimeInterval
    public var ok: Bool
    public var accounts: [Row]
    public init(at: TimeInterval, ok: Bool, accounts: [Row]) { self.at = at; self.ok = ok; self.accounts = accounts }
  }

  public var path: Path?
  public var paths: [Path: [Step]]
  public var done: [Step: Bool]
  public var next: [Path: Step]
  public var finished: Bool
  public var via: Via
  /// "web" or "desktop": what to choose when making the client.
  public var clientType: String
  public var redirectUris: [RedirectURI]
  public var links: Links
  public var client: Client
  public var accounts: [Account]
  public var testing: Bool
  public var check: Check?
  public var login: ConnectLogin?
  public var labelPattern: String

  public static let defaultPaths: [Path: [Step]] = [
    .personal: [.personal, .apis, .link, .check],
    .external: [.project, .consent, .publish, .client, .apis, .link, .check],
  ]

  public init(path: Path? = nil, paths: [Path: [Step]] = GoogleSetup.defaultPaths, done: [Step: Bool] = [:], next: [Path: Step] = [:],
              finished: Bool = false, via: Via = .server, clientType: String = "web", redirectUris: [RedirectURI] = [], links: Links = Links(),
              client: Client = Client(), accounts: [Account] = [], testing: Bool = false, check: Check? = nil, login: ConnectLogin? = nil,
              labelPattern: String = SecretsLabel.pattern) {
    self.path = path; self.paths = paths; self.done = done; self.next = next; self.finished = finished; self.via = via
    self.clientType = clientType; self.redirectUris = redirectUris; self.links = links; self.client = client; self.accounts = accounts
    self.testing = testing; self.check = check; self.login = login; self.labelPattern = labelPattern
  }

  /// Google Cloud's pages (https on console.cloud.google.com) and Google's own account page only.
  static func page(_ s: String?) -> URL? {
    guard let s, let u = URL(string: s), u.scheme == "https",
          ["console.cloud.google.com", "myaccount.google.com"].contains(u.host() ?? "") else { return nil }
    return u
  }

  init(_ j: J) {
    let steps = { (a: [J]) in a.compactMap { $0.str.flatMap(Step.init(rawValue:)) } }
    var paths = Self.defaultPaths
    for p in Path.allCases { let s = steps(j["paths"][p.rawValue].array); if !s.isEmpty { paths[p] = s } }
    var done: [Step: Bool] = [:]
    if let d = j["done"].v as? [String: Any] { for (k, v) in d { if let s = Step(rawValue: k) { done[s] = (v as? Bool) ?? false } } }
    var next: [Path: Step] = [:]
    for p in Path.allCases { if let s = j["next"][p.rawValue].str.flatMap(Step.init(rawValue:)) { next[p] = s } }
    let l = j["links"]
    let c = j["client"]
    let check: Check? = j["check"].exists && j["check"].v is [String: Any] ? Check(
      at: j["check"]["at"].double ?? 0, ok: j["check"]["ok"].bool ?? false,
      accounts: j["check"]["accounts"].array.map { a in
        var apis: [Part: Check.API] = [:]
        for p in Part.allCases where a["apis"][p.rawValue].exists {
          let x = a["apis"][p.rawValue]
          apis[p] = Check.API(state: Check.API.State(rawValue: x["state"].string) ?? .failed, count: x["count"].int ?? 0,
                              message: x["message"].string, fixUrl: Self.page(x["fixUrl"].str))
        }
        return Check.Row(label: a["label"].string, email: a["email"].string, tokenOK: a["token"]["ok"].bool ?? false,
                         tokenMessage: a["token"]["message"].string, apis: apis)
      }) : nil
    self.init(
      path: j["path"].str.flatMap(Path.init(rawValue:)), paths: paths, done: done, next: next, finished: j["finished"].bool ?? false,
      via: Via(rawValue: j["via"].string) ?? .app, clientType: j["clientType"].string == "desktop" ? "desktop" : "web",
      redirectUris: j["redirectUris"].array.compactMap { r in
        r["uri"].str.map { RedirectURI(uri: $0, required: r["required"].bool ?? false, state: RedirectURI.State(rawValue: r["state"].string) ?? .unknown) }
      },
      links: Links(personal: Self.page(l["personal"].str), project: Self.page(l["project"].str), apis: Self.page(l["apis"].str),
                   consent: Self.page(l["consent"].str), publish: Self.page(l["publish"].str), client: Self.page(l["client"].str),
                   clients: Self.page(l["clients"].str), permissions: Self.page(l["permissions"].str)),
      client: Client(set: c["set"].bool ?? false, project: c["project"].string, type: c["type"].string, path: c["path"].str.flatMap(Path.init(rawValue:))),
      accounts: j["accounts"].array.compactMap { a in
        a["label"].str.map {
          Account(label: $0, email: a["email"].string, parts: a["parts"].v is [Any] ? a["parts"].array.compactMap { $0.str.flatMap(Part.init(rawValue:)) } : nil,
                  actions: a["actions"].bool ?? false, triage: a["triage"].bool ?? false, drive: a["drive"].str.flatMap(Drive.init(rawValue:)),
                  expiresAt: a["expiresAt"].double ?? 0)
        }
      },
      testing: j["testing"].bool ?? false, check: check, login: ConnectLogin(j["login"]),
      labelPattern: j["labelPattern"].str ?? SecretsLabel.pattern)
  }

  public static func parse(_ d: Data) throws -> GoogleSetup {
    let j = try J.parse(d)
    guard j["done"].v is [String: Any] else { throw GatewayError(status: 500, message: "The server's answer could not be read") }
    return GoogleSetup(j)
  }

  /// The steps of [path] (the server's order).
  public func steps(_ path: Path) -> [Step] { paths[path] ?? Self.defaultPaths[path] ?? [] }

  /// The redirect address this server needs and the client does not have yet.
  public var missingRedirect: RedirectURI? { redirectUris.first { $0.required && $0.state == .missing } }
}

/// The client file Google offers when it makes an OAuth client ("Download JSON"): `{"web": {client_id, client_secret,
/// …}}` for a web application, `{"installed": {…}}` for a desktop app. Read here, on this Mac; its two values go to the
/// server in the one signed change that saves them.
public struct GoogleClientFile: Equatable, Sendable {
  public var clientId: String
  public var clientSecret: String
  /// "web" or "desktop".
  public var type: String

  public init(clientId: String, clientSecret: String, type: String) { self.clientId = clientId; self.clientSecret = clientSecret; self.type = type }

  public static func parse(_ data: Data) -> GoogleClientFile? {
    guard data.count < 64 * 1024, let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    for (key, type) in [("web", "web"), ("installed", "desktop")] {
      guard let c = o[key] as? [String: Any], let id = (c["client_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            let secret = (c["client_secret"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            GoogleClientFile.validId(id), !secret.isEmpty else { continue }
      return GoogleClientFile(clientId: id, clientSecret: secret, type: type)
    }
    return nil
  }

  /// A client ID as Google writes it: digits, a dash, letters and digits, ".apps.googleusercontent.com".
  public static func validId(_ s: String) -> Bool {
    s.range(of: #"^[0-9]{4,20}-[a-z0-9]{6,64}\.apps\.googleusercontent\.com$"#, options: .regularExpression) != nil
  }

  /// A secret is one line without spaces, and not the ID or a token pasted in the wrong field.
  public static func validSecret(_ s: String) -> Bool {
    !s.isEmpty && s.count <= 200 && s.range(of: #"^[\x21-\x7e]+$"#, options: .regularExpression) != nil
      && !s.hasSuffix(".apps.googleusercontent.com") && !s.hasPrefix("ya29.") && !s.hasPrefix("1//")
  }
}

/// How the wizard ended, for whoever opened it (Settings ▸ Connections, a Data health row, first-run setup).
public enum GoogleSetupResult: Equatable, Sendable {
  /// The client is set, an account is linked and its live check passed.
  case done
  /// Closed before that (what was done is kept on the server; opening it again goes on from there).
  case skipped
}

// MARK: - Calls

public extension SectionsBackend {
  func googleSetup() async throws -> GoogleSetup {
    try GoogleSetup.parse(try await sectionsData("GET", "api/v1/connect/google/setup", query: [], body: nil))
  }

  /// Asks Google again which of the redirect addresses the client has (a few seconds).
  func googleSetupRedirects() async throws -> GoogleSetup {
    try GoogleSetup.parse(try await sectionsData("POST", "api/v1/connect/google/redirects", query: [], body: JSONBody.data([:])))
  }

  /// The live check: every account's token, each API it is linked for, a count each (a few seconds).
  func googleSetupCheck() async throws -> GoogleSetup {
    try GoogleSetup.parse(try await sectionsData("POST", "api/v1/connect/google/check", query: [], body: JSONBody.data([:])))
  }

  /// Link account: Google's answer to the server (`via: server`), or to [redirectUri] on this Mac.
  func startGoogleLogin(_ body: GoogleLinkBody) async throws -> ConnectLogin {
    try ConnectLogin.parse(try await sectionsData("POST", "api/v1/connect/google/login", query: [], body: JSONBody.data(body.json)))
  }
}

/// What "Link account" asks for.
public struct GoogleLinkBody: Equatable, Sendable {
  public var label: String
  /// nil: Google's answer goes to the server (`via: server`).
  public var redirectUri: String?
  public var parts: [GoogleSetup.Part]
  public var actions: Bool
  public var triage: Bool
  /// false: Google Drive is given up with this link; nil: not said (the server keeps a full Drive grant).
  public var drive: Bool?

  public init(label: String, redirectUri: String? = nil, parts: [GoogleSetup.Part] = GoogleSetup.Part.allCases, actions: Bool = false, triage: Bool = false,
              drive: Bool? = nil) {
    self.label = label; self.redirectUri = redirectUri; self.parts = parts; self.actions = actions; self.triage = triage; self.drive = drive
  }

  public var json: [String: Any] {
    var o: [String: Any] = ["label": label, "parts": GoogleSetup.Part.allCases.filter(parts.contains).map(\.rawValue), "actions": actions,
                            "triage": triage && parts.contains(.gmail)]
    if let redirectUri { o["redirectUri"] = redirectUri } else { o["via"] = "server" }
    if let drive { o["drive"] = drive }
    return o
  }
}

/// What a linked account lets Suslik do, one row each on the Google page, with Add and Remove. Gmail, Calendar,
/// Contacts and drafts are changed by linking the account again with the new set (Google asks exactly what is sent);
/// Google Drive has its own sign-in (`google-drive` among the connectors) and its own Remove.
public enum GoogleAccess: String, Sendable, CaseIterable, Identifiable, Hashable {
  case calendar, contacts, gmail, drafts, triage, drive
  public var id: String { rawValue }

  public enum State: Sendable, Hashable {
    case on, off
    /// Google Drive granted read-only (the older grant): full access is offered.
    case readOnly
  }

  /// The Google part it is, for the three that are one.
  public var part: GoogleSetup.Part? {
    switch self {
    case .calendar: .calendar
    case .contacts: .contacts
    case .gmail: .gmail
    case .drafts, .triage, .drive: nil
    }
  }

  /// Its state for [a]; nil when the server does not know what the account was linked for (link it again to see).
  public static func state(_ x: GoogleAccess, of a: GoogleSetup.Account) -> State? {
    switch x {
    case .drive: return a.drive == .full ? .on : a.drive == .read ? .readOnly : .off
    case .triage: return a.parts.map { $0.contains(.gmail) && a.triage ? .on : .off }
    case .drafts: return a.parts == nil ? nil : a.actions ? .on : .off
    default: return a.parts.map { $0.contains(x.part!) ? .on : .off }
    }
  }

  /// Why [x] cannot be removed from [a], or nil when it can: an account keeps one of Gmail, Calendar and Contacts.
  public enum Refusal: Sendable, Hashable { case lastPart }
  public static func refusal(removing x: GoogleAccess, from a: GoogleSetup.Account) -> Refusal? {
    guard let p = x.part, let parts = a.parts else { return nil }
    return parts == [p] ? .lastPart : nil
  }

  /// The link that adds ([on]) or removes [x] for [a]: everything else as it is. nil for Google Drive (its own sign-in
  /// and Remove), for an account whose parts are unknown, and for removing its last part.
  public static func linkBody(_ x: GoogleAccess, on: Bool, for a: GoogleSetup.Account) -> GoogleLinkBody? {
    guard x != .drive, var parts = a.parts else { return nil }
    if !on, refusal(removing: x, from: a) != nil { return nil }
    var actions = a.actions
    var triage = a.triage
    if let p = x.part {
      if on { if !parts.contains(p) { parts.append(p) } } else { parts.removeAll { $0 == p } }
    } else if x == .triage {
      guard !on || parts.contains(.gmail) else { return nil }
      triage = on
    } else {
      guard !on || parts.contains(.gmail) || parts.contains(.calendar) else { return nil }
      actions = on
    }
    let ordered = GoogleSetup.Part.allCases.filter(parts.contains)
    return GoogleLinkBody(label: a.label, parts: ordered, actions: actions && (ordered.contains(.gmail) || ordered.contains(.calendar)),
                          triage: triage && ordered.contains(.gmail))
  }
}

public extension SecretChange {
  /// The OAuth client, both halves in one change (one confirmation): the server asks Google whether they belong
  /// together before it saves them.
  static func googleClient(id: String, secret: String, type: String?, path: GoogleSetup.Path?, reason: String) -> SecretChange {
    var args: [String: any Sendable] = ["clientId": id, "clientSecret": secret]
    if let type, type == "web" || type == "desktop" { args["type"] = type }
    if let path { args["path"] = path.rawValue }
    return SecretChange("google.client", args, reason: reason)
  }
}

// MARK: - The last answer, on disk

/// The setup as the server last said it, kept on this Mac so the wizard opens at once and still shows something when
/// the server cannot be reached. It holds no secret (labels, addresses, Google's pages, the check's counts; never a
/// typed client value, never a sign-in's consent page) and belongs to one server and account (`key`).
public struct GoogleSetupCache: Sendable {
  var persist: @Sendable (Data, URL, Data.WritingOptions) throws -> Void = { try $0.write(to: $1, options: $2) }
  public let url: URL?
  public let key: String
  public init(url: URL?, key: String) { self.url = url; self.key = key }

  public func read() -> GoogleSetup? {
    guard let url, let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
          o["key"] as? String == key, let setup = o["setup"], JSONSerialization.isValidJSONObject(setup),
          let raw = try? JSONSerialization.data(withJSONObject: setup) else { return nil }
    return try? GoogleSetup.parse(raw)
  }

  /// Keeps [answer] (the server's JSON) without its sign-in.
  public func write(_ answer: Data) {
    guard let url, var setup = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any] else { return }
    setup["login"] = nil
    guard let d = try? JSONSerialization.data(withJSONObject: ["key": key, "setup": setup]) else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? persist(d, url, [.atomic, .completeFileProtection])
  }
}

/// [work], or a timeout after [seconds]: every wait of the wizard ends with something to say.
func withDeadline<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
  try await withThrowingTaskGroup(of: T.self) { g in
    g.addTask { try await work() }
    g.addTask {
      try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      throw GatewayError(status: 0, message: String(localized: "Your server did not answer in time."))
    }
    defer { g.cancelAll() }
    return try await g.next()!
  }
}

// MARK: - The wizard's state

@MainActor @Observable
public final class GoogleSetupFlow {
  /// What went wrong in a step; a sign-in's own errors are the connections model's (`errors["google"]`).
  public enum Problem: Equatable, Sendable {
    case notAClientFile
    case notConfirmed
    case refused(String)
    /// Asking Google through the server did not work (offline, too slow): try again.
    case couldNotCheck
    /// Google's answer to Link Account did not come in time.
    case linkTimedOut
    /// Remove was asked of an account's last Google part.
    case lastPart(GoogleSetup.Part)
  }

  public private(set) var setup: GoogleSetup?
  public private(set) var loadProblem: ConnectProblem?
  /// The server could not be reached: `setup` is what it said last (from this Mac's cache), and the steps that need
  /// it wait.
  public private(set) var offline = false
  public private(set) var path: GoogleSetup.Path?
  public private(set) var step: GoogleSetup.Step = .choose
  /// Every screen shown, in order.
  public private(set) var screens: [GoogleSetup.Step] = []
  public private(set) var problem: Problem?
  /// Saving the client, setting this Mac up, starting a link.
  public private(set) var working = false
  /// Asking Google (the redirect addresses, the live check): a few seconds.
  public private(set) var checking = false
  /// The link's fields.
  public var label = "personal"
  public var parts: Set<GoogleSetup.Part> = Set(GoogleSetup.Part.allCases)
  public var actions = true
  public var triage = true
  public var drive = true
  public var supportsActions: Bool { parts.contains(.gmail) || parts.contains(.calendar) }
  /// The consent page of the link under way (Open the Page Again).
  public private(set) var consent: URL?
  /// Link Another Account (or Link Again) was pressed: the form shows under the linked accounts.
  public var adding = false
  /// Link Again: the account whose link is made anew (its nickname is taken, by itself).
  public private(set) var relinking: String?
  /// The type the client file said ("web" or "desktop"), when it came from a file.
  public private(set) var fileType: String?

  public let connections: ConnectionsModel
  public let secrets: SecretsModel
  /// Opens a page in the browser (the app's NSWorkspace; the tests' list).
  @ObservationIgnored let open: @MainActor (URL) -> Void
  /// Where the wizard opens: nil = where the server says he is.
  @ObservationIgnored let start: GoogleSetup.Step?
  @ObservationIgnored let demoSetUpCode: String?
  @ObservationIgnored let cache: GoogleSetupCache?
  /// How long a call to the server may take (the live check asks Google: a few seconds), and a link may wait for
  /// Google's answer.
  @ObservationIgnored let callTimeout: Double
  @ObservationIgnored let linkTimeout: Double
  /// The client, only while this Mac is set up for the change that saves it.
  @ObservationIgnored private var pendingClient: (id: String, secret: String, type: String?)?
  @ObservationIgnored private var linking: Task<Void, Never>?
  @ObservationIgnored private var listener: LoopbackListener?
  /// Where a consent page this device listens for opens, when not in the browser (`open`): the iPhone's sign-in window
  /// over the app. Safari would send the app to the background, and its listener with it, so Google's answer to
  /// 127.0.0.1 would never be heard; the window keeps the app in front and closes once the answer came. nil on the Mac.
  @ObservationIgnored public var signInWindow: SignInWindow?
  /// The sign-in window is open for the link under way (its closing by hand ends the link).
  @ObservationIgnored private var windowOpen = false

  public init(connections: ConnectionsModel, secrets: SecretsModel, start: GoogleSetup.Step? = nil, demoSetUpCode: String? = nil,
              cache: GoogleSetupCache? = nil, callTimeout: Double = 45, linkTimeout: Double = 600, open: @escaping @MainActor (URL) -> Void) {
    self.connections = connections; self.secrets = secrets; self.start = start; self.demoSetUpCode = demoSetUpCode; self.open = open
    self.cache = cache; self.callTimeout = callTimeout; self.linkTimeout = linkTimeout
    setup = cache?.read()
  }

  public var result: GoogleSetupResult { setup?.finished == true ? .done : .skipped }

  /// The steps of the chosen path (none before the choice).
  public var steps: [GoogleSetup.Step] { path.map { setup?.steps($0) ?? GoogleSetup.defaultPaths[$0] ?? [] } ?? [] }

  /// "Step N of M": nil on the choice and this Mac's set-up.
  public var position: (n: Int, of: Int)? {
    guard let i = steps.firstIndex(of: step) else { return nil }
    return (i + 1, steps.count)
  }

  /// Reads the setup and opens where he is: the choice when nothing is set yet, else the path's next step (or the step
  /// asked for: Add Account opens on the link).
  public func load() async {
    // What the server said last opens the wizard at once; its fresh answer follows.
    if screens.isEmpty, setup != nil { place() }
    await reload()
    if screens.isEmpty { place() }
  }

  private func place() {
    guard screens.isEmpty, let s = setup else { return }
    if let p = s.path ?? (s.client.set ? .external : nil) {
      path = p
      if let start, s.steps(p).contains(start) { show(start) } else { show(s.next[p] ?? s.steps(p).first ?? .link) }
    } else {
      show(.choose)
    }
    suggestLabel()
  }

  @discardableResult
  private func reload() async -> Bool {
    await ask("GET", "api/v1/connect/google/setup") == nil
  }

  /// One call to the server's setup routes: the answer taken and kept; nil, or the problem (offline: the last answer
  /// stays on screen and says so).
  private func ask(_ method: String, _ path: String) async -> ConnectProblem? {
    let backend = connections.backend
    do {
      let d = try await withDeadline(callTimeout) { try await backend.sectionsData(method, path, query: [], body: method == "GET" ? nil : JSONBody.data([:])) }
      let s = try GoogleSetup.parse(d)
      setup = s
      cache?.write(d)
      loadProblem = nil
      offline = false
      return nil
    } catch {
      let p = ConnectProblem(error)
      if case .tryLater = p { offline = true }
      if setup == nil || p == .unavailable { loadProblem = p }
      return p
    }
  }

  private func show(_ s: GoogleSetup.Step) {
    problem = nil
    step = s
    screens.append(s)
  }

  // MARK: moving

  public func choose(_ p: GoogleSetup.Path) {
    guard step == .choose else { return }
    path = p
    show(steps.first ?? .link)
  }

  /// Whether Next can go on from this step: what can be checked is checked (the client saved with its redirect
  /// address, an account linked); the rest only he can see, and the live check at the end shows it.
  public var canGoOn: Bool {
    guard let s = setup else { return false }
    switch step {
    case .personal, .client: return s.done[step] == true
    case .link: return !s.accounts.isEmpty && !linkRunning
    case .choose, .setUpMac: return false
    default: return true
    }
  }

  public func next() {
    guard canGoOn, let i = steps.firstIndex(of: step), i + 1 < steps.count else { return }
    show(steps[i + 1])
  }

  public var canGoBack: Bool { step == .setUpMac || (steps.firstIndex(of: step).map { $0 > 0 } ?? false) || (step != .choose && setup?.client.set == false && path != nil) }

  public func back() {
    if step == .setUpMac { pendingClient = nil; show(steps.first(where: \.givesClient) ?? .client); return }
    if let i = steps.firstIndex(of: step), i > 0 { show(steps[i - 1]); return }
    if setup?.client.set == false { path = nil; show(.choose) }
  }

  /// The page this step opens in the browser.
  public func openPage() {
    guard let u = setup?.links.page(step) else { return }
    open(u)
  }

  public func openURL(_ u: URL) { open(u) }

  /// Open the Page Again: the consent page of the link under way, where it opened the first time.
  public func openConsent() {
    guard let u = consent else { return }
    if listener != nil, signInWindow != nil { closeWindow(); openHere(u) } else { open(u) }
  }

  /// Google's page in the sign-in window when there is one (the listener on this device waits for its answer), else
  /// in the browser. He closing the window before Google answered ends the wait: nothing was linked.
  private func openHere(_ u: URL) {
    guard let w = signInWindow else { open(u); return }
    windowOpen = true
    w.open(u) { [weak self] in
      guard let self, self.windowOpen else { return }
      self.windowOpen = false
      self.listener?.stop()
    }
  }

  private func closeWindow() {
    guard windowOpen else { return }
    windowOpen = false
    signInWindow?.close()
  }

  // MARK: the client

  /// The downloaded client file, read here: the fields filled from it.
  public func read(file data: Data, into id: SecretEntry, secret: SecretEntry) {
    guard let f = GoogleClientFile.parse(data) else { problem = .notAClientFile; return }
    problem = nil
    id.value = f.clientId
    secret.value = f.clientSecret
    fileType = f.type
  }

  public static func canSave(id: String, secret: String) -> Bool {
    GoogleClientFile.validId(id.trimmingCharacters(in: .whitespacesAndNewlines)) && GoogleClientFile.validSecret(secret.trimmingCharacters(in: .whitespacesAndNewlines))
  }

  /// Saves the client through the signed change (Touch ID or the password); a Mac not set up for changes is set up
  /// first. The fields are emptied once sent.
  public func saveClient(id: SecretEntry, secret: SecretEntry) async {
    let c = (id.value.trimmingCharacters(in: .whitespacesAndNewlines), secret.value.trimmingCharacters(in: .whitespacesAndNewlines), fileType)
    guard Self.canSave(id: c.0, secret: c.1), !working else { return }
    let outcome = await save(c)
    if outcome != .cancelled { id.clear(); secret.clear() }
  }

  private func save(_ c: (id: String, secret: String, type: String?)) async -> SecretsModel.Outcome {
    problem = nil
    working = true
    defer { working = false }
    if secrets.overview == nil { await secrets.load() }
    if !secrets.enrolled, let code = demoSetUpCode { _ = await secrets.enroll(code: code, name: "Mac · demo", reason: "") }
    guard secrets.enrolled else { pendingClient = c; show(.setUpMac); return .refused }
    let outcome = await secrets.send(.googleClient(id: c.id, secret: c.secret, type: c.type, path: path,
                                                   reason: String(localized: "save your Google OAuth client")))
    switch outcome {
    case .done:
      pendingClient = nil
      await reload()
      await connections.load()
    case .cancelled:
      problem = .notConfirmed
    case .refused:
      if secrets.wantsEnrollment {
        secrets.wantsEnrollment = false
        pendingClient = c
        show(.setUpMac)
      } else {
        problem = .refused(secrets.status?.message ?? "")
      }
    }
    return outcome
  }

  /// Sets this Mac up with his authenticator's code, then saves the client he gave.
  public func setUpMac(code: String, name: String) async {
    guard step == .setUpMac, !working else { return }
    problem = nil
    working = true
    let outcome = await secrets.enroll(code: code, name: name, reason: String(localized: "set up this Mac for changes to your secrets"))
    working = false
    guard outcome == .done, secrets.enrolled else {
      problem = outcome == .cancelled ? .notConfirmed : .refused(secrets.status?.message ?? "")
      return
    }
    guard let c = pendingClient else { return }
    show(steps.first(where: \.givesClient) ?? .client)
    _ = await save(c)
  }

  /// Check Again: asks Google whether the client has the redirect address now.
  public func checkRedirects() async {
    guard !checking else { return }
    checking = true
    defer { checking = false }
    problem = nil
    if await ask("POST", "api/v1/connect/google/redirects") != nil { problem = .couldNotCheck }
  }

  // MARK: linking

  public var linkRunning: Bool { connections.login("google").map { !$0.finished && $0.state != .cancelled } ?? false }

  /// The nickname is free and well formed.
  public var labelOK: Bool {
    let l = SecretsLabel.normalize(label)
    return SecretsLabel.valid(l) && (l == relinking || !(setup?.accounts.contains { $0.label == l } ?? false))
  }

  public var canLink: Bool { labelOK && !parts.isEmpty && !linkRunning && !working }

  /// "personal" first, then "work", then "account2"…: a nickname not taken yet.
  private func suggestLabel() {
    let taken = Set(setup?.accounts.map(\.label) ?? [])
    guard taken.contains(SecretsLabel.normalize(label)) else { return }
    label = (["personal", "work"] + (2...20).map { "account\($0)" }).first { !taken.contains($0) } ?? ""
  }

  /// Link Account: the consent page in the browser; Google's answer goes to the server (or to a listener on this Mac
  /// when the server has no public address), and the sign-in is followed until it is over.
  public func link() {
    guard step == .link, canLink, let s = setup else { return }
    let body = GoogleLinkBody(label: SecretsLabel.normalize(label), parts: GoogleSetup.Part.allCases.filter(parts.contains), actions: actions && supportsActions,
                              triage: triage && parts.contains(.gmail), drive: relinking == nil ? drive : nil)
    startLink(body, s)
  }

  private func startLink(_ body: GoogleLinkBody, _ s: GoogleSetup) {
    linking?.cancel()
    working = true
    let backend = connections.backend
    linking = Task { [weak self] in
      guard let self else { return }
      defer { working = false }
      if s.via == .server {
        guard await connections.start("google", with: { try await backend.startGoogleLogin(body) }) != nil,
              let l = await connections.page("google"), let url = l.url, !l.finished else { return }
        consent = url
        working = false
        open(url)
        await until()
      } else {
        await linkHere(body)
      }
    }
  }

  /// Google's answer to a listener on this Mac (the server has no public address Google can send it to).
  private func linkHere(_ body: GoogleLinkBody) async {
    let expected = Expected()
    let listener = LoopbackListener(expectedState: { expected.value }, page: { r in
      switch r {
      case .code: LoopbackRedirect.page(title: String(localized: "You can go back to Suslik"), body: String(localized: "Suslik is linking your Google account. You can close this tab."))
      case .denied: LoopbackRedirect.page(title: String(localized: "Google did not allow it"), body: String(localized: "Nothing was linked. You can close this tab and try again in Suslik."))
      default: LoopbackRedirect.page(title: String(localized: "This sign-in is out of date"), body: String(localized: "Start it again in Suslik."))
      }
    })
    self.listener = listener
    defer { listener.stop(); self.listener = nil; closeWindow() }
    do {
      let port = try await listener.start()
      var b = body
      b.redirectUri = LoopbackListener.redirectURI(port: port)
      let backend = connections.backend
      guard await connections.start("google", with: { try await backend.startGoogleLogin(b) }) != nil,
            let l = await connections.page("google"), let url = l.url, !l.finished else { return }
      expected.value = LoopbackRedirect.state(of: url)
      consent = url
      working = false
      openHere(url)
      let r = await listener.redirect()
      closeWindow()
      guard !Task.isCancelled else { return }
      switch r {
      case .code(let code, let state): await connections.answer("google") { try await backend.sendGoogleCode(state: state, code: code) }
      case .denied(let why):
        // access_denied: he said no on Google's page; cancelled: he closed the sign-in window first.
        connections.errors["google"] = why == "access_denied" || why == "cancelled" ? String(localized: "Google sign-in was cancelled. Nothing was linked.")
                                                              : String(localized: "Google did not link the account (\(why)).")
        await connections.cancel("google")
      case .stateMismatch:
        connections.errors["google"] = String(localized: "That answer came from another sign-in. Start again.")
        await connections.cancel("google")
      case .ignore: break
      }
      await until()
    } catch {
      connections.errors["google"] = String(localized: "Suslik could not wait for Google's answer on this Mac.")
    }
  }

  /// Follows the sign-in to its end (or gives up after `linkTimeout`, as the server's state does after 10 minutes),
  /// then reads the setup again (the new account, what Google granted).
  private func until() async {
    let started = Date()
    while !Task.isCancelled {
      if let l = connections.login("google"), l.finished { break }
      if Date().timeIntervalSince(started) > linkTimeout {
        problem = .linkTimedOut
        await connections.cancel("google")
        break
      }
      try? await Task.sleep(nanoseconds: 300_000_000)
    }
    guard !Task.isCancelled else { return }
    consent = nil
    if connections.login("google")?.state == .done { adding = false; relinking = nil }
    await reload()
    suggestLabel()
  }

  /// Link Another Account: the form again.
  public func linkAnother() {
    connections.clearLogin("google")
    consent = nil
    relinking = nil
    parts = Set(GoogleSetup.Part.allCases)
    actions = true
    triage = true
    drive = true
    adding = true
    suggestLabel()
  }

  /// Link Again, from the check: the link of [label] made anew (a token Google ended, a part it was not linked for).
  public func relink(_ label: String) {
    connections.clearLogin("google")
    consent = nil
    relinking = label
    self.label = label
    let current = setup?.accounts.first { $0.label == label }
    parts = Set(current?.parts ?? GoogleSetup.Part.allCases)
    actions = current?.actions ?? false
    triage = current?.triage ?? false
    adding = true
    if path == nil { path = .external }
    show(.link)
  }

  // MARK: an account's accesses

  /// Google Drive's connector (its own sign-in and Remove).
  public static let driveConnector = "google-drive"

  /// Drive's sign-in or Remove under way, or its refusal (`connections.errors[driveKey]`).
  public var driveKey: String { ConnectionsModel.moreKey(Self.driveConnector) }
  public var driveWorking: Bool { connections.working.contains(driveKey) }

  /// Whether an access can be changed now (no link or Drive change under way, the server reachable).
  public var canChangeAccess: Bool { step == .link && !linkRunning && !working && !driveWorking && !offline }

  /// Add or Remove [x] for the account [label] (Remove after his yes): Gmail, Calendar, Contacts and drafts link the
  /// account again with the new set; Google Drive opens its own sign-in, or is removed on the server.
  public func change(_ x: GoogleAccess, on: Bool, account label: String) async {
    guard canChangeAccess, let s = setup, let a = s.accounts.first(where: { $0.label == label }) else { return }
    problem = nil
    connections.errors[driveKey] = nil
    if !on, let p = x.part, GoogleAccess.refusal(removing: x, from: a) != nil { problem = .lastPart(p); return }
    if x == .drive {
      if on {
        guard await connections.signInPage(Self.driveConnector, account: label, open: open) != nil else { return }
      } else {
        await connections.disconnectMore(Self.driveConnector, account: label)
      }
      await reload()
      return
    }
    guard let body = GoogleAccess.linkBody(x, on: on, for: a) else { return }
    connections.clearLogin("google")
    consent = nil
    relinking = label
    self.label = label
    parts = Set(body.parts); actions = body.actions; triage = body.triage
    adding = false
    startLink(body, s)
  }

  /// Back from the browser (the app came to the front): what changed meanwhile.
  public func refresh() async {
    await reload()
    if step == .link, let l = connections.login("google"), !l.finished { connections.follow("google") }
  }

  // MARK: the check

  /// The live check: on entering the step, and Check Again.
  public func runCheck() async {
    guard !checking else { return }
    checking = true
    defer { checking = false }
    problem = nil
    if await ask("POST", "api/v1/connect/google/check") != nil { problem = .couldNotCheck }
  }

  // MARK: closing

  /// The sheet closed: a link under way is cancelled on the server; what was done stays.
  public func close() {
    let running = linkRunning
    linking?.cancel(); linking = nil
    listener?.stop(); listener = nil
    pendingClient = nil
    connections.unfollow("google")
    if running { Task { await connections.cancel("google") } }
  }
}

/// The consent page's state, known only once the server answered (after the listener started).
private final class Expected: @unchecked Sendable {
  private let lock = NSLock()
  private var v: String?
  var value: String? {
    get { lock.withLock { v } }
    set { lock.withLock { v = newValue } }
  }
}
