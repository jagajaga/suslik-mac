import AppKit
import SwiftUI
import SuslikKit

// feature: chat.tables
/// A Markdown table in a reply (owner, 2026-11-11: "fix monospace things, they always поехавшие"): real columns, aligned
/// as the bot asked, when the table fits the reply's width; otherwise each row stacked ("Header: value") so nothing is
/// cut or squeezed, with Open Table for the whole table in a window of its own.
struct MarkdownTableView: View {
  let table: MarkdownTable

  var body: some View {
    ViewThatFits(in: .horizontal) {
      TableGrid(table: table)
      StackedTable(table: table)
    }
    .contextMenu { TableMenu(table: table) }
  }
}

/// Copy as Markdown / Copy as Text / Open Table: the same in the reply and in the window.
struct TableMenu: View {
  let table: MarkdownTable
  var body: some View {
    Button("Copy as Markdown") { Pasteboard.copy(table.markdown) }
    Button("Copy as Text (Tab-Separated)") { Pasteboard.copy(table.tsv) }
    Divider()
    Button("Open Table") { TableWindow.open(table) }
  }
}

enum Pasteboard {
  static func copy(_ s: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s, forType: .string)
  }
}

private extension MarkdownTable.Alignment {
  var horizontal: HorizontalAlignment { self == .right ? .trailing : self == .center ? .center : .leading }
}

/// Columns as wide as their widest cell, a rule under the header and between rows (as a table in Notes).
struct TableGrid: View {
  let table: MarkdownTable
  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
      GridRow {
        ForEach(Array(table.header.enumerated()), id: \.offset) { c, h in
          cell(h, column: c, font: .boldSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize), color: .labelColor)
        }
      }
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(Array(table.rows.enumerated()), id: \.offset) { r, row in
        if r > 0 { Divider().opacity(0.5).gridCellUnsizedAxes(.horizontal) }
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { c, v in
            cell(v, column: c, font: .preferredFont(forTextStyle: .body), color: .labelColor)
          }
        }
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .fixedSize(horizontal: true, vertical: false)
  }

  private func cell(_ s: String, column: Int, font: NSFont, color: NSColor) -> some View {
    let a = column < table.alignments.count ? table.alignments[column] : .none
    let text = Markdown.inline(s)
    // Numbers line up digit under digit.
    let f = a == .right ? NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: font.fontDescriptor.symbolicTraits.contains(.bold) ? .bold : .regular) : font
    return SelectableText(text: text, font: f, color: color)
      .fixedSize()
      .gridColumnAlignment(a.horizontal)
  }
}

/// Each row on its own: the first cell as a title, then "Header: value" lines; Open Table under them.
struct StackedTable: View {
  let table: MarkdownTable

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(table.rows.enumerated()), id: \.offset) { r, row in
        if r > 0 { Divider() }
        VStack(alignment: .leading, spacing: 3) {
          SelectableText(text: Markdown.inline(row.first ?? ""), font: .boldSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize))
          ForEach(Array(row.enumerated().dropFirst()), id: \.offset) { c, v in
            if !v.isEmpty { SelectableText(text: line(header: c < table.header.count ? table.header[c] : "", value: v)) }
          }
        }
      }
      Button { TableWindow.open(table) } label: {
        Label("Open Table", systemImage: "tablecells")
      }
      .controlSize(.small)
      .help("The whole table in a window: sort by any column, copy as Markdown")
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  /// "Header: value", the header in the secondary colour.
  private func line(header: String, value: String) -> AttributedString {
    var h = AttributedString(Markdown.plain(header) + ": ")
    h.foregroundColor = .secondary
    return h + Markdown.inline(value)
  }
}

/// A small window of Suslik's own (a table, a long code block): a titled, resizable window that stays until closed.
@MainActor
enum AuxWindow {
  private static var open: [NSWindow] = []

  static func show<V: View>(title: String, subtitle: String = "", size: CGSize, @ViewBuilder content: () -> V) {
    let host = NSHostingController(rootView: content())
    host.sceneBridgingOptions = [.toolbars, .title]
    let w = NSWindow(contentViewController: host)
    w.title = title
    w.subtitle = subtitle
    w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
    w.toolbarStyle = .unified
    w.setContentSize(size)
    w.isReleasedWhenClosed = false
    w.tabbingMode = .disallowed
    if let main = NSApp.mainWindow ?? NSApp.keyWindow {
      w.setFrameOrigin(NSPoint(x: main.frame.midX - w.frame.width / 2, y: main.frame.midY - w.frame.height / 2))
    } else { w.center() }
    // Closed ones go when the next opens (held until then: a window released while closing crashes).
    open.removeAll { !$0.isVisible }
    open.append(w)
    w.makeKeyAndOrderFront(nil)
  }

