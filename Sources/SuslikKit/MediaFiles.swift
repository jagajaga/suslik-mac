import Foundation
import ImageIO
import Darwin

// feature: chat.cards
/// No shared cookies, credentials, redirects or app headers. Quick Look only receives local media files.
public enum MediaFiles {
  private final class Guard: NSObject, URLSessionDownloadDelegate, Sendable {
    let limit: Int64
    init(limit: Int64) { self.limit = limit }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
      if totalBytesExpectedToWrite > limit || totalBytesWritten > limit { downloadTask.cancel() }
    }
  }

  static func configuration() -> URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 10
    config.timeoutIntervalForResource = 35
    return config
  }

  static func suffix(_ mime: String?, kind: CardMedia.Kind) -> String? {
    switch (kind, mime) {
    case (.image, "image/jpeg"): "jpg"
    case (.image, "image/png"): "png"
    case (.image, "image/gif"): "gif"
    case (.image, "image/webp"): "webp"
    case (.image, "image/heic"): "heic"
    case (.image, "image/avif"): "avif"
    case (.video, "video/mp4"): "mp4"
    case (.video, "video/quicktime"): "mov"
    case (.video, "video/x-m4v"): "m4v"
    default: nil
    }
  }

  // Do not fetch a public-looking name that resolves to the local network.
  static func isPublic(_ bytes: [UInt8]) -> Bool {
    if bytes.count == 16 {
      if bytes.prefix(12) == Array(repeating: UInt8(0), count: 10) + [255, 255] {
        return isPublic(Array(bytes.suffix(4)))
      }
      return (bytes[0] & 0xe0) == 0x20 && !bytes.starts(with: [0x20, 1, 0x0d, 0xb8])
        && !bytes.starts(with: [0x20, 2])
    }
    guard bytes.count == 4 else { return false }
    let a = bytes[0], b = bytes[1]
    return a != 0 && a != 10 && a != 127 && a < 224 &&
      !(a == 169 && b == 254) && !(a == 172 && (16...31).contains(b)) &&
      !(a == 192 && (b == 168 || b == 0)) && !(a == 100 && (64...127).contains(b)) &&
      !(a == 198 && (b == 18 || b == 19))
  }

  private static func publicHost(_ host: String) -> Bool {
    var head: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, nil, &head) == 0, let head else { return false }
    defer { freeaddrinfo(head) }
    var next: UnsafeMutablePointer<addrinfo>? = head
    while let record = next?.pointee {
      guard let address = record.ai_addr else { return false }
      switch record.ai_family {
      case AF_INET:
        let ip = UnsafeRawPointer(address).load(as: sockaddr_in.self).sin_addr
        guard isPublic(withUnsafeBytes(of: ip) { Array($0) }) else { return false }
      case AF_INET6:
        let ip = UnsafeRawPointer(address).load(as: sockaddr_in6.self).sin6_addr
        guard isPublic(withUnsafeBytes(of: ip) { Array($0) }) else { return false }
      default: return false
      }
      next = record.ai_next
    }
    return true
  }

  private static func download(_ url: URL, type: CardMedia.Kind, limit: Int64) async throws -> URL {
    guard let host = url.host, await Task.detached(priority: .utility, operation: { publicHost(host) }).value
      else { throw URLError(.cannotFindHost) }
    try Task.checkCancellation()
    let session = URLSession(configuration: configuration())
    defer { session.invalidateAndCancel() }
    let (temporary, response) = try await session.download(from: url, delegate: Guard(limit: limit))
    defer { try? FileManager.default.removeItem(at: temporary) }
    guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url,
          let ext = suffix(response.mimeType, kind: type),
          let size = try temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize,
          size > 0, size <= limit else { throw URLError(.cannotDecodeContentData) }
    try Task.checkCancellation()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
    try FileManager.default.moveItem(at: temporary, to: file)
    return file
  }

  public static func thumbnail(_ media: CardMedia) async throws -> CGImage? {
    guard let url = media.preview ?? (media.type == .image ? media.url : nil) else { return nil }
    let file = try await download(url, type: .image, limit: 6 << 20)
    defer { try? FileManager.default.removeItem(at: file) }
    guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
    let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceCreateThumbnailWithTransform: true,
                   kCGImageSourceThumbnailMaxPixelSize: 480] as CFDictionary
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
  }

  /// Load the selection first, then its neighbours. Limit simultaneous requests and total temporary storage.
  public static func load(_ items: [CardMedia], selected: Int,
                          show: @MainActor @Sendable ([(id: Int, url: URL)]) -> Void) async {
    await load(items, selected: selected, fetch: { item, limit in
      try await download(item.url, type: item.type, limit: limit)
    }, show: show)
  }

  static func load(_ items: [CardMedia], selected: Int,
                   fetch: @escaping @Sendable (CardMedia, Int64) async throws -> URL,
                   show: @MainActor @Sendable ([(id: Int, url: URL)]) -> Void) async {
    guard items.indices.contains(selected), items.count <= 20 else { return }
    let order = [selected] + items.indices.filter { $0 != selected }
    var files = [(id: Int, url: URL)]()
    var remaining: Int64 = 192 << 20
    await withTaskGroup(of: (Int, URL?).self) { group in
      var cursor = 0, active = 0
      while cursor < order.count || !group.isEmpty {
        while cursor < order.count && active < (files.isEmpty ? 1 : 3) && remaining > 0 && !Task.isCancelled {
          let index = order[cursor], item = items[index]
          let limit = min(remaining, item.type == .video ? 96 << 20 : 16 << 20)
          group.addTask { (index, try? await fetch(item, limit)) }
          cursor += 1; active += 1
        }
        guard let (index, file) = await group.next() else { break }
        active -= 1
        if let file, let bytes = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           !Task.isCancelled, bytes <= remaining {
          remaining -= Int64(bytes)
          files.append((index, file))
          await show(files.sorted { $0.id < $1.id })
        } else {
          if let file { try? FileManager.default.removeItem(at: file) }
          if index == selected { group.cancelAll(); cursor = order.count }
        }
      }
    }
  }
}
