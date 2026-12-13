import SwiftUI
import SuslikUI

// The chat text size's scale, its steps and the pinch are SuslikUI's (ChatTextSize.swift), the same on the iPhone.

// feature: chat.text_size
/// The View menu's text size items.
struct TextSizeCommands: Commands {
  @AppStorage(TextSize.key) private var scale = 1.0

  var body: some Commands {
    CommandGroup(after: .toolbar) {
      Divider()
      Button("Bigger") { scale = TextSize.bigger(scale) }
        .keyboardShortcut("+", modifiers: .command)
        .disabled(scale >= TextSize.range.upperBound)
      Button("Smaller") { scale = TextSize.smaller(scale) }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(scale <= TextSize.range.lowerBound)
      Button("Actual Size") { scale = 1 }
        .keyboardShortcut("0", modifiers: .command)
        .disabled(scale == 1)
      Divider()
    }
  }
}
