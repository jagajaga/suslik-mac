import SwiftUI

/// A card's or a page's buttons: side by side where they fit, else one under the other, each at its own size. A bare
/// HStack short of room squeezed a prominent button's bezel to its label (the new Suslik's "Choose Who It Belongs To"
/// had 5.5 points each side of its label beside Dismiss's 13, at 900 points wide); here every button keeps the
/// padding the system gives it, so a primary and a secondary button side by side look the same size. The Circles
/// family's views use this, never an HStack of their own (ButtonRowGuardTests).
public struct ButtonRow<Content: View>: View {
  public var spacing: CGFloat = 8
  @ViewBuilder public let content: Content

  public init(spacing: CGFloat = 8, @ViewBuilder content: () -> Content) {
    self.spacing = spacing
    self.content = content()
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: spacing) { content.fixedSize() }
      VStack(alignment: .leading, spacing: spacing) { content.fixedSize() }
    }
  }
}
