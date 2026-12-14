import SwiftUI

/// The circles screens' one action menu: "⋯" at the end of a card or row, its items the caller's. With a [header] it
/// opens by naming what it acts on and why ("Passkey · added 11 Dec: Sign-in refused: this passkey may have been
/// copied"). An action that ends something is `Button(role: .destructive)` inside it. CirclesTests'
/// theCirclesScreensHaveOneActionMenu fails when a screen builds its own.
public struct MoreMenu<Items: View>: View {
  let label: String
  let header: String?
  let items: Items

  public init(_ label: String, header: String? = nil, @ViewBuilder items: () -> Items) {
    self.label = label
    self.header = header
    self.items = items()
  }

  public var body: some View {
    Menu {
      if let header { Section(header) { items } } else { items }
    } label: {
      Label(label, systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }
    .menuIndicator(.hidden)
    .fixedSize()
  }
}
