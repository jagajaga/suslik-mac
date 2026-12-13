import Foundation
import UniformTypeIdentifiers

// Sharing into Suslik (the iPhone; the Mac reads its own).
/// What another app shares into Suslik, as a new chat's composer takes it (Android's share picker, the Mac's Dock, Open
/// With and Services): files go in as files; a plain text file (what a note or a page is shared as when it comes as a
/// file) as its words in the message field, as shared text does. No AppKit, no UIKit.
public enum ShareIn {
  /// The longest text file taken as words; a longer one goes in as the file.
  public static let maxTextBytes = 64 << 10

  /// [urls] split into the files for the composer and the words for its field (several texts one after another).
  public static func split(_ urls: [URL]) -> (files: [URL], text: String) {
    var files: [URL] = [], texts: [String] = []
    for u in urls {
      if let t = text(of: u) { texts.append(t) } else { files.append(u) }
    }
    return (files, texts.joined(separator: "\n\n"))
  }

  /// The words of a plain text file ("note.txt"), or nil: another kind of file (a CSV, a script, Markdown stay files),
  /// too long, not UTF-8, or empty.
  public static func text(of url: URL) -> String? {
    guard url.isFileURL, UTType(filenameExtension: url.pathExtension) == .plainText else { return nil }
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxTextBytes else { return nil }
    guard let s = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }
}
