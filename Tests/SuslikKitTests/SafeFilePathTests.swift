import Foundation
import Testing
@testable import SuslikKit

/// Where a downloaded file is kept: one folder for its id and one name in it, whatever the two hold. An ordinary id
/// and name are kept where they always were, so a file kept by an earlier version still opens with no request.
/// Every test has a folder of its own; the odd ids and names are only compared, nothing is made under them.
@Suite struct SafeFilePathTests {
  /// An id or a name under test, by what it is.
  struct Odd: Sendable, CustomTestStringConvertible {
    var what: String, value: String
    init(_ what: String, _ value: String) { self.what = what; self.value = value }
    var testDescription: String { what }
  }

  static func root() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("file paths \(UUID().uuidString)", isDirectory: true)
  }

  /// The bytes the system gets for [url].
  static func bytes(_ url: URL) -> [UInt8]? {
    url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> [UInt8]? in
      guard let p else { return nil }
      return Array(UnsafeRawBufferPointer(start: p, count: strlen(p)))
    }
  }

  /// The parts of [url] below [folder], for the URL itself and for its path (callers use both); nil: not below it.
  /// Split by bytes: a "/" with a combining mark after it is still a "/".
  static func parts(of url: URL, below folder: URL) -> [[String]?] {
    [(url, folder), (URL(fileURLWithPath: url.path), URL(fileURLWithPath: folder.path))].map { child, parent in
      guard var c = bytes(child), var p = bytes(parent) else { return nil }
      if c.last == 0x2F { c.removeLast() }
      if p.last == 0x2F { p.removeLast() }
      guard c.starts(with: p + [0x2F]) else { return nil }
      return c.dropFirst(p.count + 1).split(separator: 0x2F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }
  }

  /// Whether both forms are exactly [count] plain parts. The forms are printed too, so a run shows what the system
  /// makes of each value, also where it is harmless.
  static func plain(_ what: String, _ forms: [[String]?], count: Int) -> Bool {
    let shown: [String] = forms.map { form in
      guard let form else { return "not below the folder" }
      return "\(form)"
    }
    print("path forms, \(what): \(shown)")
    return forms.allSatisfy { form in
      guard let form, form.count == count else { return false }
      return form.allSatisfy { part in !part.isEmpty && part != "." && part != ".." }
    }
  }

  /// Everything below [folder]: each path with its type, and a file's bytes or a link's target.
  static func contents(of folder: URL) throws -> [String: Data] {
    let fm = FileManager.default
    var out: [String: Data] = [:]
    for sub in try fm.subpathsOfDirectory(atPath: folder.path) {
      let path = folder.path + "/" + sub
      let type = try fm.attributesOfItem(atPath: path)[.type] as? FileAttributeType
      if type == FileAttributeType.typeDirectory {
        out[sub] = Data("folder".utf8)
      } else if type == FileAttributeType.typeSymbolicLink {
        let target = try fm.destinationOfSymbolicLink(atPath: path)
        out[sub] = Data("link \(target)".utf8)
      } else {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        out[sub] = Data("file ".utf8) + bytes
      }
    }
    return out
  }

  // MARK: ids and names

  static let oddIds: [Odd] = [
    Odd("empty", ""), Odd("dot", "."), Odd("two dots", ".."), Odd("nested", "item/part"), Odd("repeated separator", "item//part"),
    Odd("ends with a separator", "item/"), Odd("absolute", "/item"), Odd("dots then a part", "../item"), Odd("dots inside", "item/../part"),
    Odd("separator with a combining mark", "item/\u{301}part"), Odd("zero byte", "item\u{0}part"),
    Odd("percent-encoded separator", "item%2Fpart"), Odd("percent-encoded dots", "%2e%2e"), Odd("encoded twice", "%252e%252e%252Fitem"),
    Odd("backslash", "item\\part"), Odd("full-width separator", "item\u{FF0F}part"), Odd("long", String(repeating: "a", count: 300)),
  ]

  @Test(arguments: oddIds) func anIdIsOneFolder(_ odd: Odd) throws {
    let files = ComposerFiles(caches: Self.root())
    let url = try files.downloaded(fileId: odd.value, name: "report.txt")
    let forms = Self.parts(of: url, below: files.downloads)
    #expect(Self.plain("id, " + odd.what, forms, count: 2))
    #expect(url.lastPathComponent == "report.txt")
  }

  static let oddNames: [Odd] = [
    Odd("empty", ""), Odd("dot", "."), Odd("two dots", ".."), Odd("nested", "folder/report.txt"), Odd("absolute", "/report.txt"),
    Odd("separator with a combining mark", "folder/\u{301}report.txt"), Odd("dots and a combining mark", "../\u{301}report.txt"),
    Odd("zero byte", "report\u{0}.txt"), Odd("dots and a zero byte", "..\u{0}report.txt"),
    Odd("percent-encoded separator", "folder%2Freport.txt"), Odd("backslash", "folder\\report.txt"),
    Odd("full-width separator", "folder\u{FF0F}report.txt"), Odd("long", String(repeating: "a", count: 300) + ".txt"),
  ]

  @Test(arguments: oddNames) func aNameIsOneFile(_ odd: Odd) throws {
    let files = ComposerFiles(caches: Self.root())
    let url = try files.downloaded(fileId: "item1", name: odd.value)
    let forms = Self.parts(of: url, below: files.downloads)
    #expect(Self.plain("name, " + odd.what, forms, count: 2))
    #expect(forms.allSatisfy { $0?.first == "item1" })
  }

  // MARK: ordinary files stay where they are

  @Test(arguments: ["AbCd_-01xYz9", "abcd_-01xyz9", "aAbCd_-01xYz9", "transcript:rec-2030-05-14", "workspace-1f", "demo-photo", "~notes"] as [String],
        ["Screenshot 2026-11-23 at 10.00.00.png", "Отчёт (final).pdf", "re\u{301}sume\u{301}.pdf", "r\u{E9}sum\u{E9}.pdf", "100% done.txt", ".hidden",
         "no extension", "avatar-v3", "~" + String(repeating: "0a", count: 32)] as [String])
  func anOrdinaryFileKeepsItsPlace(id: String, name: String) throws {
    let files = ComposerFiles(caches: Self.root())
    let url = try files.downloaded(fileId: id, name: name)
    let before = files.downloads.appendingPathComponent(id, isDirectory: true).appendingPathComponent(name)
    #expect(url == before && url.path == before.path)
    #expect(Self.bytes(url) == Self.bytes(before))
  }

  /// The same with the folder already there (a path can end with a separator then).
  @Test func aKeptFileKeepsItsPlace() throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = ComposerFiles(caches: root)
    let before = files.downloads.appendingPathComponent("AbCd_-01xYz9", isDirectory: true).appendingPathComponent("plan.pdf")
    try FileManager.default.createDirectory(at: before.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("kept".utf8).write(to: before)
    let url = try files.downloaded(fileId: "AbCd_-01xYz9", name: "plan.pdf")
    #expect(url == before && url.path == before.path)
    #expect(try Data(contentsOf: url) == Data("kept".utf8))
  }

  /// Today's cleaning of a name is kept: "/" and ":" become "-", and a name that is none is "file".
  @Test(arguments: [("folder/report.txt", "folder-report.txt"), ("10:30 notes.txt", "10-30 notes.txt"), ("", "file"), (".", "file"), ("..", "file")])
  func aNameIsCleanedAsBefore(name: String, kept: String) throws {
    let files = ComposerFiles(caches: Self.root())
    #expect(try files.downloaded(fileId: "item1", name: name).lastPathComponent == kept)
  }

  // MARK: a sent file

  /// A sent copy is kept in one folder for the id in the server's answer, and nothing else changes.
  @Test func aSentCopyGoesIntoOneFolder() throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let others = root.appendingPathComponent("others", isDirectory: true)
    try FileManager.default.createDirectory(at: others, withIntermediateDirectories: true)
    let original = others.appendingPathComponent("report.txt")
    try Data("sent".utf8).write(to: original)
    try Data("marker".utf8).write(to: others.appendingPathComponent("marker.txt"))
    let before = try Self.contents(of: others)

    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let copy = try files.copy(original)
    files.settle(copy.path, fileId: "item/part", name: "report.txt")

    let kept = try Self.contents(of: files.downloads)
    let file = kept.filter { $0.value == Data("file sent".utf8) }.keys
    #expect(file.count == 1 && kept.count == 2, "one folder and the file in it")
    let inOneFolder = file.allSatisfy { path in
      let separators = path.utf8.filter { byte in byte == 0x2F }
      return separators.count == 1 && path.hasSuffix("/report.txt")
    }
    #expect(inOneFolder)
    #expect(!FileManager.default.fileExists(atPath: copy.path), "moved, as before")
    #expect(try Self.contents(of: others) == before)
  }

  // MARK: workspace documents

  @Test func aWorkspaceFileKeepsItsPlace() throws {
    let files = ComposerFiles(caches: Self.root())
    let note = Note(path: "research/plan.csv", title: "Plan", mtime: 1_700_000_000, markdown: "", name: "plan.csv", size: 12)
    let url = try WorkspaceFiles.cached(note, files: files)
    let before = files.downloads.appendingPathComponent("workspace-bff39cd3210832dd", isDirectory: true).appendingPathComponent("plan.csv")
    #expect(url == before && url.path == before.path)
  }

  @Test func aWorkspaceFilesNameIsOneFile() throws {
    let files = ComposerFiles(caches: Self.root())
    let note = Note(path: "research/plan.csv", title: "Plan", mtime: 1_700_000_000, markdown: "", name: "../\u{301}plan.csv", size: 12)
    let url = try WorkspaceFiles.cached(note, files: files)
    #expect(Self.plain("workspace name", Self.parts(of: url, below: files.downloads), count: 2))
  }

  // MARK: the check itself

  static let moreHashedIds: [Odd] = [
    Odd("separator with a combining mark", "item/\u{301}part"), Odd("zero byte", "item\u{0}part"),
    Odd("a hash", "~" + String(repeating: "0a", count: 32)), Odd("a hash in capitals", "~" + String(repeating: "0A", count: 32)),
    Odd("a hash in both", "~" + String(repeating: "aB", count: 32)),
  ]
  static let hashedIds: [Odd] = Array(oddIds.prefix(7)) + moreHashedIds

  /// An id that is no part has its hash for a folder; so has one that looks like a hash, in any case, so that no id
  /// takes another's folder.
  @Test(arguments: hashedIds)
  func anIdThatCannotBeAFolderIsHashed(_ odd: Odd) throws {
    let root = Self.root()
    let folder = try SafeFilePath.folder(id: odd.value, in: root)
    #expect(folder.lastPathComponent == SafeFilePath.hash(odd.value) && folder.lastPathComponent != odd.value)
    #expect(Self.plain("hashed id, " + odd.what, Self.parts(of: folder, below: root), count: 1))
  }

  @Test func theHashIsTheSHA256() {
    #expect(SafeFilePath.hash("abc") == "~ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  /// Almost a hash: an ordinary id.
  @Test(arguments: ["~" + String(repeating: "0a", count: 31), "~" + String(repeating: "0g", count: 32), String(repeating: "0a", count: 32)] as [String])
  func anIdThatIsNoHashStays(id: String) throws {
    #expect(try SafeFilePath.folder(id: id, in: Self.root()).lastPathComponent == id)
  }

  @Test func whatIsLeftInANameIsReplaced() throws {
    let name = try SafeFilePath.file(named: "a/\u{301}b\u{0}c.txt", in: Self.root()).lastPathComponent
    #expect(Array(name.precomposedStringWithCanonicalMapping.utf8) == Array("a-\u{301}b-c.txt".precomposedStringWithCanonicalMapping.utf8))
  }

  /// A parent and a child, and whether the child is the parent and exactly one part more.
  struct Pair: Sendable, CustomTestStringConvertible {
    var parent: String, child: String, adds: Bool
    init(_ parent: String, _ child: String, _ adds: Bool) { self.parent = parent; self.child = child; self.adds = adds }
    var testDescription: String { "\(parent) and \(child)" }
  }

  static let pairs: [Pair] = [
    Pair("/a", "/a/b", true), Pair("/a/", "/a/b", true), Pair("/a", "/a/b/", true), Pair("/a/", "/a/b/", true), Pair("/", "/b", true),
    Pair("/a", "/a/b/c", false), Pair("/a", "/a/b/c/", false), Pair("/a", "/a/b//", false), Pair("/a//", "/a//b", false), Pair("/a", "/a//b", false),
    Pair("/a", "/a/", false), Pair("/a", "/a", false), Pair("/a", "/a/.", false), Pair("/a", "/a/..", false), Pair("/a", "/a/../b", false),
    Pair("/a", "/ab", false), Pair("/a", "/c/b", false), Pair("a", "a/b", false), Pair("", "/b", false),
  ]

  @Test(arguments: pairs) func exactlyOnePartIsAdded(_ pair: Pair) {
    let added = SafeFilePath.addsOnePart(Array(pair.child.utf8), to: Array(pair.parent.utf8))
    #expect(added == pair.adds)
  }

  @Test func aMissingFormIsRefused() {
    #expect(!SafeFilePath.addsOnePart(nil, to: Array("/a".utf8)))
    #expect(!SafeFilePath.addsOnePart(Array("/a/b".utf8), to: nil))
    #expect(!SafeFilePath.addsOnePart(Array("/a/b\0c".utf8), to: Array("/a".utf8)))
  }

  /// Which of the two forms a test changes.
  enum Form: CaseIterable, Sendable { case url, path }

  /// The system's forms, with [change] made to one of them.
  static func forms(_ form: Form, _ change: @escaping @Sendable (URL, [UInt8]?) -> [UInt8]?) -> SafeFilePath.Forms {
    var f = SafeFilePath.Forms.system
    switch form {
    case .url: f.url = { change($0, SafeFilePath.Forms.system.url($0)) }
    case .path: f.path = { change($0, SafeFilePath.Forms.system.path($0)) }
    }
    return f
  }

  /// Either form alone refuses an id or a name: its hash is used, in the place that was checked.
  @Test(arguments: Form.allCases) func eitherFormAloneRefusesAPart(_ form: Form) throws {
    var files = ComposerFiles(caches: Self.root())
    files.pathForms = Self.forms(form) { url, bytes in url.lastPathComponent == "item1" ? nil : bytes }
    let byId = try files.downloaded(fileId: "item1", name: "report.txt")
    #expect(byId == files.downloads.appendingPathComponent(SafeFilePath.hash("item1"), isDirectory: true).appendingPathComponent("report.txt"))
    files.pathForms = Self.forms(form) { url, bytes in url.lastPathComponent == "report.txt" ? bytes.map { $0 + Array("/more".utf8) } : bytes }
    let byName = try files.downloaded(fileId: "item1", name: "report.txt")
    #expect(byName == files.downloads.appendingPathComponent("item1", isDirectory: true).appendingPathComponent(SafeFilePath.hash("report.txt")))
  }

  /// When the hash does not pass either, that file has no place. Another one still has.
  @Test(arguments: Form.allCases) func aFileWithNoPlaceIsRefusedAlone(_ form: Form) throws {
    var files = ComposerFiles(caches: Self.root())
    files.pathForms = Self.forms(form) { url, bytes in ["item1", SafeFilePath.hash("item1")].contains(url.lastPathComponent) ? nil : bytes }
    #expect(throws: CocoaError.self) { try files.downloaded(fileId: "item1", name: "report.txt") }
    #expect(try files.downloaded(fileId: "item2", name: "report.txt").lastPathComponent == "report.txt")
  }

  /// A separator at the end of a folder's form is no part: an ordinary file keeps its place.
  @Test(arguments: Form.allCases) func aSeparatorAtTheEndChangesNothing(_ form: Form) throws {
    var files = ComposerFiles(caches: Self.root())
    files.pathForms = Self.forms(form) { _, bytes in bytes.map { $0.last == 0x2F ? $0 : $0 + [0x2F] } }
    let before = files.downloads.appendingPathComponent("item1", isDirectory: true).appendingPathComponent("report.txt")
    #expect(try files.downloaded(fileId: "item1", name: "report.txt") == before)
  }

  // MARK: a sent file with no place

  /// The message is sent and shown; its copy stays where it is, not moved and not removed.
  @MainActor @Test func aSentCopyWithNoPlaceStays() async throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = root.appendingPathComponent("report.txt")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("sent".utf8).write(to: original)
    var files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    files.pathForms = Self.forms(.url) { _, _ in nil }
    let s = ComposerFilesTests.store(files)
    await s.open(101)
    let copy = try files.copy(original)
    s.send(chatId: 101, text: "", files: [copy])
    let cid = try #require(s.outbox.all.first?.clientId)
    await s.flushOutbox()
    #expect(s.outbox.all.isEmpty)
    #expect(s.timeline(101).contains { $0.clientId == cid && $0.id > 0 })
    #expect(try Data(contentsOf: copy) == Data("sent".utf8))
    #expect(!FileManager.default.fileExists(atPath: files.downloads.path))
  }

  // MARK: a file on this Mac

  /// Only [Attachment.local] gives an attachment a file on this Mac: not its id, and not what was saved or received.
  @Test func onlyAWaitingMessagesFileIsOnThisMac() throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let path = root.appendingPathComponent("waiting.txt").path
    let mine = SuslikKit.Attachment.local(path: path)
    #expect(mine.localPath == path && mine.fileId == "local:" + path)
    #expect(PictureSource.of(mine, sentFrom: [:]) == .local(path: path))
    #expect(SuslikKit.Attachment(fileId: mine.fileId).localPath == nil)

    let saved = try JSONEncoder().encode(mine)
    let fields = try #require(try JSONSerialization.jsonObject(with: saved) as? [String: Any])
    #expect(Set(fields.keys) == ["fileId", "name", "mimeType", "size", "width", "height", "duration", "missing"])
    #expect(try JSONDecoder().decode(SuslikKit.Attachment.self, from: saved).localPath == nil)
    let named = try JSONSerialization.data(withJSONObject: ["fileId": mine.fileId, "localPath": path])
    #expect(try JSONDecoder().decode(SuslikKit.Attachment.self, from: named).localPath == nil)
  }

  /// After a restart the waiting message is made again from the outbox, and its files are still on this Mac.
  @Test func aWaitingFileIsStillOnThisMacAfterARestart() throws {
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [Self.root().appendingPathComponent("waiting.txt").path]
    let again = try JSONDecoder().decode(PendingSend.self, from: JSONEncoder().encode(p))
    let uploads = try #require(p.uploads)
    let expected: [String?] = uploads.map { Optional($0) }
    let paths: [String?] = again.localMessage.attachments.map(\.localPath)
    #expect(paths == expected)
  }

  /// Nothing else can set it: the setter is the type's own (a wider one compiles, so the source is read).
  @Test func theLocalPathIsTheTypesOwnToSet() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikKit/Models.swift")
    #expect(try String(contentsOf: source, encoding: .utf8).contains("  public private(set) var localPath: String?\n"))
  }
}
