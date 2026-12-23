import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The demo's Settings ▸ Connections: the gateway's `/api/v1/connect` routes in memory, with the states a server set up
/// from the setup page goes through: Gmail and Calendar connected with one account, WhatsApp still needing its key,
/// the Telegram account ready to sign in, the bot ready for its token, meeting notes off and Tailscale switching on.
/// Telegram's and WhatsApp's history imports are off until he signs in; then the first import starts at once
/// (`importing`), as the server's does. A QR code is "scanned" by itself a few looks after it shows (the demo has no
/// phone). Checks what it is sent as the server does (label, address, numbers, token) and never keeps a value.
public struct DemoConnections: Sendable {
  struct Item: Sendable {
    var id: String, title: String, blurb: String, kind: String
    var state: String, detail: String
    /// The keys it needs (missing ones are read from the demo's Secrets).
    var keys: [String]
    var module: String?
    var on: Bool
    var accounts: [[String: String]] = []
    /// telegram, whatsapp: the history import (`history` in the contract) once it is not derived from the state.
    var history: (state: String, message: String, at: TimeInterval)?
  }

  struct Login: Sendable {
    var state: String
    var message: String
    var at: TimeInterval
    var url: String?
    var withQR = false
    /// The demo's account has a cloud password: the QR code, once scanned, asks for it.
    var twoStep = false
    var expires: TimeInterval?
    var hint: String?
    /// Polls left before it moves on by itself (waiting → done, starting → qr, qr → scanned); 99: it stays.
    var polls = 2
    /// google: the consent page's state; whatsapp: the email; bot: the bot's name; google: the label.
    var note = ""
    /// whatsapp: another phone's sign-in, by its number.
    var number: String?
  }

  /// One of his WhatsApp phones (`phones`): the first is the main one. Numbers from the range kept for drama, never a
  /// real one's.
  struct Phone: Sendable {
    var number: String
    var email: String
    var ownEmail = false
    var signedIn = false
    var business = false
  }

  /// The main phone; a second with its own Google account, signed in, a Business number with its own backup key; a third
  /// backing up to the main phone's account, not signed in, its key not set.
  var phones: [Phone] = [
    Phone(number: "447700900123", email: "alex@example.com"),
    Phone(number: "447700900456", email: "alex.shop@example.com", ownEmail: true, signedIn: true, business: true),
    Phone(number: "447700900789", email: "alex@example.com"),
  ]

