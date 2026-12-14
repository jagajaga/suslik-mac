// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// The demo's extensions (DemoExtensions): `extensions[]` from the bundled catalogue in the server's strict shape, and
/// one state machine per sign-in kind, the same transitions as the Android app's demo, driven by the clock passed in
/// (no waiting). Every kind is reached through `everyKind`'s "demo-<kind>" extensions; the catalogue's are found by
/// their kind, never by id. feature: connect.list
@Suite struct DemoExtensionsTests {
  static let none: @Sendable (String) -> Bool = { _ in true }
  static let t0: TimeInterval = 1_800_000_000

  /// A request; the answer as the app reads it (an extension, or the error's status and code).
  static func call(_ d: inout DemoExtensions, _ method: String, _ path: String, _ body: [String: Any] = [:], at t: TimeInterval = t0,
                   missing: (String) -> Bool = none) -> Result<[String: Any], GatewayError> {
    do { return .success(try d.handle(method, path.split(separator: "/").map(String.init), body: body, missing: missing, now: t)) }
    catch { return .failure(error as! GatewayError) }
  }

  static func ext(_ r: Result<[String: Any], GatewayError>) throws -> Extension {
    let o = try r.get()
    #expect(ExtensionShape.extensionProblems(o) == [], "the server's shape")
    return try #require(Extension(J(o)))
  }

  static func code(_ r: Result<[String: Any], GatewayError>) -> (Int, String)? {
    guard case .failure(let e) = r else { return nil }
    let body = e.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    return (e.status, body?["code"] as? String ?? "")
  }

  /// The demo kinds listed, every kind built unless [allBuilt] is false.
  static func everyKind(allBuilt: Bool = true) -> DemoExtensions {
    var d = DemoExtensions()
    d.setEveryKind(true)
    d.allBuilt = allBuilt
    return d
  }

  static func id(_ k: SignIn.Kind) -> String { "demo-" + k.rawValue }

