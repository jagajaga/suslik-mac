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

  public init(text: String, code: ((_ language: String, _ code: String) -> AnyView)? = nil, table: ((MarkdownTable) -> AnyView)? = nil) {
    self.text = text
    self.code = code
    self.table = table
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      // feature: chat.code, chat.tables, chat.long_messages
      // Every block of a reply, however long, in one message: code wrapped in monospace and tables drawn,
      // or the caller's blocks for them.
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, b in block(b) }
    }
    // feature: chat.selection.text
    .textSelection(.enabled)
  }

  @ViewBuilder private func block(_ b: MarkdownBlock) -> some View {
    switch b {
    case .paragraph(let s):
      Text(Markdown.inline(s)).fixedSize(horizontal: false, vertical: true)
    case .heading(let level, let s):
      Text(Markdown.inline(s)).font(level == 1 ? .title3.bold() : level == 2 ? .headline : .subheadline.bold())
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
          HStack(alignment: .firstTextBaseline, spacing: 6) { Text("•"); Text(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true) }
        }
      }
    case .numbered(let start, let items):
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(items.enumerated()), id: \.offset) { n, i in
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "\(start + n).").monospacedDigit()
            Text(Markdown.inline(i)).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
    case .quote(let s):
      Text(Markdown.inline(s)).foregroundStyle(.secondary)
        .padding(.leading, 10)
        .overlay(alignment: .leading) { Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 3) }
    case .rule:
      Divider()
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
