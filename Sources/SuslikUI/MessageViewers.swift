import SwiftUI
import SuslikKit

/// What a message's part opens whole over the chat: a code block, a table or a drawing (the shared CodeViewer, TableViewer
/// and DrawingViewer),
/// or the message itself to select in as one document. The iPhone's chat shows them as sheets; the Mac opens the
/// viewers in windows of their own (CodeWindow, TableWindow) and selects in its AppKit text.
public enum MessageViewer: Identifiable, Hashable, Sendable {
  case code(language: String, code: String)
  case table(MarkdownTable)
  case text(Message)
  case drawing(DrawingSource)

  public var id: String {
    switch self {
    case .code(let language, let code): "code-\(language)-\(code.hashValue)"
    case .table(let t): "table-\(t.hashValue)"
    case .text(let m): "text-\(m.chatId)-\(m.id)"
    case .drawing(let d): "drawing-\(d.hashValue)"
    }
  }
}

/// What is done with a message's file: Quick Look, the share sheet, or a copy saved in Files.
public enum MessageFileAction: Hashable, Sendable {
  case open, share, save
}

extension EnvironmentValues {
  /// Opens a viewer over the chat; nil where no chat is around (a message drawn for Export as Picture).
  @Entry public var openViewer: ((MessageViewer) -> Void)? = nil
  /// Opens, shares or saves one of a message's files, with its message's other files beside it in Quick Look; nil where
  /// nothing can (the export's picture).
  @Entry public var openMessageFile: ((Attachment, MessageFileAction) -> Void)? = nil
}
