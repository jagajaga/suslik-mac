import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.code
// iOS only: a code block in the iPhone's SwiftUI reply (the Mac's is part of its AppKit text, MessageDocument): its
// lines at their real width in monospace, scrolled sideways when they are longer than the screen, never wrapped; the
// language, Copy, and the whole block opened in the shared CodeViewer.
struct ReplyCodeBlock: View {
  let language: String
  let code: String
  @Environment(\.openViewer) private var openViewer
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 14) {
        Text(language.isEmpty ? "code" : language).foregroundStyle(.secondary)
        Spacer(minLength: 0)
        if let openViewer {
          Button { openViewer(.code(language: language, code: code)) } label: {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
          }
          .accessibilityLabel("Open Code")
        }
        Button {
          Platform.copy(code)
          copied = true
          Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
        } label: {
          Image(systemName: copied ? "checkmark" : "doc.on.doc")
        }
        .accessibilityLabel(copied ? "Copied" : "Copy Code")
      }
      .font(.caption)
      .buttonStyle(.borderless)
      .padding(.horizontal, 10).padding(.top, 7).padding(.bottom, 3)
      // Short lines as they are; longer ones scroll sideways inside the block (a line wrapped loses its shape).
      ViewThatFits(in: .horizontal) {
        lines
        ScrollView(.horizontal) { lines }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    .contextMenu {
      Button("Copy Code", systemImage: "doc.on.doc") { Platform.copy(code) }
      if let openViewer {
        Button("Open Code", systemImage: "arrow.up.left.and.arrow.down.right") { openViewer(.code(language: language, code: code)) }
      }
    }
  }

  private var lines: some View {
    Text(code).font(.system(.footnote, design: .monospaced))
      .fixedSize()
      .padding(.horizontal, 10).padding(.bottom, 10)
  }
}

// feature: chat.tables
// iOS only: a table in the iPhone's SwiftUI reply (the Mac's is part of its AppKit text, DocumentTable): real columns
// when they fit the reply's width, else each row stacked ("Header: value") so nothing is cut or squeezed; a tap, its
// menu or Open Table shows it whole in the shared TableViewer.
struct ReplyTable: View {
  let table: MarkdownTable
  @Environment(\.openViewer) private var openViewer

  var body: some View {
    ViewThatFits(in: .horizontal) {
      columns
      stacked
    }
    .contentShape(Rectangle())
    .onTapGesture { openViewer?(.table(table)) }
    .contextMenu {
      Button("Copy as Markdown", systemImage: "doc.on.doc") { Platform.copy(table.markdown) }
      Button("Copy as Text (Tab-Separated)", systemImage: "tablecells") { Platform.copy(table.tsv) }
      if let openViewer {
        Button("Open Table", systemImage: "arrow.up.left.and.arrow.down.right") { openViewer(.table(table)) }
      }
    }
  }

  private func alignment(_ c: Int) -> MarkdownTable.Alignment { c < table.alignments.count ? table.alignments[c] : .none }

  /// Columns as wide as their widest cell, a rule under the header and between rows (as the Mac draws them).
  private var columns: some View {
    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 7) {
      GridRow {
        ForEach(Array(table.header.enumerated()), id: \.offset) { c, h in cell(h, column: c, header: true) }
      }
      Divider().gridCellUnsizedAxes(.horizontal)
      ForEach(Array(table.rows.enumerated()), id: \.offset) { r, row in
        if r > 0 { Divider().opacity(0.5).gridCellUnsizedAxes(.horizontal) }
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { c, v in cell(v, column: c) }
        }
      }
    }
    .font(.subheadline)
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.035)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .fixedSize(horizontal: true, vertical: false)
  }

  /// A cell aligned as the bot asked; numbers line up digit under digit.
  private func cell(_ s: String, column c: Int, header: Bool = false) -> some View {
    let a = alignment(c)
    return Text(Markdown.inline(s)).bold(header).monospacedDigit()
      .fixedSize()
      .gridColumnAlignment(a == .right ? .trailing : a == .center ? .center : .leading)
  }

  /// Each row on its own: the first cell as a title, then "Header: value" lines; Open Table under them.
  private var stacked: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(table.rows.enumerated()), id: \.offset) { r, row in
        if r > 0 { Divider() }
        VStack(alignment: .leading, spacing: 3) {
          Text(Markdown.inline(row.first ?? "")).bold().fixedSize(horizontal: false, vertical: true)
          ForEach(Array(row.enumerated().dropFirst()), id: \.offset) { c, v in
            if !v.isEmpty {
              Text(line(header: c < table.header.count ? table.header[c] : "", value: v)).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
      if let openViewer {
        Button { openViewer(.table(table)) } label: { Label("Open Table", systemImage: "tablecells") }
          .font(.subheadline)
          .buttonStyle(.borderless)
      }
    }
    .font(.subheadline)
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
