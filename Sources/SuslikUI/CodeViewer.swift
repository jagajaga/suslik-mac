import SwiftUI
import SuslikKit

// feature: chat.code
/// A code block whole, as the bot wrote it: monospaced, never wrapped, scrolled sideways and down, with Copy and Share
/// (code lines that wrap in a chat lose their shape; this is where they keep it). The Mac shows it in a window of its
/// own (CodeWindow), the iPhone in a sheet over the chat.
public struct CodeViewer: View {
  let language: String
  let code: String
  @State private var copied = false

  public init(language: String, code: String) {
    self.language = language
    self.code = code
  }

  /// The code's size: the Mac's window as it always was, a little larger on the iPhone's screen.
  static var size: CGFloat {
    #if os(macOS)
    12.5
    #else
    13
    #endif
  }

  public var body: some View {
    ScrollView([.horizontal, .vertical]) {
      Text(code)
        .font(.system(size: Self.size, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize()
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .background(Color.textPage)
    .accessibilityIdentifier("code.viewer")
    .toolbar {
      ToolbarItemGroup {
        ShareLink(item: code) { Label("Share", systemImage: "square.and.arrow.up") }
          .help("Share the code")
        Button { Platform.copy(code); copied = true } label: {
          Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .help("Copy the code")
      }
    }
  }
}
