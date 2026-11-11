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
guard let server = env["SUSLIK_SERVER"], let user = env["SUSLIK_USER"], let password = env["SUSLIK_PASSWORD"],
      let secret = env["SUSLIK_TOTP_SECRET"] else { print("set SUSLIK_SERVER, SUSLIK_USER, SUSLIK_PASSWORD, SUSLIK_TOTP_SECRET"); exit(2) }
let send = CommandLine.arguments.contains("--send")

let session: Session
do {
  session = try await GatewayClient(server: server, token: nil).login(username: user, password: password, totp: totp(secret), deviceName: "Mac check")
  step("sign in", true, "bot \(session.botName)")
} catch { step("sign in", false, "\(error)"); exit(1) }

let api = GatewayClient(server: server, token: session.token)
do { let c = try await api.chats(); step("chats", true, "\(c.count)") } catch { step("chats", false, "\(error)") }
do { let f = try await api.folders(); step("folders", true, "\(f.count)") } catch { step("folders", false, "\(error)") }

var hello = false
var reply: Message?
let stream = api.events()
let listener = Task {
  for try await ev in stream {
    switch ev {
    case .hello: hello = true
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
listener.cancel()
print("done")
