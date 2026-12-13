import Foundation

// Re-sort chats with AI (feature: chats.folders.rebuild; Android's folder menu "Re-sort chats with AI"): the server sorts
// every chat into folders again in the background (POST /api/v1/folders/rebuild) and suggests the moves, which then
// show where every folder suggestion shows. The apps say it is sorting until the server's folders say it is done
// (`building` false, by the `folders` event or a look now and then), then how many new suggestions it made; never
// "done" before that.

/// The last Re-sort he started: running since when, done with how many new suggestions, or why it failed.
public struct FoldersRebuild: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case running
    /// Done; [newSuggestions]: the suggestions it made that were not there before.
    case done(newSuggestions: Int)
    case failed(reason: String)
  }

  public var phase: Phase
  public var since: Date
  /// When it ended (done or failed).
  public var at: Date?
  /// The suggestions there before it (the new ones are counted against these).
  var before: Set<Int64>
  /// The server took it: from then on folders that are not `building` mean it is done.
  var accepted = false

  public var isRunning: Bool { phase == .running }
}

public extension Backend {
  func rebuildFolders() async throws -> FolderView { throw GatewayError(status: 501, message: "Re-sorting chats is not enabled") }
}

extension GatewayClient {
  public func rebuildFolders() async throws -> FolderView {
    let data = try await call(try request("api/v1/folders/rebuild", method: "POST", json: [String: Any]()))
    return FolderView.decode(try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:])
  }
}

extension Store {
  /// How often the folders are asked for while the server sorts (the `folders` event usually says it first), and for
  /// how long at most: after that the line stays "Running" (it is not known to be done) until an event says so.
  nonisolated static let rebuildLook: Duration = .seconds(5)
  nonisolated static let rebuildLookFor: Duration = .seconds(600)

  /// Re-sort chats with AI. One at a time: a second while one runs does nothing.
  public func rebuildFolders() async {
    guard foldersRebuild?.isRunning != true else { return }
    foldersRebuild = FoldersRebuild(phase: .running, since: Date(), before: Set(suggestions.map(\.id)))
    do {
      let v = try await backend.rebuildFolders()
      foldersRebuild?.accepted = true
      apply(.folders(v))
    } catch {
      foldersRebuild?.phase = .failed(reason: PlainReason.of(error))
      foldersRebuild?.at = Date()
      return
    }
    let clock = ContinuousClock()
    let end = clock.now.advanced(by: Self.rebuildLookFor)
    while foldersRebuild?.isRunning == true, clock.now < end, !Task.isCancelled {
      try? await Task.sleep(for: Self.rebuildLook)
      guard foldersRebuild?.isRunning == true else { break }
      if let v = try? await backend.folders() { apply(.folders(v)) }
    }
  }

  /// The Re-sort's line closed (its banner's Close): nothing more is said about it.
  public func closeFoldersRebuild() {
    if foldersRebuild?.isRunning != true { foldersRebuild = nil }
  }

  /// The server's folders: once it no longer sorts, the Re-sort is done, with the suggestions it added.
  func noteFoldersRebuild(_ v: FolderView) {
    guard var r = foldersRebuild, r.isRunning, r.accepted, !v.building else { return }
    r.phase = .done(newSuggestions: Set(v.suggestions.map(\.id)).subtracting(r.before).count)
    r.at = Date()
    foldersRebuild = r
  }
}
