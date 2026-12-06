import CryptoKit
import Foundation
import SuslikKit

// End-to-end check of the gateway client against a real server, for a throwaway test account:
//   SUSLIK_SERVER=… SUSLIK_USER=… SUSLIK_PASSWORD=… SUSLIK_TOTP_SECRET=<base32> swift run SuslikCheck [--send]
// Signs in, lists chats and folders, opens the live stream (hello), and with --send makes a chat, sends one
// message and waits for the streamed reply. Prints one line per step; exits 1 on the first failure.

func totp(_ base32: String, at date: Date = Date()) -> String {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
  var bits = 0, value = 0
  var key = [UInt8]()
  for ch in base32.uppercased() where ch != "=" {
    guard let i = alphabet.firstIndex(of: ch) else { continue }
    value = (value << 5) | i; bits += 5
    if bits >= 8 { key.append(UInt8((value >> (bits - 8)) & 0xFF)); bits -= 8 }
  }
  var counter = UInt64(date.timeIntervalSince1970 / 30).bigEndian
  let msg = Data(bytes: &counter, count: 8)
  let mac = Array(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: SymmetricKey(data: key)))
  let o = Int(mac[19] & 0x0F)
  let code = (Int(mac[o] & 0x7F) << 24 | Int(mac[o + 1]) << 16 | Int(mac[o + 2]) << 8 | Int(mac[o + 3])) % 1_000_000
  return String(format: "%06d", code)
}

func step(_ name: String, _ ok: Bool, _ detail: String = "") {
  print("\(ok ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : ": " + detail)")
  if !ok { exit(1) }
}

let env = ProcessInfo.processInfo.environment
let send = CommandLine.arguments.contains("--send")
let stepTwo = CommandLine.arguments.contains("--step2")
let cardCheck = CommandLine.arguments.contains("--card")

// "Run Suslik on this Mac" end to end, on a real Mac (LocalSetupCheck.swift):
//   E2E_AI_PROVIDER=openai SUSLIK_E2E_OPENAI_KEY=… SUSLIK_E2E_TS_AUTHKEY=… SUSLIK_FETCH_TOKEN=… swift run SuslikCheck --local-setup
//   (E2E_AI_PROVIDER=anthropic takes SUSLIK_E2E_ANTHROPIC_KEY instead)
if CommandLine.arguments.contains("--local-setup") { await runLocalSetupCheck(env) }

// Settings ▸ Secrets against a real server, through the app's own SecretsModel (feature: secrets.keys), with a
// throwaway software key instead of the Secure Enclave (no Touch ID without a screen session):
//   swift run SuslikCheck --secrets-keygen KEYFILE        a new P-256 key (hex, 0600); prints its public key (SPKI, base64)
//                                                         to set up from the server's shell: scripts/selfadmin devices add NAME KEY
//   SUSLIK_SERVER=… SUSLIK_TOKEN_FILE=… SUSLIK_SECRETS_KEY=KEYFILE swift run SuslikCheck --secrets
// Reads the three pages, then sets TEST_DUMMY_KEY (it must be in the panel's schema; it restarts nothing) to a random
// value, follows the apply, checks the last 4, replays the same signed change (409), and clears it. Prints no value.
if let i = CommandLine.arguments.firstIndex(of: "--secrets-keygen"), CommandLine.arguments.indices.contains(i + 1) {
  let k = P256.Signing.PrivateKey()
  let path = CommandLine.arguments[i + 1]
  guard FileManager.default.createFile(atPath: path, contents: Data(k.rawRepresentation.map { String(format: "%02x", $0) }.joined().utf8),
                                       attributes: [.posixPermissions: 0o600]) else { print("could not write \(path)"); exit(1) }
  print(SecretsOps.spki(x963: k.publicKey.x963Representation)!.base64EncodedString())
  exit(0)
}

