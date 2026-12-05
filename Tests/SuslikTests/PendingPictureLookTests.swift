import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A picture he sends (Android 2.1.33's finding: the Mac's waiting bubble was a grey box until the server confirmed it):
/// drawn from the file on this Mac while it waits, decoded no larger than it is drawn, and when the server has it the
/// same picture at the same place and size in the very first frame of the sent row, then from the server's copy.
@MainActor
@Suite(.serialized) struct PendingPictureLookTests {
  /// A screenshot-like picture (bands of colour, rows of "text") of [width]×[height] named [name], in a folder with a
  /// space in its name. PNG, or JPEG for a camera-sized photo.
  static func picture(_ name: String, width: Int, height: Int, type: UTType = .png) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("sent pictures \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    for band in 0..<12 {
      let y = height * band / 12
      ctx.setFillColor(NSColor(hue: CGFloat(band) / 12, saturation: 0.75, brightness: 0.85, alpha: 1).cgColor)
      ctx.fill(CGRect(x: 0, y: y, width: width, height: height / 12 + 1))
      ctx.setFillColor(CGColor(gray: band % 2 == 0 ? 1 : 0.1, alpha: 1))
      for line in 0..<6 { ctx.fill(CGRect(x: width / 24, y: y + height / 100 + line * height / 90, width: width * 3 / 4 - (line * 97 % (width / 4)), height: height / 200 + 1)) }
    }
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
    #expect(CGImageDestinationFinalize(dest))
    return url
  }

  // MARK: decoding

  /// A 1440×2971 screenshot is drawn at 310×640 pt (640 tall at most); at 2x that needs 620×1280 px, not the
  /// original's 17 MB: the decoded picture is the thumbnail, while its point size stays the original's, so the layout
  /// (and the switch to the server's copy) follows the original.
  @Test func aLargeScreenshotIsDecodedAtTheSizeItIsDrawn() throws {
    let url = try PendingPictureLookTests.picture("Screenshot 2026-11-23 at 10.00.00.png", width: 1440, height: 2971)
    let d = try #require(ChatPictures.decode(url, scale: 2))
    #expect(d.pixels == CGSize(width: 1440, height: 2971))
    #expect(max(d.image.width, d.image.height) <= 1280, "decoded \(d.image.width)×\(d.image.height)")
    #expect(max(d.image.width, d.image.height) >= 1279, "not blurrier than drawn: \(d.image.width)×\(d.image.height)")
    let img = ChatPictures.image(d, scale: 2)
    #expect(img.size == CGSize(width: 720, height: 1485.5))
    let drawn = ChatPictures.drawnSize(natural: img.size)
    #expect(drawn.height == 640 && abs(drawn.width - 640 * 1440 / 2971) < 0.01)
  }

  @Test func aCameraPhotoIsDecodedAtTheSizeItIsDrawn() throws {
    let url = try PendingPictureLookTests.picture("IMG 0001.jpg", width: 6000, height: 4000, type: .jpeg)
    let d = try #require(ChatPictures.decode(url, scale: 2))
    #expect(d.pixels == CGSize(width: 6000, height: 4000))
    #expect(d.image.width <= 1120 && d.image.width >= 1119, "decoded \(d.image.width)×\(d.image.height)")
    #expect(ChatPictures.drawnSize(natural: ChatPictures.image(d, scale: 2).size) == CGSize(width: 560, height: 560 / 1.5))
  }

  /// Never blown up: a small picture is decoded at its own size and drawn at its own point size.
  @Test func aSmallPictureKeepsItsOwnSize() throws {
    let url = try PendingPictureLookTests.picture("small one.png", width: 300, height: 200)
    let d = try #require(ChatPictures.decode(url, scale: 2))
    #expect(d.image.width == 300 && d.image.height == 200)
    #expect(ChatPictures.drawnSize(natural: ChatPictures.image(d, scale: 2).size) == CGSize(width: 150, height: 100))
  }

  /// The placeholder (pixel size known from the attachment, nothing decoded yet) has the decoded picture's size.
  @Test func thePlaceholderHasThePicturesSize() throws {
    let url = try PendingPictureLookTests.picture("Pasted Image 2026-11-23 at 10.00.00.png", width: 1440, height: 2971)
    let a = Attachment.local(path: url.path)
    let placeholder = ChatPictures.drawnSize(natural: CGSize(width: CGFloat(a.width) / 2, height: CGFloat(a.height) / 2))
    let d = try #require(ChatPictures.decode(url, scale: 2))
    #expect(placeholder == ChatPictures.drawnSize(natural: ChatPictures.image(d, scale: 2).size))
  }

  @Test func aWaitingFileOpensWhereItIs() async throws {
    let url = try PendingPictureLookTests.picture("Pasted Image 2026-11-23 at 10.00.00.png", width: 40, height: 30)
    let a = Attachment.local(path: url.path)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("waiting file \(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let opened = try await FileCache(files: ComposerFiles(caches: root)).url(for: a, backend: DemoBackend(wordDelay: 0))
    #expect(opened == url)
    #expect(!FileManager.default.fileExists(atPath: root.path), "nothing is downloaded")
  }

  // MARK: the bubble

  /// The waiting bubble draws the picture from this Mac; when the server has the message, the sent row draws the same
  /// picture at the same place in its first frame (no grey box, no jump), and still after the server's copy is in.
  /// Light and dark, two widths; `SUSLIK_SNAPSHOTS=DIR` also writes the renders (whole list and the picture, 2x).
  @Test func theSentPictureNeverBlinks() async throws {
    let url = try PendingPictureLookTests.picture("Screenshot 2026-11-23 at 10.00.00.png", width: 1440, height: 2971)
    let out = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let out { try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true) }
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [CGFloat(760), 1400] {
        let tag = "\(name)-\(Int(width))"
        // A copy per run: every run starts with nothing decoded.
        let file = url.deletingLastPathComponent().appendingPathComponent("\(tag) \(url.lastPathComponent)")
        try FileManager.default.copyItem(at: url, to: file)
        let h = ChatListTests.Harness(width: width, height: 900)
        h.window.appearance = NSAppearance(named: look)
        await h.store.open(101)
        var p = PendingSend(chatId: 101, text: "")
        p.uploads = [file.path]
        h.store.outbox.add(p)
        let mine = { h.store.timeline(101).filter { $0.clientId == p.clientId } }
        await h.show(mine(), request: ScrollRequest(message: nil, animated: false))
        let firstLayout = try picture(h)
        // The bubble's shape is final before the picture is decoded.
        #expect(firstLayout.rect.height > 600, "\(tag): \(firstLayout.rect)")
        // Waited for on screen, not in the cache (which may drop it any moment): the waiting bubble draws the picture.
        await until("\(tag): the waiting picture drawn") { (try? picture(h).colourful) ?? 0 > 0.5 }
        await h.settle(count: 1)
        let waiting = try picture(h)
        #expect(waiting.rect == firstLayout.rect, "\(tag): the bubble changed size when its picture came")
        #expect(waiting.colourful > 0.5, "\(tag): the waiting bubble is not drawing the picture (\(waiting.colourful))")

        // The server has it: the sent row, first frame. The cache drops everything first, as it may at any time (memory
        // pressure on a busy Mac did, now and then): the sent row's picture must not depend on it.
        ChatPictures.evict()
        await h.store.flushOutbox()
        let sent = try #require(mine().first)
        #expect(sent.id > 0 && sent.attachments.first?.localPath == nil)
        await h.show(mine(), request: ScrollRequest(message: nil, animated: false))
        let first = try picture(h)
        #expect(first.rect == waiting.rect, "\(tag): the picture moved or changed size when sent")
        #expect(first.colourful > 0.5, "\(tag): the sent row's first frame has no picture (\(first.colourful))")
        #expect(difference(first.pixels, waiting.pixels) < 2, "\(tag): the sent row's first frame is another picture")

        // And with the server's copy in.
        let fileId = try #require(sent.attachments.first?.fileId)
        await until("\(tag): the server's copy") { ChatPictures.cached(.server(fileId: fileId, sentFrom: nil)).image != nil }
        ChatPictures.evict()
        await h.settle(count: 1)
        let server = try picture(h)
        #expect(server.rect == waiting.rect && difference(server.pixels, waiting.pixels) < 2, "\(tag): the server's copy looks different")

        if let out {
          try png(firstLayout.whole, "\(out)/sent-picture-\(tag)-0-laid-out.png")
          try png(waiting.whole, "\(out)/sent-picture-\(tag)-1-waiting.png")
          try png(waiting.crop, "\(out)/sent-picture-\(tag)-1-waiting-picture.png")
          try png(first.whole, "\(out)/sent-picture-\(tag)-2-sent-first-frame.png")
          try png(server.whole, "\(out)/sent-picture-\(tag)-3-server-copy.png")
          try png(server.crop, "\(out)/sent-picture-\(tag)-3-server-copy-picture.png")
        }
      }
    }
  }

  /// A picture put in the composer (pasted, dropped or picked: a file each way) is decoded while he writes, so the bubble
  /// Send makes has it in its very first frame.
  @Test(arguments: [760, 1400] as [CGFloat]) func aComposerPictureIsInTheBubblesFirstFrame(width: CGFloat) async throws {
    let file = try PendingPictureLookTests.picture("Pasted Image 2026-11-23 at 10.00.0\(Int(width)).png", width: 1440, height: 2971)
    let composer = -Int64(width)   // its own composer: the two widths may run at once
    ChatPictures.prepare([file], chat: composer)
    defer { ChatPictures.prepare([], chat: composer) }
    await until("the composer's picture decoded") { ChatPictures.cached(.local(path: file.path)).image != nil }
    let h = ChatListTests.Harness(width: width, height: 900)
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [file.path]
    await h.show([p.localMessage], request: ScrollRequest(message: nil, animated: false))
    let first = try picture(h)
    #expect(first.colourful > 0.5, "\(Int(width)): the first frame has no picture (\(first.colourful))")
    #expect(first.rect.height == 640, "\(Int(width)): \(first.rect)")
  }

  /// The cache may drop any picture at any time (memory pressure, other pictures crowding it: CI, where other suites
  /// decode theirs in the same process). The composer's waits for its bubble: decoded once, it must stay until sent.
  @Test func aComposerPictureOutlastsTheCacheDroppingIt() async throws {
    let file = try PendingPictureLookTests.picture("Pasted Image 2026-11-23 at 10.00.99.png", width: 1440, height: 2971)
    ChatPictures.prepare([file], chat: -99)
    await until("the composer's picture decoded") { ChatPictures.cached(.local(path: file.path)).image != nil }
    ChatPictures.evict()
    #expect(ChatPictures.cached(.local(path: file.path)).image != nil, "dropped while the composer holds it")
    let h = ChatListTests.Harness(width: 760, height: 900)
    var p = PendingSend(chatId: 101, text: "")
    p.uploads = [file.path]
    await h.show([p.localMessage], request: ScrollRequest(message: nil, animated: false))
    #expect(try picture(h).colourful > 0.5, "the first frame has no picture")
    // Sent, or taken out of the composer: no longer held by it (nor among his recent own pictures, as after many sends).
    ChatPictures.prepare([], chat: -99)
    ChatPictures.evict(own: true)
    #expect(ChatPictures.cached(.local(path: file.path)).image == nil, "still held after the composer let it go")
  }

  // MARK: rendering

  struct Shot {
    /// The picture's place in the list (points, the list's own coordinates).
    var rect: CGRect
    var whole: CGImage
    var crop: CGImage
    /// RGBA bytes of [crop].
    var pixels: [UInt8]
    /// The share of the picture's pixels that are clearly coloured (the bands; about 3/4 of the picture, the rest is
    /// its grey "text"), where the placeholder has none.
    var colourful: Double
  }

  /// The list drawn offscreen at 2x, and the last row's picture in it: right-aligned in the row's top parts, as wide as
  /// ChatPictures draws it, as tall as the parts.
  private func picture(_ h: ChatListTests.Harness) throws -> Shot {
    h.list.container.layoutSubtreeIfNeeded()
    h.window.displayIfNeeded()
    let item = try #require(h.messageItems.last)
    let top = try #require(item.geometry.top)
    let index = item.index
    let row = try #require(h.list.table.viewNecessary(at: index))
    let view = h.list.container
    let natural = CGSize(width: CGFloat(item.message.attachments[0].width) / ChatPictures.scale,
                         height: CGFloat(item.message.attachments[0].height) / ChatPictures.scale)
    let w = ChatPictures.drawnSize(natural: natural).width
    let inRow = CGRect(x: top.maxX - w, y: top.minY, width: w, height: top.height)
    let rect = view.convert(inRow, from: row).integral
    let scale: CGFloat = 2
    let size = view.bounds.size
    let ctx = try #require(CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.scaleBy(x: scale, y: scale)
    h.window.effectiveAppearance.performAsCurrentDrawingAppearance {
      ctx.setFillColor(NSColor.windowBackgroundColor.cgColor)
      ctx.fill(CGRect(origin: .zero, size: size))
    }
    view.layer?.render(in: ctx)
    let whole = try #require(ctx.makeImage())
    // CGImage rows run top down; the view's y runs up unless it is flipped. 4 px in from the rounded corners.
    let y = view.isFlipped ? rect.minY : size.height - rect.maxY
    let cropRect = CGRect(x: rect.minX * scale, y: y * scale, width: rect.width * scale, height: rect.height * scale).insetBy(dx: 8, dy: 8)
    let crop = try #require(whole.cropping(to: cropRect))
    let pixels = rgba(crop)
    var coloured = 0
    for i in stride(from: 0, to: pixels.count, by: 4) {
      let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
      if max(r, g, b) - min(r, g, b) > 60 { coloured += 1 }
    }
    return Shot(rect: rect, whole: whole, crop: crop, pixels: pixels, colourful: Double(coloured) / Double(max(1, pixels.count / 4)))
  }

  private func rgba(_ image: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: image.width * image.height * 4)
    out.withUnsafeMutableBytes { buf in
      let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      ctx?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return out
  }

  /// The mean difference per channel (0…255) of two same-sized renders; infinite when their sizes differ.
  private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
    guard a.count == b.count, !a.isEmpty else { return .infinity }
    var sum = 0
    for i in a.indices { sum += abs(Int(a[i]) - Int(b[i])) }
    return Double(sum) / Double(a.count)
  }

  private func png(_ image: CGImage, _ path: String) throws {
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}