  var items: [Item]
  var logins: [String: Login] = [:]
  /// More connectors and his own MCP servers (`more`): the contract's demo data.
  var more = DemoMore()
  /// The one extension standard's `extensions[]` and `/ext/:id` routes (DemoExtensions).
  var ext = DemoExtensions()
  // The simulator and tests use the same detail, ticket exchange and status requests as a paired device.
  var demoAI = ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("connections-ext-ai") }
  var aiSelected = "claude"
  var aiSwitching = ProcessInfo.processInfo.arguments.contains("connections-ext-ai-switch")
  var aiCircle = AIAccount.Circle()
  private var aiRow: [String: Any] {
    ["id": AIAccount.controlID, "title": "AI account", "state": "connected", "on": true, "source": "builtin",
     "blurb": "Choose Codex or Claude for chats, agents and memory.",
     "link": ["title": "Choose AI account", "url": "https://example.test/api/v1/connect/ai#" + String(repeating: "a", count: 43)]]
  }
  /// The guided Google setup's own state (DemoGoogleSetup).
  var google = DemoGoogleSetup()
  /// Settings ▸ Backups (DemoBackups.swift): the summary and Back up now.
  var backups = DemoBackups()
  /// The copies of the backup (DemoBackupCopies.swift): in the summary, their routes, and their add-on rows in `more`.
  var copies = DemoCopies()
  /// The switch running now and when it is over.
  var busy: (id: String, message: String, at: TimeInterval, until: TimeInterval)?

  init(now: TimeInterval = Date().timeIntervalSince1970) {
    items = [
      Item(id: "google", title: "Gmail and Calendar", blurb: "Your assistant reads your mail and calendar, and drafts replies for you to send.",
           kind: "signin", state: "connected", detail: "Connected: alex@example.com",
           keys: ["GOOGLE_OAUTH_CLIENT_ID", "GOOGLE_OAUTH_CLIENT_SECRET"], module: "gmail", on: true,
           accounts: [["label": "personal", "email": "alex@example.com"]]),
      Item(id: "whatsapp", title: "WhatsApp", blurb: Self.whatsAppBlurb,
           kind: "signin", state: "needs_keys", detail: "Needs your backup's 64-character key",
           keys: ["WHATSAPP_DECRYPTION_KEY"], module: "whatsapp", on: false),
      Item(id: "telegram", title: "Telegram account", blurb: Self.telegramBlurb,
           kind: "signin", state: "ready", detail: "On; not signed in yet",
           keys: [], module: "telegram", on: true),
      Item(id: "bot", title: "Telegram bot", blurb: "Talk to your assistant in Telegram, from any device.",
           kind: "token", state: "ready", detail: "Paste the token @BotFather gave you", keys: [], module: nil, on: false),
      Item(id: "meetings", title: "Meeting notes", blurb: "Transcribes and summarises the meetings you record on your devices.",
           kind: "toggle", state: "off", detail: "Off", keys: ["ELEVENLABS_API_KEY", "ANTHROPIC_API_KEY"], module: "meetings", on: false),
      Item(id: "tailnet", title: "Tailscale", blurb: "Reach your server privately from your own devices, without the public address.",
           kind: "toggle", state: "switching", detail: "Switching Tailscale on…", keys: [], module: "tailscale", on: true),
    ]
    busy = ("tailnet", "Switching on Tailscale…", now, now + 45)
    // The catalogue's extensions start where the old demo's connectors stand.
    ext.seed(from: more.connectors)
  }

  /// The owner's opt-in sentences, as the server sends them (docs/API.md "Connections").
  public static let telegramBlurb = "Import your Telegram chats into Suslik's memory. Suslik signs in as one more device on your account; you can remove it anytime in Telegram ▸ Settings ▸ Devices."
  public static let whatsAppBlurb = "Import your WhatsApp chats from your Google Drive backup into Suslik's memory. Needs your backup's 64-character key and a Google sign-in; nothing is sent to WhatsApp."
  /// The server's words for each step (scripts/connector.py).
  static let qrMessage = "Open the link in Telegram and confirm the new device, or scan the code from another device: Telegram ▸ Settings ▸ Devices ▸ Link Desktop Device"
  static let passwordMessage = "Your Telegram account has a cloud password. Enter it here to finish signing in."
  static let wrongPassword = "That cloud password is not right; start again"
  /// The history lines as the server writes them: short enough for a row (jagajaga/suslik #26).
  static let importing = "Importing"
  static let imported = "Imported; new messages daily"
  static let notImported = "Not imported"
  /// The demo's login link: low in entropy, so no secret scan reads it as a token.
  public static let link = "tg://login?token=demo-demo-demo-demo-demo"

  /// The demo's stand-in for a Telegram login code: a real QR code of a `tg://login` link, its quiet zone cut off as
  /// the server sends it.
  static let qrRows: [String] = qrRows(for: link)

  /// A real QR code of [text], row by row, its quiet zone cut off as the server sends it.
  static func qrRows(for text: String) -> [String] {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(text.utf8)
    f.correctionLevel = "M"
    guard let out = f.outputImage, let cg = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(out, from: out.extent) else { return [] }
    let w = cg.width, h = cg.height
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let data = ctx.data else { return [] }
    let px = data.bindMemory(to: UInt8.self, capacity: w * h)
    // Row 0 of the bitmap is the image's top.
    let dark = (0..<h).map { y in (0..<w).map { x in px[y * w + x] < 128 } }
    let rows = dark.indices.filter { dark[$0].contains(true) }, cols = (0..<w).filter { x in dark.contains { $0[x] } }
    guard let r0 = rows.first, let r1 = rows.last, let c0 = cols.first, let c1 = cols.last else { return [] }
    return (r0...r1).map { y in String((c0...c1).map { dark[y][$0] ? "1" : "0" }) }
  }

  // MARK: The routes

  mutating func handle(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data?, missing: (String) -> Bool, now: Date) throws -> Data {
    let t = now.timeIntervalSince1970
    settle(t)
    more.settle(t)
    copies.settle(t)
    more.sync(copies)
    let rest = Array(path.split(separator: "/").map(String.init).dropFirst(3))   // api v1 connect …
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    if demoAI, rest == ["ext", AIAccount.controlID] { return json(aiRow) }
    if demoAI, rest == ["ai"], method == "POST" {
      let token = String(repeating: "b", count: 43)
      if b["action"] as? String == "open", b["ticket"] as? String == String(repeating: "a", count: 43) {
        return json(["ticket": token])
      }
      guard b["ticket"] as? String == token else { return json(["error": "expired"]) }
      if ProcessInfo.processInfo.arguments.contains("connections-ext-ai-code") {
        return json(["busy": "connect", "code": "DEMO-1234"])
      }
      if let mode = b["mode"] as? String { aiSelected = mode }
      if let rule = b["circle"] as? [String: Any] { aiCircle = try JSONDecoder().decode(AIAccount.Circle.self, from: json(rule)) }
      var snapshot: [String: Any] = ["selected": aiSelected, "chat": aiSelected, "ready": AIAccount.allCases.map(\.rawValue),
                                     "circle": try JSONSerialization.jsonObject(with: JSONEncoder().encode(aiCircle))]
      if aiSwitching {
        snapshot["busy"] = "use"
        snapshot["target"] = "codex"
      }
      return json(snapshot)
    }
    if let d = try googleDriveRoute(method, rest, query: query) { return json(d) }
    // An extension of the standard answers under …/ext/<id>; a connector's server switches (Gmail and Calendar for the
    // assistant) keep their PUT …/ext/<id> in `more`.
    if rest.first == "ext", ext.on, rest.count > 1, ext.knows(rest[1]) {
      return json(try ext.handle(method, Array(rest.dropFirst()), body: b, missing: missing, now: t))
    }
    ext.settle(t, missing: missing)   // the list's extensions (…/ext/ settles in its handle)
    if rest.first == "more" || rest.first == "custom" || rest.first == "proposals" || rest.first == "ext" {
      return json(try more.handle(method, rest, query: query, body: b, missing: missing, now: t))
    }
    if rest.count == 2, rest[0] == "google", let d = try googleSetupRoute(method, rest[1], missing, t) { return d }
    if method == "POST", rest == ["backup", "now"] { return json(try backups.backUpNow(t)) }
    if rest.count > 2, rest[0] == "backup", rest[1] == "copies" {
      let r = try copies.handle(method, Array(rest.dropFirst(2)), body: b, now: t)
      more.sync(copies)
      return json(r)
    }
    if method == "POST", rest.count == 2, rest[1] == "restart" { return json(try more.restart(rest[0])) }
    switch (method, rest.count, rest.first) {
    case ("GET", 0, _): return json(list(missing, t))
    case ("PUT", 2, _) where rest[1] == "module":
      return json(try module(rest[0], on: b["on"] as? Bool, missing, t))
    case ("POST", 2, _) where rest[1] == "login":
      return json(try start(rest[0], b, missing, t))
    case ("GET", 2, _) where rest[1] == "login":
      guard index(rest[0]) != nil else { throw err(404, "unknown", "No such connection") }
      guard var l = logins[rest[0]] else { throw err(404, "no_login", "No sign-in ran") }
      advance(rest[0], &l, t)
      logins[rest[0]] = l
      return json(login(rest[0], l))
    case ("DELETE", 2, _) where rest[1] == "login":
      guard var l = logins[rest[0]] else { throw err(404, "no_login", "No sign-in ran") }
      if !["done", "failed", "cancelled"].contains(l.state) { l.state = "cancelled"; l.message = "Cancelled."; l.at = t; l.url = nil; l.withQR = false }
      logins[rest[0]] = l
      return json(login(rest[0], l))
    case ("POST", 2, "google") where rest[1] == "code":
      guard var l = logins["google"], l.state == "open_url" else { throw err(409, "wrong_state", "This sign-in is not waiting for a code") }
      guard let state = b["state"] as? String, state == l.note.split(separator: "|").first.map(String.init),
            let code = b["code"] as? String, !code.isEmpty else { throw err(409, "wrong_state", "This sign-in was started elsewhere or is too old: start it again") }
      l.state = "waiting"; l.message = "Linking your Google account…"; l.at = t; l.url = nil; l.polls = 2
      logins["google"] = l
      return json(login("google", l))
    case ("POST", 2, "whatsapp") where rest[1] == "phone":
      return json(try phone(b, missing))
    case ("POST", 2, "whatsapp") where rest[1] == "token":
      guard var l = logins["whatsapp"], l.state == "open_url" else { throw err(409, "wrong_state", "This sign-in is not waiting for a token") }
      guard (b["token"] as? String)?.isEmpty == false else { throw err(400, "bad_request", "No token") }
      l.state = "waiting"; l.message = "Reading your WhatsApp backup's list…"; l.at = t; l.url = nil; l.polls = 2
      logins["whatsapp"] = l
      return json(login("whatsapp", l))
    case ("POST", 2, "telegram") where rest[1] == "password":
      guard var l = logins["telegram"], l.state == "password" else { throw err(409, "wrong_state", "This sign-in is not asking for a password") }
      guard let password = b["password"] as? String, !password.isEmpty else { throw err(400, "bad_request", "No password") }
      // As Telegram: a wrong password ends the sign-in ("wrong" is the demo's wrong one).
      if password == "wrong" {
        l = Login(state: "failed", message: Self.wrongPassword, at: t)
      } else {
        l.state = "waiting"; l.message = "Checking the password…"; l.at = t; l.hint = nil; l.polls = 2
      }
      logins["telegram"] = l
      return json(login("telegram", l))
    default: throw err(404, "unknown", "Not found")
    }
  }

  /// For the captures: [id]'s sign-in in [state] (telegram "qr", "password" or "failed", bot "waiting", google
  /// "open_url", whatsapp "open_url"); it stays there.
  mutating func show(_ id: String, _ state: String, now: TimeInterval) {
    switch (id, state) {
    case ("telegram", "password"):
      logins[id] = Login(state: "password", message: Self.passwordMessage, at: now, hint: "my usual one", polls: 99)
    case ("telegram", "failed"):
      logins[id] = Login(state: "failed", message: Self.wrongPassword, at: now)
    case ("telegram", "qr"):
      logins[id] = Login(state: "qr", message: Self.qrMessage, at: now, withQR: true, expires: now + 30, polls: 99)
    case ("whatsapp", "open_url"):
      logins[id] = Login(state: "open_url", message: "Sign in to alex@example.com in the window that opens.", at: now,
                         url: WhatsAppSignIn.setupURL.absoluteString, polls: 99, note: "alex@example.com")
    case ("bot", "waiting"):
      logins[id] = Login(state: "waiting", message: "Send @suslik_alex_bot any message in Telegram: the first one makes you its owner.", at: now,
                         url: "https://t.me/suslik_alex_bot", polls: 99, note: "suslik_alex_bot")
    case ("google", "open_url"):
      logins[id] = Login(state: "open_url", message: "Sign in to Google in your browser, then come back here.", at: now,
                         url: "https://accounts.google.com/o/oauth2/v2/auth?state=demo", polls: 99, note: "demo|work")
    default:
      logins[id] = nil
    }
  }

  /// For the captures: [id]'s history import in [state] (off, connecting, importing, done, failed), with the server's
  /// words; a source with its history on is signed in.
  mutating func showHistory(_ id: String, _ state: String, now: TimeInterval) {
    guard let i = index(id) else { return }
    let message = switch state {
    case "connecting": "Connecting"
    case "importing": Self.importing
    case "done": Self.imported
    case "failed": "Stopped; tries again daily"
    case "off": Self.notImported
    default: ""
    }
    items[i].history = state == "off" ? nil : (state, message, now - 3600)
    if state == "off" {
      if id == "whatsapp" { items[i].state = "needs_keys"; items[i].on = false } else { items[i].state = "ready" }
      items[i].accounts = []
      items[i].detail = id == "whatsapp" ? "Needs your backup's 64-character key" : "On; not signed in yet"
      logins[id] = nil
    } else if state != "connecting" {
      items[i].state = "connected"; items[i].on = true
      items[i].accounts = id == "telegram" ? [["label": "@alex", "email": ""]] : [["label": "", "email": "alex@example.com"]]
      items[i].detail = id == "telegram" ? "Connected: @alex" : "Connected: alex@example.com"
    }
  }

  // MARK: WhatsApp phones

  /// A phone's backup key: the first phone's is the shared one, another's is by its number.
  static func phoneKey(_ p: Phone, first: Bool) -> String { first ? "WHATSAPP_DECRYPTION_KEY" : "WHATSAPP_DECRYPTION_KEY_" + p.number }

  func phonesList(_ missing: (String) -> Bool) -> [[String: Any]] {
    let shared = !missing("WHATSAPP_DECRYPTION_KEY")
    return phones.enumerated().map { i, p in
      let key = Self.phoneKey(p, first: i == 0), own = i > 0 && !missing(key)
      let email = i == 0 || p.ownEmail ? p.email : phones[0].email
      return ["number": p.number, "last4": String(p.number.suffix(4)), "first": i == 0, "email": email, "ownEmail": i > 0 && p.ownEmail,
              "signedIn": p.signedIn, "business": p.business, "key": key, "keySet": own || shared, "ownKey": own]
    }
  }

  /// `POST …/whatsapp/phone { number, email?, business? }`, checked as the server checks it.
  mutating func phone(_ b: [String: Any], _ missing: (String) -> Bool) throws -> [String: Any] {
    guard let n = (b["number"] as? String).map({ $0.hasPrefix("+") ? String($0.dropFirst()) : $0 }),
          ConnectFormat.matches(n, WhatsAppPhone.numberPattern) else { throw err(400, "bad_request", "number is the phone's digits") }
    guard let i = phones.firstIndex(where: { $0.number == n }) else { throw err(404, "unknown", "No such WhatsApp number") }
    if let e = b["email"] {
      guard let email = e as? String, email.isEmpty || ConnectFormat.validEmail(email) else { throw err(400, "bad_request", "That is not an email address") }
      guard i > 0 || !email.isEmpty else { throw err(400, "bad_request", "The main phone's account is the WhatsApp sign-in's") }
      if email.isEmpty { phones[i].ownEmail = false; phones[i].email = phones[0].email } else {
        if email != phones[i].email { phones[i].signedIn = false }
        phones[i].email = email; phones[i].ownEmail = i > 0
      }
    }
    if let v = b["business"] {
      guard let business = v as? Bool else { throw err(400, "bad_request", "business is true or false") }
      phones[i].business = business
    }
    return ["phones": phonesList(missing)]
  }

  // MARK: The list

  /// The keys the modules switched on need: what a set-up server marks required (with a Claude subscription, nothing
  /// else is).
  var moduleKeys: Set<String> { Set(items.filter { $0.module != nil && $0.on }.flatMap(\.keys)) }

  func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

  func needs(_ item: Item, _ missing: (String) -> Bool) -> [String] { item.keys.filter(missing) }

  func list(_ missing: (String) -> Bool, _ t: TimeInterval) -> [String: Any] {
    var out: [String: Any] = [
      "connections": items.map { connection($0, missing, t) },
      "busy": busy.map { ["id": $0.id, "message": $0.message, "at": $0.at] as [String: Any] } as Any? ?? NSNull(),
    ]
    if more.on { out["more"] = more.list(missing) }
    if ext.on {
      out.merge(ext.overview(missing)) { _, b in b }
      if demoAI { out["extensions"] = [aiRow] + (out["extensions"] as? [[String: Any]] ?? []) }
      var b = backups.summary(t)
      // The copies' section: a server with the page's fields only (an older one sends none).
      if backups.state != .oldServer { b.merge(copies.summary(t)) { _, c in c } }
      out["backup"] = b
    }
    return out
  }

  func connection(_ i: Item, _ missing: (String) -> Bool, _ t: TimeInterval) -> [String: Any] {
    // Signed in: what it needed was there (a capture's state set by hand says so too).
    let needs = i.state == "connected" ? [] : needs(i, missing)
    var state = i.state, detail = i.detail
    let labels = needs.map { KeyNames.catalog[$0] ?? "key" }
    if !needs.isEmpty && state != "connected" { state = "needs_keys"; detail = "Needs the " + labels.joined(separator: " and the ") }
    else if state == "needs_keys" { state = i.module == nil || i.on ? "ready" : "off"; detail = state == "off" ? "Off" : "Ready to connect" }
    var out: [String: Any] = [
      "id": i.id, "title": i.title, "blurb": i.blurb, "kind": i.kind, "state": state, "detail": detail, "needs": needs,
      "needsKeys": zip(needs, labels).map { ["key": $0, "label": $1] },
      "module": i.module.map { ["name": $0, "on": i.on] as [String: Any] } as Any? ?? NSNull(),
      "accounts": i.accounts,
      "login": logins[i.id].map { login(i.id, $0) } as Any? ?? NSNull(),
      "history": history(i, state) as Any? ?? NSNull(),
    ]
    if i.id == "whatsapp" { out["phones"] = phonesList(missing) }
    return out
  }

  /// As the server derives it: the import's own state once one ran, else done when connected, connecting while a
  /// sign-in runs, off until then.
  func history(_ i: Item, _ state: String) -> [String: Any]? {
    guard i.id == "telegram" || i.id == "whatsapp" else { return nil }
    if let h = i.history { return ["state": h.state, "message": h.message, "at": h.at] }
    if state == "connected" { return ["state": "done", "message": Self.imported, "at": 0] }
    if let l = logins[i.id], !["done", "failed", "cancelled"].contains(l.state) { return ["state": "connecting", "message": "Connecting", "at": 0] }
    return ["state": "off", "message": Self.notImported, "at": 0]
  }

  func login(_ id: String, _ l: Login) -> [String: Any] {
    var out: [String: Any] = ["id": id, "state": l.state, "message": l.message, "at": l.at]
    if let u = l.url { out["url"] = u }
    if l.withQR {
      out["qr"] = ["size": Self.qrRows.count, "rows": Self.qrRows]; out["expires"] = l.expires ?? l.at + 30
      if id == "telegram" { out["link"] = Self.link }
    }
    if let h = l.hint { out["hint"] = h }
    return out
  }

  /// A switch's time is up: its module is on or off.
  mutating func settle(_ t: TimeInterval) {
    guard let b = busy, t >= b.until, let i = index(b.id) else { return }
    busy = nil
    let on = items[i].on
    items[i].state = on ? (items[i].kind == "toggle" && items[i].id != "tailnet" ? "connected" : "ready") : "off"
    items[i].detail = switch (items[i].id, on) {
    case ("tailnet", true): "On: sign in to add this server to your tailnet"
    case ("meetings", true): "On: meetings you record are summarised"
    case (_, true): "Ready to connect"
    default: "Off"
    }
  }

  mutating func module(_ id: String, on: Bool?, _ missing: (String) -> Bool, _ t: TimeInterval) throws -> [String: Any] {
    guard let i = index(id) else { throw err(404, "unknown", "No such connection") }
    guard let on, items[i].module != nil else { throw err(400, "bad_request", "This connection has no switch") }
    if items[i].on == on && items[i].state != "switching" { return connection(items[i], missing, t) }
    let needs = needs(items[i], missing)
    if on && !needs.isEmpty { throw err(400, "needs_keys", "Set the \(needs.map { KeyNames.catalog[$0] ?? "key" }.joined(separator: " and the ")) first (Settings ▸ Secrets)", ["needs": needs]) }
    if let b = busy, b.id != id { throw err(409, "busy", "\(b.message) Try again when it is done.") }
    items[i].on = on
    items[i].state = "switching"
    items[i].detail = on ? "Switching \(items[i].title.lowercased()) on…" : "Switching \(items[i].title.lowercased()) off…"
    busy = (id, on ? "Switching on \(items[i].title.lowercased())…" : "Switching off \(items[i].title.lowercased())…", t, t + 4)
    return connection(items[i], missing, t)
  }

  mutating func start(_ id: String, _ b: [String: Any], _ missing: (String) -> Bool, _ t: TimeInterval) throws -> [String: Any] {
    guard let i = index(id) else { throw err(404, "unknown", "No such connection") }
    // Another WhatsApp phone: its own key, or the shared one.
    if id == "whatsapp", let n = b["number"] as? String {
      guard let p = phones.firstIndex(where: { $0.number == n }), p > 0 else { throw err(400, "bad_request", "Not one of the other WhatsApp numbers") }
      let key = Self.phoneKey(phones[p], first: false)
      if missing(key) && missing("WHATSAPP_DECRYPTION_KEY") {
        throw err(400, "needs_keys", "Set the WhatsApp backup key (+\(phones[p].number.suffix(4))) first (Settings ▸ Secrets)", ["needs": [key]])
      }
      if let e = b["email"] as? String, ConnectFormat.validEmail(e) { phones[p].email = e; phones[p].ownEmail = true }
      let email = phones[p].ownEmail ? phones[p].email : phones[0].email
      let l = Login(state: "open_url", message: "Sign in to \(email) in the window that opens.", at: t, url: WhatsAppSignIn.setupURL.absoluteString,
                    note: email, number: n)
      logins[id] = l
      return login(id, l)
    }
    let needs = needs(items[i], missing)
    if !needs.isEmpty { throw err(400, "needs_keys", "Set the \(needs.map { KeyNames.catalog[$0] ?? "key" }.joined(separator: " and the ")) first (Settings ▸ Secrets)", ["needs": needs]) }
    var l: Login
    switch id {
    case "google":
      let label = b["label"] as? String ?? ""
      let server = b["via"] as? String == "server"
      let redirect = server ? DemoGoogleSetup.callback : b["redirectUri"] as? String ?? ""
      guard SecretsLabel.valid(label) else { throw err(400, "bad_request", "A nickname is lowercase letters, digits and _, up to 16") }
      guard server || redirect.range(of: #"^http://(127\.0\.0\.1|\[::1\]):\d{1,5}/$"#, options: .regularExpression) != nil else {
        throw err(400, "bad_request", "The redirect address must be this computer's loopback address")
      }
      var drive = google.notes[label]?.drive
      if let requested = b["drive"] as? Bool { drive = requested ? "full" : nil }
      if let parts = b["parts"] as? [String] {
        guard !parts.isEmpty, parts.allSatisfy({ ["gmail", "calendar", "contacts"].contains($0) }) else {
          throw err(400, "bad_request", "parts are gmail, calendar and contacts")
        }
        google.notes[label] = .init(parts: parts, actions: b["actions"] as? Bool ?? false, triage: b["triage"] as? Bool ?? false, linkedAt: 0,
                                    drive: drive)
      } else {
        google.notes[label] = .init(parts: ["gmail", "calendar", "contacts"], actions: false, triage: false, linkedAt: 0,
                                    drive: drive)
      }
      let state = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255)) }.joined()
      var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
      c.queryItems = [.init(name: "client_id", value: "demo.apps.googleusercontent.com"), .init(name: "redirect_uri", value: redirect),
                      .init(name: "response_type", value: "code"), .init(name: "scope", value: "openid email https://www.googleapis.com/auth/gmail.modify https://www.googleapis.com/auth/calendar"),
                      .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"), .init(name: "state", value: state),
                      .init(name: "code_challenge", value: "demo"), .init(name: "code_challenge_method", value: "S256")]
      // Google's answer to the server: the demo plays it a few looks later (as if he approved in the browser).
      l = Login(state: "open_url", message: "Approve in your browser, then come back", at: t, url: c.url?.absoluteString, polls: server ? 3 : 2,
                note: state + "|" + label + (server ? "|server" : ""))
    case "whatsapp":
      let email = b["email"] as? String ?? "", numbers = b["numbers"] as? String ?? ""
      guard ConnectFormat.validEmail(email) else { throw err(400, "bad_request", "That is not an email address") }
      guard ConnectFormat.matches(numbers, ConnectFormat.numbersPattern) else { throw err(400, "bad_request", "Numbers are digits with the country code") }
      l = Login(state: "open_url", message: "Sign in to \(email) in the window that opens.", at: t, url: WhatsAppSignIn.setupURL.absoluteString, note: email)
    case "telegram":
      // The QR code and its link only: the server takes no phone number.
      guard b.isEmpty else { throw err(400, "bad_request", "The Telegram sign-in takes no fields") }
      l = Login(state: "starting", message: "Asking Telegram for a code…", at: t, twoStep: twoStep, polls: 1)
    case "bot":
      let token = b["token"] as? String ?? ""
      guard ConnectFormat.matches(token, ConnectFormat.botTokenPattern) else { throw err(400, "bad_request", "That does not look like a token from @BotFather") }
      if token.hasPrefix("00000") {
        l = Login(state: "failed", message: "Telegram does not know this token", at: t)
      } else {
        l = Login(state: "waiting", message: "Send @suslik_alex_bot any message in Telegram: the first one makes you its owner.", at: t,
                  url: "https://t.me/suslik_alex_bot", polls: 3, note: "suslik_alex_bot")
      }
    case "tailnet":
      l = Login(state: "open_url", message: "Sign in to Tailscale in your browser.", at: t, url: "https://login.tailscale.com/a/1f2e3d4c5b6a", polls: 3)
    default:
      throw err(400, "bad_request", "\(items[i].title) has no sign-in: switch it on")
    }
    logins[id] = l
    return login(id, l)
  }

  /// A sign-in moves on by itself as the server's would: starting → qr, waiting → done, a browser's sign-in → done;
  /// and as his phone would: a QR code is scanned a few looks after it shows (then the cloud password when the demo's
  /// account has one).
  mutating func advance(_ id: String, _ l: inout Login, _ t: TimeInterval) {
    guard !["done", "failed", "cancelled", "password"].contains(l.state), l.polls < 99 else { return }
    // waits for the redirect or the cookie; Google's answer to the server comes by itself in the demo
    if l.state == "open_url" && id != "tailnet" && !(id == "google" && l.note.hasSuffix("|server")) { return }
    l.polls -= 1
    guard l.polls <= 0, let i = index(id) else { return }
    switch l.state {
    case "starting" where id == "telegram":
      l = Login(state: "qr", message: Self.qrMessage, at: t, withQR: true, twoStep: l.twoStep, expires: t + 30, polls: Self.scanAfter)
    case "qr" where l.twoStep:
      l = Login(state: "password", message: Self.passwordMessage, at: t, hint: "", polls: 99)
    default:
      l.state = "done"; l.at = t; l.url = nil; l.withQR = false
      switch id {
      case "google":
        let label = String(l.note.split(separator: "|").dropFirst().first ?? "work")
        google.notes[label]?.linkedAt = t
        if google.testing { google.notes[label]?.expiresAt = t + 7 * 86_400 }
        items[i].accounts.removeAll { $0["label"] == label }
        let email = ["personal": "alex@example.com", "work": "alex@northwind.example"][label] ?? "alex+\(label)@example.com"
        items[i].accounts.append(["label": label, "email": email])
        items[i].detail = "Connected: " + items[i].accounts.compactMap { $0["email"] }.joined(separator: ", ")
        l.message = google.testing
          ? "Connected: \(items[i].accounts.last?["email"] ?? label). Google ends this link in 7 days because your Google app is still in Testing: publish it (Audience ▸ Publish app), then link this account again."
          : "Connected: \(items[i].accounts.last?["email"] ?? label)"
      case "whatsapp" where l.number != nil:
        // Another phone: signed in to its account; the connection stays as it was.
        if let p = phones.firstIndex(where: { $0.number == l.number }) { phones[p].signedIn = true }
        l.message = "Signed in: \(l.note). This phone's chats come with the next import"
        return
      case "whatsapp":
        items[i].accounts = [["label": "", "email": l.note]]
        items[i].detail = "Connected: \(l.note)"
        l.message = "Connected: \(l.note). Importing your chats now"
        items[i].history = ("importing", Self.importing, t)
      case "telegram":
        items[i].accounts = [["label": "@alex", "email": ""]]
        items[i].detail = "Connected: @alex"
        l.message = "Connected: @alex. Importing your chats now"
        items[i].history = ("importing", Self.importing, t)
      case "bot":
        items[i].detail = "Connected: @\(l.note)"
        l.message = "The bot knows you now."
      case "tailnet":
        items[i].detail = "Connected: suslik.tail1234.ts.net"
        l.message = "This server is in your tailnet."
      default: break
      }
      items[i].state = "connected"
      if items[i].module != nil { items[i].on = true }
    }
  }

  /// Looks at a QR code before the demo's phone scans it (1.5 s each in the app: about 6 s to see it).
  static let scanAfter = 4
  /// The demo's Telegram account has a cloud password (DemoBackend.demoTelegramTwoStep).
  var twoStep = false

  func err(_ status: Int, _ code: String, _ message: String, _ extra: [String: Any] = [:]) -> GatewayError {
    var b: [String: Any] = ["error": message, "code": code]
    b.merge(extra) { $1 }
    return GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: b))
  }

  func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }
}

