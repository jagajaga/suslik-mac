import SwiftUI
import SuslikKit

// feature: files.sort_search
/// Sort ▾: the column and its direction (Finder's "Sort By"), the same menu in the Mac's Files bar and the iPhone's
/// Files toolbar (where it shows as its symbol).
public struct FilesSortMenu: View {
  @Bindable var model: FilesModel

  public init(model: FilesModel) { self.model = model }

  public var body: some View {
    Menu {
      Picker("Sort By", selection: Binding(get: { model.sort.field }, set: { model.sort = FileSort($0) })) {
        ForEach(FileSort.Field.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.inline)
      Picker("Order", selection: $model.sort.ascending) {
        Text(model.sort.orderTitles.descending).tag(false)
        Text(model.sort.orderTitles.ascending).tag(true)
      }
      .pickerStyle(.inline)
    } label: {
      Label(model.sort.field.title, systemImage: "arrow.up.arrow.down")
    }
    .fixedSize()
    .help("Sort files")
    .accessibilityIdentifier("files.sort")
  }
}
