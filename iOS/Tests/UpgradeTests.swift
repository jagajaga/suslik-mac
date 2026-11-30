// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Security
import Testing
import SuslikKit
@testable import Suslik

/// An update from the build testers have to this one keeps the same account and server, and draws his connections
/// the same (scripts/ios-upgrade.sh, against scripts/upgrade_gateway.py). Step "seed" runs in the previous build: it
/// signs in and opens Connections with that build's own code, and writes down what it showed. That build is then
/// replaced by this one on the same simulator, its data kept, and step "check" runs here. Off in every other run.
/// This file is the same in both builds: it uses only what both have.
nonisolated private let upgradeStep = ProcessInfo.processInfo.environment["UPGRADE_STEP"]
nonisolated private let upgradeServer = ProcessInfo.processInfo.environment["UPGRADE_SERVER"] ?? ""

@MainActor @Suite(.serialized) struct UpgradeTests {
  static var notes: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("upgrade-old-shown.json")
  }

  /// What Connections shows: each connection's state and accounts, each of his MCP servers' line.
  static func shown(_ c: Connections?) -> [String] {
    guard let c else { return ["nothing"] }
    return c.connections.map { "\($0.id) \($0.state.rawValue) \($0.accounts.map(\.email).joined(separator: ","))" }
      + (c.more?.custom ?? []).map { "custom \($0.id) \($0.name): \($0.host) · \($0.tools)" }
  }

  static func signIns(_ c: Connections?) -> [String] {
    (c?.connections ?? []).compactMap { x in x.login.map { "\(x.id) \($0.state.rawValue)" } }
  }

  static func gateway(_ path: String, _ method: String = "GET") async throws -> [String: Any] {
    var r = URLRequest(url: URL(string: upgradeServer + path)!)
    r.httpMethod = method
    let (d, _) = try await URLSession.shared.data(for: r)
    return try JSONSerialization.jsonObject(with: d) as? [String: Any] ?? [:]
  }

  static func connections(_ s: Session, load: Bool) async -> Connections? {
    let m = ConnectionsModel(backend: GatewayClient(server: s.server, token: s.token), cache: ConnectCache(server: s.server))
    if load { await m.load() }
    return m.list
  }

  @Test(.enabled(if: upgradeStep == "seed")) func seedInThePreviousBuild() async throws {
    SessionStore.clear()
    // As PhoneModel.signIn does.
    let s = try await GatewayClient(server: upgradeServer, token: nil).login(username: "tester", password: "not-a-password", totp: "123456", deviceName: "upgrade")
    SessionStore.save(s)
    let list = await Self.connections(s, load: true)
    #expect(list != nil)
    let seen: [String: Any] = ["server": s.server, "owner": s.ownerName, "token": s.token, "shown": Self.shown(list), "signIns": Self.signIns(list)]
    try FileManager.default.createDirectory(at: Self.notes.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: seen).write(to: Self.notes)
    #expect(SessionStore.load()?.token == s.token, "signed in, in the previous build")
    // A tester's app lives on after signing in; this test ends at once. The preferences daemon writes UserDefaults to
    // disk a moment later, so give it that moment, or the update finds no account the phone would have had.
    UserDefaults.standard.synchronize()
    try await Task.sleep(for: .seconds(5))
  }

  @Test(.enabled(if: upgradeStep == "check")) func theSameAccountAndServerAfterTheUpdate() async throws {
    let old = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Self.notes)) as? [String: Any])
    let oldShown = old["shown"] as? [String] ?? []
    #expect(oldShown.count == 6, "the previous build showed the three connections and three servers: \(oldShown)")

    // The account and the server, as the app opens them at launch.
    // Each half on its own, so a failure says which: the account in UserDefaults, the token in the Keychain.
    #expect(UserDefaults.standard.dictionary(forKey: "suslik.session.meta") != nil, "the account's meta is kept")
    var item: CFTypeRef?
    let found = SecItemCopyMatching([kSecClass: kSecClassGenericPassword, kSecAttrService: "me.jagajaga.suslik.mac",
                                     kSecAttrAccount: "device-token", kSecReturnData: true] as CFDictionary, &item)
    #expect(found == errSecSuccess, "the token is in the Keychain (\(found))")
    let s = try #require(SessionStore.load(), "still signed in after the update")
    #expect(s.server == old["server"] as? String)
    #expect(s.ownerName == old["owner"] as? String)
    #expect(s.token == old["token"] as? String)
    #expect(PhoneModel().currentServer == old["server"] as? String)

    // Used: a request of the app's own gateway reaches that server with that token.
    _ = try await PhoneModel.gateway(s).chats()
    #expect(try await Self.gateway("/__test/state")["lastAuth"] as? String == "Bearer \(s.token)")

    // The server away: Connections draws the previous build's saved copy as that build did.
    _ = try await Self.gateway("/__test/down", "POST")
    #expect(Self.shown(await Self.connections(s, load: false)) == oldShown)

    // Back: the same as before, sign-ins included; this build now keeps its own copy.
    _ = try await Self.gateway("/__test/up", "POST")
    let fresh = await Self.connections(s, load: true)
    #expect(Self.shown(fresh) == oldShown)
    #expect(Self.signIns(fresh) == old["signIns"] as? [String])

    // Away again: this build's own copy draws the same lines (without the sign-ins, which it never keeps).
    _ = try await Self.gateway("/__test/down", "POST")
    let kept = await Self.connections(s, load: false)
    #expect(Self.shown(kept) == oldShown)
    #expect(Self.signIns(kept).isEmpty)
    _ = try await Self.gateway("/__test/up", "POST")
  }
}
