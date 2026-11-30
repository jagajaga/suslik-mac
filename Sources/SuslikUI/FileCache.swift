import Foundation
import SuslikKit

/// Downloaded files, kept in ~/Library/Caches/Suslik/files/<fileId>/<name> so Quick Look, Open, Share and Zip get
/// a real file with its real name. One download per file at a time.
@MainActor
public final class FileCache {
  public static let shared = FileCache()
  private let files: ComposerFiles
  private var inflight: [String: Task<URL, Error>] = [:]

  /// [files]: the app's own folders, or a test's.
  init(files: ComposerFiles = .standard) { self.files = files }

  /// Caches/Suslik/files/<fileId>/<name>: also where a file he sent from a composer's copy is kept (ComposerFiles.settle).
  private func path(_ fileId: String, _ name: String) throws -> URL { try files.downloaded(fileId: fileId, name: name) }

  /// Downloaded already (no request needed).
  public func has(fileId: String, name: String) -> Bool {
    guard let dest = try? path(fileId, name) else { return false }
    return FileManager.default.fileExists(atPath: dest.path)
  }

  /// [attachment]'s file. One of a message still waiting to be sent (PendingSend.localMessage) is read where it is, as
  /// the server has nothing under its id; any other is the server's.
  public func url(for attachment: Attachment, backend: Backend) async throws -> URL {
    if let path = attachment.localPath {
      let local = URL(fileURLWithPath: path)
      guard FileManager.default.fileExists(atPath: local.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: local.path]) }
      return local
    }
    return try await url(fileId: attachment.fileId, name: attachment.name, backend: backend)
  }

  /// The server's file [fileId], downloaded when it is not kept yet. Never a file elsewhere on this Mac.
  public func url(fileId: String, name: String, backend: Backend) async throws -> URL {
    let dest = try path(fileId, name)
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
