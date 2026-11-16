import AppKit
import UniformTypeIdentifiers

// feature: chat.paste
/// ⌘V in the composer of something that is not text (Android SusPaste): files copied in Finder are attached as they are,
/// a picture (a screenshot taken with ⌃⇧⌘4, an image copied from Preview or a web page) is written to a PNG and
/// attached. Text, and pictures that come with text (a cell from Numbers), paste as text, as usual.
@MainActor
final class PasteMonitor {
  var active = true
  private var monitor: Any?

  func start(_ attach: @escaping @MainActor ([URL]) -> Void) {
    stop()
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
      guard let self, self.active, e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            e.charactersIgnoringModifiers == "v", let urls = PasteMonitor.attachments(from: .general) else { return e }
      attach(urls)
      return nil
    }
  }

  func stop() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  /// What ⌘V attaches, or nil to let the text field paste.
  static func attachments(from pb: NSPasteboard) -> [URL]? {
    if let files = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !files.isEmpty {
      return files
    }
    let types = pb.types ?? []
    guard !types.contains(.string), let image = NSImage(pasteboard: pb),
          let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { return nil }
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Suslik/pasted/\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let url = dir.appendingPathComponent("Pasted Image \(f.string(from: Date())).png")
    do { try png.write(to: url) } catch { return nil }
    return [url]
  }
}
