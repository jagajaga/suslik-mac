import AppKit
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: chat.export
/// One message exported from its menu (Export ▸ As Markdown… / As Picture…), the Mac's way: the shared file
/// (SuslikKit's MessageExport, SuslikUI's MessagePicture, the iPhone's too), then a save panel with its name, as the
/// whole chat's Export as Markdown… does (ChatToolsMac.export).
@MainActor
enum MessageExportMac {
  enum Kind { case markdown, picture }

  /// The Export submenu of a message's menu.
  static func menuItem(_ m: Message, chat: String?) -> NSMenuItem {
    let sub = NSMenu()
    sub.addItem(ClosureMenuItem(String(localized: "As Markdown…")) { save(m, chat: chat, as: .markdown) })
    sub.addItem(ClosureMenuItem(String(localized: "As Picture…")) { save(m, chat: chat, as: .picture) })
    let item = NSMenuItem(title: String(localized: "Export"), action: nil, keyEquivalent: "")
    item.submenu = sub
    return item
  }

  /// The file made, then the save panel (after the menu has closed).
  static func save(_ m: Message, chat: String?, as kind: Kind) {
    Task { @MainActor in
      let made = kind == .picture ? MessagePicture.file(m) : MessageExport.markdownFile(m, chat: chat)
      guard let file = made else {
        ChatToolsMac.fail(failure(String(localized: "The file could not be made.")))
        return
      }
      defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
      let panel = NSSavePanel()
      panel.nameFieldStringValue = file.lastPathComponent
      panel.allowedContentTypes = [kind == .picture ? UTType.png : (UTType(filenameExtension: "md") ?? UTType.plainText)]
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let url = panel.url else { return }
      do { try Data(contentsOf: file).write(to: url, options: .atomic) }
      catch { ChatToolsMac.fail(failure(PlainReason.of(error))) }
    }
  }

  static func failure(_ reason: String) -> ChatTools.Failure {
    ChatTools.Failure(title: String(localized: "The message could not be exported"), reason: reason)
  }
}
