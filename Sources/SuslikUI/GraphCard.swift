import SwiftUI

// feature: graphs
/// The section's card: a quiet filled rounded rectangle with a hairline, the app's card look (Pulse's lists, Data
/// Health's sources and issues). The Graphs views use this one, never their own (GraphsComponentGuardTests).
public struct GraphCard<Content: View>: View {
  public var padding: CGFloat = 14
  /// Under the pointer, on a card a click opens (Data health's sources, feature: memory.sources): a shade darker.
  public var lit = false
  @ViewBuilder public let content: Content
  public var body: some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(lit ? 0.08 : 0.04)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  public init(padding: CGFloat = 14, lit: Bool = false, @ViewBuilder content: () -> Content) {
    self.padding = padding
    self.lit = lit
    self.content = content()
  }
}
