import CoreGraphics
import Foundation

// feature: chat.attach
/// One message is one bubble (owner: pictures and a file sent with text were "still separate" while the pictures,
/// the file and the text were drawn apart). His message with files and text, or with several files, is one bubble: the
/// pictures on top (one at its own shape, more as a grid of thumbnails), the file rows under them, the text last, one
/// time under the bubble. The sizes are fixed here, the same on the Mac and the iPhone, so the Mac's list can place the
/// bubble around its SwiftUI part before that is drawn.
public enum MessageBubble {
  /// The bubble's width.
  public static let width: CGFloat = 300
  /// Between the bubble's edge and the pictures and rows.
  public static let inset: CGFloat = 4
  /// Between pictures, between rows, and between the pictures and the first row.
  public static let gap: CGFloat = 4
  /// One file row's height.
  public static let fileRow: CGFloat = 48
  /// The corner of a picture and of a row inside the bubble (the bubble's own is 18).
  public static let innerRadius: CGFloat = 14
  /// One picture's height to width, at most and at least (a tall screenshot is a thumbnail, not a column).
  public static let tallest: CGFloat = 1.25
  public static let widest: CGFloat = 0.4

  /// The width inside the bubble's insets.
  public static var innerWidth: CGFloat { width - 2 * inset }

  /// A voice message: drawn by its own player, never in the bubble's rows.
  public static func isVoice(_ a: Attachment) -> Bool { a.mimeType.hasPrefix("audio/") && !a.missing }

  /// The pictures drawn on top, in the message's order (one no longer on the server is a row).
  public static func pictures(_ m: Message) -> [Attachment] { m.attachments.filter { $0.isImage && !$0.missing } }

  /// The files drawn as rows under the pictures, in the message's order.
  public static func files(_ m: Message) -> [Attachment] {
    m.attachments.filter { !($0.isImage && !$0.missing) && !isVoice($0) }
  }

  /// Whether [m] is drawn as one bubble: his, with pictures or files, and with text or more than one of them (a lone
  /// picture or file without text is drawn as itself).
  public static func applies(_ m: Message) -> Bool {
    guard !m.fromBot else { return false }
    let n = pictures(m).count + files(m).count
    return n > 0 && (!m.text.isEmpty || n > 1)
  }

  /// Where [pictures] go in a box [width] wide: one at its own shape (between [widest] and [tallest]), two or four as two
  /// columns of squares, others as three columns.
  public static func cells(_ pictures: [Attachment], width: CGFloat) -> [CGRect] {
    guard let first = pictures.first else { return [] }
    if pictures.count == 1 {
      let ratio = first.width > 0 && first.height > 0 ? CGFloat(first.height) / CGFloat(first.width) : 0.75
      return [CGRect(x: 0, y: 0, width: width, height: (width * min(tallest, max(widest, ratio))).rounded())]
    }
    let columns = pictures.count == 2 || pictures.count == 4 ? 2 : 3
    let side = ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
    return pictures.indices.map { i in
      CGRect(x: CGFloat(i % columns) * (side + gap), y: CGFloat(i / columns) * (side + gap), width: side, height: side)
    }
  }

  /// The pictures' height in a box [width] wide.
  public static func picturesHeight(_ pictures: [Attachment], width: CGFloat) -> CGFloat {
    cells(pictures, width: width).map(\.maxY).max() ?? 0
  }

  /// The height of the bubble's pictures and rows with the insets around them; the text, if any, goes under it.
  public static func mediaHeight(_ m: Message) -> CGFloat {
    let p = pictures(m), f = files(m)
    var h = inset + picturesHeight(p, width: innerWidth)
    if !p.isEmpty, !f.isEmpty { h += gap }
    if !f.isEmpty { h += CGFloat(f.count) * fileRow + CGFloat(f.count - 1) * gap }
    if m.text.isEmpty { h += inset }
    return h
  }
}