final class FileKeySigner: SecretsSigner, @unchecked Sendable {
  let key: P256.Signing.PrivateKey
  private(set) var prompts = 0
  init(_ key: P256.Signing.PrivateKey) { self.key = key }
  func publicKey() async -> String? { SecretsOps.spki(x963: key.publicKey.x963Representation)?.base64EncodedString() }
  func ensureKey() async throws -> String { await publicKey()! }
  func sign(_ payload: String, reason: String) async throws -> String? {
    prompts += 1
    return try key.signature(for: Data(payload.utf8)).derRepresentation.base64EncodedString()
  }
  func forget() async {}
}

// feature: local_mcp.relay
// This Mac's local tools through the app's own host and bridge, Firefox first:
//   [SUSLIK_FIREFOX_APP=…/Firefox.app] [SUSLIK_FIREFOX_HEADLESS=1] swift run SuslikCheck --local-tools [--profile DIR | --separate]
//       runs Firefox MCP here and checks it alone: tools listed, example.com opened, its title read
//   SUSLIK_SERVER=… SUSLIK_TOKEN_FILE=… swift run SuslikCheck --local-tools --serve SECONDS [--profile DIR | --separate]
//       then offers the tools to that server on the live stream (an owner session) and answers the bot's calls
//   --profile DIR: "his own" profile: Firefox is opened with it and remote control (firefox-mcp --connect-existing);
//   --separate: firefox-mcp starts Firefox itself with a separate profile. --expect-reopen: Firefox is open with the profile
//   but without remote control; the check reopens it.
if CommandLine.arguments.contains("--local-tools") {
  let a = CommandLine.arguments
  func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil } }
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-local-tools-check-\(ProcessInfo.processInfo.processIdentifier)")
  let headless = env["SUSLIK_FIREFOX_HEADLESS"] == "1"
  let (host, bridgeBox) = await MainActor.run { () -> (LocalToolsHost, Box) in
    let h = LocalToolsHost(folder: folder)
    h.firefoxControl = ProcessFirefox(headless: headless)
    // The check's one tool has no owner and is every account's: the token's account in --serve, "check" before it.
    h.claimOldTools = false
    h.setAccount("check")
    return (h, Box())
  }
  let profile = value("--profile")
  await MainActor.run {
    host.add(LocalServerConfig(id: "firefox", name: "Firefox", firefox: FirefoxSettings(profilePath: a.contains("--separate") ? nil : profile,
                                                                                   profileName: profile == nil ? "Separate" : "check", headless: headless)), account: nil)
  }
  var running = false
  for _ in 0..<720 {
    let st = await MainActor.run { host.runtime["firefox"]?.status }
    if st == .running { running = true; break }
    if case .waiting(let why)? = st { step("firefox-mcp starts", false, why) }
    try? await Task.sleep(for: .milliseconds(250))
  }
  let logTail = await MainActor.run { host.runtime["firefox"]?.log.suffix(8).map(\.text).joined(separator: " | ") ?? "" }
  step("firefox-mcp starts", running, logTail)
  let tools = await MainActor.run { host.runtime["firefox"]?.tools.map(\.name) ?? [] }
  step("tools listed", tools.contains("navigate_page"), "\(tools.count): \(tools.joined(separator: ", "))")
  if a.contains("--expect-reopen") {
    // Firefox was started by hand without remote control: the bot is told to ask; Reopen brings it back with it.
    let refused = await host.call(server: "firefox", tool: "list_pages", arguments: .object([:]))
    step("a Firefox without remote control is not used", refused.isError && refused.text.contains("Reopen Firefox"), refused.text)
    do { try await host.reopenFirefox() } catch { step("reopen Firefox", false, error.localizedDescription) }
    let state = await MainActor.run { host.firefoxState }
    step("reopen Firefox", state == .ready, "\(state)")
  }
  if !a.contains("--serve") {
    let nav = await host.call(server: "firefox", tool: "navigate_page", arguments: .object(["url": .string("https://example.com")]))
    step("navigate to example.com", !nav.isError, String(nav.text.prefix(200)))
    let title = await host.call(server: "firefox", tool: "evaluate_script", arguments: .object(["function": .string("() => document.title")]))
    step("read the title", title.text.contains("Example Domain"), String(title.text.prefix(200)))
  } else {
    guard let server = env["SUSLIK_SERVER"], let file = env["SUSLIK_TOKEN_FILE"],
          let token = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
      print("set SUSLIK_SERVER and SUSLIK_TOKEN_FILE"); exit(2)
    }
    let api = GatewayClient(server: server, token: token)
    let seconds = Double(value("--serve") ?? "600") ?? 600
    // This token's account: the tool (every account's) is offered to it.
    guard let me = try? await api.me(), let account = ToolAccount.key(serverId: me.serverId, userId: me.userId, address: server) else {
      print("FAIL GET /api/v1/me did not say who this token is"); exit(1)
    }
    let log = await MainActor.run { () -> CallLog in
      let bridge = LocalToolsBridge(host: host, logRoot: folder)
      bridge.onSent = { m in
        if m["type"] as? String == "mcp.result" { print("     → result \(m["callId"] ?? "") error=\(m["isError"] ?? "") \(m["summary"] ?? "")") }
      }
      bridge.attach(source: api, backend: api, address: server, account: account, mayClaim: true)
      bridgeBox.bridge = bridge
      return bridge.log(for: account)
    }
    let serve = Task {
      while !Task.isCancelled {
        // The stream's connection, read at once: at its end the client no longer has it.
        let events = api.events()
        let connection = api.liveConnection
        do {
          for try await ev in events {
            switch ev {
            case .mcpHello: print("ok   live stream: the server takes this Mac's tools")
            case .mcpCall(let c): print("     ← call \(c.callId) \(c.server)/\(c.tool) \(c.arguments.data().count) bytes, chat \(c.chatTitle ?? "-")")
            case .mcpCancel: break
            default: continue
            }
            await MainActor.run { bridgeBox.bridge?.event(ev, from: api, on: connection) }
          }
        } catch { print("     live stream ended: \(error.localizedDescription); reconnecting") }
        await MainActor.run { bridgeBox.bridge?.event(.status(connected: false), from: api, on: connection) }
        try? await Task.sleep(for: .seconds(2))
      }
    }
    print("ok   serving for \(Int(seconds)) s")
    try? await Task.sleep(for: .seconds(seconds))
    serve.cancel()
    let entries = log.entries()
    print("ok   \(entries.count) calls: " + entries.map { "\($0.tool) \($0.ok ? "ok" : "failed") \($0.ms) ms" }.joined(separator: ", "))
  }
  await MainActor.run { host.stopAll() }
  try? await Task.sleep(for: .seconds(4))
  exit(0)
}

