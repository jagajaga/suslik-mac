import CoreGraphics
import Foundation

/// Drawings already laid out, by what they were made from: a message scrolled back to, a second message with the same
/// text and a repaint cost nothing. Colours are not part of it: they are filled in when a drawing is painted.
public enum DrawingCache {
  private final class Key: NSObject {
    let source: DrawingSource, width: CGFloat, fontScale: CGFloat
    init(_ s: DrawingSource, _ w: CGFloat, _ f: CGFloat) { source = s; width = w; fontScale = f }
    override var hash: Int { var h = Hasher(); h.combine(source); h.combine(width); h.combine(fontScale); return h.finalize() }
    override func isEqual(_ o: Any?) -> Bool {
      guard let o = o as? Key else { return false }
      return width == o.width && fontScale == o.fontScale && source == o.source
    }
  }

  private struct Store: @unchecked Sendable { let cache = NSCache<Key, Drawing>() }
  private static let store: Store = {
    let s = Store()
    s.cache.countLimit = 400
    return s
  }()

  /// The widest a drawing is.
  public static let maxWidth = DrawingLayout.maxWidth

  /// The finished drawings of [texts] laid out ahead, several at once, so the first look at each costs nothing. Any thread.
  public static func prepare(_ texts: [String], width: CGFloat, fontScale: CGFloat = 1) {
    let sources = texts.filter { $0.contains("```view") || $0.contains("```svg") }.flatMap { Markdown.blocks($0) }
      .compactMap { if case .drawing(let d) = $0 { d } else { nil } }
    guard !sources.isEmpty else { return }
    DispatchQueue.concurrentPerform(iterations: sources.count) { i in _ = drawing(sources[i], width: width, fontScale: fontScale) }
  }

  private static func key(_ s: DrawingSource, _ width: CGFloat, _ fontScale: CGFloat) -> Key {
    Key(s, min(DrawingLayout.maxWidth, (width * 2).rounded(.down) / 2), (fontScale * 100).rounded() / 100)
  }

  /// The drawing when it is there already.
  public static func ready(_ source: DrawingSource, width: CGFloat, fontScale: CGFloat = 1) -> Drawing? {
    store.cache.object(forKey: key(source, width, fontScale))
  }

  /// The drawing [width] wide, laid out now when it is not there. Ask off the main thread.
  public static func drawing(_ source: DrawingSource, width: CGFloat, fontScale: CGFloat = 1) -> Drawing {
    let k = key(source, width, fontScale)
    if let hit = store.cache.object(forKey: k) { return hit }
    let made = DrawingLayout.make(source, width: k.width, fontScale: k.fontScale)
    store.cache.setObject(made, forKey: k)
    return made
  }
}