  /// The newest of these windows (screenshots capture it).
  static var front: NSWindow? { open.last }
}

// feature: chat.tables
/// The whole table: a real Table (columns sized by hand, sorted by a click on a header), Copy as Markdown in the toolbar.
struct TableWindow: View {
  let table: MarkdownTable
  @State private var order: [KeyPathComparator<TableRow>] = []
  @State private var selection = Set<Int>()

  struct TableRow: Identifiable {
    let id: Int
    let cells: [String]
    subscript(c: Int) -> String { c < cells.count ? cells[c] : "" }
    /// Sort key of a column: numbers by value ("€18,000", "31", "12%"), words by the Finder's order.
    func key(_ c: Int) -> SortKey { SortKey(Markdown.plain(self[c])) }
  }

  struct SortKey: Comparable {
    let text: String
    let number: Double?
    init(_ s: String) {
      text = s
      let digits = s.filter { $0.isNumber || $0 == "." || $0 == "-" || $0 == "−" }.replacingOccurrences(of: "−", with: "-")
      number = s.contains(where: \.isNumber) ? Double(digits) : nil
    }
    static func < (a: SortKey, b: SortKey) -> Bool {
      if let x = a.number, let y = b.number { return x < y }
      if (a.number == nil) != (b.number == nil) { return a.number != nil }
      return a.text.localizedStandardCompare(b.text) == .orderedAscending
    }
  }

  static func open(_ table: MarkdownTable) {
    let rows = table.rows.count == 1 ? "1 row" : "\(table.rows.count) rows"
    let width = min(1100, max(480, CGFloat(table.columns) * 170))
    let height = min(720, max(260, CGFloat(table.rows.count) * 24 + 120))
    AuxWindow.show(title: Markdown.plain(table.header.first ?? "Table"), subtitle: rows, size: CGSize(width: width, height: height)) {
      TableWindow(table: table)
    }
  }

  private var rows: [TableRow] {
    let all = table.rows.enumerated().map { TableRow(id: $0.offset, cells: $0.element) }
    return order.isEmpty ? all : all.sorted(using: order)
  }

  var body: some View {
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
          Pasteboard.copy(table.rows.enumerated().filter { ids.contains($0.offset) }.map { $0.element.map(Markdown.plain).joined(separator: "\t") }.joined(separator: "\n"))
        }
      }
    }
    .toolbar {
      ToolbarItemGroup {
        Button { Pasteboard.copy(table.markdown) } label: { Label("Copy as Markdown", systemImage: "doc.on.doc") }
          .help("Copy the table as Markdown")
        Button { Pasteboard.copy(table.tsv) } label: { Label("Copy as Text", systemImage: "tablecells") }
          .help("Copy as tab-separated text, for Numbers or Excel")
      }
    }
    .frame(minWidth: 360, minHeight: 200)
  }

  private func alignment(_ c: Int) -> Alignment {
    let a = c < table.alignments.count ? table.alignments[c] : .none
    return a == .right ? .trailing : a == .center ? .center : .leading
  }
}

extension TableWindow.TableRow {
  subscript(sortKey c: Int) -> TableWindow.SortKey { key(c) }
}

// feature: chat.code
/// A code block whole, as written: monospaced, never wrapped, scrolled sideways, with Copy (code lines that wrap in the
/// chat lose their shape; this is where they keep it).
struct CodeWindow: View {
  let language: String
  let code: String
  @State private var copied = false

  static func open(language: String, code: String) {
    let lines = code.components(separatedBy: "\n")
    let longest = lines.map(\.count).max() ?? 40
    let w = min(1100, max(520, CGFloat(longest) * 7.4 + 60))
    let h = min(760, max(220, CGFloat(lines.count) * 17 + 100))
    AuxWindow.show(title: language.isEmpty ? "Code" : language.capitalized,
                   subtitle: lines.count == 1 ? "1 line" : "\(lines.count) lines", size: CGSize(width: w, height: h)) {
      CodeWindow(language: language, code: code)
    }
  }

  var body: some View {
    ScrollView([.horizontal, .vertical]) {
      Text(code)
        .font(.system(size: 12.5, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize()
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .background(Color(nsColor: .textBackgroundColor))
    .toolbar {
      ToolbarItem {
        Button { Pasteboard.copy(code); copied = true } label: {
          Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .help("Copy the code")
      }
    }
    .frame(minWidth: 320, minHeight: 160)
  }
}
