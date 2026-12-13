import SwiftUI
import SuslikKit

// feature: chat.tables
/// A reply's table whole: every column at its own width, sorted by a click or tap on a header (numbers by value,
/// SuslikKit's TableSortKey), copied as Markdown or as tab-separated text. The Mac shows it in a window of its own
/// (TableWindow) as a real Table, its rows selected and copied; the iPhone in a sheet over the chat as a grid scrolled
/// both ways (a Table shows only its first column on an iPhone's narrow screen), with Share.
public struct TableViewer: View {
  let table: MarkdownTable
  #if os(macOS)
  @State private var order: [KeyPathComparator<TableRow>] = []
  @State private var selection = Set<Int>()
  #else
  /// The column the rows are sorted by (nil: as the bot wrote them), and which way.
  @State private var column: Int?
  @State private var ascending = true
  #endif

  public init(table: MarkdownTable) {
    self.table = table
  }

  struct TableRow: Identifiable {
    let id: Int
    let cells: [String]
    subscript(c: Int) -> String { c < cells.count ? cells[c] : "" }
    /// Sort key of a column: numbers by value ("€18,000", "31", "12%"), words by the Finder's order.
    subscript(sortKey c: Int) -> TableSortKey { TableSortKey(Markdown.plain(self[c])) }
  }

  public var body: some View {
    content
      .toolbar { ToolbarItemGroup { tools } }
  }

  @ViewBuilder private var tools: some View {
    #if os(macOS)
    Button { Platform.copy(table.markdown) } label: { Label("Copy as Markdown", systemImage: "doc.on.doc") }
      .help("Copy the table as Markdown")
    Button { Platform.copy(table.tsv) } label: { Label("Copy as Text", systemImage: "tablecells") }
      .help("Copy as tab-separated text, for Numbers or Excel")
    #else
    ShareLink(item: table.markdown) { Label("Share", systemImage: "square.and.arrow.up") }
    Menu {
      Button("Copy as Markdown", systemImage: "doc.on.doc") { Platform.copy(table.markdown) }
      Button("Copy as Text (Tab-Separated)", systemImage: "tablecells") { Platform.copy(table.tsv) }
    } label: {
      Label("Copy", systemImage: "doc.on.doc")
    }
    #endif
  }

  #if os(macOS)
  private var rows: [TableRow] {
    let all = table.rows.enumerated().map { TableRow(id: $0.offset, cells: $0.element) }
    return order.isEmpty ? all : all.sorted(using: order)
  }

  private var content: some View {
    Table(rows, selection: $selection, sortOrder: $order) {
      TableColumnForEach(0..<table.columns, id: \.self) { c in
        TableColumn(Markdown.plain(table.header[c]), sortUsing: KeyPathComparator(\TableRow.[sortKey: c])) { row in
          Text(Markdown.inline(row[c]))
            .monospacedDigit()
            .frame(maxWidth: .infinity, alignment: alignment(c))
            .help(Markdown.plain(row[c]))
        }
      }
    }
    .contextMenu(forSelectionType: Int.self) { ids in
      if !ids.isEmpty {
        Button(ids.count == 1 ? "Copy Row" : "Copy \(ids.count) Rows") {
          Platform.copy(table.rows.enumerated().filter { ids.contains($0.offset) }.map { MarkdownTable.rowText($0.element) }.joined(separator: "\n"))
        }
      }
    }
    .frame(minWidth: 360, minHeight: 200)
  }

  private func alignment(_ c: Int) -> Alignment {
    let a = c < table.alignments.count ? table.alignments[c] : .none
    return a == .right ? .trailing : a == .center ? .center : .leading
  }
  #else
  private var content: some View {
    ScrollView([.horizontal, .vertical]) {
      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 9) {
        GridRow {
          ForEach(0..<table.columns, id: \.self) { c in
            Button { sort(c) } label: {
              HStack(spacing: 4) {
                Text(Markdown.inline(table.header[c])).bold()
                if column == c {
                  Image(systemName: ascending ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                }
              }
              .fixedSize()
            }
            .buttonStyle(.plain)
            .gridColumnAlignment(horizontal(c))
            .accessibilityHint("Sorts the rows by this column")
          }
        }
        Divider().gridCellUnsizedAxes(.horizontal)
        ForEach(Array(table.rowsSorted(by: column, ascending: ascending).enumerated()), id: \.offset) { r, row in
          if r > 0 { Divider().opacity(0.5).gridCellUnsizedAxes(.horizontal) }
          GridRow {
            ForEach(0..<table.columns, id: \.self) { c in
              Text(Markdown.inline(c < row.count ? row[c] : "")).monospacedDigit().fixedSize()
            }
          }
        }
      }
      .font(.subheadline)
      .textSelection(.enabled)
      .padding(16)
    }
    .background(Color.textPage)
  }

  /// A tap on a header: sorted by it, then the other way, then as the bot wrote it.
  private func sort(_ c: Int) {
    if column != c {
      column = c
      ascending = true
    } else if ascending {
      ascending = false
    } else {
      column = nil
      ascending = true
    }
  }

  private func horizontal(_ c: Int) -> HorizontalAlignment {
    let a = c < table.alignments.count ? table.alignments[c] : .none
    return a == .right ? .trailing : a == .center ? .center : .leading
  }
  #endif
}
