import Foundation

/// Settings ▸ Storage's numbers: Caches/Suslik (the Mac's ~/Library/Caches/Suslik, the iPhone's app container): downloaded files and pictures (chats and messages live on the server).
public enum CacheInfo {
  public static var root: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik", isDirectory: true)
  }

  public static func size() async -> Int64 { await Task.detached(priority: .utility) { sizeNow() }.value }

  public nonisolated static func sizeNow() -> Int64 {
    var total: Int64 = 0
    let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
    guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys) else { return 0 }
    while let u = e.nextObject() as? URL {
      guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
      total += Int64(v.totalFileAllocatedSize ?? 0)
    }
    return total
  }

  /// Removes the downloaded files (not files shared into a chat and still waiting in its composer).
  public static func clear() async {
    await Task.detached(priority: .utility) {
      let fm = FileManager.default
      for u in (try? fm.contentsOfDirectory(at: CacheInfo.root, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent != "shared" {
        try? fm.removeItem(at: u)
      }
    }.value
  }
}

