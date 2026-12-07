import Foundation
import Testing
@testable import SuslikKit

/// Settings ▸ Connections: the server's answers read as the contract says (docs/API.md "Connections"), what he types
/// checked before it is sent, Google's loopback redirect, the WhatsApp cookie, and the page's model against the demo
/// server (which refuses what the real one refuses). feature: connect.list
@Suite struct ConnectionsTests {
  static let answer = #"""
  {"connections":[
    {"id":"tailnet","title":"Tailscale","blurb":"Private access","kind":"toggle","state":"switching","detail":"Switching Tailscale on…","needs":[],
     "module":{"name":"tailscale","on":true},"accounts":[],"login":null},
    {"id":"google","title":"Gmail and Calendar","blurb":"Mail","kind":"signin","state":"connected","detail":"Connected: ann@gmail.com","needs":[],
     "module":{"name":"gmail","on":true},"accounts":[{"label":"personal","email":"ann@gmail.com"}],"login":null},
    {"id":"whatsapp","title":"WhatsApp","blurb":"","kind":"signin","state":"needs_keys","detail":"Needs your key","needs":["WHATSAPP_DECRYPTION_KEY"],
     "module":{"name":"whatsapp","on":false},"accounts":[],"login":null,
     "history":{"state":"off","message":"Not imported","at":0}},
    {"id":"telegram","title":"Telegram account","kind":"signin","state":"ready","detail":"","needs":[],"module":{"name":"telegram","on":true},"accounts":[],
     "login":{"id":"telegram","state":"qr","message":"Scan it","at":1795000000,"qr":{"size":21,"rows":ROWS},"link":"tg://login?token=demo-demo-demo",
              "expires":1795000030},
     "history":{"state":"connecting","message":"","at":0}},
    {"id":"bot","title":"Telegram bot","kind":"token","state":"failed","detail":"Telegram does not know this token","needs":[],"module":null,"accounts":[],
     "login":{"id":"bot","state":"waiting","message":"Send it a message","at":1795000000,"url":"http://t.me/insecure"}},
    {"id":"meetings","title":"Meeting notes","state":"brand_new","detail":"","needs":[],"module":{"name":"meetings","on":false},"accounts":[],"login":null},
    {"id":"future","title":"Something new","kind":"toggle","state":"off","needs":[],"module":null,"accounts":[],"login":null}
  ],"busy":{"id":"tailnet","message":"Switching on Tailscale…","at":1795000000}}
  """#

  static func rows(_ n: Int = 21) -> [String] {
    (0..<n).map { r in String((0..<n).map { c in (r * 7 + c * 3) % 5 < 2 ? "1" : "0" }) }
  }

  static func json(_ rows: [String] = rows()) -> Data {
    let r = String(decoding: try! JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
    return Data(answer.replacingOccurrences(of: "ROWS", with: r).utf8)
  }

  @Test func readsTheListInTheContractsOrder() throws {
    let l = try Connections.parse(Self.json())
    #expect(l.connections.map(\.id) == ["google", "whatsapp", "telegram", "bot", "meetings", "tailnet", "future"])
    #expect(l.busy == .init(id: "tailnet", message: "Switching on Tailscale…", at: 1_795_000_000))
    let g = try #require(l["google"])
    #expect(g.kind == .signin && g.state == .connected && g.module == .init(name: "gmail", on: true))
    #expect(g.accounts == [.init(label: "personal", email: "ann@gmail.com")])
    let w = try #require(l["whatsapp"])
    #expect(w.state == .needsKeys && w.needs == ["WHATSAPP_DECRYPTION_KEY"] && w.module?.on == false)
    let t = try #require(l["telegram"]?.login)
    #expect(t.state == .qr && t.qr?.size == 21 && t.expires == 1_795_000_030 && !t.finished)
    #expect(t.qr?.modules[0][0] == true && t.qr?.modules[0][1] == false)
    #expect(t.link?.absoluteString == "tg://login?token=demo-demo-demo")
    // The history import: Telegram's and WhatsApp's; none for the rest (and none from an older server).
    #expect(w.history == .init(state: .off, message: "Not imported") && w.history?.on == false)
    #expect(l["telegram"]?.history?.state == .connecting && l["telegram"]?.history?.on == true)
    #expect(g.history == nil && l["bot"]?.history == nil)
    // A missing kind is the contract's for that id; an unknown state reads as off.
    #expect(l["meetings"]?.kind == .toggle && l["meetings"]?.state == .off)
    #expect(l["bot"]?.kind == .token && l["bot"]?.module == nil)
    // Only https leaves the app.
    #expect(l["bot"]?.login?.url == nil)
    #expect(l["tailnet"]?.moving == true && l["google"]?.moving == false && l["telegram"]?.moving == true)
  }

  @Test func aQRCodeIsASquareOfModules() throws {
    #expect(ConnectQR(rows: Self.rows(25))?.size == 25)
    #expect(ConnectQR(rows: Self.rows(20)) == nil, "smaller than any QR code")
    #expect(ConnectQR(rows: Array(Self.rows(21).dropLast())) == nil, "not square")
    var bad = Self.rows(21); bad[3] = String(bad[3].dropLast()) + "2"
    #expect(ConnectQR(rows: bad) == nil, "only 0 and 1")
    // A size that disagrees with the rows: not drawn.
    let l = try Connections.parse(Data(String(decoding: Self.json(Self.rows(25)), as: UTF8.self).utf8))
    #expect(l["telegram"]?.login?.qr == nil)
    // The demo's code is a real one, square and without its quiet zone (a finder pattern in the top left corner).
    let demo = try #require(ConnectQR(rows: DemoConnections.qrRows))
    #expect(demo.modules[0].prefix(7).allSatisfy { $0 } && demo.modules[6].prefix(7).allSatisfy { $0 } && demo.modules[1][1] == false)
  }

  /// `history` as the contract has it: off, connecting, importing, done, failed, with the server's sentence and when.
  @Test func readsTheHistoryImport() throws {
    func h(_ j: String) throws -> Connection.History? {
      try Connections.parse(Data(#"{"connections":[{"id":"telegram","kind":"signin","state":"connected","history":\#(j)}],"busy":null}"#.utf8))["telegram"]?.history
    }
    for s in ["off", "connecting", "importing", "done", "failed"] {
      #expect(try h(#"{"state":"\#(s)","message":"m","at":1795000000}"#)?.state.rawValue == s)
    }
    let importing = try #require(try h(#"{"state":"importing","message":"Importing","at":1795000000}"#))
    #expect(importing.message == "Importing" && importing.at == 1_795_000_000)
    #expect(try h(#"{"state":"done","message":"","at":0}"#)?.at == nil, "0 is no time")
    #expect(try h(#"{"state":"paused"}"#) == nil, "a state this app does not know: none")
    #expect(try h("null") == nil)
  }

  /// Only Telegram's login link is ever opened: `tg://login?token=` and the token's characters, as the server checks it.
  @Test func theTelegramLinkIsTelegramsOnly() throws {
    #expect(ConnectLogin.telegramLink("tg://login?token=AQAzZ_-=demo") != nil)
    for bad in ["https://t.me/login?token=demo-demo-demo", "tg://resolve?domain=evil", "tg://login?token=short", "tg://login?token=demo demo demo",
                "tg://login?token=demo-demo-demo&x=1", "javascript:alert(1)", ""] {
      #expect(ConnectLogin.telegramLink(bad) == nil, "\(bad)")
    }
    let l = try ConnectLogin.parse(Data(#"{"id":"telegram","state":"qr","link":"tg://resolve?domain=evil"}"#.utf8))
    #expect(l.link == nil)
    // A login in a state this app no longer has (the phone sign-in's "code") is not read.
    #expect(throws: GatewayError.self) { try ConnectLogin.parse(Data(#"{"id":"telegram","state":"code"}"#.utf8)) }
  }

  @Test func readsALogin() throws {
    let l = try ConnectLogin.parse(Data(#"{"id":"telegram","state":"password","message":"Two-step","at":1,"hint":""}"#.utf8))
    #expect(l.state == .password && l.hint == "" && l.url == nil && l.qr == nil)
    let o = try ConnectLogin.parse(Data(#"{"id":"google","state":"open_url","message":"Go","url":"https://accounts.google.com/o/oauth2/v2/auth?state=abc"}"#.utf8))
    #expect(o.state == .openURL && o.url?.host() == "accounts.google.com")
    #expect(LoopbackRedirect.state(of: try #require(o.url)) == "abc")
    for s in ["done", "failed", "cancelled"] {
      #expect(try ConnectLogin.parse(Data(#"{"id":"x","state":"\#(s)"}"#.utf8)).finished)
    }
    #expect(throws: GatewayError.self) { try ConnectLogin.parse(Data(#"{"id":"x","state":"dancing"}"#.utf8)) }
  }

  @Test func errorsAsThePageActsOnThem() {
    func e(_ status: Int, _ code: String, _ extra: String = "") -> ConnectProblem {
      ConnectProblem(GatewayError(status: status, message: "msg", body: Data(#"{"error":"msg","code":"\#(code)"\#(extra)}"#.utf8)))
    }
    #expect(e(501, "not_enabled") == .unavailable)
    #expect(e(403, "owner_only") == .unavailable)
    #expect(e(400, "needs_keys", #","needs":["A","B"]"#) == .needsKeys("msg", ["A", "B"]))
    #expect(e(409, "busy") == .busy("msg"))
    #expect(e(409, "wrong_state") == .failed("msg"))
    #expect(e(503, "connector_unreachable") == .tryLater("msg"))
    #expect(e(401, "") == .signedOut("msg"))
    #expect(e(400, "bad_request").message == "msg")
  }

  // MARK: what he types

  // feature: connect.list
  /// Keys by what they are called: the server's label, else this app's, else the description's first part, never the
  /// variable name.
  @Test func keysAreNamedInWords() throws {
    #expect(KeyNames.name(key: "WHATSAPP_DECRYPTION_KEY", label: "WhatsApp backup key") == "WhatsApp backup key")
    #expect(KeyNames.name(key: "WHATSAPP_DECRYPTION_KEY") == "WhatsApp backup key", "the web panel sends no label")
    #expect(KeyNames.name(key: "MY_CUSTOM_KEY", description: "MODULE notes — the notes service's token (from its settings page).")
            == "The notes service's token")
    #expect(KeyNames.name(key: "MY_CUSTOM_KEY", description: "REQUIRED — the model. Get one somewhere.") == "The model")
    #expect(KeyNames.name(key: "MY_CUSTOM_API_KEY") == "My custom API key", "nothing else to go by: its words")
    #expect(KeyNames.name(key: "MY_CUSTOM_KEY", description: "Set OTHER_KEY first") == "My custom key", "a description naming a variable is not used")
    #expect(KeyNames.name(key: "GOOGLE_REFRESH_TOKEN_WORK") == "Google token of «work»")
    #expect(KeyNames.name(key: "SLACK_USER_TOKEN_ACME") == "Slack «acme» User OAuth Token")
    #expect(KeyNames.words(in: "Set WHATSAPP_DECRYPTION_KEY and ANTHROPIC_API_KEY first") == "Set WhatsApp backup key and Anthropic API key first")
    // Secrets: a key's name, and its description in words.
    let s = SecretKey(key: "DEEPSEEK_API_KEY", description: "Cheaper than OPENAI_API_KEY for summaries.")
    #expect(s.name == "DeepSeek API key" && s.shownDescription == "Cheaper than OpenAI API key for summaries.")
    #expect(SecretKey(key: "A_KEY", description: "REQUIRED — the model (Claude).").shownDescription == "The model (Claude).", "no marker")
    #expect(SecretKey(key: "OPENAI_API_KEY", description: "OpenAI — speech to text").shownDescription == "OpenAI — speech to text", "a name is not a marker")
    let o = try SecretsOverview.parse(Data(#"{"thisDevice":{"id":1},"secrets":[{"key":"X_TOKEN","label":"The X token","description":"x"}]}"#.utf8))
    #expect(o.secrets.first?.name == "The X token" && o.name(of: "X_TOKEN") == "The X token")
    // Connections: needsKeys' labels; without them (an older server), this app's names; a detail naming a variable.
    let c = try Connections.parse(Data(#"""
      {"connections":[{"id":"whatsapp","kind":"signin","state":"needs_keys","detail":"Needs WHATSAPP_DECRYPTION_KEY","needs":["WHATSAPP_DECRYPTION_KEY"],
        "needsKeys":[{"key":"WHATSAPP_DECRYPTION_KEY","label":"backup key"}]},
       {"id":"meetings","kind":"toggle","state":"needs_keys","detail":"","needs":["ELEVENLABS_API_KEY"]}],"busy":null}
      """#.utf8))
    #expect(c["whatsapp"]?.needsKeys == [.init(key: "WHATSAPP_DECRYPTION_KEY", label: "backup key")])
    #expect(c["whatsapp"]?.detail == "Needs backup key")
    #expect(c["meetings"]?.needsKeys.map(\.label) == ["ElevenLabs API key"])
  }

  // feature: connect.whatsapp
  /// The WhatsApp key as it is pasted: its 64 hex characters (in either case) kept from groups with spaces, dashes and
  /// line breaks, and given back lower-case; anything else is not the key. (An invented key, not anyone's.)
  @Test func whatsAppKeyFromWhatIsPasted() {
    let key = String(repeating: "0123456789abcdef", count: 4)
    let mixed = String(repeating: "0123456789AbCdEf", count: 4)
    #expect(ConnectFormat.WhatsAppKey(key) == .key(key))
    #expect(ConnectFormat.WhatsAppKey(mixed) == .key(key), "upper-case letters kept, as lower-case")
    #expect(ConnectFormat.WhatsAppKey(key.uppercased()).value == key)
    let grouped = stride(from: 0, to: 64, by: 4).map { String(Array(mixed)[$0..<$0 + 4]) }
    #expect(ConnectFormat.WhatsAppKey(grouped.joined(separator: " ")).value == key, "WhatsApp's groups of four")
    #expect(ConnectFormat.WhatsAppKey(grouped.joined(separator: "-")).value == key, "dashes")
    #expect(ConnectFormat.WhatsAppKey(" " + grouped.joined(separator: "\n") + "\n").value == key, "line breaks, and round it")
    #expect(ConnectFormat.WhatsAppKey(grouped.joined(separator: " \u{2013} ")).value == key, "a typographic dash")
    let all = grouped.enumerated().map { i, g in g + [" ", "-", "\n", " - ", "\r\n"][i % 5] }.joined()
    #expect(ConnectFormat.WhatsAppKey(all).value == key, "spaces, dashes and line breaks together")
    #expect(ConnectFormat.WhatsAppKey(String(key.dropLast())) == .characters(63))
    #expect(ConnectFormat.WhatsAppKey(String(grouped.joined(separator: " ").dropLast())) == .characters(63), "63, grouped")
    #expect(ConnectFormat.WhatsAppKey(key + "5") == .characters(65))
    #expect(ConnectFormat.WhatsAppKey("") == .empty && ConnectFormat.WhatsAppKey(" \n ") == .empty)
    for bad in ["Key: " + key, String(key.dropLast()) + "g", String(key.dropLast()) + "G", String(repeating: "xy", count: 32),
                key.replacingOccurrences(of: "5", with: "٥")] {
      #expect(ConnectFormat.WhatsAppKey(bad) == .notAKey, "\(bad)")
    }
    // The server's pattern for the apps: hex in either case, with separators; 63 or a non-hex letter is not it.
    let p = ConnectFormat.whatsAppKeyPattern
    #expect(ConnectFormat.matches(key, p) && ConnectFormat.matches(mixed, p) && ConnectFormat.matches(grouped.joined(separator: "\n"), p))
    #expect(!ConnectFormat.matches(String(key.dropLast()), p) && !ConnectFormat.matches(key + "1", p))
    #expect(!ConnectFormat.matches(String(key.dropLast()) + "g", p))
  }

  /// Settings ▸ Secrets checks and sends a WhatsApp backup key (the first phone's and each further phone's) as its hex
  /// characters, lower-case and without separators: a grouped key with line breaks is not refused as control
  /// characters; a short one reads as not matching; any other key's value is left as it is.
  @Test func whatsAppKeyInSecretsIsNormalised() {
    let key = String(repeating: "0123456789abcdef", count: 4)
    let pasted = stride(from: 0, to: 64, by: 4).map { String(Array(key.uppercased())[$0..<$0 + 4]) }.joined(separator: " - ")
      .replacingOccurrences(of: "CDEF - 0123", with: "CDEF\n0123")
    for k in ["WHATSAPP_DECRYPTION_KEY", "WHATSAPP_DECRYPTION_KEY_447700900456", "WHATSAPP_DECRYPTION_KEY_1234567"] {
      #expect(ConnectFormat.isWhatsAppKey(k), "\(k)")
      #expect(ConnectFormat.secretValue(key: k, pasted) == key, "\(k)")
      #expect(SecretFormat.check(ConnectFormat.secretValue(key: k, pasted), pattern: ConnectFormat.whatsAppKeyPattern) == .ok)
      #expect(SecretFormat.check(ConnectFormat.secretValue(key: k, pasted), pattern: #"^[0-9a-fA-F]{64}$"#) == .ok, "the server's own check")
      let short = String(pasted.dropLast())
      #expect(SecretFormat.check(ConnectFormat.secretValue(key: k, short), pattern: ConnectFormat.whatsAppKeyPattern) == .mismatch, "63: \(k)")
      let g = String(pasted.dropLast()) + "g"
      #expect(SecretFormat.check(ConnectFormat.secretValue(key: k, g), pattern: ConnectFormat.whatsAppKeyPattern) != .ok, "not hex: \(k)")
    }
    #expect(SecretFormat.check(pasted, pattern: ConnectFormat.whatsAppKeyPattern) == .unusable, "unnormalised, the line break is refused")
    for k in ["WHATSAPP_DECRYPTION_KEY_123", "WHATSAPP_DECRYPTION_KEY_X", "OPENAI_API_KEY", "TEST_DUMMY_KEY"] {
      #expect(!ConnectFormat.isWhatsAppKey(k) && ConnectFormat.secretValue(key: k, pasted) == pasted, "\(k)")
    }
  }

  @Test func botTokens() {
    // (Fake tokens, split at the colon so no literal reads as a real one to the secret scan.)
    #expect(ConnectFormat.validBotToken("123456789" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w"))
    #expect(ConnectFormat.validBotToken("  123456789" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w\n"), "pasted with a line break")
    #expect(ConnectFormat.botToken(" 12345:abc ") == "12345:abc")
    for bad in ["", "123456789", "1234" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w", "123456789:short", "1234567890123" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w",
                "123456789" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE q-w", "123456789" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w!"] {
      #expect(!ConnectFormat.validBotToken(bad), "\(bad)")
    }
  }

  @Test func whatsAppNumbersAndEmail() {
    #expect(ConnectFormat.numbers("+44 7700 900123") == "447700900123")
    #expect(ConnectFormat.numbers("+44 7700 900123, +7 (916) 123-45-67") == "447700900123 79161234567")
    #expect(ConnectFormat.numbers("447700900123;\n15551234567") == "447700900123 15551234567")
    #expect(ConnectFormat.numbers("123456") == nil, "too short")
    #expect(ConnectFormat.numbers("1234567890123456") == nil, "too long")
    #expect(ConnectFormat.numbers("") == nil && ConnectFormat.numbers(" , ") == nil)
    #expect(ConnectFormat.numbers("+٤٤٧٧٠٠٩٠٠١٢٣") == nil, "ASCII digits only")
    #expect(ConnectFormat.validEmail("ann@gmail.com") && ConnectFormat.validEmail(" ann@gmail.com "))
    #expect(!ConnectFormat.validEmail("ann") && !ConnectFormat.validEmail("ann@gmail") && !ConnectFormat.validEmail("a nn@gmail.com"))
  }

  // MARK: Google's redirect

  @Test func loopbackRedirects() {
    func p(_ line: String, _ expected: String? = "s1") -> LoopbackRedirect { LoopbackRedirect.parse(requestLine: line, expectedState: expected) }
    #expect(p("GET /?state=s1&code=4/0Ab-c_d HTTP/1.1") == .code(code: "4/0Ab-c_d", state: "s1"))
    #expect(p("GET /?code=4%2F0Abc&state=s1&scope=email%20openid HTTP/1.1") == .code(code: "4/0Abc", state: "s1"), "percent-decoded")
    #expect(p("GET /?code=abc&state=s2 HTTP/1.1") == .stateMismatch)
    #expect(p("GET /?code=abc HTTP/1.1") == .stateMismatch, "no state at all")
    #expect(p("GET /?code=abc&state=zz HTTP/1.1", nil) == .code(code: "abc", state: "zz"), "no state known: the server checks it")
    #expect(p("GET /?error=access_denied&state=s1 HTTP/1.1") == .denied("access_denied"))
    #expect(p("GET /?error=access_denied&state=other HTTP/1.1") == .stateMismatch, "a refusal for another sign-in")
    #expect(p("GET /?error=access_denied HTTP/1.1", nil) == .denied("access_denied"))
    #expect(p("GET /favicon.ico HTTP/1.1") == .ignore)
    #expect(p("GET /other?code=abc&state=s1 HTTP/1.1") == .ignore)
    #expect(p("POST /?code=abc&state=s1 HTTP/1.1") == .ignore)
    #expect(p("GET / HTTP/1.1") == .ignore)
    #expect(p("") == .ignore && p("garbage") == .ignore)
    #expect(LoopbackListener.redirectURI(port: 53682) == "http://127.0.0.1:53682/")
    let page = LoopbackRedirect.page(title: "Go <back>", body: "a & b")
    #expect(page.contains("Go &lt;back&gt;") && page.contains("a &amp; b") && !page.contains("<back>"))
  }

  @Test func theListenerAnswersTheBrowserAndHandsOverTheRedirect() async throws {
    let l = LoopbackListener(expectedState: { "s1" }, page: { _ in "<p>back</p>" })
    let port = try await l.start()
    #expect(port > 0)
    defer { l.stop() }
    let session = URLSession(configuration: .ephemeral)
    let (_, probe) = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(port)/favicon.ico")))
    #expect((probe as? HTTPURLResponse)?.statusCode == 404)
    let (body, ok) = try await session.data(from: try #require(URL(string: "http://127.0.0.1:\(port)/?code=c-1&state=s1")))
    #expect((ok as? HTTPURLResponse)?.statusCode == 200)
    #expect(String(decoding: body, as: UTF8.self) == "<p>back</p>")
    #expect(await l.redirect() == .code(code: "c-1", state: "s1"))
  }

  // MARK: WhatsApp's cookie

  @Test func whatsAppTokenIsGooglesCookieOnly() throws {
    func cookie(_ name: String, _ domain: String, _ value: String = "tok-123") -> HTTPCookie {
      HTTPCookie(properties: [.name: name, .domain: domain, .path: "/", .value: value])!
    }
    #expect(WhatsAppSignIn.token(in: [cookie("SID", "accounts.google.com"), cookie("oauth_token", ".accounts.google.com")]) == "tok-123")
    #expect(WhatsAppSignIn.token(in: [cookie("oauth_token", "evil.example.com")]) == nil)
    #expect(WhatsAppSignIn.token(in: [cookie("oauth_token", "google.com")]) == nil)
    #expect(WhatsAppSignIn.token(in: [cookie("oauth_token", "accounts.google.com.evil.com")]) == nil)
    #expect(WhatsAppSignIn.token(in: []) == nil)
  }

  // MARK: the page's model, against the demo server

  @MainActor static func model() async -> (ConnectionsModel, DemoBackend) {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 0.02, slow: 0.05)
    await m.load()
    return (m, demo)
  }

  @Test @MainActor func demoStates() async throws {
    let (m, _) = await Self.model()
    let l = try #require(m.list)
    #expect(l.connections.map(\.id) == Connections.order)
    #expect(m["google"]?.state == .connected && m["google"]?.accounts.count == 1)
    #expect(m["whatsapp"]?.state == .needsKeys && m["whatsapp"]?.needs == ["WHATSAPP_DECRYPTION_KEY"])
    #expect(m.login("telegram") == nil, "no sign-in runs until he asks for one")
    #expect(m["telegram"]?.history?.state == .off && m["whatsapp"]?.history?.state == .off)
    #expect(m["telegram"]?.blurb == DemoConnections.telegramBlurb && m["whatsapp"]?.blurb == DemoConnections.whatsAppBlurb)
    #expect(m["bot"]?.state == .ready && m["meetings"]?.state == .off && m["tailnet"]?.state == .switching)
    #expect(l.busy?.id == "tailnet" && m.moving)
  }

  @Test @MainActor func aSwitchIsPutBackWhenTheServerRefuses() async throws {
    let (m, _) = await Self.model()
    // Tailscale is switching: another switch is refused (409 busy), and the page shows it off again.
    await m.setModule("meetings", on: true)
    #expect(m["meetings"]?.module?.on == false && m["meetings"]?.state == .off)
    #expect(m.errors["meetings"]?.contains("Tailscale") == true)
    #expect(m.sending.isEmpty)
  }

  @Test @MainActor func aSwitchWithoutItsKeysIsRefused() async throws {
    let (m, _) = await Self.model()
    await m.setModule("whatsapp", on: true)
    #expect(m["whatsapp"]?.module?.on == false)
    #expect(m.errors["whatsapp"]?.contains("WhatsApp backup key") == true)
  }

  @Test @MainActor func theBotSignsInAndIsFollowedToTheEnd() async throws {
    let (m, _) = await Self.model()
    #expect(await m.start("bot", ["token": "bad"]) == nil)
    #expect(m.errors["bot"] != nil)
    let l = try #require(await m.start("bot", ["token": "123456789" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w"]))
    #expect(l.state == .waiting && l.url?.absoluteString == "https://t.me/suslik_alex_bot" && m.errors["bot"] == nil)
    await until { m.logins["bot"]?.finished == true && m["bot"]?.state == .connected }
    #expect(m.logins["bot"]?.state == .done)
    #expect(m["bot"]?.state == .connected)
    let failed = try #require(await m.start("bot", ["token": "00000" + ":" + "AAEhBP0av28aIA6xqLMbP8kZ9fT0SoE_q-w"]))
    #expect(failed.state == .failed && failed.message == "Telegram does not know this token")
  }

  /// Telegram: the QR code with its login link, the cloud password (a wrong one ends the sign-in with Telegram's
  /// reason), and a cancel.
  @Test @MainActor func telegramAsksForThePasswordAndCanBeCancelled() async throws {
    let (m, demo) = await Self.model()
    #expect(await m.start("telegram", ["phone": "+447700900123"]) == nil, "the sign-in takes no phone number")
    await demo.showConnectLogin("telegram", "qr")
    await m.load()
    #expect(m.login("telegram")?.state == .qr && m.login("telegram")?.qr != nil)
    #expect(m.login("telegram")?.link?.absoluteString == DemoConnections.link)
    await demo.showConnectLogin("telegram", "password")
    await m.load()
    #expect(m.login("telegram")?.state == .password && m.login("telegram")?.message == "Your Telegram account has a cloud password. Enter it here to finish signing in.")
    await m.answer("telegram") { try await m.backend.sendTelegramPassword("correct horse") }
    #expect(m.logins["telegram"]?.state == .waiting)
    // The sign-in is done before the list that says so is back: wait for the list too.
    await until { m.logins["telegram"]?.state == .done && m["telegram"]?.state == .connected && m["telegram"]?.history?.state == .importing }
    #expect(m["telegram"]?.state == .connected && m["telegram"]?.accounts.first?.label == "@alex")
    #expect(m["telegram"]?.history?.state == .importing, "signing in started the first import")
    // A wrong password: failed, Telegram's words as they are.
    await demo.showConnectLogin("telegram", "password")
    await m.load()
    await m.answer("telegram") { try await m.backend.sendTelegramPassword("wrong") }
    #expect(m.logins["telegram"]?.state == .failed && m.logins["telegram"]?.message == "That cloud password is not right; start again")
    // A new sign-in, cancelled: the server says cancelled.
    _ = await m.start("telegram")
    #expect(m.logins["telegram"]?.state == .starting)
    await m.cancel("telegram")
    #expect(m.logins["telegram"]?.state == .cancelled)
  }

  /// The QR code is scanned (the demo's phone does it a few looks later): connected, and the first import starts at
  /// once, with no step of his.
  @Test @MainActor func aScannedCodeStartsTheImport() async throws {
    let (m, _) = await Self.model()
    _ = await m.start("telegram")
    // The sign-in is done before the list that says so is back: wait for the list too.
    await until { m.logins["telegram"]?.state == .done && m["telegram"]?.state == .connected && m["telegram"]?.history?.state == .importing }
    #expect(m.logins["telegram"]?.state == .done && m["telegram"]?.state == .connected)
    #expect(m["telegram"]?.history?.state == .importing && m["telegram"]?.history?.message.isEmpty == false)
  }

  @Test @MainActor func googleTakesTheRedirectsCodeOnce() async throws {
    let (m, _) = await Self.model()
    #expect(await m.start("google", ["label": "Work Mail", "redirectUri": "http://127.0.0.1:5000/"]) == nil, "a nickname is checked")
    #expect(await m.start("google", ["label": "work", "redirectUri": "https://evil.example/"]) == nil, "the loopback only")
    let l = try #require(await m.start("google", ["label": "work", "redirectUri": "http://127.0.0.1:5000/"]))
    #expect(await m.page("google")?.url == l.url, "a sign-in with its page is not waited for")
    let state = try #require(l.url.flatMap(LoopbackRedirect.state(of:)))
    await m.answer("google") { try await m.backend.sendGoogleCode(state: "not-" + state, code: "c") }
    #expect(m.errors["google"] != nil, "a state of another sign-in is refused")
    await m.answer("google") { try await m.backend.sendGoogleCode(state: state, code: "c") }
    // The sign-in is done before the list with the new account is back: wait for the list too.
    await until { m.logins["google"]?.state == .done && m["google"]?.accounts.count == 2 }
    #expect(m["google"]?.accounts.map(\.label) == ["personal", "work"])
  }

  // MARK: Secrets on a set-up server

  @Test @MainActor func secretsOnASetUpServerAreAPIKeysOnly() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoSecretsOnlyKeys(true)
    let m = SecretsModel(backend: demo, signer: TestSigner())
    await m.load()
    let o = try #require(m.overview)
    #expect(o.only == ["keys"] && o.publishes("keys") && !o.publishes("google") && !o.publishes("payments") && !o.publishes("selfadmin"))
    #expect(m.payments == nil && m.selfAdmin == nil, "payments and requests are not asked for")
    #expect(o.key("WHATSAPP_DECRYPTION_KEY")?.set == false)
    // Without the field: everything, as before.
    await demo.demoSecretsOnlyKeys(false)
    await m.load()
    #expect(m.overview?.only == nil && m.overview?.publishes("payments") == true && m.payments != nil && m.selfAdmin != nil)
  }
}
