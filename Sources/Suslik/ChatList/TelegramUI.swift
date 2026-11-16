import AppKit
import TGUIKit

/// What TGUIKit expects of the app around it before its first view is made.
@MainActor
enum TelegramUI {
  private static var prepared = false

  /// TGUIKit's default theme force-unwraps a few icons from Telegram's asset catalogue (search field, quote, menu); the
  /// chat list draws none of them, so empty stand-ins are registered under those names.
  static func prepare() {
    guard !prepared else { return }
    prepared = true
    for name in ["Icon_SearchField", "Icon_SearchClear", "Icon_Quote", "Icon_Quote_Collapse", "Icon_Quote_Expand", "Icon_Pip_Close",
                 "Icon_Menu_Selected", "Icon_Menu_More", "Icon_NavigationBack", "Icon_MessageFile", "Icon_CopyCode", "Icon_EmojiLock",
                 "textSpeckle_Normal"] where NSImage(named: name) == nil {
      let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in true }
      image.setName(name)
    }
  }
}

/// Main-thread state handed across threads in one piece (its owner makes sure only one thread uses it at a time).
struct Unchecked<T>: @unchecked Sendable {
  let value: T
  init(_ value: T) { self.value = value }
}
