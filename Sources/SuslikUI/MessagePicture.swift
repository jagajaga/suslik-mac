import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import SuslikKit

// feature: chat.export
/// A message drawn for Export as Picture (ImageRenderer), the same on both apps: his in the accent bubble, the bot's
/// reply full width, on the page's background, the time under it. The Mac draws it in the light look (its own chat is
/// AppKit's text, which a renderer cannot draw).
public struct MessagePicture: View {
  let message: Message

  public init(message: Message) { self.message = message }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(message.fromBot ? "Суслик" : String(localized: "You")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if message.fromBot {
        MarkdownBlocks(text: message.text).environment(\.drawingPage, .pictureBackground).environment(\.drawingScale, 1)
      } else {
        HStack {
          Spacer(minLength: 40)
          Text(Markdown.inline(message.text))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.accentColor))
        }
      }
      Text(When.time(Date(timeIntervalSince1970: message.date))).font(.caption2).foregroundStyle(.secondary)
    }
    .padding(16)
    .frame(width: 390, alignment: .leading)
    .background(Color.pictureBackground)
  }
}

extension MessagePicture {
  /// The picture as PNG, [scale] pixels a point; nil when it could not be drawn.
  @MainActor public static func png(_ m: Message, scale: CGFloat = 3) -> Data? {
    #if os(macOS)
    let r = ImageRenderer(content: MessagePicture(message: m).environment(\.colorScheme, .light))
    #else
    let r = ImageRenderer(content: MessagePicture(message: m))
    #endif
    r.scale = scale
    guard let cg = r.cgImage else { return nil }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
  }

  /// The picture in a file of its own ("Message.png"), for the share sheet or the save panel.
  @MainActor public static func file(_ m: Message) -> URL? {
    png(m).flatMap { MessageExport.write($0, named: MessageExport.fileName(nil, ext: "png")) }
  }
}
