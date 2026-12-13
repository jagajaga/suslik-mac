import Foundation
import Synchronization
import Testing
@testable import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A file on this Mac opens only for a message this Mac is sending. An id that came from the server is an id,
/// whatever it starts with. Kept files open with no request. Every test has a folder and a file cache of its own.
@MainActor
@Suite(.serialized) struct FileCacheLocalTests {
  static func root() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("file cache \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  /// A gateway client on [FileStub]; nothing is kept, not by URLSession either.
  static func client() -> GatewayClient {
    GatewayClient(server: "https://files.example.test", token: "test", protocols: [FileStub.self], cache: ResponseCache(dir: nil))
  }

  /// An attachment as the server sends it.
  static func received(fileId: String, name: String) throws -> SuslikKit.Attachment {
    try JSONDecoder().decode(SuslikKit.Attachment.self, from: JSONSerialization.data(withJSONObject: ["fileId": fileId, "name": name]))
  }

  // MARK: ids from the server

  @Test func aReceivedIdIsNotAFileOnThisMac() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("marker.png")
    let a = try Self.received(fileId: "local:" + marker.path, name: "marker.png")
    #expect(a.localPath == nil)
    #expect(PictureSource.of(a, sentFrom: [:]) == .server(fileId: a.fileId, sentFrom: nil))
  }

  @Test func aReceivedIdIsDownloaded() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("marker.txt")
    try Data("marker".utf8).write(to: marker)
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let cache = FileCache(files: files)
    FileStub.reset(Data("from the server".utf8))

