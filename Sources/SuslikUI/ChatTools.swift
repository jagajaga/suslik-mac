import SwiftUI
import SuslikKit

// feature: chats.picture, chat.export
/// A chat's own tools, the same on both apps: Export as Markdown…, New Picture, Use Emoji Only. The server does the
/// work (GET /chats/:id/export, POST /chats/:id/avatar…); each app shows the result its way: the Mac a save panel, the
/// iPhone the share sheet, and both say in an alert why one failed (`ChatTools.Failure`).
@MainActor public enum ChatTools {
  /// Why a tool did nothing: the alert's title and its plain reason.
  public struct Failure: Identifiable, Equatable {
    public let id = UUID()
    public let title: String
    public let reason: String
    public init(title: String, reason: String) { self.title = title; self.reason = reason }
  }

  /// New Picture needs a chat he may write in; Use Emoji Only a chat that has a picture.
  public static func canNewPicture(_ chat: Chat?) -> Bool { chat != nil && chat?.readOnly != true }
  public static func canUseEmoji(_ chat: Chat?) -> Bool { chat?.avatar.fileId != nil }

  /// The chat as the server writes it in Markdown, in a file of its own with the server's name (in a folder of its
  /// own under the temporary folder, so two exports of chats with the same title never meet).
  public static func exportFile(_ backend: Backend, chatId: Int64) async throws -> URL {
    let e = try await backend.exportChat(chatId: chatId)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("chat-export-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = try SafeFilePath.file(named: e.filename.isEmpty ? "Chat.md" : e.filename, in: dir)
    try Data(e.markdown.utf8).write(to: url, options: .atomic)
    return url
  }

  public static func newPicture(_ backend: Backend, chatId: Int64) async -> Failure? {
    do { try await backend.regenerateAvatar(chatId: chatId); return nil }
    catch { return Failure(title: String(localized: "No new picture"), reason: PlainReason.of(error)) }
  }

  public static func useEmoji(_ backend: Backend, chatId: Int64) async -> Failure? {
    do { try await backend.useEmojiAvatar(chatId: chatId); return nil }
    catch { return Failure(title: String(localized: "The picture was not changed"), reason: PlainReason.of(error)) }
  }

  public static func exportFailure(_ error: Error) -> Failure {
    Failure(title: String(localized: "The chat could not be exported"), reason: PlainReason.of(error))
  }
}

// feature: chats.picture, chat.export
/// The chat tools' menu items (the Mac's Chat menu, the iPhone's chat menu): one list, one set of titles and rules.
public struct ChatToolButtons: View {
  let chat: Chat?
  let export: () -> Void
  let newPicture: () -> Void
  let useEmoji: () -> Void

  public init(chat: Chat?, export: @escaping () -> Void, newPicture: @escaping () -> Void, useEmoji: @escaping () -> Void) {
    self.chat = chat; self.export = export; self.newPicture = newPicture; self.useEmoji = useEmoji
  }

  public var body: some View {
    #if os(macOS)
    Button("Export as Markdown…", action: export)
      .keyboardShortcut("e", modifiers: [.command, .shift])
      .disabled(chat == nil)
    Button("New Picture", action: newPicture)
      .disabled(!ChatTools.canNewPicture(chat))
    Button("Use Emoji Only", action: useEmoji)
      .disabled(!ChatTools.canUseEmoji(chat))
    #else
    Button(action: export) { Label("Export as Markdown…", systemImage: "square.and.arrow.up") }
      .disabled(chat == nil)
    Button(action: newPicture) { Label("New Picture", systemImage: "photo.badge.arrow.down") }
      .disabled(!ChatTools.canNewPicture(chat))
    Button(action: useEmoji) { Label("Use Emoji Only", systemImage: "face.smiling") }
      .disabled(!ChatTools.canUseEmoji(chat))
    #endif
  }
}
