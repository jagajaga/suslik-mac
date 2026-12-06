import CryptoKit
import Foundation

// feature: local_mcp.host
/// Whose a local tool is. A tool belongs to the account that added it: only that account's server is offered it, may
/// call it, and sees it, its settings and its call log in Settings ▸ Tools. An account is a user of one server:
/// `"<server.id>/<user.id>"` from GET /api/v1/me (the server's id is made once with its database, so a reinstalled
/// server at the same address is another account, and one server under two addresses is one). A server whose `/me`
/// has no `server.id` (older than it) is known by its address instead. Until the key is known, nothing is offered,
/// called or listed.
///
/// Not a security boundary: every account's tools run as the same macOS user, so a tool that reads files or runs
/// commands can read the tool file (every account's tokens), other accounts' logs and Firefox profiles.
public enum ToolAccount {
  /// The key for user [userId] of the server at [address] with id [serverId] (nil: an older server without one).
  public static func key(serverId: String?, userId: Int64, address: String) -> String? {
    if let s = serverId?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty { return "\(s)/\(userId)" }
    guard let a = Self.address(address) else { return nil }
    return "\(a)/\(userId)"
  }

  /// The address as an account's name for a server without an id: normalized, its host lowercased.
  /// "A.example/" → "https://a.example"; another port or path stays another.
  public static func address(_ server: String) -> String? {
    guard let n = ServerAddress.normalize(server), var c = URLComponents(string: n) else { return nil }
    c.host = c.host?.lowercased()
    return c.string
  }

  /// The account's folder under [root] (its call log): a hash of the key, so no address or id is in a path.
  public static func folder(_ key: String, root: URL) -> URL {
    let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    return root.appendingPathComponent("Accounts", isDirectory: true).appendingPathComponent(String(hash.prefix(16)), isDirectory: true)
  }
}

/// Who this device is signed in as, from GET /api/v1/me.
public struct AccountIdentity: Equatable, Sendable {
  /// The server's own id (`server.id`); nil from a server older than it.
  public var serverId: String?
  public var userId: Int64
  public init(serverId: String?, userId: Int64) { self.serverId = serverId; self.userId = userId }

  /// `{ user: { id }, server: { id } }`; nil without a user id.
  public static func parse(_ data: Data) -> AccountIdentity? {
    guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let user = o["user"] as? [String: Any], let id = (user["id"] as? NSNumber)?.int64Value else { return nil }
    let server = (o["server"] as? [String: Any])?["id"]
    let sid = (server as? String) ?? (server as? NSNumber)?.stringValue
    return AccountIdentity(serverId: sid, userId: id)
  }
}

/// A backend that can say who it is signed in as (the gateway; the demo cannot, so it is offered no tools).
public protocol IdentityBackend: Sendable {
  func me() async throws -> AccountIdentity
}

extension Session {
  /// This session's account for local tools; nil until GET /api/v1/me has answered once.
  public var toolAccount: String? { userId.flatMap { ToolAccount.key(serverId: serverId, userId: $0, address: server) } }
}

// feature: local_mcp.host
/// The owner's open questions about tools per account. Each is
/// built with the proposed answer; changing one constant here switches it.
public enum ToolOwnerChoices {
  /// 1. Tools saved before accounts (no owner) go to the first account whose server asks for tools (not the demo, the
  ///    server's owner). false: they stay every account's until someone moves them.
  public static let claimOldTools = true
  /// 2. Settings ▸ Tools offers "Move to This Account" for other accounts' tools.
  public static let offersMove = true
  /// 3. What goes with an account when it signs out or is removed from this Mac: its call log (proposed), its tools.
  public static let signOutRemoves: Set<SignOutPart> = [.callLog]
  /// 4. Another account's tools keep running while a different account is signed in. false: they stop, and only the
  ///    signed-in account's start.
  public static let runOtherAccountsTools = true
  /// 5. The call log from before accounts (it may mix several servers' chats) is deleted. false: it stays where it
  ///    is and no account shows it.
  public static let deleteSharedOldLog = false

  public enum SignOutPart: Sendable { case callLog, tools }
}
