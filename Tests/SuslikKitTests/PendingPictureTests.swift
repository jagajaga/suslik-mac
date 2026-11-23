import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SuslikKit

/// A picture he sends is drawn from the file on this Mac while the message waits (pasted, dropped or picked: a file
/// either way), and from the server's copy once the server has the message, with this Mac's file remembered for it so
/// the switch shows the same picture (Android 2.1.33's finding: the Mac's waiting bubble asked the server for a
/// "local:" id nobody serves and stayed grey).
@MainActor @Suite struct PendingPictureTests {
  /// A screenshot-like PNG of [width]×[height] named [name] (spaces and all), in a folder with a space in its name.
  nonisolated static func screenshot(_ name: String = "Screenshot 2026-11-23 at 10.00.00.png", width: Int = 1440, height: Int = 2971) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pending picture \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    // Bands of colour and rows of "text": something a screenshot looks like, and that is not one flat colour.
    for band in 0..<12 {
      let y = height * band / 12
      ctx.setFillColor(CGColor(srgbRed: CGFloat(band) / 12, green: 0.45, blue: 1 - CGFloat(band) / 12, alpha: 1))
      ctx.fill(CGRect(x: 0, y: y, width: width, height: height / 12 + 1))
      ctx.setFillColor(CGColor(gray: band % 2 == 0 ? 1 : 0.1, alpha: 1))
      for line in 0..<6 { ctx.fill(CGRect(x: 60, y: y + 30 + line * 34, width: width - 120 - (line * 97 % 400), height: 16)) }
    }
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
    #expect(CGImageDestinationFinalize(dest))
    return url
  }

  @Test func theWaitingBubbleShowsTheFileOnThisMac() throws {
    let url = try PendingPictureTests.screenshot()
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [url.path]
    let a = try #require(p.localMessage.attachments.first)
    #expect(a.fileId == "local:" + url.path && a.localPath == url.path)
    #expect(a.name == "Screenshot 2026-11-23 at 10.00.00.png" && a.mimeType == "image/png" && a.isImage)
    // Its shape before anything is decoded: the bubble is laid out at its final size.
    #expect(a.width == 1440 && a.height == 2971)
    #expect(a.size == (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value)
    #expect(PictureSource.of(a, sentFrom: [:]) == .local(path: url.path))
  }

  /// Uploaded but not yet sent (the send itself still to go, or a second file still uploading): still drawn from here,
  /// in the order they go. A forwarded file (on the server already, no path here) is not drawn as a local one.
  @Test func anUploadedFileStaysInTheBubbleUntilTheServerHasTheMessage() throws {
    let first = try PendingPictureTests.screenshot("Pasted Image 2026-11-23 at 10.00.00.png")
    let second = try PendingPictureTests.screenshot("second one.png", width: 400, height: 300)
    var p = PendingSend(chatId: 101, text: "two", fileIds: ["srv-1", "forwarded"])
    p.uploaded = ["srv-1": first.path]
    p.uploads = [second.path]
    let shown = p.localMessage.attachments
    #expect(shown.map(\.fileId) == ["local:" + first.path, "local:" + second.path])
    #expect(shown.map { [$0.width, $0.height] } == [[1440, 2971], [400, 300]])
  }

  @Test func theUploadedPathsSurviveARelaunch() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID()).json")
    var p = PendingSend(chatId: 4, text: "", fileIds: ["srv-9"])
    p.uploaded = ["srv-9": "/tmp/a b.png"]
    Outbox(url: url).add(p)
    #expect(Outbox(url: url).all.first?.uploaded == ["srv-9": "/tmp/a b.png"])
  }

  /// The whole send: local while it waits, the server's copy (its id, its pixel size) once the server has it, with the
  /// file it was sent from remembered for that id.
  @Test func theSentPictureComesFromTheServerWithItsLocalFileRemembered() async throws {
    let url = try PendingPictureTests.screenshot()
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.open(101)
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [url.path]
    s.outbox.add(p)
    let waiting = try #require(s.timeline(101).last?.attachments.first)
    #expect(PictureSource.of(waiting, sentFrom: s.sentFrom) == .local(path: url.path))

    await s.flushOutbox()
    #expect(s.outbox.all.isEmpty)
    let sent = try #require(s.timeline(101).last { $0.clientId == p.clientId })
    #expect(sent.id > 0 && sent.attachments.count == 1)
    let a = try #require(sent.attachments.first)
    #expect(a.localPath == nil && a.fileId.hasPrefix("demo-"))
    #expect(a.width == 1440 && a.height == 2971 && a.mimeType == "image/png")
    #expect(s.sentFrom[a.fileId] == url.path)
    #expect(PictureSource.of(a, sentFrom: s.sentFrom) == .server(fileId: a.fileId, sentFrom: url.path))
    // The server's copy is the same bytes.
    #expect(try await s.backend.fileData(fileId: a.fileId) == Data(contentsOf: url))
  }
}