extension DemoBackend {
  func connectData(_ method: String, _ path: String, query: [URLQueryItem] = [], body: Data?) throws -> Data {
    let keys = account.secrets.keys
    return try account.connect.handle(method, path, query: query, body: body, missing: { k in !(keys.first { $0.key == k }?.set ?? false) }, now: Date())
  }

  public func demoAIAccount(switching: Bool = false) {
    account.connect.demoAI = true
    account.connect.aiSwitching = switching
  }

  /// For the captures and tests: the demo server as one older than More connectors (no `more`), or back.
  public func demoMoreConnectors(_ on: Bool) { account.connect.more.on = on }

  /// For the captures: [id]'s connector in [state] (garmin "waiting" with the emailed code's field, "failed"; slack
  /// "off": no workspace), or as the demo starts ("reset").
  public func showMoreConnector(_ id: String, _ state: String) { account.connect.more.show(id, state) }

  /// For the captures and tests: Gmail and Calendar for the assistant among the connectors, with its three switches.
  public func demoGoogleAssistant() {
    if account.connect.more.index(DemoMore.googleAssistant.id) == nil { account.connect.more.connectors.append(DemoMore.googleAssistant) }
  }

  /// For the captures and tests: the demo server as one older than the extension standard (no `extensions`), or back.
  public func demoExtensions(_ on: Bool) { account.connect.ext.on = on }

