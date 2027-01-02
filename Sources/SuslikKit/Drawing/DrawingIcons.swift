import Foundation
import Synchronization

/// The icons a drawing may name: Lucide's line art (Resources/drawing/lucide.json: each name with its shapes, 24 by 24).
/// The file is large and a drawing names a few, so each is looked up in its bytes and kept.
enum DrawingIcons {
  private static let data: Data? = ShippedResources.url("drawing", "lucide.json").flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
  private struct Made: @unchecked Sendable { var icons: [String: DrawingNode?] = [:] }
  private static let made = Mutex(Made())

  /// The shapes of an icon; nil for a name nobody has.
  static func icon(_ name: String) -> DrawingNode? {
    let name = name.trimmingCharacters(in: .whitespaces).lowercased()
    guard !name.isEmpty, name.utf8.count <= 64, name.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }) else { return nil }
    return made.withLock { m in
      if let hit = m.icons[name] { return Unchecked(hit) }
      let art = shapes(name).map { DrawingParser.parse($0) }
      // Names a hostile text makes up must not fill the memory.
      if m.icons.count > 3000 { m.icons.removeAll() }
      m.icons[name] = art
      return Unchecked(art)
    }.value
  }

  /// An icon's markup as the file has it.
  static func shapes(_ name: String) -> String? {
    guard let data, let key = data.range(of: Data("\"\(name)\":\"".utf8)) else { return nil }
    var end = key.upperBound
    while end < data.endIndex, data[end] != UInt8(ascii: "\"") { end += data[end] == UInt8(ascii: "\\") ? 2 : 1 }
    guard end < data.endIndex else { return nil }
    return try? JSONDecoder().decode(String.self, from: data[(key.upperBound - 1)...end])
  }
}