    let a = try Self.received(fileId: "local:" + marker.path, name: "marker.txt")
    #expect(!cache.has(fileId: a.fileId, name: a.name))
    let opened = try await cache.url(fileId: a.fileId, name: a.name, backend: Self.client())
    #expect(opened.path != marker.path)
    #expect(opened.path.hasPrefix(files.downloads.path + "/"))
    #expect(try Data(contentsOf: opened) == Data("from the server".utf8))
    #expect(FileStub.paths.count == 1)
    #expect(try Data(contentsOf: marker) == Data("marker".utf8))
  }

  // MARK: files of waiting messages

  @Test func aWaitingFileOpensWhereItIs() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("waiting file.txt")
    try Data("waiting".utf8).write(to: file)
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let cache = FileCache(files: files)
    FileStub.reset(Data("from the server".utf8))

    let mine = SuslikKit.Attachment.local(path: file.path)
    #expect(try await cache.url(for: mine, backend: Self.client()).path == file.path)
    #expect(FileStub.paths.isEmpty)

    // One from the server with the same id is the server's, asked for either way.
    let received = try Self.received(fileId: mine.fileId, name: mine.name)
    let opened = try await cache.url(for: received, backend: Self.client())
    #expect(opened.path.hasPrefix(files.downloads.path + "/"))
    #expect(try await cache.url(fileId: mine.fileId, name: mine.name, backend: Self.client()) == opened)
    #expect(try Data(contentsOf: opened) == Data("from the server".utf8))
    #expect(try Data(contentsOf: file) == Data("waiting".utf8))
    #expect(FileStub.paths.count == 1)
  }

  /// The three places that show a waiting message's files ask with the attachment, not only its id. The first and the
  /// last are views and the second plays sound, so their source is read; it says nothing about any other place.
  @Test(arguments: [("Sources/Suslik/MarkdownView.swift", "FileCache.shared.url(for: a, backend: store.backend)"),
                    ("Sources/SuslikUI/Voice.swift", "FileCache.shared.url(for: a, backend: backend)"),
                    ("iOS/App/ChatScreen.swift", "FileCache.shared.url(for: attachment, backend: backend)")])
  func aWaitingFileIsAskedForByItsAttachment(file: String, call: String) throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    #expect(try String(contentsOf: repo.appendingPathComponent(file), encoding: .utf8).contains(call))
  }

  // MARK: a file with no place

  /// That file is not downloaded and not kept; another one is.
  @Test func aFileWithNoPlaceFailsAlone() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    var files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let system = SafeFilePath.Forms.system
    files.pathForms.url = { ["item1", SafeFilePath.hash("item1")].contains($0.lastPathComponent) ? nil : system.url($0) }
    let cache = FileCache(files: files)
    FileStub.reset(Data("from the server".utf8))

    #expect(!cache.has(fileId: "item1", name: "report.txt"))
    await #expect(throws: CocoaError.self) { try await cache.url(fileId: "item1", name: "report.txt", backend: Self.client()) }
    #expect(FileStub.paths.isEmpty && !FileManager.default.fileExists(atPath: files.downloads.path))
    let other = try await cache.url(fileId: "item2", name: "report.txt", backend: Self.client())
    #expect(try Data(contentsOf: other) == Data("from the server".utf8))
  }

  // MARK: ordinary files

  @Test(arguments: [("AbCd_-01xYz9", "Отчёт (final).pdf"), ("transcript:rec-2030-05-14", "Planning.txt"), ("aAbCd_-01xYz9", "avatar-v3")])
  func aKeptFileOpensWithNoRequest(id: String, name: String) async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let kept = files.downloads.appendingPathComponent(id, isDirectory: true).appendingPathComponent(name)
    try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("kept".utf8).write(to: kept)
    FileStub.reset(Data("from the server".utf8))

    let cache = FileCache(files: files)
    #expect(cache.has(fileId: id, name: name))
    let opened = try await cache.url(fileId: id, name: name, backend: Self.client())
    #expect(opened == kept && opened.path == kept.path)
    #expect(try Data(contentsOf: opened) == Data("kept".utf8))
    #expect(FileStub.paths.isEmpty)
  }

  @Test func aFileIsDownloadedOnceToTheSamePlace() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let place = files.downloads.appendingPathComponent("AbCd_-01xYz9", isDirectory: true).appendingPathComponent("plan.pdf")
    FileStub.reset(Data("plan".utf8))

    let cache = FileCache(files: files)
    #expect(!cache.has(fileId: "AbCd_-01xYz9", name: "plan.pdf"))
    for _ in 0..<2 {
      let opened = try await cache.url(fileId: "AbCd_-01xYz9", name: "plan.pdf", backend: Self.client())
      #expect(opened == place && opened.path == place.path)
    }
    #expect(try Data(contentsOf: place) == Data("plan".utf8))
    #expect(FileStub.paths == ["/api/v1/files/AbCd_-01xYz9"])
  }

  // MARK: zips and voice notes (paths only, nothing is made)

  /// The number of parts of [url] below [folder], by bytes; nil when it is not below it or a part is none.
  static func depth(_ url: URL, below folder: URL) -> Int? {
    func bytes(_ u: URL) -> [UInt8]? {
      u.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> [UInt8]? in
        guard let p else { return nil }
        return Array(UnsafeRawBufferPointer(start: p, count: strlen(p)))
      }
    }
    guard var c = bytes(url), var f = bytes(folder) else { return nil }
    if c.last == 0x2F { c.removeLast() }
    if f.last == 0x2F { f.removeLast() }
    guard c.starts(with: f + [0x2F]) else { return nil }
    let parts = c.dropFirst(f.count + 1).split(separator: 0x2F, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    print("path parts: \(parts)")
    return parts.contains { $0.isEmpty || $0 == "." || $0 == ".." } ? nil : parts.count
  }

  /// The zip's folder is one folder in a new one, whatever the chat is called.
  @Test(arguments: ["AC/DC files", "../notes files", "/notes files", "notes/../plan files", "notes/\u{301}plan files", "notes/..", ""])
  func aZipIsGatheredInOneFolder(title: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip \(UUID().uuidString)", isDirectory: true)
    let staging = try FileActions.stagingFolder(in: root, suggested: title)
    #expect(Self.depth(staging, below: root) == 2)
  }

  @Test(arguments: [("Trip plan files", "Trip plan files"), ("Trip: day 1 files", "Trip: day 1 files"), ("AC/DC files", "DC files"),
                    ("Отчёт files", "Отчёт files"), ("v1.2 files", "v1.2 files"), ("Suslik files", "Suslik files")])
  func aZipsFolderKeepsItsName(title: String, name: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip \(UUID().uuidString)", isDirectory: true)
    #expect(try FileActions.stagingFolder(in: root, suggested: title).lastPathComponent == name)
  }

  /// A title whose last part is no name has the plain one.
  @Test(arguments: ["", "/", ".", "notes/..", "notes\u{0}files"])
  func aZipWithNoNameHasThePlainOne(title: String) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("zip \(UUID().uuidString)", isDirectory: true)
    #expect(try FileActions.stagingFolder(in: root, suggested: title).lastPathComponent == "Suslik files")
  }

  @Test(arguments: [("Voice 2030-05-14 at 10.00.00.ogg", "Voice 2030-05-14 at 10.00.00.decoded.caf"), ("note.opus", "note.decoded.caf"),
                    ("two.dots.ogg", "two.dots.decoded.caf"), ("no extension", "no extension.decoded.caf"), ("Заметка.ogg", "Заметка.decoded.caf")])
  func aDecodedVoiceNoteKeepsItsPlace(name: String, decoded: String) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("voice \(UUID().uuidString)", isDirectory: true)
    let url = try VoicePlayer.decodedFile(for: folder.appendingPathComponent(name))
    let before = folder.appendingPathComponent(decoded)
    #expect(url == before && url.path == before.path)
  }

  /// The same file as the URL's own extension calls gave before, so a note decoded by an earlier version is found.
  @Test(arguments: ["Voice 2030-05-14 at 10.00.00.ogg", "note.opus", "two.dots.ogg", "Talk. part two", "v1.2", "no extension", "100% done.ogg",
                    "Заметка (1).ogg", "re\u{301}sume\u{301}.ogg", ".hidden.ogg"])
  func aDecodedVoiceNoteIsWhereItWas(name: String) throws {
    let note = FileManager.default.temporaryDirectory.appendingPathComponent("voice \(UUID().uuidString)", isDirectory: true).appendingPathComponent(name)
    let before = note.deletingPathExtension().appendingPathExtension("decoded.caf")
    let url = try VoicePlayer.decodedFile(for: note)
    #expect(url == before && url.path == before.path)
  }

  /// The same for names where it is less plain what the extension is.
  @Test(arguments: ["Talk. ogg", "Talk.part two", "Talk.ogg ", "Talk .ogg", "Talk.two  words", "Talk. ",
                    "Talk.", "Talk.ogg.", "Talk..", "Talk..ogg", "Talk...part two", "Talk.one.part two",
                    "Talk.часть", "Talk.часть два", "Talk.re\u{301}sume\u{301}", "Talk.r\u{E9}sum\u{E9}", "Talk.音声", "Talk.100%", "Talk.%20ogg",
                    "Talk." + String(repeating: "x", count: 40), "Talk." + String(repeating: "x", count: 180),
                    "Talk. " + String(repeating: "long part ", count: 12) + "end", ".hidden", ".hidden. part two",
                    "note\u{0600}.ogg", "~" + String(repeating: "0a", count: 32) + ".ogg", "~" + String(repeating: "0A", count: 32) + ".ogg",
                    "~" + String(repeating: "aB", count: 32) + "-talk.ogg", "talk.decoded.caf", "talk.caf"] as [String])
  func aDecodedVoiceNoteWithAnUnusualExtensionIsWhereItWas(name: String) throws {
    let note = FileManager.default.temporaryDirectory.appendingPathComponent("voice \(UUID().uuidString)", isDirectory: true).appendingPathComponent(name)
    let before = note.deletingPathExtension().appendingPathExtension("decoded.caf")
    let url = try VoicePlayer.decodedFile(for: note)
    #expect(url == before, "\(url.lastPathComponent) is not \(before.lastPathComponent)")
    #expect(url.path == before.path)
  }

  /// Where the URL's calls put it when that is right beside the note, else one file in the separate folder.
  static func expectItsPlace(_ name: String) throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let notes = root.appendingPathComponent("notes", isDirectory: true), apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let note = notes.appendingPathComponent(name)
    try Self.write("note", to: note)
    let before = note.deletingPathExtension().appendingPathExtension("decoded.caf")
    let url = try Self.decoded(note, apart: apart)
    let kept = url.path == before.path
    print("decoded, \(name): \(url.lastPathComponent), as before: \(kept)")
    #expect(Self.depth(url, below: kept ? notes : apart) == 1, "\(name)")
    #expect(url.path != note.path || before.path == note.path, "only when the calls give the note itself")
  }

  /// Whatever the URL's calls make of a name, the result is one file in one of the two folders.
  @Test(arguments: ["..ogg", "...ogg", "....ogg", ".ogg", ".hidden.ogg", ". ogg", ".. ogg", "Talk.", "Talk..", "Talk.ogg ", " .ogg",
                    "part%2Ftalk.ogg", "%2e%2e.ogg", "%252e%252e%252Ftalk.ogg", "part\u{FF0F}talk.ogg", "re\u{301}sume\u{301}.ogg"] as [String])
  func aDecodedVoiceNoteIsOneFileBesideIt(name: String) throws { try Self.expectItsPlace(name) }

  // MARK: the separate folder

  /// What the URL's calls could give for a note that can't be its decoded file.
  enum NoPlace: CaseIterable, Sendable {
    case parent, further, dot, dots, folder, noEnding, empty

    func url(for note: URL) -> URL {
      let folder = note.deletingLastPathComponent()
      switch self {
      case .parent: return folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + ".decoded.caf")
      case .further: return folder.appendingPathComponent("more", isDirectory: true).appendingPathComponent("note.decoded.caf")
      case .dot: return folder.appendingPathComponent(".")
      case .dots: return folder.appendingPathComponent("..")
      case .folder: return folder
      case .noEnding: return folder.appendingPathComponent("note")
      case .empty: return folder.appendingPathComponent("")
      }
    }
  }

  /// [note]'s decoded file; the separate folder is the test's own, always.
  static func decoded(_ note: URL, apart: URL, _ place: NoPlace? = nil) throws -> URL {
    try VoicePlayer.decodedFile(for: note, earlier: place?.url(for: note), apart: apart)
  }

  /// [text] in a new file at [url]; one that is there (the disk may not tell two cases apart) is left as it is.
  static func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if FileManager.default.fileExists(atPath: url.path) { return }
    try Data(text.utf8).write(to: url, options: .withoutOverwriting)
  }

  static func text(_ url: URL) throws -> String { String(decoding: try Data(contentsOf: url), as: UTF8.self) }

  static func systemBytes(_ url: URL) -> [UInt8] {
    url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> [UInt8] in
      guard let p else { return [] }
      return Array(UnsafeRawBufferPointer(start: p, count: strlen(p)))
    }
  }

  /// Each such note has another file there, the same each time, next to an ordinary note that keeps its place. The
  /// file's name is only a hash, and looking makes nothing.
  @Test(arguments: NoPlace.allCases) func aNoteWithNoPlaceHasAFileInTheSeparateFolder(_ place: NoPlace) throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let notes = root.appendingPathComponent("notes", isDirectory: true)
    let ordinary = notes.appendingPathComponent("notes.ogg")
    let ordinaryFile = try Self.decoded(ordinary, apart: apart)
    #expect(ordinaryFile == ordinary.deletingPathExtension().appendingPathExtension("decoded.caf"))
    var seen: Set<String> = [ordinaryFile.path.lowercased()]
    let names: [String] = ["..ogg", "..opus", "...ogg", "....ogg", ".ogg", "..ogg.ogg", "one.ogg", "one.opus", "ONE.ogg", "note.decoded.caf",
                           String(repeating: "x", count: 251) + ".ogg"]
    for folder in [notes, root.appendingPathComponent("other notes", isDirectory: true)] as [URL] {
      for name in names {
        let note = folder.appendingPathComponent(name)
        try Self.write("note", to: note)
        let file = try Self.decoded(note, apart: apart, place)
        print("decoded, \(place), \(name.prefix(20)): \(file.lastPathComponent)")
        #expect(Self.depth(file, below: apart) == 1, "\(name)")
        let kept = file.lastPathComponent
        #expect(kept.hasPrefix("~") && kept.hasSuffix(".caf") && kept.utf8.count == 69, "\(name)")
        #expect(try Self.decoded(note, apart: apart, place) == file, "\(name)")
        let isNew = seen.insert(file.path.lowercased()).inserted
        #expect(isNew, "\(name) has another note's decoded file")
      }
    }
    #expect(!FileManager.default.fileExists(atPath: apart.path))
  }

  /// With what the system really gives. Notes it puts beside themselves stay there, as before, even when two of them
  /// have one decoded file; a note that does not stay shares with none.
  @Test(arguments: [("..ogg", "..opus"), ("...ogg", "...opus"), ("..ogg", "...ogg"), (".ogg", ".opus"), (". ogg", ".. ogg"), ("..ogg", "..ogg.ogg")])
  func anOddNoteThatMovedSharesWithNone(first: String, second: String) throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let folder = root.appendingPathComponent("notes", isDirectory: true)
    let notes: [URL] = [first, second, "note.ogg", "notes.ogg"].map { folder.appendingPathComponent($0) }
    var files: [URL] = [], moved: [Bool] = []
    for note in notes {
      try Self.write("note", to: note)
      let before = note.deletingPathExtension().appendingPathExtension("decoded.caf")
      let file = try Self.decoded(note, apart: apart)
      let same = file.path == before.path
      print("decoded, \(note.lastPathComponent): \(file.lastPathComponent), as before: \(same)")
      #expect(Self.depth(file, below: same ? folder : apart) == 1)
      files.append(file); moved.append(!same)
    }
    #expect(!moved[2] && !moved[3], "an ordinary note keeps its place")
    for i in files.indices {
      for j in files.indices where j > i && (moved[i] || moved[j]) {
        #expect(files[i].path.lowercased() != files[j].path.lowercased(), "\(notes[i].lastPathComponent), \(notes[j].lastPathComponent)")
      }
    }
  }

  /// A second file of the same id, whatever its name, is another file than the first one's decoded file. So is one
  /// under any other id. Both are downloaded as ever.
  @Test(arguments: NoPlace.allCases) func anotherDownloadIsNotTheNotesDecodedFile(_ place: NoPlace) async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let apart = caches.appendingPathComponent("decoded-voice", isDirectory: true)
    let files = ComposerFiles(caches: caches)
    let cache = FileCache(files: files)
    let names: [String] = ["..ogg", "...ogg", ".ogg", "one.ogg", "note.decoded.caf"]
    for (i, name) in names.enumerated() {
      let id = "item\(i)"
      FileStub.reset(Data("the note".utf8))
      let note = try await cache.url(fileId: id, name: name, backend: Self.client())
      let file = try Self.decoded(note, apart: apart, place)
      let named = Array(Self.systemBytes(note).split(separator: 0x2F).last ?? [])
      let hash = SafeFilePath.hash("/" + named.map { String(format: "%02x", $0) }.joined())

      FileStub.reset(Data("another file".utf8))
      let others: [String] = [hash + "-" + name + ".decoded.caf", hash + ".decoded.caf", file.lastPathComponent,
                              name + ".decoded.caf", "decoded-voice", "another.caf"]
      for other in others {
        let url = try await cache.url(fileId: id, name: other, backend: Self.client())
        #expect(try Self.text(url) == "another file")
        #expect(url.path.lowercased() != file.path.lowercased(), "\(name), \(other)")
      }
      let ids: [String] = ["decoded-voice", "../decoded-voice", "..", "item/../../decoded-voice", "/decoded-voice", hash]
      for other in ids {
        let url = try await cache.url(fileId: other, name: file.lastPathComponent, backend: Self.client())
        #expect(url.path.lowercased() != file.path.lowercased(), "\(name), \(other)")
        #expect(Self.depth(url, below: files.downloads) == 2)
      }
      #expect(try Self.decoded(note, apart: apart, place) == file)
      #expect(!FileManager.default.fileExists(atPath: file.path), "\(name)")
      #expect(try Self.text(note) == "the note")
    }
    #expect(!FileManager.default.fileExists(atPath: apart.path))
  }

  /// Nor is a sent file, a workspace file, or another file copied in beside a waiting note.
  @Test func noOtherFileGoesIntoTheSeparateFolder() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let apart = caches.appendingPathComponent("decoded-voice", isDirectory: true)
    let files = ComposerFiles(caches: caches)
    let picked = root.appendingPathComponent("picked", isDirectory: true)
    try Self.write("waiting", to: picked.appendingPathComponent("..ogg"))
    let waiting = try files.copy(picked.appendingPathComponent("..ogg"))
    let file = try Self.decoded(waiting, apart: apart, .parent)
    let chosen = picked.appendingPathComponent(file.lastPathComponent)
    try Self.write("chosen", to: chosen)
    let beside = try files.copy(chosen, into: waiting.deletingLastPathComponent())
    #expect(beside.path.lowercased() != file.path.lowercased())
    for id in ["decoded-voice", "../decoded-voice", "item/../../decoded-voice"] as [String] {
      let copy = try files.copy(chosen)
      files.settle(copy.path, fileId: id, name: file.lastPathComponent)
    }
    let note = SuslikKit.Note(path: "../decoded-voice", title: "", mtime: 1, markdown: "", name: file.lastPathComponent, size: 1)
    let workspace = try WorkspaceFiles.cached(note, files: files)
    #expect(Self.depth(workspace, below: files.downloads) == 2)
    #expect(try Self.decoded(waiting, apart: apart, .parent) == file)
    #expect(!FileManager.default.fileExists(atPath: apart.path))
    #expect(try Self.text(waiting) == "waiting")
  }

  /// A note with another size or time of change is decoded again, also when it took an earlier note's name. The same
  /// note is found again. One that can't be read has none.
  @Test func aChangedNoteHasAnotherDecodedFile() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let note = root.appendingPathComponent("one.ogg")
    let first = Date(timeIntervalSince1970: 1_700_000_000), later = Date(timeIntervalSince1970: 1_700_000_001)
    func decoded(_ text: String, _ date: Date) throws -> URL {
      try Data(text.utf8).write(to: note)
      try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: note.path)
      return try Self.decoded(note, apart: apart, .parent)
    }
    let one = try decoded("one", first)
    let size = try decoded("three", first)
    let time = try decoded("one", later)
    #expect(Set([one.path, size.path, time.path]).count == 3)
    #expect(try decoded("one", first) == one)
    try FileManager.default.removeItem(at: note)
    #expect(throws: CocoaError.self) { try Self.decoded(note, apart: apart, .parent) }
    #expect(!FileManager.default.fileExists(atPath: apart.path))
  }

  /// The hash is of the bytes the system gets: two forms of an accent have one file only when they are one path.
  @Test func theFormsOfANameShareOnlyWhenTheyAreOneFile() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let composed = root.appendingPathComponent("r\u{E9}.ogg"), decomposed = root.appendingPathComponent("re\u{301}.ogg")
    try Self.write("note", to: composed)
    try Self.write("note", to: decomposed)
    let first = try Self.decoded(composed, apart: apart, .parent), second = try Self.decoded(decomposed, apart: apart, .parent)
    let onePath = Self.systemBytes(composed) == Self.systemBytes(decomposed)
    print("decoded, two forms: one path \(onePath), \(first.lastPathComponent), \(second.lastPathComponent)")
    if !onePath { #expect(first != second) }
  }

  // MARK: decoding into it (with no audio)

  struct Stopped: Error {}

  /// Each note finds its own again in one folder, and in an empty one it is decoded again.
  @Test func eachNoteFindsItsOwnDecodedFile() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let notes: [URL] = ["..ogg", "..opus", "one.ogg", "one.opus"].map { root.appendingPathComponent("notes", isDirectory: true).appendingPathComponent($0) }
    for note in notes { try Self.write("note \(note.lastPathComponent)", to: note) }
    for _ in 0..<2 {
      try FileManager.default.createDirectory(at: apart, withIntermediateDirectories: true)
      for note in notes {
        let file = try Self.decoded(note, apart: apart, .parent)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        try VoicePlayer.decodeApart(note, to: file) { from, to in try Data("audio of \(Self.name(from))".utf8).write(to: to) }
      }
      for note in notes {
        let file = try Self.decoded(note, apart: apart, .parent)
        #expect(try Self.text(file) == "audio of \(Self.name(note))")
        #expect(try Self.text(note) == "note \(note.lastPathComponent)")
      }
      let kept = try FileManager.default.contentsOfDirectory(atPath: apart.path)
      #expect(kept.count == notes.count)
      try FileManager.default.removeItem(at: apart)
    }
  }

  nonisolated static func name(_ url: URL) -> String { url.lastPathComponent }

  /// In this order of two decodes, nothing is at the file's place before the first is done, and that one stays.
  @Test func ofTwoDecodesTheFirstToFinishStays() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let note = root.appendingPathComponent("one.ogg")
    try Self.write("note", to: note)
    let file = try Self.decoded(note, apart: root.appendingPathComponent("decoded-voice", isDirectory: true), .parent)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try VoicePlayer.decodeApart(note, to: file) { _, outer in
      try Data("out".utf8).write(to: outer)
      #expect(outer != file && !FileManager.default.fileExists(atPath: file.path))
      try VoicePlayer.decodeApart(note, to: file) { _, inner in
        #expect(inner != outer)
        try Data("inner, whole".utf8).write(to: inner)
        #expect(!FileManager.default.fileExists(atPath: file.path))
      }
      #expect(try Data(contentsOf: file) == Data("inner, whole".utf8))
      try Data("outer, whole".utf8).write(to: outer)
    }
    #expect(try Self.text(file) == "inner, whole")
    let kept = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
    #expect(kept == [file.lastPathComponent])
  }

  /// A decode that fails, or a part left by a crash, is never the note's decoded file. The part left is not touched.
  @Test func aPartIsNeverTheDecodedFile() throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let note = root.appendingPathComponent("one.ogg")
    let apart = root.appendingPathComponent("decoded-voice", isDirectory: true)
    let left = apart.appendingPathComponent("part-\(UUID().uuidString).caf")
    try Self.write("note", to: note)
    try Self.write("half", to: left)
    let file = try Self.decoded(note, apart: apart, .parent)
    #expect(file != left)
    #expect(throws: Stopped.self) {
      try VoicePlayer.decodeApart(note, to: file) { _, part in
        try Data("ha".utf8).write(to: part)
        throw Stopped()
      }
    }
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try VoicePlayer.decodeApart(note, to: file) { _, part in try Data("whole".utf8).write(to: part) }
    #expect(try Self.text(file) == "whole")
    #expect(try Self.text(left) == "half")
    let kept = try FileManager.default.contentsOfDirectory(atPath: apart.path)
    #expect(Set(kept) == [file.lastPathComponent, left.lastPathComponent])
  }

  // MARK: what is played, and this run's folder (with no audio)

  /// The decodes a test's decoder was asked for.
  final class Decodes: Sendable {
    private let list = Mutex<[URL]>([])
    var all: [URL] { list.withLock { $0 } }
    /// Writes [text] for each.
    func write(_ text: String) -> @Sendable (URL, URL) throws -> Void {
      { _, to in
        self.list.withLock { $0.append(to) }
        try Data(text.utf8).write(to: to)
      }
    }
  }

  /// A folder for one run in [caches]; [names] in order when given, then "last" each time.
  static func run(_ caches: URL, _ names: [String]? = nil) -> DecodedFolder {
    guard let names else { return DecodedFolder(parent: caches) }
    var rest = names
    return DecodedFolder(parent: caches) { rest.isEmpty ? "last" : rest.removeFirst() }
  }

  /// An ordinary note is decoded beside it, once, straight to its place, and no folder is made.
  @Test(arguments: ["note.ogg", "Talk. part two", "note\u{0600}.ogg", "no extension"])
  func anOrdinaryNoteIsDecodedBesideIt(name: String) async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let note = root.appendingPathComponent(name)
    try Self.write("note", to: note)
    let place = note.deletingPathExtension().appendingPathExtension("decoded.caf")
    let decodes = Decodes(), folder = Self.run(caches)
    for _ in 0..<2 {
      let file = try await VoicePlayer.playable(note, folder: folder, decode: decodes.write("audio"))
      #expect(file == place && file.path == place.path)
    }
    #expect(decodes.all == [place])
    #expect(try Self.text(place) == "audio")
    #expect(!FileManager.default.fileExists(atPath: caches.path))
  }

  /// When the URL's calls give the note itself, it is played as it is: never decoded, never written to, nothing made.
  @Test(arguments: ["..ogg", "one.ogg", "note.decoded.caf", ".ogg"])
  func aNoteThatIsItsOwnFileIsNotDecoded(name: String) async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let note = root.appendingPathComponent(name)
    try Self.write("note", to: note)
    let decodes = Decodes(), folder = Self.run(caches)
    let file = try await VoicePlayer.playable(note, earlier: note, folder: folder, decode: decodes.write("audio"))
    #expect(file == note)
    #expect(try Self.text(note) == "note")
    // Gone: the player has nothing to open, and nothing is put there.
    try FileManager.default.removeItem(at: note)
    let gone = try await VoicePlayer.playable(note, earlier: note, folder: folder, decode: decodes.write("audio"))
    #expect(gone == note && !FileManager.default.fileExists(atPath: note.path))
    #expect(decodes.all.isEmpty && !FileManager.default.fileExists(atPath: caches.path))
  }

  /// Each run has a new folder, made when it is needed, for this user only. A run finds its own files again, and no
  /// file of an earlier one, also under the exact name; those stay as they are.
  @Test(arguments: NoPlace.allCases) func aNewRunUsesNoEarlierFolder(_ place: NoPlace) async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let note = root.appendingPathComponent("notes", isDirectory: true).appendingPathComponent("..ogg")
    try Self.write("note", to: note)
    let decodes = Decodes(), first = Self.run(caches)
    #expect(!FileManager.default.fileExists(atPath: caches.path))
    let key = try VoicePlayer.decodedKey(note)
    let old = try VoicePlayer.decodedApart(key, in: caches.appendingPathComponent("decoded-voice", isDirectory: true))
    try Self.write("earlier", to: old)

    let file = try await VoicePlayer.playable(note, earlier: place.url(for: note), folder: first, decode: decodes.write("first run"))
    let again = try await VoicePlayer.playable(note, earlier: place.url(for: note), folder: first, decode: decodes.write("again"))
    #expect(again == file && decodes.all.count == 1)
    let made = try first.url()
    #expect(file.deletingLastPathComponent().path == made.path && made.lastPathComponent.hasPrefix("decoded-voice-"))
    let mode = try FileManager.default.attributesOfItem(atPath: made.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o700)

    let second = Self.run(caches)
    let next = try await VoicePlayer.playable(note, earlier: place.url(for: note), folder: second, decode: decodes.write("second run"))
    #expect(next.lastPathComponent == file.lastPathComponent && next.path != file.path && next.path != old.path)
    #expect(try Self.text(next) == "second run")
    #expect(try Self.text(file) == "first run")
    #expect(try Self.text(old) == "earlier")
    #expect(try Self.text(note) == "note")
  }

  /// A sent file can keep a date that is known. One fixed folder would find a file put there for it; a run's does not.
  @Test func aSentNoteWithAKnownDateUsesNoFileThatWasThere() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let files = ComposerFiles(caches: caches)
    let original = root.appendingPathComponent("picked", isDirectory: true).appendingPathComponent("..ogg")
    try Self.write("note", to: original)
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: original.path)
    let copy = try files.copy(original)
    files.settle(copy.path, fileId: "item1", name: "..ogg")
    let note = try files.downloaded(fileId: "item1", name: "..ogg")
    let kept = try FileManager.default.attributesOfItem(atPath: note.path)[.modificationDate] as? Date
    print("sent file keeps its date: \(kept == date)")

    let fixed = caches.appendingPathComponent("decoded-voice", isDirectory: true)
    let planted = try Self.decoded(note, apart: fixed, .parent)
    try Self.write("was there", to: planted)
    let found = try Self.decoded(note, apart: fixed, .parent)
    #expect(try Self.text(found) == "was there", "a fixed folder finds it")
    let decodes = Decodes()
    let file = try await VoicePlayer.playable(note, earlier: NoPlace.parent.url(for: note), folder: Self.run(caches), decode: decodes.write("audio"))
    #expect(file.path != planted.path && decodes.all.count == 1)
    #expect(try Self.text(file) == "audio")
    #expect(try Self.text(planted) == "was there")
  }

  /// A folder, a file or a link that is there is never the run's folder, and is left as it is.
  @Test func whatIsThereIsNeverTheRunsFolder() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let caches = root.appendingPathComponent("caches", isDirectory: true), target = root.appendingPathComponent("target", isDirectory: true)
    let note = root.appendingPathComponent("..ogg")
    try Self.write("note", to: note)
    let key = try VoicePlayer.decodedKey(note)
    let names: [String] = ["folder", "file", "link", "dangling"]
    try Self.write("there", to: VoicePlayer.decodedApart(key, in: caches.appendingPathComponent("folder", isDirectory: true)))
    try Self.write("there", to: VoicePlayer.decodedApart(key, in: target))
    try Self.write("a file", to: caches.appendingPathComponent("file"))
    try fm.createSymbolicLink(at: caches.appendingPathComponent("link"), withDestinationURL: target)
    try fm.createSymbolicLink(at: caches.appendingPathComponent("dangling"), withDestinationURL: root.appendingPathComponent("nothing"))
    let before = try fm.subpathsOfDirectory(atPath: root.path).sorted()

    // All five tries taken: an error, and nothing changes.
    let decodes = Decodes(), none = Self.run(caches, names + ["folder"])
    await #expect(throws: CocoaError.self) {
      try await VoicePlayer.playable(note, earlier: NoPlace.parent.url(for: note), folder: none, decode: decodes.write("audio"))
    }
    #expect(decodes.all.isEmpty)
    #expect(try fm.subpathsOfDirectory(atPath: root.path).sorted() == before)

    // The fifth is free.
    let file = try await VoicePlayer.playable(note, earlier: NoPlace.parent.url(for: note), folder: Self.run(caches, names + ["free"]),
                                              decode: decodes.write("audio"))
    #expect(file.deletingLastPathComponent().lastPathComponent == "free")
    #expect(try Self.text(file) == "audio")
    #expect(try Self.text(VoicePlayer.decodedApart(key, in: target)) == "there")
    #expect(try Self.text(caches.appendingPathComponent("file")) == "a file")
    #expect(!fm.fileExists(atPath: root.appendingPathComponent("nothing").path))
    let after = try fm.subpathsOfDirectory(atPath: root.path)
    #expect(Set(after).subtracting(before) == ["caches/free", "caches/free/" + file.lastPathComponent])
  }

  /// When the run's folder is gone, or another is in its place, a new one is made. One that changes during a decode
  /// gives an error, and the next try makes a new one.
  @Test func anotherFolderInItsPlaceIsNotUsed() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let fm = FileManager.default
    let caches = root.appendingPathComponent("caches", isDirectory: true), note = root.appendingPathComponent("..ogg")
    try Self.write("note", to: note)
    let earlier = NoPlace.parent.url(for: note)
    let decodes = Decodes(), folder = Self.run(caches)
    let file = try await VoicePlayer.playable(note, earlier: earlier, folder: folder, decode: decodes.write("first"))
    let made = file.deletingLastPathComponent()
    try fm.moveItem(at: made, to: root.appendingPathComponent("moved 1"))
    try Self.write("another's", to: file)
    let next = try await VoicePlayer.playable(note, earlier: earlier, folder: folder, decode: decodes.write("second"))
    #expect(next.path != file.path)
    #expect(try Self.text(next) == "second")
    #expect(try Self.text(file) == "another's")

    try fm.removeItem(at: next)
    let aside = root.appendingPathComponent("moved 2")
    await #expect(throws: (any Error).self) {
      try await VoicePlayer.playable(note, earlier: earlier, folder: folder) { _, part in
        let place = part.deletingLastPathComponent()
        try FileManager.default.moveItem(at: place, to: aside)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: false)
        try Data("swapped".utf8).write(to: part)
      }
    }
    let last = try await VoicePlayer.playable(note, earlier: earlier, folder: folder, decode: decodes.write("third"))
    #expect(last.deletingLastPathComponent().path != next.deletingLastPathComponent().path)
    #expect(try Self.text(last) == "third")
  }

  /// Accepted limits for these notes: a note that can't be decoded, or a caches folder that can't be made, gives an
  /// error, also where an earlier version has decoded audio. That audio is not used and not touched.
  @Test func aNoteThatCannotBeDecodedGivesAnError() async throws {
    let root = try Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let caches = root.appendingPathComponent("caches", isDirectory: true)
    let note = root.appendingPathComponent("notes", isDirectory: true).appendingPathComponent("..ogg")
    let earlier = NoPlace.parent.url(for: note)
    try Self.write("damaged", to: note)
    try Self.write("earlier audio", to: earlier)
    await #expect(throws: Stopped.self) {
      try await VoicePlayer.playable(note, earlier: earlier, folder: Self.run(caches)) { _, _ in throw Stopped() }
    }
    let blocked = root.appendingPathComponent("blocked")
    try Self.write("a file", to: blocked)
    let decodes = Decodes()
    await #expect(throws: (any Error).self) {
      try await VoicePlayer.playable(note, earlier: earlier, folder: Self.run(blocked), decode: decodes.write("audio"))
    }
    #expect(decodes.all.isEmpty)
    #expect(try Self.text(earlier) == "earlier audio")
    #expect(try Self.text(note) == "damaged")
    #expect(try Self.text(blocked) == "a file")
    // One that is gone makes no folder.
    try FileManager.default.removeItem(at: note)
    let unused = root.appendingPathComponent("unused", isDirectory: true)
    await #expect(throws: CocoaError.self) {
      try await VoicePlayer.playable(note, earlier: earlier, folder: Self.run(unused), decode: decodes.write("audio"))
    }
    #expect(decodes.all.isEmpty && !FileManager.default.fileExists(atPath: unused.path))
  }

  /// The same for a name that is all dots. The system may keep it beside the note by itself: what is printed says so.
  @Test(arguments: ["..ogg", "...ogg", ".ogg"])
  func aDecodedVoiceNoteStaysBesideIt(name: String) throws { try Self.expectItsPlace(name) }
}

/// Answers every request with the same bytes, and remembers the paths asked for. Only [FileCacheLocalTests] uses it.
final class FileStub: URLProtocol, @unchecked Sendable {
  private struct State { var body = Data(); var paths: [String] = [] }
  private static let state = Mutex(State())

  static var paths: [String] { state.withLock { $0.paths } }
  static func reset(_ body: Data) { state.withLock { $0 = State(body: body) } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let path = request.url?.path ?? ""
    let body = Self.state.withLock { s -> Data in s.paths.append(path); return s.body }
    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: body)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