  /// Demo only: one extension of every sign-in kind besides the catalogue's ("demo-<kind>", and the owner-client
  /// variant), so each kind's block can be seen; off, they go again (demoAllBuilt lifts the unbuilt kinds' 501s).
  public func demoEveryKind(_ on: Bool) { account.connect.ext.setEveryKind(on) }

  /// Demo only: every sign-in kind built, as a server that has them all (no 501 for device-link, embedded-web or an
  /// owner client).
  public func demoAllBuilt(_ on: Bool) { account.connect.ext.allBuilt = on }

  /// Demo only: these setup checks of an owner client fail, saying why (the pictures' failed check).
  public func demoFailingChecks(_ names: Set<String>) { account.connect.ext.failingChecks = names }

  /// For the captures: his own MCP servers can not be added on this server (its `customWhy` instead).
  public func demoCustomUnavailable(_ off: Bool) { account.connect.more.customAvailable = !off }

  /// For the captures: [id]'s module switched on or off at once.
  public func showConnectModule(_ id: String, on: Bool) {
    guard let i = account.connect.index(id) else { return }
    account.connect.items[i].on = on
    account.connect.items[i].state = on ? (account.connect.items[i].kind == "toggle" ? "connected" : "ready") : "off"
    account.connect.items[i].detail = on ? "On" : "Off"
  }

