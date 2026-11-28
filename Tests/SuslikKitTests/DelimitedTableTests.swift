import Foundation
import Testing
@testable import SuslikKit

// feature: notes
/// A CSV or TSV workspace document as a table, and its file kept in the cache.
@Suite struct DelimitedTableTests {
  @Test func quotesSeparatorsAndLineBreaksInFields() throws {
    let csv = "date,fund,questions\r\n2030-01-02,\"North, Ltd\",\"said \"\"maybe\"\"\nthen yes\"\n2030-01-03,South\n\n"
    let (t, total) = try #require(DelimitedTable.parse(csv, separator: ","))
    #expect(t.header == ["date", "fund", "questions"])
    #expect(t.rows == [["2030-01-02", "North, Ltd", "said \"maybe\" then yes"], ["2030-01-03", "South", ""]])
    #expect(total == 2)
    #expect(DelimitedTable.parse("a\tb\n1\t2\t3", separator: "\t")?.table.rows == [["1", "2"]])
    #expect(DelimitedTable.parse("", separator: ",") == nil)
    #expect(DelimitedTable.separator(forName: "supplier-calls.CSV") == "," && DelimitedTable.separator(forName: "x.tsv") == "\t")
    #expect(DelimitedTable.separator(forName: "report.md") == nil)
  }

  @Test func longFilesAreCut() throws {
    let csv = "n\n" + (1...700).map(String.init).joined(separator: "\n")
    let (t, total) = try #require(DelimitedTable.parse(csv, separator: ","))
    #expect(t.rows.count == DelimitedTable.maxRows && total == 700)
  }

  /// The server sends a text file fenced, with its language: the table is read from inside the fence.
  @Test func theServersFencedTextIsUnfenced() {
    let n = Note(path: "research/supplier-calls.csv", title: "supplier-calls.csv", mtime: 1, markdown: "```csv\na,b\n1,2\n```\n",
                 source: .workspace, kind: .text, name: "supplier-calls.csv")
    #expect(n.plainText == "a,b\n1,2")
    #expect(n.table?.table.header == ["a", "b"] && n.table?.table.rows == [["1", "2"]])
    var md = n; md.kind = .markdown
    #expect(md.table == nil)
    var vault = n; vault.source = .vault
    #expect(vault.table == nil)
  }

  /// Downloaded once through the gateway, then read from the cache; a vault note is written out as Markdown.
  @Test func theFileIsKeptInTheCache() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = ComposerFiles(caches: dir)
    let demo = DemoBackend(wordDelay: 0)
    let (note, url) = try await WorkspaceFiles.fetch(.workspace("research/supplier-calls.csv"), backend: demo, files: files)
    #expect(url.path.hasPrefix(files.downloads.path) && url.lastPathComponent == "supplier-calls.csv")
    #expect(try String(contentsOf: url, encoding: .utf8) == DemoWorkspace.callsCSV)
    try Data("kept".utf8).write(to: url)
    #expect(try String(contentsOf: try await WorkspaceFiles.url(note, backend: demo, files: files), encoding: .utf8) == "kept")
    let copy = try await WorkspaceFiles.localCopy(.workspace("research/supplier-calls.csv"), backend: demo, files: files)
    #expect(copy == url)
    let vault = try await WorkspaceFiles.localCopy(.vault("Projects/Notes on item 1.md"), backend: demo, files: files)
    let text = try String(contentsOf: vault, encoding: .utf8)
    #expect(vault.lastPathComponent == "Notes on item 1.md" && !text.isEmpty)
  }
}
