import AppKit
import SuslikKit
import UniformTypeIdentifiers

// feature: chat.paste
/// ⌘V in the composer of something that is not text (Android SusPaste): files copied in Finder are attached as they are,
/// a picture (a screenshot taken with ⌃⇧⌘4, an image copied from Preview, Photos or a web page) is written to a PNG and
/// attached. Text, and pictures that come with real text (a cell from Numbers), paste as text, as usual.
/// The composer itself does it (ComposerTextView.paste), so Edit ▸ Paste and ⌘V both work (owner, 2026-11-17:
/// "I still can't paste images in chat": the plain-text field did not even offer Paste for a picture).
struct PasteContent: Equatable {
  var files: [URL] = []
  /// The picture's bytes in any image format (PNG, TIFF, JPEG, HEIC), if there is one.
  var image: Data?
  var text: String?

  /// Image types a clipboard picture can come as.
  static let imageTypes: [NSPasteboard.PasteboardType] = [.png, .tiff, .init("public.jpeg"), .init("public.heic")]

  @MainActor static func read(_ pb: NSPasteboard) -> PasteContent {
    var c = PasteContent()
    c.files = (pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    if let t = pb.availableType(from: imageTypes) { c.image = pb.data(forType: t) }
    c.text = pb.string(forType: .string)
    return c
  }

  /// Text worth pasting as text: more than a lone URL or file name (a browser's "Copy Image" adds the picture's
  /// address; a Numbers cell or a styled paragraph comes with a picture of itself plus its words, which stay text).
  var hasRealText: Bool {
    guard let s = text?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return false }
    return s.contains(where: { $0.isWhitespace })
  }

  /// Whether ⌘V attaches something rather than pasting text.
  var attaches: Bool { !files.isEmpty || (image != nil && !hasRealText) }

  /// The files ⌘V attaches (the clipboard's own files, which the composer then copies: FileIntake; or a picture
  /// written as a PNG in a composer folder of its own, ComposerFiles), or nil to paste text.
  func attachments(dir: URL? = nil, now: Date = Date()) -> [URL]? {
    if !files.isEmpty { return files }
    guard let data = image, !hasRealText else { return nil }
    return PasteContent.png(data, named: "Pasted Image", in: dir, now: now).map { [$0] }
  }

  /// [data] (a picture in any image format) written as "<name> 2026-11-23 at 10.00.00.png" in [dir] (by default a new
  /// composer folder, ComposerFiles); nil when it is not a picture. Any thread.
  static func png(_ data: Data, named name: String, in dir: URL? = nil, now: Date = Date()) -> URL? {
    guard let rep = NSBitmapImageRep(data: data) ?? NSImage(data: data)
      .flatMap({ $0.tiffRepresentation }).flatMap(NSBitmapImageRep.init(data:)),
      let png = rep.representation(using: .png, properties: [:]),
      let folder = dir ?? (try? ComposerFiles.standard.newFolder()) else { return nil }
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let url = folder.appendingPathComponent("\(name) \(f.string(from: now)).png")
    do { try png.write(to: url) } catch { return nil }
    return url
  }
}
