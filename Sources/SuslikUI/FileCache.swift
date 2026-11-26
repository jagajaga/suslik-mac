import Foundation
import SuslikKit

/// Downloaded files, kept in ~/Library/Caches/Suslik/files/<fileId>/<name> so Quick Look, Open, Share and Zip get
/// a real file with its real name. One download per file at a time.
@MainActor
public final class FileCache {
  public static let shared = FileCache()
  private var inflight: [String: Task<URL, Error>] = [:]
  /// Caches/Suslik/files/<fileId>/<name>: also where a file he sent from a composer's copy is kept (ComposerFiles.settle).
  private func path(_ fileId: String, _ name: String) -> URL { ComposerFiles.standard.downloaded(fileId: fileId, name: name) }

  /// Downloaded already, or a file on this Mac (no request needed).
  public func has(fileId: String, name: String) -> Bool {
    if let local = FileCache.local(fileId) { return FileManager.default.fileExists(atPath: local.path) }
    return FileManager.default.fileExists(atPath: path(fileId, name).path)
  }

  /// A file of a message still waiting to be sent ("local:" ids, PendingSend.localMessage): read where it is, as the
  /// server has nothing under that id.
  nonisolated static func local(_ fileId: String) -> URL? {
    Attachment(fileId: fileId).localPath.map { URL(fileURLWithPath: $0) }
  }

  public func url(fileId: String, name: String, backend: Backend) async throws -> URL {
    if let local = FileCache.local(fileId) {
      guard FileManager.default.fileExists(atPath: local.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: local.path]) }
      return local
    }
    let dest = path(fileId, name)
    if FileManager.default.fileExists(atPath: dest.path) { return dest }
    if let t = inflight[fileId] { return try await t.value }
    let t = Task<URL, Error> {
      var data = try await backend.fileOrTranscript(fileId)
      if data == nil { data = try await backend.fileData(fileId: fileId) }
      try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (data ?? Data()).write(to: dest, options: .atomic)
      return dest
    }
    inflight[fileId] = t
    defer { inflight[fileId] = nil }
    return try await t.value
  }

  public func urls(_ files: [FileItem], backend: Backend) async throws -> [URL] {
    var out: [URL] = []
    for f in files { out.append(try await url(fileId: f.fileId, name: f.name, backend: backend)) }
    return out
  }
}
