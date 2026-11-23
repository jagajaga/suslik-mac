import Foundation
import Testing
@testable import SuslikKit

/// A file put in a composer is copied into this Mac's own folder at once, and the copy is what is shown, uploaded and
/// opened: what was dropped is often another app's temporary file (the screenshot thumbnail's, a promise from Photos
/// or Mail) and can be gone before the upload (found shipping 2.1.45). Once the server has the message the copy is its
/// downloaded copy; copies nothing needs go.
@MainActor @Suite struct ComposerFilesTests {
  /// A cache folder of the test's own, with a space in its path.
  static func caches() -> ComposerFiles {
    ComposerFiles(caches: FileManager.default.temporaryDirectory.appendingPathComponent("composer files \(UUID().uuidString)", isDirectory: true))
  }

  /// A temporary file of another app: [name] (spaces and all) in a folder of its own.
  static func theirs(_ name: String = "Screenshot 2026-11-23 at 10.00.00.png", bytes: Data = Data((0..<4096).map { UInt8($0 % 251) })) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TemporaryItems \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try bytes.write(to: url)
    return url
  }

  static func store(_ files: ComposerFiles) -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.composerFiles = files
    return s
  }

  @Test func theCopyKeepsTheNameAndOutlivesTheOriginal() throws {
    let files = Self.caches()
    let original = try Self.theirs()
    let bytes = try Data(contentsOf: original)
    let copy = try files.copy(original)
    try FileManager.default.removeItem(at: original)
    #expect(copy.lastPathComponent == "Screenshot 2026-11-23 at 10.00.00.png")
    #expect(try Data(contentsOf: copy) == bytes)
    #expect(files.owns(copy.path) && !files.owns(original.path))
    #expect(copy.deletingLastPathComponent().deletingLastPathComponent().standardizedFileURL == files.root.standardizedFileURL,
            "each copy in a folder of its own under the root")
  }

  /// Two files of the same name (two screenshots dragged from two folders) are two copies, neither overwritten.
  @Test func sameNamesDoNotClash() throws {
    let files = Self.caches()
    let a = try files.copy(try Self.theirs("image.png", bytes: Data("a".utf8)))
    let b = try files.copy(try Self.theirs("image.png", bytes: Data("b".utf8)))
    #expect(a != b && a.lastPathComponent == "image.png" && b.lastPathComponent == "image.png")
    #expect(try Data(contentsOf: a) == Data("a".utf8) && Data(contentsOf: b) == Data("b".utf8))
  }

  @Test func aCopyIsNotCopiedAgain() throws {
    let files = Self.caches()
    let copy = try files.copy(try Self.theirs())
    #expect(try files.copy(copy) == copy)
  }

  @Test func aCloneIsMadeAtOnceUnderItsOwnName() throws {
    let files = Self.caches()
    let original = try Self.theirs("my report (final).pdf")
    let clone = try #require(files.clone(original, into: try files.newFolder()), "the temporary folder and the caches are on one APFS disk")
    try FileManager.default.removeItem(at: original)
    #expect(clone.lastPathComponent == "my report (final).pdf" && FileManager.default.fileExists(atPath: clone.path))
  }

  @Test func aPromisedFileKeepsTheNameItsAppGaveIt() {
    let tmp = URL(fileURLWithPath: "/private/var/folders/x/T/com.apple.Photos/0D1F-UUID.jpeg")
    #expect(ComposerFiles.name(suggested: "IMG_0042", file: tmp) == "IMG_0042.jpeg")
    #expect(ComposerFiles.name(suggested: "Holiday plan.pdf", file: tmp) == "Holiday plan.pdf")
    #expect(ComposerFiles.name(suggested: "  ", file: URL(fileURLWithPath: "/tmp/Screenshot 1.png")) == "Screenshot 1.png")
    #expect(ComposerFiles.name(suggested: nil, file: URL(fileURLWithPath: "/tmp/a b.png")) == "a b.png")
    #expect(ComposerFiles.name(suggested: "a/b", file: URL(fileURLWithPath: "/tmp/x")) == "a-b")
  }

  /// The whole way: dropped, the original deleted at once (the thumbnail went away), sent while that is long gone:
  /// the waiting bubble draws the copy, the upload reads it, and once the server has the message the copy is the
  /// file's downloaded copy (the same bytes, its folder gone), with the bubble still told where it was sent from.
  @Test func aDroppedFileDeletedRightAwayStillUploadsAndIsKeptAsTheDownload() async throws {
    let files = Self.caches()
    let s = Self.store(files)
    await s.open(101)
    let original = try PendingPictureTests.screenshot()
    let bytes = try Data(contentsOf: original)
    let copy = try files.copy(original)
    try FileManager.default.removeItem(at: original)

    s.send(chatId: 101, text: "", files: [copy])
    let cid = try #require(s.outbox.all.first?.clientId)
    let waiting = try #require(s.timeline(101).last?.attachments.first)
    #expect(waiting.localPath == copy.path && waiting.width == 1440 && waiting.height == 2971)
    await s.flushOutbox()

    #expect(s.outbox.all.isEmpty)
    let sent = try #require(s.timeline(101).last { $0.clientId == cid }?.attachments.first)
    #expect(!sent.fileId.hasPrefix("local:") && sent.name == "Screenshot 2026-11-23 at 10.00.00.png")
    #expect(s.sentFrom[sent.fileId] == copy.path)
    let kept = files.downloaded(fileId: sent.fileId, name: sent.name)
    #expect(try Data(contentsOf: kept) == bytes, "the copy is the file's downloaded copy")
    #expect(!FileManager.default.fileExists(atPath: copy.path))
    #expect(!FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path), "its folder goes too")
  }

  /// A file of a send that also went with another waiting send (a resend split) stays until both are sent.
  @Test func aCopyAnotherSendStillUploadsStays() async throws {
    let files = Self.caches()
    let s = Self.store(files)
    await s.open(101)
    let copy = try files.copy(try Self.theirs())
    var later = PendingSend(chatId: 102, text: "")
    later.uploads = [copy.path]
    later.failed = "waiting"
    s.outbox.add(later)
    s.send(chatId: 101, text: "", files: [copy])
    await s.flushOutbox()
    #expect(FileManager.default.fileExists(atPath: copy.path))
    s.releaseComposerFile(copy)
    #expect(FileManager.default.fileExists(atPath: copy.path), "the composer letting go does not take it from the send")
  }

  /// Files that were never copies (a voice note in the temporary folder, an outbox from before copies) stay put.
  @Test func filesThatAreNotCopiesAreLeftAlone() async throws {
    let files = Self.caches()
    let s = Self.store(files)
    await s.open(101)
    let voice = try Self.theirs("voice.ogg")
    s.send(chatId: 101, text: "", files: [voice])
    await s.flushOutbox()
    #expect(s.outbox.all.isEmpty && FileManager.default.fileExists(atPath: voice.path))
    files.release(voice.path)
    #expect(FileManager.default.fileExists(atPath: voice.path))
  }

  @Test func aFileTakenOutOfTheComposerGoes() throws {
    let files = Self.caches()
    let s = Self.store(files)
    let copy = try files.copy(try Self.theirs())
    s.releaseComposerFile(copy)
    #expect(!FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
  }

  @Test func aFailedSendGivenUpOnTakesItsCopiesWithIt() throws {
    let files = Self.caches()
    let s = Self.store(files)
    let copy = try files.copy(try Self.theirs())
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [copy.path]
    p.failed = "too large"
    s.outbox.add(p)
    s.discard(clientId: p.clientId)
    #expect(!FileManager.default.fileExists(atPath: copy.path))
  }

  @Test func aSendTakenBackForCorrectingTakesItsCopiesWithIt() throws {
    let files = Self.caches()
    let s = Self.store(files)
    let copy = try files.copy(try Self.theirs())
    var p = PendingSend(chatId: 101, text: "typo")
    p.uploads = [copy.path]
    p.failed = "offline"
    s.outbox.add(p)
    #expect(s.takeBackLast(101)?.takenBack == true)
    #expect(!FileManager.default.fileExists(atPath: copy.path))
  }

  /// At launch: old copies nothing refers to go; a draft's and a waiting send's stay, and so does anything new (a
  /// drop on its way into a composer).
  @Test func theLaunchSweepKeepsWhatIsStillNeeded() throws {
    let files = Self.caches()
    let drafted = try files.copy(try Self.theirs("drafted.png"))
    let waiting = try files.copy(try Self.theirs("waiting.png"))
    let orphan = try files.copy(try Self.theirs("orphan.png"))
    let fresh = try files.copy(try Self.theirs("fresh.png"))
    let old = Date().addingTimeInterval(-4 * 24 * 3600)
    for u in [drafted, waiting, orphan] {
      try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: u.deletingLastPathComponent().path)
    }
    files.sweep(keeping: [drafted.path, waiting.path])
    #expect(FileManager.default.fileExists(atPath: drafted.path))
    #expect(FileManager.default.fileExists(atPath: waiting.path))
    #expect(FileManager.default.fileExists(atPath: fresh.path))
    #expect(!FileManager.default.fileExists(atPath: orphan.deletingLastPathComponent().path))
  }

  @Test func theStoreSweepKnowsDraftsAndTheOutbox() async throws {
    let files = Self.caches()
    let s = Self.store(files)
    let drafted = try files.copy(try Self.theirs("drafted.png"))
    let waiting = try files.copy(try Self.theirs("waiting.png"))
    let orphan = try files.copy(try Self.theirs("orphan.png"))
    for u in [drafted, waiting, orphan] {
      try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-4 * 24 * 3600)], ofItemAtPath: u.deletingLastPathComponent().path)
    }
    s.drafts.set(ChatDraft(text: "", files: [drafted]), for: 7)
    var p = PendingSend(chatId: 8, text: "")
    p.uploads = [waiting.path]
    p.failed = "offline"
    s.outbox.add(p)
    s.sweepComposerFiles()
    for _ in 0..<100 where FileManager.default.fileExists(atPath: orphan.path) { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!FileManager.default.fileExists(atPath: orphan.path))
    #expect(FileManager.default.fileExists(atPath: drafted.path) && FileManager.default.fileExists(atPath: waiting.path))
  }

  /// Shared in (the Dock, Open With, Services): copied as before, now into the same folder as drops.
  @Test func sharedFilesAreCopiesToo() async throws {
    let files = Self.caches()
    let s = Self.store(files)
    await s.refresh()
    let original = try Self.theirs("shared in.png")
    let c = try #require(await s.shareIntoNewChat(files: [original]))
    let got = try #require(s.incoming[c.id]?.files.first)
    #expect(files.owns(got.path) && got.lastPathComponent == "shared in.png")
  }
}