@MainActor final class Box { var bridge: LocalToolsBridge? }

/// Firefox for the check, as a plain process (no screen session here: headless).
struct ProcessFirefox: FirefoxControl {
  let headless: Bool
  private func pids() -> [Int32] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    p.arguments = ["-f", "Firefox.app/Contents/MacOS/firefox"]
    let out = Pipe(); p.standardOutput = out
    try? p.run(); p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
  }
  func isRunning() async -> Bool { !pids().isEmpty }
  func open(app: String, arguments: [String]) async throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: Firefox.binary(inApp: app))
    p.arguments = arguments + (headless ? ["--headless"] : [])
    p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run()
  }
  func quit(timeout: Double) async -> Bool {
    for pid in pids() { kill(pid, SIGTERM) }
    for _ in 0..<Int(timeout * 4) { if pids().isEmpty { return true }; try? await Task.sleep(for: .milliseconds(250)) }
    return false
  }
}

if CommandLine.arguments.contains("--secrets") {
  guard let server = env["SUSLIK_SERVER"], let file = env["SUSLIK_TOKEN_FILE"], let keyFile = env["SUSLIK_SECRETS_KEY"],
        let token = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty,
        let hex = try? String(contentsOfFile: keyFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
        let key = try? P256.Signing.PrivateKey(rawRepresentation: Data(stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) }))
  else { print("set SUSLIK_SERVER, SUSLIK_TOKEN_FILE and SUSLIK_SECRETS_KEY"); exit(2) }
  let api = GatewayClient(server: server, token: token)
  let signer = FileKeySigner(key)
  let model = SecretsModel(backend: api, signer: signer, pollEvery: 1.5, pollFor: 180)
  await model.load()
  let o = model.overview, pay = model.payments, sa = model.selfAdmin, problem = model.loadProblem
  step("overview", o != nil, o.map { "device \($0.deviceId), \($0.secrets.count) keys (\($0.secrets.filter(\.set).count) set), \($0.google.accounts.count) Google, \($0.slack.workspaces.count) Slack, \($0.devices.count) device keys" } ?? "\(String(describing: problem))")
  step("payments", pay != nil, pay.map { "card \($0.card != nil), on \($0.enabled), \($0.attempts.count) attempts" } ?? "")
  step("self-administration", sa != nil, sa.map { "published \($0.published), \($0.pending.count) waiting, \($0.grants.count) grants" } ?? "")
  step("this key is set up", model.enrolled, "key \(model.thisKeyId ?? "-")")
  guard let dummy = o?.key("TEST_DUMMY_KEY") else { step("TEST_DUMMY_KEY in the schema", false); exit(1) }
  step("TEST_DUMMY_KEY in the schema", true, "set \(dummy.set), restarts the assistant \(dummy.restartsAssistant)")
  // A value nobody has, made here and never printed.
  let value = "mac-check-" + (0..<16).map { _ in String("abcdefghijkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
  let entry = SecretEntry()
  entry.value = value
  let sent = await model.setSecret("TEST_DUMMY_KEY", from: entry, reason: "set TEST_DUMMY_KEY")
  let firstStatus = model.status
  step("set TEST_DUMMY_KEY (signed)", sent == .done, firstStatus.map { "\"\($0.message)\", apply \($0.apply?.state ?? "-")" } ?? "")
  step("the field is empty after sending", entry.value.isEmpty)
  for _ in 0..<150 where model.status?.working == true { try await Task.sleep(nanoseconds: 1_000_000_000) }
  let st = model.status
  step("applied", st?.apply?.state == "applied", st.map { "\($0.apply?.state ?? "-"): \($0.apply?.message ?? "")" } ?? "")
  let after = model.overview?.key("TEST_DUMMY_KEY")
  step("listed as set with its last 4", after?.set == true && after?.last4 == String(value.suffix(4)), "changed by \(after?.changedBy ?? "-")")
  // The same signed change again: the gateway takes a nonce once.
  let id = SecretsOps.newId()
  let payload = SecretsOps.payload(id: id, op: "secret.clear", args: ["key": "TEST_DUMMY_KEY"], ts: Int64(Date().timeIntervalSince1970 * 1000),
                                   nonce: SecretsOps.newNonce(), device: o!.deviceId)
  let sig = try await signer.sign(payload, reason: "")!
  let pub = await signer.publicKey()!
  let first = try await api.secretsChange(payload: payload, key: pub, sig: sig)
  step("clear TEST_DUMMY_KEY (signed)", first.ok, "\"\(first.message)\"")
  do {
    _ = try await api.secretsChange(payload: payload, key: pub, sig: sig)
    step("the same change again is refused", false)
  } catch {
    let p = SecretsProblem(error)
    step("the same change again is refused", p == .confirmAgain((error as? GatewayError)?.message ?? ""), "\((error as? GatewayError)?.status ?? 0): \(p.message)")
  }
  var cleared = first
  for _ in 0..<120 where cleared.apply.map({ !$0.finished }) ?? false {
    try await Task.sleep(nanoseconds: 1_500_000_000)
    cleared = try await api.secretsChangeState(id: id)
  }
  step("cleared and applied", cleared.apply?.state == "applied", cleared.apply?.message ?? "")
  await model.load()
  // The host drops a cleared TEST_DUMMY_KEY from the schema: gone or not set.
  step("listed as not set", model.overview?.key("TEST_DUMMY_KEY")?.set != true, model.overview?.key("TEST_DUMMY_KEY") == nil ? "no longer listed" : "listed, not set")
  step("one confirmation per change", signer.prompts == 2, "\(signer.prompts)")
  exit(0)
}

// --readonly with SUSLIK_SERVER and SUSLIK_TOKEN_FILE (a device token of the owner's account, 0600): reads only, and
// prints counts and statuses, never the owner's content.
if CommandLine.arguments.contains("--readonly") {
  guard let server = env["SUSLIK_SERVER"], let file = env["SUSLIK_TOKEN_FILE"],
        let token = try? String(contentsOfFile: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !token.isEmpty
  else { print("set SUSLIK_SERVER and SUSLIK_TOKEN_FILE"); exit(2) }
  let api = GatewayClient(server: server, token: token)
  let chats = (try? await api.chats()) ?? []
  step("chats", !chats.isEmpty, "\(chats.count), \(chats.filter { $0.avatar.fileId != nil }.count) with pictures, \(chats.filter { !$0.meetingIds.isEmpty }.count) about meetings")
  if let c = chats.first(where: { $0.avatar.fileId != nil }), let id = c.avatar.fileId {
    let d = try? await api.fileData(fileId: id)
    step("avatar picture", (d?.count ?? 0) > 1000, "\(d?.count ?? 0) bytes")
  }
  do { let f = try await api.folders(); step("folders", true, "\(f.folders.count) (\(f.suggestions.count) suggestions)") } catch { step("folders", false, "\(error)") }
  do { let f = try await api.favourites(limit: 50); step("favourites", true, "\(f.count)") } catch { step("favourites", false, "\(error)") }
  do {
    let f = try await api.files(kind: .all, query: "", chatId: nil, before: nil, limit: 30)
    step("files", true, "\(f.files.count) on the first page, more: \(f.next != nil)")
    if let next = f.next {
      let more = try await api.files(kind: .all, query: "", chatId: nil, before: next, limit: 30)
      step("files, next page", Set(more.files.map(\.id)).isDisjoint(with: f.files.map(\.id)), "\(more.files.count)")
    }
    let photos = try await api.files(kind: .photo, query: "", chatId: nil, before: nil, limit: 30)
    step("files, photos only", photos.files.allSatisfy { $0.kind == "photo" }, "\(photos.files.count)")
  } catch { step("files", false, "\(error)") }
  let carded = chats.prefix(15)
  var cards = 0
  for c in carded { cards += ((try? await api.messages(chatId: c.id, before: nil, limit: 50))?.messages.filter { $0.card != nil }.count ?? 0) }
  step("cards decode in recent history", true, "\(cards) in the newest pages of \(carded.count) chats")
  if let mid = chats.lazy.flatMap(\.meetingIds).first {
    do {
      let m = try await api.meeting(id: mid)
      step("meeting detail", !m.title.isEmpty, "\(m.speakers.count) speakers, \(m.keyPoints.count) key points, \(m.actions.count) actions, start \(m.start != nil)")
      if let pid = m.speakers.compactMap(\.person).first(where: { $0 != "owner" }) {
        let d = try await api.dossier(pid: pid)
        step("person dossier", d.status != "", "status \(d.status), \(d.dossier?.facts.count ?? 0) facts, \(d.contacts.count) contacts")
      } else { step("person dossier", true, "no named person in that meeting") }
    } catch { step("meeting detail", false, "\(error)") }
  } else { step("meeting detail", true, "no chat about a meeting") }
  var hello = false
  let t = Task { for try await ev in api.events() { if case .hello = ev { hello = true; break } } }
  for _ in 0..<50 where !hello { try await Task.sleep(nanoseconds: 100_000_000) }
  t.cancel()
  step("live stream hello", hello)
  exit(0)
}

guard let server = env["SUSLIK_SERVER"], let user = env["SUSLIK_USER"], let password = env["SUSLIK_PASSWORD"],
      let secret = env["SUSLIK_TOTP_SECRET"] else { print("set SUSLIK_SERVER, SUSLIK_USER, SUSLIK_PASSWORD, SUSLIK_TOTP_SECRET"); exit(2) }

let session: Session
do {
  session = try await GatewayClient(server: server, token: nil).login(username: user, password: password, totp: totp(secret), deviceName: "Mac check")
  step("sign in", true, "bot \(session.botName)")
  if let out = env["SUSLIK_TOKEN_OUT"] {  // for trying --readonly with a throwaway account
    FileManager.default.createFile(atPath: out, contents: Data(session.token.utf8), attributes: [.posixPermissions: 0o600])
  }
} catch { step("sign in", false, "\(error)"); exit(1) }

let api = GatewayClient(server: server, token: session.token)
do { let c = try await api.chats(); step("chats", true, "\(c.count)") } catch { step("chats", false, "\(error)") }
do { let f = try await api.folders(); step("folders", true, "\(f.folders.count) (\(f.suggestions.count) suggestions)") } catch { step("folders", false, "\(error)") }

var hello = false
var reply: Message?
var carded: Message?
let stream = api.events()
let listener = Task {
  for try await ev in stream {
    switch ev {
    case .hello: hello = true
    case .message(let m) where m.fromBot && !m.streaming && m.card != nil: carded = m
    case .message(let m) where m.fromBot && !m.streaming && m.text.contains("OK"): reply = m
    default: break
    }
  }
}
for _ in 0..<50 where !hello { try await Task.sleep(nanoseconds: 100_000_000) }
step("live stream hello", hello)

if send {
  let chat = try await api.createChat(title: "Mac client check")
  step("create chat", true, "id \(chat.id)")
  let m = try await api.send(chatId: chat.id, clientId: UUID().uuidString, text: "Reply with exactly: OK", fileIds: [], replyTo: nil)
  step("send", m.role == "user", "message \(m.id), delivery \(m.delivery ?? "-")")
  for _ in 0..<1200 where reply == nil { try await Task.sleep(nanoseconds: 100_000_000) }
  step("streamed reply", reply != nil, reply.map { "\"\($0.text.prefix(40))\"" } ?? "no reply in 120 s")
  let page = try await api.messages(chatId: chat.id, after: 0, limit: 50)
  step("catch-up page", page.messages.count >= 2, "\(page.messages.count) messages")
}
if stepTwo {
  // Files, favourites, forwarding (a send with an existing file id) and "chat about these" against the real API.
  let chats = try await api.chats()
  guard let chat = chats.first else { step("step 2 needs a chat (run --send first)", false); exit(1) }
  let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-check-\(Int(Date().timeIntervalSince1970)).txt")
  try Data("Suslik Mac check file\n".utf8).write(to: tmp)
  let file = try await api.upload(fileURL: tmp, mimeType: "text/plain")
  step("upload", !file.fileId.isEmpty, file.fileId)
  let sent = try await api.send(chatId: chat.id, clientId: UUID().uuidString, text: "Check file (no reply needed)", fileIds: [file.fileId], replyTo: nil)
  step("send with a file", sent.attachments.map(\.fileId) == [file.fileId], "message \(sent.id)")
  let all = try await api.files(kind: .all, query: "", chatId: nil, before: nil, limit: 20)
  step("files, all", all.files.contains { $0.fileId == file.fileId }, "\(all.files.count) files, next \(all.next ?? "-")")
  let docs = try await api.files(kind: .document, query: "suslik-check", chatId: chat.id, before: nil, limit: 20)
  step("files, kind + name + chat", docs.files.contains { $0.fileId == file.fileId && $0.chatId == chat.id && $0.from == "owner" })
  let photos = try await api.files(kind: .photo, query: "", chatId: chat.id, before: nil, limit: 20)
  step("files, photo filter leaves the text out", !photos.files.contains { $0.fileId == file.fileId })
  let bytes = try await api.fileData(fileId: file.fileId)
  step("file download", String(decoding: bytes, as: UTF8.self) == "Suslik Mac check file\n", "\(bytes.count) bytes")
  let starred = try await api.setFavourite(chatId: chat.id, messageId: sent.id, on: true)
  let favs = try await api.favourites(limit: 50)
  step("favourite on", starred.favourite && favs.contains { $0.chatId == chat.id && $0.message.id == sent.id })
  let unstarred = try await api.setFavourite(chatId: chat.id, messageId: sent.id, on: false)
  let favs2 = try await api.favourites(limit: 50)
  step("favourite off", !unstarred.favourite && !favs2.contains { $0.message.id == sent.id })
  let other = try await api.createChat(title: "Mac check, forward target")
  let fwd = try await api.send(chatId: other.id, clientId: UUID().uuidString, text: sent.text, fileIds: sent.attachments.map(\.fileId), replyTo: nil)
  step("forward (send the same file to another chat)", fwd.attachments.map(\.fileId) == [file.fileId], "chat \(other.id)")
  let key = "mac-check-\(chat.id)-\(other.id)"
  let merged = try await api.mergeChats([chat.id, other.id], clientKey: key)
  let again = try await api.mergeChats([chat.id, other.id], clientKey: key)
  step("chat about these", Set(merged.sourceChatIds) == [chat.id, other.id] && again.id == merged.id, "chat \(merged.id) \"\(merged.displayTitle)\"")
}
if cardCheck {
  // Ask the bot for a card (its suslik_card tool), answer it from here, and see it frozen with the answer.
  guard let chat = try await api.chats().first else { step("card check needs a chat", false); exit(1) }
  _ = try await api.send(chatId: chat.id, clientId: UUID().uuidString, text: """
    Test of the Mac app's cards: use your suslik_card tool to show me a buttons card titled "Mac card check"     with two options, Yes (id yes, primary) and No (id no). Say nothing else.
    """, fileIds: [], replyTo: nil)
  for _ in 0..<1800 where carded == nil { try await Task.sleep(nanoseconds: 100_000_000) }
  guard let m = carded, let card = m.card else { step("card arrives", false, "no card in 180 s"); exit(1) }
  step("card arrives", card.isOpen, "\(card.kind) \"\(card.title)\" options \(card.options.map(\.id))")
  let opt = card.options.first { $0.id == "yes" } ?? card.options[0]
  let r = try await api.answerCard(chatId: chat.id, cardId: card.id, clientId: UUID().uuidString,
                                   reply: CardReply(action: "option", option: opt.id), card: card)
  step("card answered", !r.card.isOpen && r.card.answer?.option == opt.id, "answer \"\(r.message.text)\" via \(r.card.answer?.via ?? "-")")
  do {
    _ = try await api.answerCard(chatId: chat.id, cardId: card.id, clientId: UUID().uuidString, reply: CardReply(action: "option", option: opt.id), card: card)
    step("second answer refused", false)
  } catch let e as GatewayError { step("second answer refused", e.status == 409, "\(e.status)") }
  let page = try await api.messages(chatId: chat.id, before: nil, limit: 10)
  step("history keeps the frozen card", page.messages.first { $0.id == m.id }?.card?.isOpen == false)
}
listener.cancel()
print("done")
