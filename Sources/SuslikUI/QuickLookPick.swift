import Foundation
import SuslikKit

// feature: chat.files
/// What Quick Look shows after a click: the clicked file, found by its own id, with the others that loaded beside it.
/// Never the n-th of a shorter list (a picture that failed to load moved every later click onto the next picture),
/// never the first of a selection when another of its files was clicked, and never an older, slower click's file once
/// a newer click came.
public enum QuickLookPick {
  /// [loaded]: the files that did load, in order. Nil when the clicked one did not (there is nothing right to show).
  public static func pick<ID: Equatable>(clicked: ID, loaded: [(id: ID, url: URL)]) -> (items: [URL], shown: URL)? {
    guard let shown = loaded.first(where: { $0.id == clicked })?.url else { return nil }
    return (loaded.map(\.url), shown)
  }

  /// The files a Quick Look of [clicked] shows: the selection when he clicked one of the files it still lists, else the
  /// clicked file alone. Matched by id: a reload that changed the clicked file (its date, its name) keeps it the one shown.
  public static func group<T: Identifiable>(clicked: T, selected: [T]) -> [T] {
    selected.count > 1 && selected.contains(where: { $0.id == clicked.id }) ? selected : [clicked]
  }

  /// Where [clicked] is in [group], by id.
  public static func index<T: Identifiable>(of clicked: T, in group: [T]) -> Int? {
    group.firstIndex { $0.id == clicked.id }
  }

  /// A message's files for Quick Look, each downloaded once (the shared FileCache; a waiting message's own files are read
  /// where they are), the clicked one shown.
  @MainActor public static func load(_ attachments: [Attachment], clicked fileId: String, backend: Backend) async -> (items: [URL], shown: URL)? {
    var loaded: [(id: String, url: URL)] = []
    for a in attachments where !a.missing {
      if let u = try? await FileCache.shared.url(for: a, backend: backend) { loaded.append((a.fileId, u)) }
    }
    return pick(clicked: fileId, loaded: loaded)
  }
}

/// The latest Quick Look click of one view: a slower, older click's file is dropped when it lands.
public struct QuickLookRequests: Sendable {
  public private(set) var latest = 0
  public init() {}
  /// A new click; its number is the latest until the next one.
  public mutating func begin() -> Int { latest &+= 1; return latest }
  public func isLatest(_ n: Int) -> Bool { n == latest }
}
