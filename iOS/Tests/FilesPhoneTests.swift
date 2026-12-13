import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Files on the iPhone (feature: files, files.sort_search): the order the Sort menu sets, and several files saved as
/// one zip (SuslikKit's FilesZip, as the Mac's Save as Zip gathers them).
@MainActor @Suite struct FilesPhoneTests {
  static func defaults() -> UserDefaults {
    let name = "files-phone-\(UUID().uuidString)"
    return UserDefaults(suiteName: name)!
  }

  // feature: files.sort_search
  /// Sort by name: A to Z (then Z to A), one list with no date headers; the order is kept for the next time.
  @Test func sortByNameIsKept() async throws {
    let d = Self.defaults()
    let model = FilesModel(backend: DemoBackend(wordDelay: 0), defaults: d)
    await model.reload()
    #expect(model.items.count > 1)
    #expect(model.sort == FileSort.newest, "newest first until he picks another order")
    model.sort = FileSort(.name)
    let names = model.items.map(\.name)
    #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    #expect(model.groups.count == 1 && model.groups[0].title.isEmpty, "no date headers out of date order")
    model.sort.ascending = false
    #expect(model.items.map(\.name).first == names.last)
    #expect(FilesModel(backend: DemoBackend(wordDelay: 0), defaults: d).sort == FileSort(.name, ascending: false))
  }

  // feature: files
  /// Several files as one zip: each name once ("a.txt", "a 2.txt"), in a folder named after the chat, as a real zip.
  @Test func severalFilesSaveAsOneZip() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("zip-phone-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmp) }
    let one = tmp.appendingPathComponent("one", isDirectory: true), two = tmp.appendingPathComponent("two", isDirectory: true)
    for d in [one, two] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    let a = one.appendingPathComponent("a.txt"), b = two.appendingPathComponent("a.txt"), c = one.appendingPathComponent("notes")
    try Data("first".utf8).write(to: a)
    try Data("second".utf8).write(to: b)
    try Data("third".utf8).write(to: c)
    #expect(FilesZip.names([a, b, c]) == ["a.txt", "a 2.txt", "notes"])
    let zip = try FilesZip.zip([a, b, c], suggested: "Trip plan files", in: tmp)
    #expect(zip.lastPathComponent == "Trip plan files.zip")
    let data = try Data(contentsOf: zip)
    #expect(data.prefix(2) == Data("PK".utf8), "a zip")
    #expect(data.count > 40)
  }
}
