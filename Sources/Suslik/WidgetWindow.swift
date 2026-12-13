import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.widgets
/// A widget (SuslikUI's WidgetBlock), large, in a window of its own.
enum WidgetWindow {
  @MainActor static func open(info: WidgetInfo, chatId: Int64, store: Store) {
    AuxWindow.show(title: info.title, subtitle: store.chat(chatId)?.displayTitle ?? "", size: CGSize(width: 720, height: 600)) {
      WidgetFullView(info: info, chatId: chatId, store: store)
    }
  }
}
