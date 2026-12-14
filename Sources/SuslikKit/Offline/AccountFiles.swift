import Foundation

/// The files an account keeps on this device, in one folder (ResponseCache.accountDir): gone when it signs out.
public struct AccountFiles: Sendable {
  public let dir: URL
  public init(root: URL, session: Session) { dir = ResponseCache.accountDir(root: root, server: session.server, token: session.token) }
  public init(dir: URL) { self.dir = dir }
  /// The gateway's GET answers (ResponseCache).
  public var responses: URL { dir.appendingPathComponent("responses", isDirectory: true) }
  /// The Store's chats, folders, favourites and recent messages.
  public var store: URL { dir.appendingPathComponent("store.json") }
  /// Changes made offline, waiting for the server (ActionQueue).
  public var actions: URL { dir.appendingPathComponent("actions.json") }
  /// Memory source changes and actions waiting for the server, and the sources as last read (MemorySourceCache).
  public var memorySources: URL { dir.appendingPathComponent("memory-sources.json") }
  /// Contours' changes (review answers, marks, names, flags, floors, statements) waiting for the server (ContourQueue).
  public var contours: URL { dir.appendingPathComponent("contours.json") }
  /// Everything of this account on this device.
  public func remove() { try? FileManager.default.removeItem(at: dir) }
}
