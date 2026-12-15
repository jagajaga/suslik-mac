import SwiftUI

/// The circles screens' one action menu: "⋯" at the end of a card or row, its items the caller's. With a [header] it
/// opens by naming what it acts on and why ("Passkey · added 11 Dec: Sign-in refused: this passkey may have been
/// copied"). An action that ends something is `Button(role: .destructive)` inside it. CirclesTests'
/// theCirclesScreensHaveOneActionMenu fails when a screen builds its own.
public struct MoreMenu<Items: View>: View {
  let label: String
  let header: String?
  /// In a row of buttons (a card's Send, Edit, Deny, ⋯): as tall as the row, so its bezel is theirs to the pixel.
  let fillsRow: Bool
  let items: Items

  public init(_ label: String, header: String? = nil, fillsRow: Bool = false, @ViewBuilder items: () -> Items) {
    self.label = label
    self.header = header
    self.fillsRow = fillsRow
    self.items = items()
  }

  public var body: some View {
    Menu {
      if let header { Section(header) { items } } else { items }
    } label: {
      // the symbol set in text, so the button is as tall as the text buttons beside it (Send, Edit, Deny)
      Text(Image(systemName: "ellipsis")).accessibilityLabel(label).frame(maxHeight: fillsRow ? .infinity : nil)
    }
    .menuStyle(.button)
    .buttonStyle(.bordered)
    .menuIndicator(.hidden)
    .fixedSize(horizontal: true, vertical: !fillsRow)
  }
}
