import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.tables
/// A Markdown table in a reply (owner: "fix monospace things, they always поехавшие"): real columns, aligned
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
/// The whole table in a window of its own: SuslikUI's TableViewer (a real Table, columns sized by hand, sorted by a
/// click on a header, Copy as Markdown in the toolbar), the same viewer the iPhone opens in a sheet.
@MainActor
enum TableWindow {
  static func open(_ table: MarkdownTable) {
    let rows = String(localized: "\(table.rows.count) rows")
    let width = min(1100, max(480, CGFloat(table.columns) * 170))
    let height = min(720, max(260, CGFloat(table.rows.count) * 24 + 120))
    AuxWindow.show(title: Markdown.plain(table.header.first ?? "Table"), subtitle: rows, size: CGSize(width: width, height: height)) {
      TableViewer(table: table)
    }
  }
}

// feature: chat.markdown
/// A drawing of an answer in a window of its own: SuslikUI's DrawingViewer, which zooms, the same viewer the iPhone opens
/// over its screen.
@MainActor
enum DrawingWindow {
  static func open(_ source: DrawingSource) {
    let d = DrawingCache.drawing(source, width: DrawingCache.maxWidth, fontScale: 1)
    let room = NSScreen.main?.visibleFrame.height ?? 800
    AuxWindow.show(title: d.title.isEmpty ? String(localized: "Drawing") : d.title,
                   size: CGSize(width: DrawingCache.maxWidth + 40, height: min(room - 80, max(260, d.size.height + 92)))) {
      DrawingViewer(source: source).frame(minWidth: 320, minHeight: 200)
    }
  }
}

// feature: chat.code
/// A code block whole, in a window of its own: SuslikUI's CodeViewer (monospaced, never wrapped, scrolled sideways,
/// Copy and Share), the same viewer the iPhone opens in a sheet.
@MainActor
enum CodeWindow {
  static func open(language: String, code: String) {
    let lines = code.components(separatedBy: "\n")
    let longest = lines.map(\.count).max() ?? 40
    let w = min(1100, max(520, CGFloat(longest) * 7.4 + 60))
    let h = min(760, max(220, CGFloat(lines.count) * 17 + 100))
    AuxWindow.show(title: language.isEmpty ? "Code" : language.capitalized,
                   subtitle: String(localized: "\(lines.count) lines"), size: CGSize(width: w, height: h)) {
      CodeViewer(language: language, code: code)
        .frame(minWidth: 320, minHeight: 160)
    }
  }
}