  @Test func theOverviewIsTheServersShapeInEveryState() throws {
    var d = Self.everyKind()
    let catalogue = try #require(Extensions.bundled)
    #expect(d.items.map(\.base.id) == catalogue.extensions.map(\.id) + DemoExtensions.shown().map(\.id) + DemoExtensions.demos().map(\.id),
            "the catalogue first, in its order, then the rows shown before they move")
    #expect(Set(d.items.map(\.kind)).isSuperset(of: SignIn.Kind.known), "every kind is there")
    // Each kind's sign-in started: every answer on the way is still the server's shape.
    for k in SignIn.Kind.known where k != .keys && k != .needsNothing {
      let way = try #require(DemoExtensions.demos().first { $0.id == Self.id(k) }?.ways.first)
      var body: [String: Any] = ["way": way.wire]
      if k == .token { body["values"] = ["token": String(repeating: "a", count: 24)] }
      if k == .form { body["values"] = ["email": "ann@example.com", "password": "invented"] }
      _ = try Self.ext(Self.call(&d, "POST", Self.id(k) + "/signin", body))
    }
    d.settle(Self.t0 + 1, missing: Self.none)
    #expect(ExtensionShape.overviewProblems(d.overview(Self.none)) == [])
    d.settle(Self.t0 + DemoExtensions.step, missing: Self.none)
    #expect(ExtensionShape.overviewProblems(d.overview(Self.none)) == [])
    #expect(d.overview(Self.none)["backup"] != nil && d.overview(Self.none)["accounts"] is [Any])
    d.setEveryKind(false)
    #expect(d.items.map(\.base.id) == catalogue.extensions.map(\.id) + DemoExtensions.shown().map(\.id), "turned off, the demo kinds go again")
    d.setEveryKind(true)
    #expect(try Self.ext(Self.call(&d, "GET", Self.id(.token))).state == .off, "on again, they start afresh")
  }

  /// everyKind lists the kinds; only allBuilt lifts the 501s of the kinds the server has not built.
  @Test func everyKindAloneKeepsTheUnbuiltKinds501() throws {
    var d = Self.everyKind(allBuilt: false)
    #expect(Self.code(Self.call(&d, "POST", Self.id(.deviceLink) + "/signin", ["way": "device-link"]))! == (501, "not_enabled"))
    #expect(Self.code(Self.call(&d, "POST", Self.id(.embeddedWeb) + "/signin", ["way": "embedded-web"]))! == (501, "not_enabled"))
    let owner = try #require(DemoExtensions.demos().first { $0.ways.contains(where: \.ownerClient) }).id
    #expect(Self.code(Self.call(&d, "POST", owner + "/signin", ["way": "oauth2"]))! == (501, "not_enabled"))
    #expect(Self.code(Self.call(&d, "POST", owner + "/signin/setup/client"))! == (501, "not_enabled"))
    #expect(try Self.ext(Self.call(&d, "POST", Self.id(.oauth2) + "/signin", ["way": "oauth2"])).login?.state == .openURL, "a built kind signs in")
    d.allBuilt = true
    #expect(try Self.ext(Self.call(&d, "POST", Self.id(.deviceLink) + "/signin", ["way": "device-link"])).login?.state == .qr)
  }

  @Test func needsNothingSwitchesOnThenOff() throws {
    var d = Self.everyKind()
    let id = Self.id(.needsNothing)
    #expect(try Self.ext(Self.call(&d, "GET", id)).actions == [Extension.Action.on])
    let on = try Self.ext(Self.call(&d, "PUT", id, ["on": true]))
    #expect(on.state == .connecting && !on.on)
    #expect(try Self.ext(Self.call(&d, "GET", id, at: Self.t0 + 1)).state == .connecting)
    let done = try Self.ext(Self.call(&d, "GET", id, at: Self.t0 + DemoExtensions.step))
    #expect(done.state == .connected && done.on && done.accounts.isEmpty && done.actions == [Extension.Action.off, "sync-now"])
    let off = try Self.ext(Self.call(&d, "PUT", id, ["on": false]))
    #expect(off.state == .off && !off.on)
    #expect(Self.code(Self.call(&d, "POST", id + "/signin", ["way": "none"]))?.0 == 400, "it has no way in")
  }

  @Test func keysAreOnWhileTheyAreSet() throws {
    var d = Self.everyKind()
    let id = Self.id(.keys)
    let off = try Self.ext(Self.call(&d, "GET", id))
    #expect(off.state == .off && !off.on && off.needs.map(\.key) == [DemoExtensions.demoKey] && off.actions.isEmpty, "none set: off, every key needed")
    #expect(Self.code(Self.call(&d, "PUT", id, ["on": true]))?.0 == 400, "set in Secrets, never switched")
    #expect(Self.code(Self.call(&d, "POST", id + "/signin", ["way": "keys"]))?.0 == 400, "never signed in")
    let set = try Self.ext(Self.call(&d, "GET", id, missing: { _ in false }))
    #expect(set.state == .connected && set.on && set.needs.isEmpty)
    // The catalogue's keys extensions: off, every key named, none set.
    for e in try #require(Extensions.bundled).extensions where e.kind == .keys {
      let x = try Self.ext(Self.call(&d, "GET", e.id))
      #expect(x.state == .off && !x.on && x.needs.map(\.key) == e.way(.keys)?.keys && !x.offers(Extension.Action.signin))
    }
    // Two keys, one set: on, the other still needed; never needs_keys.
    let two = Extension(id: "two-keys", title: "Two keys", needs: [.init(key: "FIRST_KEY", label: "First key"), .init(key: "SECOND_KEY", label: "Second key")],
                        signin: SignIn(ways: [SignIn.Way(kind: .keys, keys: ["FIRST_KEY", "SECOND_KEY"])]))
    var t = DemoExtensions(catalogue: [two])
    let half = try Self.ext(Self.call(&t, "GET", two.id, missing: { $0 == "SECOND_KEY" }))
    #expect(half.state == .connected && half.on && half.needs == [.init(key: "SECOND_KEY", label: "Second key")])
    let none = try Self.ext(Self.call(&t, "GET", two.id))
    #expect(none.state == .off && !none.on && none.needs.map(\.key) == ["FIRST_KEY", "SECOND_KEY"])
    let both = try Self.ext(Self.call(&t, "GET", two.id, missing: { _ in false }))
    #expect(both.state == .connected && both.needs.isEmpty)
  }

  @Test func aTokenOrAFormSignsInWhenItsFieldsPass() throws {
    var d = Self.everyKind()
    #expect(Self.code(Self.call(&d, "POST", Self.id(.token) + "/signin", ["way": "token", "values": ["token": "short"]]))! == (400, "bad_value"))
    let t = try Self.ext(Self.call(&d, "POST", Self.id(.token) + "/signin", ["way": "token", "values": ["token": String(repeating: "b", count: 24)]]))
    #expect(t.state == .connected && t.on && t.accounts.map(\.label) == ["account"] && !t.offers(Extension.Action.signin))
    #expect(Self.code(Self.call(&d, "POST", Self.id(.form) + "/signin", ["way": "form", "values": ["email": "nope", "password": "x"]]))?.1 == "bad_value")
    let f = try Self.ext(Self.call(&d, "POST", Self.id(.form) + "/signin", ["way": "form", "values": ["email": "ann@example.com", "password": "x"]]))
    #expect(f.state == .connected && f.detail.hasPrefix("Connected: "))
    // A way with a nickname takes several accounts, each once; removing the last turns it off.
    let several = try #require(Extensions.bundled?.extensions.first { e in e.ways.contains { w in w.fields.contains { $0.name == "label" } } })
    let way = try #require(several.ways.first { w in w.fields.contains { $0.name == "label" } })
    let token = try #require(way.fields.first { $0.name != "label" })
    let value = token.pattern.contains("xoxp") ? "xoxp-" + String(repeating: "c1", count: 12) : String(repeating: "c", count: 24)
    let one = try Self.ext(Self.call(&d, "POST", several.id + "/signin", ["way": way.wire, "values": ["label": "work", token.name: value]]))
    #expect(one.accounts.map(\.label) == ["work"] && one.offers(Extension.Action.signin), "another account may be added")
    #expect(Self.code(Self.call(&d, "POST", several.id + "/signin", ["way": way.wire, "values": ["label": "work", token.name: value]]))?.1 == "bad_value")
    let gone = try Self.ext(Self.call(&d, "DELETE", several.id + "/accounts/work"))
    #expect(gone.state == .off && !gone.on && gone.accounts.isEmpty)
    #expect(Self.code(Self.call(&d, "DELETE", several.id + "/accounts/work"))?.0 == 404)
  }

  @Test func oauth2OpensTheBrowserThenConnects() throws {
    var d = Self.everyKind()
    let id = Self.id(.oauth2)
    let open = try Self.ext(Self.call(&d, "POST", id + "/signin", ["way": "oauth2"]))
    #expect(open.state == .connecting && open.login?.state == .openURL && open.login?.url?.scheme == "https")
    let got = try Self.call(&d, "GET", id + "/signin").get()
    #expect(SignIn(J(got)).login?.state == .openURL)
    let done = try Self.ext(Self.call(&d, "GET", id, at: Self.t0 + DemoExtensions.step))
    #expect(done.state == .connected && done.login == nil && done.accounts.count == 1)
    // Cancelled before the callback: nothing is signed in.
    var c = Self.everyKind()
    _ = Self.call(&c, "POST", id + "/signin", ["way": "oauth2"])
    #expect(SignIn(J(try Self.call(&c, "DELETE", id + "/signin").get())).login == nil)
    #expect(try Self.ext(Self.call(&c, "GET", id, at: Self.t0 + 60)).state == .off)
  }

  /// The owner's own client: 501 until it is built, and its setup checks 501 too; a way without one has no setup.
  @Test func anOwnerClientIsNotBuiltYet() throws {
    let owner = try #require(DemoExtensions.demos().first { $0.ways.contains(where: \.ownerClient) })
    var d = DemoExtensions(catalogue: [owner] + (Extensions.bundled?.extensions ?? []))
    #expect(Self.code(Self.call(&d, "POST", owner.id + "/signin", ["way": "oauth2"]))! == (501, "not_enabled"))
    #expect(Self.code(Self.call(&d, "POST", owner.id + "/signin/setup/client"))! == (501, "not_enabled"))
    let plain = try #require(Extensions.bundled?.extensions.first { $0.kind == .oauth2 })
    #expect(Self.code(Self.call(&d, "POST", plain.id + "/signin/setup/client"))?.0 == 400)
    #expect(try Self.ext(Self.call(&d, "POST", plain.id + "/signin", ["way": "oauth2"])).login?.state == .openURL, "an oauth2 way of its own is built")
    // everyKind builds it: its checks answer, an unknown one is 404.
    var e = Self.everyKind()   // and every kind built
    let oid = DemoExtensions.demos().last!.id
    #expect(try Self.ext(Self.call(&e, "POST", oid + "/signin/setup/redirects")).ways[0].checks.map(\.name) == ["client", "redirects", "apis"])
    #expect(Self.code(Self.call(&e, "POST", oid + "/signin/setup/nope"))?.0 == 404)
    #expect(try Self.ext(Self.call(&e, "POST", oid + "/signin", ["way": "oauth2"])).login?.state == .openURL)
  }

  @Test func aDeviceLinkShowsItsCodeThenAsksThenConnects() throws {
    var plain = DemoExtensions(catalogue: DemoExtensions.demos())
    #expect(Self.code(Self.call(&plain, "POST", Self.id(.deviceLink) + "/signin", ["way": "device-link"]))! == (501, "not_enabled"),
            "not built on the server: that block only")
    #expect(Self.code(Self.call(&plain, "POST", Self.id(.embeddedWeb) + "/signin", ["way": "embedded-web"]))! == (501, "not_enabled"))
    #expect(Self.code(Self.call(&plain, "POST", Self.id(.oauth2) + "/signin/setup/client"))?.0 == 400, "a setup check is 501 only for an owner client")
    var d = Self.everyKind()
    let id = Self.id(.deviceLink)
    let qr = try #require(try Self.ext(Self.call(&d, "POST", id + "/signin", ["way": "device-link"])).login)
    #expect(qr.state == .qr && qr.qr != nil && qr.link == DemoExtensions.demoLink && qr.input == nil)
    #expect(Self.code(Self.call(&d, "POST", id + "/signin/input", ["values": ["password": "x"]]))?.0 == 409, "nothing asked yet")
    let asks = try #require(try Self.ext(Self.call(&d, "GET", id, at: Self.t0 + DemoExtensions.step)).login)
    #expect(asks.state == .input && asks.input?.name == "password" && asks.input?.secret == true && asks.qr == nil && asks.link == nil)
    #expect(Self.code(Self.call(&d, "POST", id + "/signin/input", ["values": ["password": "  "]]))?.1 == "bad_value")
    let done = try Self.ext(Self.call(&d, "POST", id + "/signin/input", ["values": ["password": "invented"]], at: Self.t0 + 4))
    #expect(done.state == .connected && done.login == nil && done.accounts.count == 1)
  }

  @Test func anEmbeddedWebOpensItsPageThenConnects() throws {
    var d = Self.everyKind()
    let id = Self.id(.embeddedWeb)
    let open = try Self.ext(Self.call(&d, "POST", id + "/signin", ["way": "embedded-web"]))
    #expect(open.login?.state == .openURL && open.login?.url?.host() == "accounts.example.com")
    #expect(try Self.ext(Self.call(&d, "GET", id, at: Self.t0 + DemoExtensions.step)).state == .connected)
  }

  @Test func runsMemorySettingsAndBackupAsTheServer() throws {
    var d = Self.everyKind()
    let id = Self.id(.token)
    #expect(Self.code(Self.call(&d, "POST", id + "/run/sync"))?.0 == 409, "off: turn it on first")
    _ = Self.call(&d, "POST", id + "/signin", ["way": "token", "values": ["token": String(repeating: "d", count: 24)]])
    #expect(try Self.call(&d, "POST", id + "/run/sync", at: Self.t0 + 5).get()["ok"] as? Bool == true)
    let x = try Self.ext(Self.call(&d, "GET", id))
    #expect(x.runs[0].last == .init(at: Self.t0 + 5, ok: true) && x.runsNow.map(\.id) == ["sync"])
    #expect(Self.code(Self.call(&d, "POST", id + "/run/nope"))?.0 == 404)
    #expect(try Self.ext(Self.call(&d, "PUT", id, ["memory": ["on": true]])).memory?.on == true)
    #expect(Self.code(Self.call(&d, "PUT", id, ["settings": ["NOPE": "x"]]))?.1 == "not_its_setting")
    #expect(Self.code(Self.call(&d, "PUT", id, ["backup": ["on": true]]))! == (501, "not_enabled"))
    #expect(Self.code(Self.call(&d, "PUT", id, ["on": true, "memory": ["on": true]]))?.0 == 400, "one at a time")
    #expect(Self.code(Self.call(&d, "PUT", id, ["on": false]))?.0 == 400, "on while it is signed in")
    #expect(Self.code(Self.call(&d, "GET", "nope"))?.0 == 404)
    let summary = try Self.call(&d, "GET", id).get()
    #expect(ExtensionShape.extensionProblems(summary) == [] && summary["summary"] != nil)
  }

  /// Through the demo server as the app calls it: GET /api/v1/connect carries `extensions[]` beside the old fields,
  /// and an older server's has none.
  @Test func theDemoServerAnswersTheApp() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let c = try await demo.connections()
    let x = try #require(c.extensions)
    #expect(x.extensions.map(\.id) == (Extensions.bundled?.extensions.map(\.id) ?? []) + DemoExtensions.shown().map(\.id) && !x.isBundled && c.connections.count == 6)
    await demo.demoEveryKind(true)
    await demo.demoAllBuilt(true)
    #expect(try await demo.connections().extensions?.extensions.count
            == (Extensions.bundled?.extensions.count ?? 0) + DemoExtensions.shown().count + DemoExtensions.demos().count)
    let e = try await demo.startExtensionSignIn(Self.id(.oauth2), way: "oauth2")
    #expect(e.login?.state == .openURL)
    #expect(try await demo.extensionSignIn(Self.id(.oauth2)).login != nil)
    #expect(try await demo.cancelExtensionSignIn(Self.id(.oauth2)).login == nil)
    await demo.demoExtensions(false)
    #expect(try await demo.connections().extensions == nil)
  }
}
