import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.code, chat.tables, chat.selection.text, chat.selection.document
// iOS only: the sheets a message's parts open over the iPhone's conversation: the shared CodeViewer and TableViewer
// (the Mac opens the same two in windows of their own) and Select Text (the Mac selects in its AppKit text itself).
struct ChatViewers: ViewModifier {
  let store: Store
  let chatId: Int64
  @State private var shown: MessageViewer?

  func body(content: Content) -> some View {
    content
      .environment(\.openViewer) { shown = $0 }
      .sheet(item: Binding(get: { full == nil ? shown : nil }, set: { shown = $0 })) { v in sheet(v) }
      // feature: chat.markdown
      // A drawing is looked at over the whole screen.
      .fullScreenCover(item: Binding(get: { full }, set: { shown = $0 })) { v in sheet(v) }
      .task(id: chatId) { await demo() }
  }

  private var full: MessageViewer? { if case .drawing? = shown { shown } else { nil } }

  @ViewBuilder private func sheet(_ v: MessageViewer) -> some View {
    switch v {
    case .code(let language, let code):
      NavigationStack {
        CodeViewer(language: language, code: code)
          .navigationTitle(CodeBlockInfo.title(language: language))
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { shown = nil } } }
      }
    case .table(let t):
      NavigationStack {
        TableViewer(table: t)
          .navigationTitle(Markdown.plain(t.header.first ?? String(localized: "Table")))
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { shown = nil } } }
      }
    case .drawing(let d):
      NavigationStack {
        DrawingViewer(source: d)
          .navigationTitle(d.title)
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { shown = nil } } }
      }
    case .text(let m):
      MessageTextReader(message: m, backend: store.backend, selectAll: PhoneLaunch.current.screen == "reply-select")
    }
  }

  /// "reply-drawing-2", "-4": that answer of the chat, from its first line (feature: chat.markdown).
  static func focusDemoMessage(in chat: Int64) {
    guard let last = PhoneLaunch.current.screen?.split(separator: "-").last, let message = Int64(last) else { return }
    ChatScreen.focus[chat] = message
  }

  /// The chat a reply capture opens (demo only): the budget chat's code and tables, the trip's reply with pictures,
  /// Chat B's spreadsheet. Nil for any other screen.
  static func demoChat(_ screen: String?) -> Int64? {
    switch screen {
    case "reply-blocks"?, "reply-code"?, "reply-table"?: return 110
    case "reply-select"?, "reply-picture"?: return 102
    case "reply-file"?: return 104
    case "reply-drawing"?, "reply-drawing-2"?, "reply-drawing-4"?, "reply-drawing-open"?: return DemoBackend.drawingsChatId
    default: return nil
    }
  }

  /// The captures (demo only): "reply-code" the budget chat's long command opened whole, "reply-table" its wide table,
  /// "reply-select" the trip's reply (its two pictures and its words) in Select Text with everything selected.
  /// "reply-picture" and "reply-file" are OpensMessageFiles'.
  private func demo() async {
    guard let screen = PhoneLaunch.current.screen, screen.hasPrefix("reply-"), store.backend is DemoBackend else { return }
    try? await Task.sleep(for: .milliseconds(900))
    let replies = store.timeline(chatId).filter(\.fromBot)
    let blocks = replies.flatMap { Markdown.blocks($0.text) }
    switch screen {
    case "reply-code":
      for b in blocks {
        if case .code(let language, let code) = b { shown = .code(language: language, code: code); break }
      }
    case "reply-table":
      for b in blocks.reversed() {
        if case .table(let t) = b { shown = .table(t); break }
      }
    case "reply-drawing-open":
      for b in blocks.reversed() {
        if case .drawing(let d) = b { shown = .drawing(d); break }
      }
    case "reply-select":
      if let m = replies.last(where: { $0.attachments.contains(where: \.isImage) }) { shown = .text(m) }
    default:
      break
    }
  }
}
