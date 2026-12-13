import SwiftUI
import SuslikKit

// feature: chats.folders.rebuild
// Re-sort Chats with AI, the same on both apps (Android's folder menu "Re-sort chats with AI", no question first): the
// menu item, and while the server sorts and after it, a banner above the chat list (the folder suggestions' banner)
// saying so in ActionStatus's words, with Review… once it has suggested moves.

/// The menu item: the Mac's chat list menu and folder menu, the iPhone's folder menu.
public struct FoldersRebuildButton: View {
  let store: Store

  public init(store: Store) { self.store = store }

  public var body: some View {
    Button("Re-sort Chats with AI", systemImage: "arrow.triangle.2.circlepath") { Task { await store.rebuildFolders() } }
      .disabled(store.foldersRebuild?.isRunning == true)
      .help("Suslik sorts every chat into folders again and suggests the moves")
  }
}

/// Above the chat list while a Re-sort runs, and after it until closed: running since when, done with how many new
/// suggestions (Review… opens them), or why it failed.
public struct FoldersRebuildBanner: View {
  let store: Store
  let review: () -> Void

  public init(store: Store, review: @escaping () -> Void) { self.store = store; self.review = review }

  public var body: some View {
    if let r = store.foldersRebuild {
      SuggestionBanner(icon: Self.icon(r), title: String(localized: "Re-sort chats with AI"), detail: Self.status(r).text(),
                       detailLines: 3, busy: r.isRunning) {
        if case .done(let n) = r.phase, n > 0 {
          Button("Review…", action: review).buttonStyle(.borderedProminent)
        }
        if !r.isRunning {
          Button("Close") { store.closeFoldersRebuild() }.buttonStyle(.bordered)
        }
      }
      .contrastProbe("folders rebuild")
    }
  }

  static func icon(_ r: FoldersRebuild) -> String {
    if case .failed = r.phase { return "exclamationmark.triangle" }
    return "arrow.triangle.2.circlepath"
  }

  /// Its line in every app's words for an action (ActionStatus): never done before the server says it is.
  public static func status(_ r: FoldersRebuild) -> ActionStatus {
    switch r.phase {
    case .running: return .running(since: r.since)
    case .done(let n):
      return .done(at: r.at, result: n == 0 ? String(localized: "no new suggestions") : String(localized: "\(n) new folder suggestions"))
    case .failed(let reason): return .failed(at: r.at, reason: ActionStatus.reason(reason))
    }
  }
}
