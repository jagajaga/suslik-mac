import Foundation

/// How a message from the server is folded into what the app holds (the Android engine's CatchUp rules).
public enum Merge {
  /// True when `incoming` carries no news over `held`: a streaming copy that is a prefix of what is shown, or a
  /// finished copy with the same text but fewer files (a catch-up page read just before the bot's file was added).
  public static func stale(held: Message?, incoming: Message) -> Bool {
    guard let held else { return false }
    if incoming.streaming {
      if !held.streaming { return held.text.hasPrefix(incoming.text) }
      return held.text.count > incoming.text.count && held.text.hasPrefix(incoming.text)
    }
    return !held.streaming && incoming.attachments.count < held.attachments.count && held.text == incoming.text
  }

  /// `held` (sorted by id) with `incoming` applied: new ids inserted in order, newer copies replace older ones.
  public static func apply(_ incoming: [Message], to held: [Message]) -> [Message] {
    var byId = Dictionary(uniqueKeysWithValues: held.map { ($0.id, $0) })
    for m in incoming where !stale(held: byId[m.id], incoming: m) { byId[m.id] = m }
    return byId.values.sorted { $0.id < $1.id }
  }

  /// Where catch-up starts: below the oldest message still streaming, else after the newest one held.
  public static func cursor(_ held: [Message]) -> Int64 {
    guard let last = held.last else { return 0 }
    if let firstStreaming = held.first(where: \.streaming) { return max(0, firstStreaming.id - 1) }
    return last.id
  }
}
