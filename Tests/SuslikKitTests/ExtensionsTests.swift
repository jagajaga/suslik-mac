// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// The one extension standard's model (spec §6, suslik docs/API.md "Extensions"): GET /api/v1/connect's extensions[],
/// accounts[], destinations[] and backup, read into the kinds the screens switch on. The answer it reads
/// (Fixtures/connect/extensions-answer.json, invented ids, the Android app's fixture) is checked against the server's
/// strict shape (Fixtures/connect/extension.schema.json, copied by scripts/sync-catalog.sh), so this reads what the
/// server really answers. The bundled catalogue and enums are the server's generated connectors/catalog.json and
/// connectors/enums.json (Sources/SuslikKit/Resources/connect, the same script). feature: connect.list
@Suite struct ExtensionsTests {
  static func answer() -> [String: Any] { ExtensionShape.fixture("extensions-answer.json") as! [String: Any] }
  static func data(_ o: Any) -> Data { try! JSONSerialization.data(withJSONObject: o) }
  static func parse(_ o: [String: Any]) -> Extensions? { Extensions.parse(data(o)) }

  @Test func theFixtureAnswerIsTheServersShape() throws {
    let a = Self.answer()
    #expect(ExtensionShape.overviewProblems(a) == [])
    let list = try #require(a["extensions"] as? [[String: Any]])
    for e in list { #expect(ExtensionShape.extensionProblems(e) == []) }
    // and the validator can fail: a field the shape does not have, a state it does not list
    var wrong = list[0]
    wrong["surprise"] = 1
    wrong["state"] = "sleeping"
    #expect(ExtensionShape.extensionProblems(wrong).count == 2)
  }

  @Test func readsEveryFieldOfAnExtension() throws {
    let x = try #require(Self.parse(Self.answer()))
    #expect(!x.isBundled)
    #expect(x.extensions.map(\.id) == ["example-chat", "example-mail", "my-weather", "example-notes"], "the server's order, as it is")

    let c = try #require(x["example-chat"])
    #expect(c.title == "Example chat account" && c.blurb == "Copies your chats every night and adds them to memory.")
    #expect(c.icon == Extension.Icon(sf: "paperplane", material: "send"))
    #expect(c.source == .builtin && !c.custom && c.account == nil && c.order == 5)
    #expect(c.facets == [.runs, .memory, .backup] && c.has(.backup) && !c.has(.tools))
    #expect(c.state == .connected && c.detail == "Last copy 12:04, 38 chats" && c.on && c.needs.isEmpty)
    #expect(c.ways.count == 1 && c.ways[0].kind == .deviceLink && c.ways[0].label == "Link Suslik as a device" && c.ways[0].steps.count == 2)
    #expect(c.kind == .deviceLink && c.login == nil)
    #expect(c.accounts == [Extension.Account(label: "personal", name: "Ann Example")])
    #expect(c.stores.count == 2 && c.stores[0].sealed && !c.stores[1].sealed)
    #expect(c.runs.count == 2)
    let copy = c.runs[0]
    #expect(copy.id == "backup" && copy.role == .copy && copy.last == Extension.AtOk(at: 1_764_331_440, ok: true) && copy.next == 1_764_417_600)
    #expect(c.runs[1].last == nil && c.runs[1].next == nil && c.runs[1].role == .signin)
    #expect(c.memory == Extension.Memory(source: "example-chat", on: true, episodes: 41210, ready: 0))
    #expect(c.backup == Extension.Backup(on: true, schedule: "daily", last: .init(at: 1_764_303_000, ok: true), destinations: ["disk", "s3-main"]))
    #expect(c.settings == [Extension.Setting(key: "EXAMPLE_CHAT_SELF_ID", label: "Your user id", type: .digits, value: "1234567")])
    #expect(c.actions == ["signin", "off", "copy-now"])
    #expect(c.offers(Extension.Action.signin) && c.offers(Extension.Action.off) && !c.offers(Extension.Action.on))
    #expect(c.runsNow == [copy], "a run's action is <role>-now; the sign-in run is not one")

    let m = try #require(x["example-mail"])
    #expect(m.icon == nil && m.account == "example-cloud" && m.order == nil && m.state == .needsSignin)
    #expect(m.needs == [Connection.NeededKey(key: "EXAMPLE_MAIL_CLIENT_ID", label: "Example mail client ID")])
    #expect(m.kind == .oauth2)
    #expect(m.ways[0].ownerClient && m.ways[0].checks.map(\.name) == ["client", "redirects", "apis"] && m.ways[0].checks[0].label == "Your client is saved", "the owner's own client: the guided setup")
    #expect(m.reads == "Reads your mail and drafts replies." && m.link?.url.absoluteString == "https://console.example.com/apps/new", "reads, link")
    #expect(!m.ways[1].ownerClient && m.ways[1].checks.isEmpty && m.ways[1].keys.isEmpty, "absent: not an owner client")
    #expect(m.ways[1].fields.map(\.name) == ["label", "token"] && m.ways[1].fields[1].secret)
    #expect(m.ways[1].fields[1].check("abcdefghij0123456789") == .ok)
    let login = try #require(m.login)
    #expect(login.kind == .oauth2 && login.state == .openURL && login.url?.absoluteString == "https://auth.example.com/authorize?state=abc")
    #expect(m.memory == nil && m.backup == nil)

    let w = try #require(x["my-weather"])
    #expect(w.custom && w.state == .late && w.runs[0].role == nil && w.runs[0].last?.ok == false && w.memory?.ready == 12)
    #expect(w.kind == .needsNothing, "no ways and a switch: needs nothing")

    let n = try #require(x["example-notes"])
    #expect(n.kind == .keys, "a keys extension has a keys way")
    #expect(n.way(.keys)?.keys == ["EXAMPLE_NOTES_KEY"] && n.needs.first?.label == "Example notes API key")
    #expect(!n.offers(Extension.Action.signin), "its keys are set in Secrets: no sign-in")

    #expect(x.accounts == [Extensions.Account(id: "example-cloud", title: "Example cloud", state: .connected, labels: ["work"], extensions: ["example-mail"])])
    #expect(x.destinations.count == 1 && x.destinations[0].icon?.material == "hard_drive" && x.destinations[0].state == .off)
    #expect(x.backup == Extensions.BackupSummary(offServer: true, last: .init(at: 1_764_303_000, ok: true), lastResult: .ok,
                                                 verified: .init(at: 1_764_304_200, snapshotAt: "2025-11-28T04:10:00Z"), problem: nil,
                                                 vaultKey: .init(state: .ok, inBackup: true), hasPage: true, restore: .init(at: 1_764_304_200, ok: true),
                                                 canBackUpNow: true, canConfirmKey: true))
    #expect(x.moving, "a sign-in waits")
  }

  @Test func anOlderServerHasNoExtensions() throws {
    var a = Self.answer()
    a["extensions"] = nil
    #expect(Self.parse(a) == nil, "the old connections and more fields are read instead")
    #expect(Extensions.parse(Data("not json".utf8)) == nil)
    #expect(Self.parse(["extensions": "not a list"]) == nil)
    // The whole answer still reads, without them; with them, beside the old fields.
    #expect(try Connections.parse(Self.data(a)).extensions == nil)
    let both = try Connections.parse(Self.data(Self.answer()))
    #expect(both.extensions?.extensions.count == 4 && both.connections.isEmpty)
  }

  @Test func aValueTheAppDoesNotKnowIsUnknown() throws {
    var a = Self.answer()
    var list = a["extensions"] as! [[String: Any]]
    var e = list[0]
    e["state"] = "teleporting"
    e["facets"] = ["runs", "hologram"]
    var signin = e["signin"] as! [String: Any]
    var ways = signin["ways"] as! [[String: Any]]
    ways[0]["kind"] = "carrier-pigeon"
    signin["ways"] = ways
    e["signin"] = signin
    var runs = e["runs"] as! [[String: Any]]
    runs[0]["role"] = "polish"
    e["runs"] = runs
    list[0] = e
    a["extensions"] = list
    let x = try #require(Self.parse(a)?["example-chat"])
    #expect(x.state == .unknown && x.state.drawn == .unavailable, "an unknown state is drawn as unavailable")
    #expect(ExtState.connected.drawn == .connected)
    #expect(x.facets == [.runs, .unknown])
    #expect(x.ways[0].kind == .unknown && x.ways[0].wire == "carrier-pigeon" && x.kind == .unknown)
    #expect(x.runs[0].role == .unknown && x.runs[0].action == nil)
    #expect(SignIn.Kind.of(nil) == .unknown && SignIn.Kind.of("NONE") == .unknown && SignIn.Kind.of("") == .unknown)
    #expect(SignIn.Kind.unknown.wire == nil && SignIn.Kind.deviceLink.wire == "device-link")
  }

  @Test func theLeastExtensionParsesAndIsNoKind() throws {
    let e = try #require(Extension(J(["id": "x"])))
    #expect(e.title == "x" && e.kind == .unknown, "no ways, no switch: unknown, never keys")
    #expect(e.state == .unknown && e.state.drawn == .unavailable)
    #expect(e.ways.isEmpty && e.needs.isEmpty && e.actions.isEmpty && e.runs.isEmpty && e.login == nil && e.memory == nil && e.order == nil)
    let unknownFirst = try #require(Extension(J(["id": "y", "signin": ["ways": [["kind": "carrier-pigeon"], ["kind": "token"]]]])))
    #expect(unknownFirst.kind == .token, "the first way whose kind is known")
    let w = unknownFirst.ways[1]
    #expect(w.keys.isEmpty && w.checks.isEmpty && w.fields.isEmpty && !w.ownerClient)
    #expect(Extension(J(["title": "no id"])) == nil)
  }

  /// The server's sign-in progress fixture (Fixtures/connect/logins.json, its tests/fixtures/extensions/api/logins.json).
  @Test func readsTheServersLogins() throws {
    let f = ExtensionShape.fixture("logins.json") as! [String: Any]
    let valid = f["valid"] as! [[String: Any]]
    for v in valid {
      #expect(ExtensionShape.problems(v, ExtensionShape.def("login"), "$") == [])
      let l = try #require(SignIn.Login(J(v)))
      #expect(l.state != .unknown && l.kind != .unknown, "\(v)")
    }
    let qr = try #require(SignIn.Login(J(valid[2])))
    #expect(qr.state == .qr)
    #expect(qr.link != nil && qr.link == valid[2]["link"] as? String, "a link with a scheme")
    #expect(qr.qr == nil, "5 x 5 is not a real code (21 to 177)")
    #expect(SignIn.Login(J(valid[3]))?.link == nil)
    let input = try #require(SignIn.Login(J(valid[4])))
    #expect(input.state == .input && input.input == SignIn.Input(name: "password", label: "Two-step password", secret: true))
    #expect(SignIn.Login(J(valid[5]))?.state == .done)
    let invalid = f["invalid"] as! [[String: Any]]
    for v in invalid {
      #expect(!ExtensionShape.problems(v, ExtensionShape.def("login"), "$").isEmpty)
      #expect(SignIn.Login(J(v)) != nil, "read safely all the same")
    }
    #expect(SignIn.Login(J(invalid[0]))?.state == .unknown)
    #expect(SignIn.Login(J(invalid[3]))?.link == nil, "not a link")
    #expect(SignIn.Login(J(invalid[4]))?.input == SignIn.Input(name: "Pass Word", label: "Two-step password", secret: true), "its name is only sent back")
  }

  @Test func aLoginsCodeLinkAndExpiryAreReadSafely() throws {
    let rows = DemoConnections.qrRows
    #expect(rows.count >= 21)
    var l: [String: Any] = ["kind": "device-link", "state": "qr", "detail": "", "fields": [] as [Any],
                            "qr": ["size": rows.count, "rows": rows], "link": "tg://login?token=Abc123", "expires": 1_764_331_500]
    var x = try #require(SignIn.Login(J(l)))
    #expect(x.qr?.size == rows.count && x.link == "tg://login?token=Abc123" && x.expires == 1_764_331_500)
    l["qr"] = nil
    l["rows"] = rows
    #expect(SignIn.Login(J(l))?.qr?.size == rows.count, "a bare rows beside it is read too")
    l["expires"] = nil
    x = try #require(SignIn.Login(J(l)))
    #expect(x.expires == nil && x.input == nil)
    for bad in ["tg://login?token=a b", "tg://login?token=a\u{07}b", "tg://login?token=a\u{200B}b", "tg://login?token=ab\n", "login?token=ab",
                "TG://x", "javascript:alert(1)", ""] {
      l["link"] = bad
      #expect(SignIn.Login(J(l))?.link == nil, "\(bad.debugDescription)")
    }
    l["rows"] = ["101", "010"]
    #expect(SignIn.Login(J(l))?.qr == nil, "not square")
  }

  @Test func anExtensionWithoutAnIdIsSkippedAndALoginAddressIsHttpsOnly() throws {
    var a = Self.answer()
    var list = a["extensions"] as! [[String: Any]]
    list[1]["id"] = nil
    a["extensions"] = list
    #expect(Self.parse(a)?.extensions.count == 3)
    let login: [String: Any] = ["kind": "oauth2", "state": "open_url", "detail": "", "fields": [] as [Any], "url": "http://auth.example.com/x"]
    #expect(SignIn.Login(J(login))?.url == nil)
  }

  /// enums.json is the server's (connectors/schema.json $defs), and each value is a case here, in its order.
  @Test func theEnumsAreTheServers() throws {
    let file = try #require(ConnectResources.data("enums.json"))
    let enums = try #require(try JSONSerialization.jsonObject(with: file) as? [String: [String]])
    #expect(SignIn.Kind.known.map(\.rawValue) == enums["authKind"])
    #expect(Facet.known.map(\.rawValue) == enums["facet"])
    #expect(ExtState.known.map(\.rawValue) == enums["state"])
    #expect(Role.known.map(\.rawValue) == enums["role"])
    for name in ["authKind", "facet", "state", "role"] {
      #expect(ExtensionShape.def(name)["enum"] as? [String] == enums[name], "the shape fixture's \(name)")
    }
    for k in SignIn.Kind.known { #expect(SignIn.Kind.of(k.rawValue) == k) }
    for s in ExtState.known { #expect(ExtState.of(s.rawValue) == s) }
  }

  @Test func theBundledCatalogueIsTheServersEveryOneOff() throws {
    let file = try #require(ConnectResources.data("catalog.json"))
    let o = try #require(try JSONSerialization.jsonObject(with: file) as? [String: Any])
    #expect(o["v"] as? Int == 1, "connectors/catalog.json version")
    let b = try #require(Extensions.bundled, "connect/catalog.json ships with the app")
    #expect(b.isBundled && b.backup == nil, "the catalogue has no backup summary")
    let list = try #require(o["extensions"] as? [[String: Any]])
    #expect(!list.isEmpty && list.count == b.extensions.count)
    for (raw, e) in zip(list, b.extensions) {
      #expect(ExtensionShape.extensionProblems(raw) == [])
      #expect(raw["id"] as? String == e.id)
      #expect(!e.on && e.login == nil && e.accounts.isEmpty, "\(e.id): the bundle holds no sign-in")
      #expect(e.ways.allSatisfy { $0.kind != .unknown } && e.kind != .unknown && e.state != .unknown, "\(e.id): kinds the app knows")
    }
    #expect(b.accounts.count == (o["accounts"] as? [Any])?.count && b.destinations.count == (o["destinations"] as? [Any])?.count)
    // The shipped first paint: the six connections, and the catalogue's extensions as the old More connectors.
    #expect(Connections.bundled.extensions == b && Connections.bundled.connections.count == 6)
    #expect(MoreConnector.bundled.map(\.id) == b.extensions.map(\.id))
    #expect(MoreConnector.bundled.allSatisfy { $0.state == .off })
  }

  /// The old More connectors' shipped list, read from the catalogue by kind: a keys way is a keys connector, a form or
  /// a token way its form (several accounts when it asks for a nickname), an oauth2 way the framework's ways in.
  @Test func theOldConnectorsComeFromTheCatalogueByKind() throws {
    let b = try #require(Extensions.bundled)
    for (e, c) in zip(b.extensions, MoreConnector.bundled) {
      #expect(c.title == e.title && c.blurb == e.blurb)
      switch e.kind {
      case .keys: #expect(c.kind == .keys && c.fields.isEmpty && c.ways.isEmpty)
      case .oauth2: #expect(c.source == .catalog && c.auth.map(\.kind.rawValue) == e.ways.compactMap { $0.kind.wire } && c.on == true)
      case .form, .token:
        let fields = try #require(e.ways.first { $0.kind == .form || $0.kind == .token }?.fields)
        #expect(c.kind == .form && c.fields == fields && c.multiple == fields.contains { $0.name == "label" } && c.connectable)
      default: #expect(c.kind == .form)
      }
      #expect(c.memory?.on == e.memory?.on)
      // What it reads, the page that helps set it up and the keys it needs: the first paint and an older server's
      // demo say them as the extension does.
      #expect(c.reads == e.reads, "\(e.id): its reads line")
      #expect(c.link?.url == e.link?.url && c.link?.title == e.link?.title, "\(e.id): its link")
      #expect(c.needsKeys == e.needs, "\(e.id): the keys it needs")
    }
    #expect(b.extensions.contains { !$0.reads.isEmpty } && b.extensions.contains { $0.link != nil } && b.extensions.contains { !$0.needs.isEmpty },
            "the catalogue has a reads line, a link and needed keys to compare")
  }

  /// What is kept on this Mac (ConnectCache) is the list, never a sign-in under way: no address, code or link.
  @Test func theCacheKeepsNoSignIn() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("connect-cache-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    var cache = ConnectCache(server: "https://a.example", dir: dir)
    cache.persist = writeProtectedFixture
    cache.write(Self.data(Self.answer()))
    let kept = try #require(cache.read())
    #expect(!String(decoding: kept, as: UTF8.self).contains("auth.example.com/authorize"))
    let x = try #require(Extensions.parse(kept))
    #expect(x.extensions.allSatisfy { $0.login == nil } && x.extensions.count == 4 && x["example-mail"]?.ways.count == 2)
    cache.write(Data("not json".utf8))
    #expect(cache.read() == Data("not json".utf8))
  }

  // MARK: per kind, never per service

  /// The Kit's new connection code names no catalogue extension: it reads them from the bundled catalogue.
  static let perKindFiles = ["Extensions.swift", "ConnectResources.swift", "ConnectBundled.swift", "DemoExtensions.swift"]
  static let kitDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/SuslikKit")

  /// The string literals of [source] equal to a catalogue id.
  static func catalogueIds(in source: String, ids: Set<String>) -> [String] {
    let literal = try! NSRegularExpression(pattern: #""((?:[^"\\\n]|\\.)*)""#)
    return literal.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap { m in
      Range(m.range(at: 1), in: source).map { String(source[$0]) }
    }.filter(ids.contains)
  }

  @Test func theKitCodeNamesNoCatalogueId() throws {
    let ids = Set(try #require(Extensions.bundled).extensions.map(\.id))
    #expect(!ids.isEmpty)
    for f in Self.perKindFiles {
      let src = try String(contentsOf: Self.kitDir.appendingPathComponent(f), encoding: .utf8)
      #expect(Self.catalogueIds(in: src, ids: ids) == [], "\(f)")
    }
    // and the check can fail: a planted id is found
    let id = try #require(ids.sorted().first)
    #expect(Self.catalogueIds(in: "let x = \"\(id)\"\n", ids: ids) == [id])
  }
}
