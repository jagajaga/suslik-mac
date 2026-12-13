import Foundation

// Files (the Mac and the iPhone).
/// Several of the owner's files as one zip ("Save as Zip" in Files, on the Mac and the iPhone): the files gathered in a
/// folder named after the chat ("Trip plan files"), each name once ("photo.jpg", "photo 2.jpg"), then that folder
/// zipped. The Mac zips with the Finder's own `ditto`; the iPhone has no such tool, so `zip` asks the system's file
/// coordinator for the folder as one file (`.forUploading`, a zip). No AppKit, no UIKit.
public enum FilesZip {
  /// The folder a zip's files are gathered in: the last part of [suggested] ("Suslik files" when that is no name), in a
  /// new folder of its own under [temporary].
  public static func folder(in temporary: URL, suggested: String) throws -> URL {
    try SafeFilePath.folder(titled: suggested, or: "Suslik files", in: temporary.appendingPathComponent(UUID().uuidString))
  }

  /// [urls] copied into a new folder (`folder(in:suggested:)`), each under its own name, a second "photo.jpg" as
  /// "photo 2.jpg". The folder.
  public static func gather(_ urls: [URL], suggested: String, in temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
    let fm = FileManager.default
    let staging = try folder(in: temporary, suggested: suggested)
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    for (u, name) in Swift.zip(urls, names(urls)) {
      try fm.copyItem(at: u, to: staging.appendingPathComponent(name))
    }
    return staging
  }

  /// Each file's name in the zip, in [urls]' order: its own, or "name 2.ext", "name 3.ext" after the first.
  public static func names(_ urls: [URL]) -> [String] {
    var used = Set<String>(), out: [String] = []
    for u in urls {
      var name = u.lastPathComponent
      var n = 2
      while used.contains(name) {
        let base = u.deletingPathExtension().lastPathComponent, ext = u.pathExtension
        name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
        n += 1
      }
      used.insert(name)
      out.append(name)
    }
    return out
  }

  /// [urls] as one zip, "<suggested>.zip" (its folder's name) in a new temporary folder: the file to save or share. The
  /// gathered copies go once it is made. Slow for big files: call it off the main thread.
  public static func zip(_ urls: [URL], suggested: String, in temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
    let fm = FileManager.default
    let staging = try gather(urls, suggested: suggested, in: temporary)
    defer { try? fm.removeItem(at: staging.deletingLastPathComponent()) }
    let outDir = temporary.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: outDir, withIntermediateDirectories: true)
    let dest = outDir.appendingPathComponent(staging.lastPathComponent + ".zip")
    var coordination: NSError?
    var failure: Error?
    // The system zips the folder for the reader (as for an upload); its zip is gone once this returns, so it is copied.
    NSFileCoordinator().coordinate(readingItemAt: staging, options: .forUploading, error: &coordination) { zipped in
      do { try FileManager.default.copyItem(at: zipped, to: dest) } catch { failure = error }
    }
    if let coordination { throw coordination }
    if let failure { throw failure }
    return dest
  }
}
