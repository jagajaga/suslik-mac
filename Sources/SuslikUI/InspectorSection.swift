import SwiftUI

/// A titled part of a page or sheet: its title in small capitals over its content (the Mac's inspector, its section
/// pages, and a Memory source's page on both Apple apps).
public struct InspectorSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  public init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) { self.title = String(localized: title); self.content = content() }
  /// A title that is data (a skill's name), shown as it is.
  @_disfavoredOverload public init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      content
    }
  }
}
