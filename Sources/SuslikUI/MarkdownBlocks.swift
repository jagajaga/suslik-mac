import SwiftUI
import SuslikKit

// feature: chat.markdown
/// A bot reply's Markdown in SwiftUI text, every block of it: the iPhone's replies, notes and skills, and the picture
/// of a message both apps export (MessagePicture). The Mac's chat draws replies in its own AppKit text view (for its
/// selection); the blocks and the inline styles are SuslikKit's Markdown, the same on both.
public struct MarkdownBlocks: View {
  let text: String
  /// A code block and a table drawn by the caller instead (the iPhone's, which open whole in their viewers); nil draws
  /// them here, as the exported picture does.
  let code: ((String, String) -> AnyView)?
  let table: ((MarkdownTable) -> AnyView)?
  /// Still being written: its last line may be half of something (Markdown.blocks).
  let streaming: Bool

  public init(text: String, streaming: Bool = false, code: ((_ language: String, _ code: String) -> AnyView)? = nil, table: ((MarkdownTable) -> AnyView)? = nil) {
    self.text = text
    self.streaming = streaming
    self.code = code
    self.table = table
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // feature: chat.code, chat.tables, chat.long_messages
      // Every block of a reply, however long, in one message: code wrapped in monospace and tables drawn,
      // or the caller's blocks for them.
      ForEach(Array(Markdown.blocks(text, streaming: streaming).enumerated()), id: \.offset) { i, b in block(b, first: i == 0) }
    }
    // feature: chat.selection.text
    .textSelection(.enabled)
  }

  @ViewBuilder private func block(_ b: MarkdownBlock, first: Bool) -> some View {
    switch b {
    case .paragraph(let s):
      SourceText(Markdown.inline(s)).fixedSize(horizontal: false, vertical: true)
    case .heading(let level, let s):
      Text(Markdown.inline(s)).modifier(HeadingFont(level: level)).fixedSize(horizontal: false, vertical: true)
        .padding(.top, first ? 0 : MarkdownHeading.above(level) - 8)
        .accessibilityAddTraits(.isHeader)
    case .drawing(let d):
      DrawingBlock(source: d)
    case .code(let language, let text) where code != nil:
      code?(language, text)
    case .table(let t) where table != nil:
      table?(t)
    case .code(_, let code):
      // Wrapped, not scrolled sideways: no line is cut at the screen's edge.
      Text(code).font(.system(.footnote, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.quietFill))
    case .bullet(let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { _, i in
          HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); SourceText(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true) }
        }
      }
    case .numbered(let start, let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { n, i in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(start + n).").monospacedDigit()
            SourceText(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    case .quote(let s):
      SourceText(Markdown.inline(s)).foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 3) }
    case .rule:
      Divider().padding(.vertical, 6)
    case .table(let t):
      ScrollView(.horizontal, showsIndicators: false) {
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
          GridRow { ForEach(Array(t.header.enumerated()), id: \.offset) { _, h in Text(Markdown.inline(h)).bold() } }
          Divider()
          ForEach(Array(t.rows.enumerated()), id: \.offset) { _, r in
            GridRow { ForEach(Array(r.enumerated()), id: \.offset) { _, c in Text(Markdown.inline(c)) } }
          }
        }
        .font(.footnote)
        .padding(10)
      }
      .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.quietFill))
    }
  }
}

/// A heading's size and the space above it, in both apps: "#", "##" and "###" are three sizes, each larger than the text
/// under it (deeper ones are as the third).
public enum MarkdownHeading {
  /// Of the body text's size.
  public static func size(_ level: Int) -> CGFloat { level == 1 ? 1.5 : level == 2 ? 1.27 : 1.12 }
  /// Points from the text before it.
  public static func above(_ level: Int) -> CGFloat { level == 1 ? 20 : level == 2 ? 17 : 14 }
}

private struct HeadingFont: ViewModifier {
  let level: Int
  #if os(macOS)
  private let body17: CGFloat = 13
  #else
  @ScaledMetric(relativeTo: .body) private var body17: CGFloat = 17
  #endif
  func body(content: Content) -> some View { content.font(.system(size: body17 * MarkdownHeading.size(level), weight: .bold)) }
}
