import AppKit
import Foundation
import SwiftUI
import Testing
import UniformTypeIdentifiers
import SuslikKit
@testable import Suslik

/// What is dropped or pasted into a composer arrives as copies of its own (ComposerFiles): a file the other app
/// deletes right after the drop (the screenshot thumbnail), promised files (Photos, Mail, a browser), a SwiftUI drop's
/// temporary copy, a bare picture. An ssh session has no pasteboard and no drag, so the pasteboard is stood in for by
/// what it is read into (IncomingFile) and by real NSItemProviders.
@MainActor @Suite(.serialized) struct FileIntakeTests {
  static func caches() -> ComposerFiles {
    ComposerFiles(caches: FileManager.default.temporaryDirectory.appendingPathComponent("intake \(UUID().uuidString)", isDirectory: true))
  }

  static func theirs(_ name: String, _ text: String = "bytes") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TemporaryItems \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
  }

  /// Until [ok], at most [seconds]. The copies land on the main actor, which this process's other suites keep busy
  /// for seconds at a time while the Mac also runs the other runner's build: 5 s was red there
  /// (promisedFilesArriveInTheirOrderUnderTheirNames), so the wait is long and ends as soon as they are in.
  static func until(_ seconds: Double = 30, _ ok: () -> Bool) async throws {
    let end = Date().addingTimeInterval(seconds)
    while !ok(), Date() < end { try await Task.sleep(for: .milliseconds(10)) }
  }

  /// [intake]'s copies of [items], once they are all in.
  static func take(_ items: [IncomingFile], _ intake: FileIntake) async throws -> [URL] {
    var got: [URL]?
    intake.take(items) { got = $0 }
    try await until { got != nil }
    return try #require(got, "the copies never came")
  }

  /// The screenshot thumbnail's case: its file is gone the moment the drop is over, and the composer still has it.
  @Test func aFileDeletedRightAfterTheDropIsStillThere() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    let original = try Self.theirs("Screenshot 2026-11-23 at 10.00.00.png", "the picture")
    var got: [URL]?
    intake.take([.file(original)]) { got = $0 }
    try FileManager.default.removeItem(at: original)
    try await Self.until { got != nil }
    let copy = try #require(got?.first)
    #expect(got?.count == 1 && files.owns(copy.path))
    #expect(copy.lastPathComponent == "Screenshot 2026-11-23 at 10.00.00.png")
    #expect(try String(contentsOf: copy, encoding: .utf8) == "the picture")
    #expect(!intake.busy)
  }

  /// Files from Photos or Mail: written by their app into the composer's folder when asked, later and on its own
  /// queue, under the names it gives them; a drop mixing them with ordinary files keeps its order.
  @Test func promisedFilesArriveInTheirOrderUnderTheirNames() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    let first = try Self.theirs("first one.txt", "1")
    let last = try Self.theirs("last one.txt", "3")
    var asked: URL?
    let photos = IncomingFile.Promised(count: 2) { dir, each in
      asked = dir
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
        for (name, text) in [("IMG_0042.HEIC", "2a"), ("IMG 0043.jpeg", "2b")] {
          let u = dir.appendingPathComponent(name)
          try? Data(text.utf8).write(to: u)
          each(u)
        }
      }
    }
    let got = try await Self.take([.file(first), .promised(photos), .file(last)], intake)
    #expect(got.map(\.lastPathComponent) == ["first one.txt", "IMG_0042.HEIC", "IMG 0043.jpeg", "last one.txt"])
    #expect(try got.map { try String(contentsOf: $0, encoding: .utf8) } == ["1", "2a", "2b", "3"])
    #expect(got.allSatisfy { files.owns($0.path) })
    #expect(asked.map { files.owns($0.path) } == true, "promises are written straight into the composer's own folder")
  }

  @Test func aPromiseThatFailsBringsNothingAndLeavesNoFolder() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    var asked: URL?
    let broken = IncomingFile.Promised(count: 1) { dir, each in asked = dir; DispatchQueue.global().async { each(nil) } }
    let got = try await Self.take([.promised(broken)], intake)
    #expect(got.isEmpty && !intake.busy)
    #expect(!FileManager.default.fileExists(atPath: try #require(asked).path))
  }

  /// A promise its app never keeps holds the composer (Send waits) only until the timeout.
  @Test func aPromiseNeverKeptStopsBeingWaitedFor() async throws {
    let intake = FileIntake(files: Self.caches())
    intake.promiseTimeout = 3
    var got: [URL]?
    intake.take([.promised(.init(count: 1) { _, _ in })]) { got = $0 }
    #expect(intake.busy, "Send waits while it is on its way")
    #expect(intake.jobs.first?.shown == false, "not shown at once: most copies are over before a frame")
    try await Self.until { intake.jobs.first?.shown == true }
    #expect(intake.jobs.first?.shown == true, "after a moment it shows in the composer")
    try await Self.until { got != nil }
    #expect(got == [] && !intake.busy)
  }

  @Test func stoppingAWaitThrowsAwayWhatComesLater() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    var asked: URL?
    var got: [URL]?
    let slow = IncomingFile.Promised(count: 1) { dir, each in
      asked = dir
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
        let u = dir.appendingPathComponent("late.pdf")
        try? Data("x".utf8).write(to: u)
        each(u)
      }
    }
    intake.take([.promised(slow)]) { got = $0 }
    intake.cancel(try #require(intake.jobs.first?.id))
    #expect(!intake.busy)
    try await Self.until { got != nil }
    #expect(got == [])
    #expect(!FileManager.default.fileExists(atPath: try #require(asked).appendingPathComponent("late.pdf").path))
  }

  /// A SwiftUI drop of a promised file: the provider's temporary copy is removed when its handler returns, so it is
  /// copied inside it, under the name the other app suggested (with the file's extension).
  @Test func aDropsTemporaryCopyIsCopiedBeforeItGoes() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    let source = try Self.theirs("0D1F7A.png", "png bytes")
    let p = NSItemProvider()
    p.suggestedName = "IMG_0042"
    p.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { done in
      done(source, false, nil)
      return nil
    }
    #expect(IncomingFile.usable(p))
    let got = try await Self.take([.provider(p)], intake)
    let copy = try #require(got.first)
    #expect(copy.lastPathComponent == "IMG_0042.png" && files.owns(copy.path))
    #expect(try String(contentsOf: copy, encoding: .utf8) == "png bytes")
  }

  @Test func aDroppedFileURLIsCopiedToo() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    let original = try Self.theirs("Screen Recording 2026-11-23 at 10.00.00.mov", "movie")
    let got = try await Self.take([.provider(NSItemProvider(object: original as NSURL))], intake)
    try FileManager.default.removeItem(at: original)
    let copy = try #require(got.first)
    #expect(copy.lastPathComponent == original.lastPathComponent && files.owns(copy.path))
    #expect(try String(contentsOf: copy, encoding: .utf8) == "movie")
  }

  /// A text drag over the chat is not a file: not taken (it would become a .txt).
  @Test func textIsNotAFile() {
    #expect(!IncomingFile.usable(NSItemProvider(object: "some words" as NSString)))
    #expect(!IncomingFile.usable(NSItemProvider(object: NSURL(string: "https://example.com/a.png")!)))
    let rtf = NSItemProvider()
    rtf.registerDataRepresentation(forTypeIdentifier: UTType.rtf.identifier, visibility: .all) { $0(Data(), nil); return nil }
    #expect(!IncomingFile.usable(rtf))
    let pdf = NSItemProvider()
    pdf.registerDataRepresentation(forTypeIdentifier: UTType.pdf.identifier, visibility: .all) { $0(Data(), nil); return nil }
    #expect(IncomingFile.usable(pdf))
  }

  /// A picture with no file (dragged out of a page): written as a PNG of its own.
  @Test func aBarePictureBecomesAPNG() async throws {
    let files = Self.caches()
    let intake = FileIntake(files: files)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let got = try await Self.take([.picture(try #require(rep.representation(using: .png, properties: [:])))], intake)
    let png = try #require(got.first)
    #expect(png.pathExtension == "png" && png.lastPathComponent.hasPrefix("Dropped Image ") && files.owns(png.path))
    #expect(NSImage(contentsOf: png) != nil)
  }

  /// A pasted picture is written into a composer folder of its own, which Clear Cache keeps.
  @Test func aPastedPictureIsWrittenIntoAComposerFolder() throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let url = try #require(PasteContent(image: rep.representation(using: .png, properties: [:])).attachments()?.first)
    defer { ComposerFiles.standard.release(url.path) }
    #expect(ComposerFiles.standard.owns(url.path), "not Caches/Suslik/pasted, which Clear Cache emptied under a waiting send")
  }

  /// Send waits for what is still being copied (it would go without it, and the file land in the next message).
  @Test func sendWaitsForCopies() {
    #expect(Composer.canSend(readOnly: false, copying: false, hasComments: false, text: "hi", files: []))
    #expect(!Composer.canSend(readOnly: false, copying: true, hasComments: false, text: "hi", files: []))
    #expect(!Composer.canSend(readOnly: false, copying: true, hasComments: false, text: "", files: [URL(fileURLWithPath: "/tmp/a.png")]))
    #expect(Composer.canSend(readOnly: false, copying: false, hasComments: false, text: " ", files: [URL(fileURLWithPath: "/tmp/a.png")]))
  }

  /// The composer while a big file and a promise are on their way, at two widths in light and dark
  /// (SUSLIK_SNAPSHOTS only: to look at).
  @Test func copyingRowsSnapshots() throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let intake = FileIntake(files: Self.caches())
    var big = FileIntake.Job(name: "Screen Recording 2026-11-23 at 10.00.00.mov", total: 2_000_000_000, done: 900_000_000)
    big.shown = true
    var promise = FileIntake.Job(name: "")
    promise.shown = true
    for look in [NSAppearance.Name.aqua, .darkAqua] {
      for width in [380, 760] as [CGFloat] {
        let size = NSSize(width: width, height: 220)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: look)
        intake.jobs = []
        let host = NSHostingView(rootView: IntakeHarness(intake: intake).frame(width: width, height: 220, alignment: .bottom)
          .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, look == .darkAqua ? .dark : .light))
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        // The copy on its way arrives after the composer is up (as a drop does).
        intake.jobs = [big, promise]
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/intake-\(Int(width))-\(look == .darkAqua ? "dark" : "light").png"))
      }
    }
  }
}

private struct IntakeHarness: View {
  let intake: FileIntake
  @State private var text = "Here is the recording"
  @State private var mentions: [Mention] = []
  @State private var files: [URL] = [URL(fileURLWithPath: "/tmp/Screenshot 2026-11-23 at 10.00.00.png")]
  @State private var reply: Message?
  @State private var spot = MentionSpot()
  @State private var control = ComposerControl()
  @State private var picker = MentionPickerModel(backend: DemoBackend(wordDelay: 0))

  var body: some View {
    Composer(text: $text, mentions: $mentions, files: $files, replyTo: $reply, readOnly: false, chatId: 1, picker: picker,
             control: control, spot: $spot, intake: intake, take: { _ in }, send: {}, editLast: { nil })
      .padding(.horizontal, 20).padding(.bottom, 14)
  }
}
