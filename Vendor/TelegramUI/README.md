# TelegramUI (vendored)

The chat's message list is a TGUIKit `TableView`, the UI kit of Telegram for macOS, for its scrolling.
These are copies of Telegram's own packages, kept at their relative paths so their
`Package.swift` files resolve each other as they do upstream, changed in one place only (below):

| Here | From | Commit |
| --- | --- | --- |
| `packages/TGUIKit`, `packages/ColorPalette`, `packages/Colors`, `packages/Strings`, `packages/KeyboardKey`, `packages/ObjcUtils` | [TelegramMessenger/telegram-macos](https://github.com/TelegramMessenger/telegram-macos) `packages/` | `4f71cdd5925c19f4174cae39412247feac3f73dc` (2026-11-16) |
| `submodules/telegram-ios/submodules/SSignalKit` | [TelegramMessenger/Telegram-iOS](https://github.com/TelegramMessenger/Telegram-iOS) `submodules/SSignalKit`, at the commit telegram-macos pins as its `submodules/telegram-ios` | `24638bc69bd083981b178dd1e7f921eebbf7fc46` |

Changed here: `packages/Strings/Sources/Strings/Strings.swift` lost `String.transformKeyboard`, an unused hand-written
Russian-to-English key table (2026-11-25); the app reads keyboard layouts from macOS instead (SuslikKit's KeyboardLayouts).

License: GNU General Public License v2.0 (`LICENSE`, from telegram-macos; Telegram-iOS is under the same license).
They build in Swift 5 language mode in their own packages; the app stays in Swift 6 mode.

To update: copy the same directories from newer commits of both repositories, change the commits above and take
`transformKeyboard` out of `Strings.swift` again.
