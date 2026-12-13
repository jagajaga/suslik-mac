import Foundation
import Testing
@testable import SuslikKit

/// Sharing a meeting as Markdown files, on the Mac and the iPhone (feature: meetings.export).
@Suite struct MeetingShareTests {
  // feature: meetings.export
  @Test func theChoicesAsTheySayThem() {
    #expect(MeetingExport.Content.allCases.map(\.title) == ["Summary and transcript", "Summary only", "Transcript only"])
  }

  /// Each group in a folder of its own, written; a new share clears the last one's folders.
  @Test func writesEachGroupInItsOwnFolder() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let a = MeetingExport.File(name: "Kick-off.md", text: "# a"), b = MeetingExport.File(name: "Kick-off.md", text: "# b")
    let first = try MeetingExport.temporary([[a], [b]], root: root)
    #expect(first.count == 2 && first[0][0].lastPathComponent == "Kick-off.md")
    #expect(first[0][0].deletingLastPathComponent() != first[1][0].deletingLastPathComponent())
    #expect(try String(contentsOf: first[1][0], encoding: .utf8) == "# b")
    let second = try MeetingExport.temporary([[a]], root: root)
    #expect(FileManager.default.fileExists(atPath: second[0][0].path))
    #expect(!FileManager.default.fileExists(atPath: first[1][0].path))
  }
}