  /// For the captures: [id]'s sign-in shown in [state] (telegram "qr", "password" or "failed", bot "waiting", google and
  /// whatsapp "open_url").
  public func showConnectLogin(_ id: String, _ state: String) { account.connect.show(id, state, now: Date().timeIntervalSince1970) }

  /// For the captures: [id]'s (telegram, whatsapp) history import in [state].
  public func showConnectHistory(_ id: String, _ state: String) { account.connect.showHistory(id, state, now: Date().timeIntervalSince1970) }

  /// The graph sources whose module is off (feature: memory.page): Telegram's chats and groups while its history is
  /// not imported, WhatsApp's likewise. Data health says them "off", not behind, as the server does.
  func graphSourcesOff() -> Set<String> {
    let list = account.connect.list({ _ in false }, Date().timeIntervalSince1970)["connections"] as? [[String: Any]] ?? []
    var off: Set<String> = []
    for c in list where (c["history"] as? [String: Any])?["state"] as? String == "off" {
      switch c["id"] as? String {
      case "telegram": off.formUnion(["telegram", "groups"])
      case "whatsapp": off.insert("whatsapp")
      default: break
      }
    }
    return off
  }

  /// The demo's Telegram account asks for its cloud password after the QR code (the tests' and the captures' step).
  public func demoTelegramTwoStep(_ on: Bool) { account.connect.twoStep = on }
}
