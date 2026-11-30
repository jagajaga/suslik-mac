import Darwin
import Foundation

// feature: chat.attach
/// Files put in a composer (dropped, pasted, picked, shared in) are copied into this Mac's own folder the moment they
/// come, each in a folder of its own under its own name (spaces and all), and the copy is what the composer lists, the
/// waiting bubble draws, Quick Look opens and the upload reads. What was dropped is often another app's temporary
/// file: the screenshot thumbnail's, a promised file from Photos or Mail, a browser's picture. It can be gone before
/// the upload starts (a send waits in the outbox while offline, a draft waits for days).
///
/// Once the server has the message, the copy becomes the file's downloaded copy (Caches/Suslik/files/<id>/<name>, the
/// same bytes the server serves): nothing is fetched again, and from then on the downloads' rules keep or clear it
/// (Settings ▸ Storage). Copies nothing refers to any more are removed when he takes them out of the composer or gives
/// up a failed send, and at launch once they are [ComposerFiles.staleAfter] old.
public struct ComposerFiles: Sendable {
  /// Caches/Suslik/shared: one folder per file put in a composer (kept when Settings ▸ Storage clears the cache).
  public let root: URL
  /// Caches/Suslik/files: downloaded files, <fileId>/<name> (the app's FileCache).
  public let downloads: URL
  /// How a path is checked ([SafeFilePath]): the system's way, but in tests.
  var pathForms = SafeFilePath.Forms.system

  /// A copy nothing refers to is removed at launch after this long (a composer's own copy is referred to by its draft).
  public static let staleAfter: TimeInterval = 3 * 24 * 3600

  /// [caches]: ~/Library/Caches/Suslik, or a test's own folder.
  public init(caches: URL) {
    root = caches.appendingPathComponent("shared", isDirectory: true)
    downloads = caches.appendingPathComponent("files", isDirectory: true)
  }

  public static let standard = ComposerFiles(
    caches: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik", isDirectory: true))

  /// A new empty folder for one file (or one promise's files).
  public func newFolder() throws -> URL {
    let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  /// Whether [path] is one of these copies.
  public func owns(_ path: String) -> Bool {
    let base = root.standardizedFileURL.path
    return URL(fileURLWithPath: path).standardizedFileURL.path.hasPrefix(base + "/")
  }

  /// [url] copied into [folder] (a new one by default) under its own name; a copy already is returned as it is. On one
  /// disk the copy is a clone (APFS): instant, and no space used until one of them changes. Any thread.
  public func copy(_ url: URL, into folder: URL? = nil) throws -> URL {
    if owns(url.path) { return url }
    let dir = try folder ?? newFolder()
    let dest = dir.appendingPathComponent(url.lastPathComponent)
    do { try FileManager.default.copyItem(at: url, to: dest) } catch {
      if folder == nil { try? FileManager.default.removeItem(at: dir) }
      throw error
    }
    return dest
  }

  /// [url] cloned into [folder] under its own name, or nil when it can't be (another disk, a disk that is not APFS):
  /// instant whatever its size, so a drop takes it before the other app can take its file away (the screenshot
  /// thumbnail moves its file to the Desktop as it goes). Any thread.
  public func clone(_ url: URL, into folder: URL) -> URL? {
    let dest = folder.appendingPathComponent(url.lastPathComponent)
    return clonefile(url.path, dest.path, 0) == 0 ? dest : nil
  }

  /// [url] copied, or [url] itself when it can't be (already gone: the upload then says so, as before).
  public func copyOrKeep(_ url: URL) -> URL { (try? copy(url)) ?? url }

  /// The name a received file keeps: the other app's suggested name (a promise's, "IMG_0042"), with the file's own
  /// extension when it has none; else the file's name. Never empty, never a path.
  public static func name(suggested: String?, file: URL) -> String {
    let own = file.lastPathComponent
    guard let s = suggested?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return safeName(own) }
    let ext = file.pathExtension
    let named = (s as NSString).pathExtension.isEmpty && !ext.isEmpty ? s + "." + ext : s
    return safeName(named)
  }

  /// [name] as one file name: "/" and ":" would make it a path, an empty one "file".
  static func safeName(_ name: String) -> String {
    let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return safe.isEmpty || safe == "." || safe == ".." ? "file" : safe
  }

  /// Where the file [fileId] named [name] is kept once downloaded (the app's FileCache reads it there): one folder for
  /// the id and one name in it, whatever they hold ([SafeFilePath]).
  public func downloaded(fileId: String, name: String) throws -> URL {
    let folder = try SafeFilePath.folder(id: fileId, in: downloads, forms: pathForms)
    return try SafeFilePath.file(named: ComposerFiles.safeName(name), in: folder, forms: pathForms)
  }

  /// The server has the file [fileId] that was uploaded from [path]: a copy of ours becomes its downloaded copy (moved,
  /// so the copy's folder goes). Anything else (a voice note, a file from before copies) is left where it is.
  public func settle(_ path: String, fileId: String, name: String) {
    guard owns(path), FileManager.default.fileExists(atPath: path) else { return }
    // No place for it: the copy stays where it is.
    guard let dest = try? downloaded(fileId: fileId, name: name) else { return }
    let fm = FileManager.default
    if !fm.fileExists(atPath: dest.path) {
      try? fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try? fm.moveItem(atPath: path, toPath: dest.path)
    }
    release(path)
  }

  /// A copy nothing needs any more: removed, with its folder when that is left empty. Anything not ours is left alone.
  public func release(_ path: String) {
    guard owns(path) else { return }
    let fm = FileManager.default
    let u = URL(fileURLWithPath: path)
    try? fm.removeItem(at: u)
    let dir = u.deletingLastPathComponent()
    if dir.standardizedFileURL.path != root.standardizedFileURL.path, owns(dir.path),
       (try? fm.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? false {
      try? fm.removeItem(at: dir)
    }
  }

  /// At launch: the folders holding none of [keeping] (paths an outbox send or a draft refers to) and made more than
  /// [staleAfter] before [now] are removed. A newer folder may be a drop still on its way into a composer.
  public func sweep(keeping: Set<String>, now: Date = Date(), staleAfter: TimeInterval = ComposerFiles.staleAfter) {
    let fm = FileManager.default
    let kept = Set(keeping.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    for dir in folders {
      let made = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
      guard now.timeIntervalSince(made) > staleAfter else { continue }
      let inside = ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).map { dir.appendingPathComponent($0).standardizedFileURL.path }
      if inside.contains(where: kept.contains) || kept.contains(dir.standardizedFileURL.path) { continue }
      try? fm.removeItem(at: dir)
    }
  }
}
