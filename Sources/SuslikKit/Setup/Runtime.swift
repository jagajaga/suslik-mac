import CryptoKit
import Darwin
import Foundation

// feature: setup.local_mac

public enum Arch: String, Sendable {
  case arm64, x86_64
  public static var current: Arch {
    #if arch(arm64)
    .arm64
    #else
    .x86_64
    #endif
  }
}

public struct PinnedDownload: Sendable {
  public enum Kind: Sendable { case binary, tarGz }
  public var name: String        // "colima", "lima", "docker", "tailscale"
  public var url: URL
  public var sha256: String
  public var bytes: Int64        // download size, for the consent message
  public var kind: Kind
  public init(name: String, url: URL, sha256: String, bytes: Int64, kind: Kind = .tarGz) {
    self.name = name; self.url = url; self.sha256 = sha256; self.bytes = bytes; self.kind = kind
  }
}

/// Everything the app downloads for its own container runtime, pinned by version and SHA-256.
/// Colima 0.10.3 and Lima 2.3.0: hashes from the projects' own `*.sha256sum` / `SHA256SUMS` release files.
/// Tailscale 1.104.7: hashes from pkgs.tailscale.com's `<file>.sha256`.
/// Docker CLI 29.10.0: Docker publishes no checksum for the static archive, so these hashes were measured
/// by downloading it from download.docker.com over https.
public enum RuntimeManifest {
  public static func mac(_ a: Arch) -> [PinnedDownload] {
    func u(_ s: String) -> URL { URL(string: s)! }
    switch a {
    case .arm64:
      return [
        PinnedDownload(name: "colima", url: u("https://github.com/abiosoft/colima/releases/download/v0.10.3/colima-Darwin-arm64"),
                       sha256: "980ad8bf61a4ca370243f4cb41401a61276dcd2c2502bee7b9b86f9250169f34", bytes: 15_656_320, kind: .binary),
        PinnedDownload(name: "lima", url: u("https://github.com/lima-vm/lima/releases/download/v2.3.0/lima-2.3.0-Darwin-arm64.tar.gz"),
                       sha256: "b7af444bd8f91d3c307477e562f2cf3bd7595d62b9429185e4fa841563578cfc", bytes: 50_317_981),
        PinnedDownload(name: "docker", url: u("https://download.docker.com/mac/static/stable/aarch64/docker-29.10.0.tgz"),
                       sha256: "84025e01f7716eb8bd1064c49a9d2b3a38547fa963983e81017c73ee8c5d540b", bytes: 10_331_557),
      ]
    case .x86_64:
      return [
        PinnedDownload(name: "colima", url: u("https://github.com/abiosoft/colima/releases/download/v0.10.3/colima-Darwin-x86_64"),
                       sha256: "3082737fe8a98afda11cba7d9a20b6e56fe80c6153464beda04bec630758770b", bytes: 16_954_240, kind: .binary),
        PinnedDownload(name: "lima", url: u("https://github.com/lima-vm/lima/releases/download/v2.3.0/lima-2.3.0-Darwin-x86_64.tar.gz"),
                       sha256: "d58bc7d6b8158d638720d8c8fdb17eb58527dfead6a29a5b60f48a35ee4a65a6", bytes: 37_793_345),
        PinnedDownload(name: "docker", url: u("https://download.docker.com/mac/static/stable/x86_64/docker-29.10.0.tgz"),
                       sha256: "18fd600a2fc0bc2e62f34f66b0fd717dc2a774aa533bf3cef98011b9d37e0459", bytes: 11_235_689),
      ]
    }
  }

  /// Tailscale for the Linux VM (arm64 / amd64 follow the Mac's architecture).
  public static func tailscaleLinux(_ a: Arch) -> PinnedDownload {
    switch a {
    case .arm64:
      PinnedDownload(name: "tailscale", url: URL(string: "https://pkgs.tailscale.com/stable/tailscale_1.104.7_arm64.tgz")!,
                     sha256: "d6bed2720310b328b861f943d7b4016c5358a9bad60575eb51e8143b79068484", bytes: 38_069_792)
    case .x86_64:
      PinnedDownload(name: "tailscale", url: URL(string: "https://pkgs.tailscale.com/stable/tailscale_1.104.7_amd64.tgz")!,
                     sha256: "e56693ff74a64f2591b7e819c280635a100aae1ddfb0ef058fcd052b7cd8d16c", bytes: 41_386_551)
    }
  }
}

public struct MachineCheck: Sendable, Equatable {
  public var memoryGB: Int
  public var freeDiskGB: Int
  public var found: [String]
  public var runtimeInstalled: Bool
  /// Blocking: setup does not start.
  public var problems: [String]
  /// Not blocking: shown, and setup goes on.
  public var notes: [String]
  public init(memoryGB: Int, freeDiskGB: Int, found: [String] = [], runtimeInstalled: Bool = false) {
    self.memoryGB = memoryGB; self.freeDiskGB = freeDiskGB
    self.found = found; self.runtimeInstalled = runtimeInstalled
    var p: [String] = []
    if memoryGB < 8 { p.append(String(localized: "This Mac has \(memoryGB) GB of memory; Suslik needs 8 GB (its Linux system uses 4 GB).")) }
    var n: [String] = []
    if freeDiskGB < 6 { p.append(String(localized: "\(freeDiskGB) GB of disk is free; Suslik needs 6 GB to install.")) }
    else if freeDiskGB < 15 { n.append(String(localized: "Suslik fits, but \(freeDiskGB) GB free is tight as your data grows.")) }
    problems = p
    notes = n
  }
}

public protocol Downloader: Sendable {
  func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws
}

public enum RuntimeError: Error, Equatable {
  case hashMismatch(String)
  case extractFailed(String)
  case missing(String)
}

public final class Runtime: Sendable {
  public let root: URL
  let runner: CommandRunner
  let downloader: Downloader
  let manifest: [PinnedDownload]
  /// COLIMA_HOME and LIMA_HOME live here. Lima's ssh control socket is `<LIMA_HOME>/colima-<profile>/ssh.sock` plus
  /// OpenSSH's 17-character temp suffix, and macOS allows 104 bytes in a socket path: Application Support is too long
  /// (and has a space), so the app uses `~/.suslik` (`vmHome(home:)`).
  public let vmHome: URL
  /// Where Colima keeps the Linux images it downloaded (about 330 MB): Go's user cache directory, which on macOS is
  /// always `~/Library/Caches`, whatever COLIMA_HOME says. Removing Suslik deletes it. nil: none (tests).
  public let colimaCache: URL?

  /// root: ~/Library/Application Support/Suslik/runtime (the binaries); vmHome: the VM's state (nil: inside root,
  /// for tests, which never touch the user's home).
  public init(root: URL, runner: CommandRunner, downloader: Downloader, arch: Arch = .current,
              manifest: [PinnedDownload]? = nil, vmHome: URL? = nil, colimaCache: URL? = nil) {
    self.root = root; self.runner = runner; self.downloader = downloader
    self.manifest = manifest ?? RuntimeManifest.mac(arch)
    self.vmHome = vmHome ?? root
    self.colimaCache = colimaCache
  }

  /// Colima's image cache for the user whose home is [home] (`colimaCache`).
  public static func colimaCache(home: String) -> URL {
    URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Library/Caches/colima", isDirectory: true)
  }

  /// The app's short home for the VM's state: `<home>/<name>`.
  public static func vmHome(home: String, name: String = ".suslik") -> URL {
    URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent(name, isDirectory: true)
  }

  /// The longest socket path the VM's tools make under this layout, with OpenSSH's temp suffix
  /// (`ssh.sock.XXXXXXXXXXXXXXXX`): Lima's own (LIMA_HOME) and Colima's Lima dir (COLIMA_HOME/_lima), for [profile].
  public func longestSocketPath(profile: String) -> String {
    let suffix = "." + String(repeating: "X", count: 16)
    let homes = [env["LIMA_HOME"] ?? "", (env["COLIMA_HOME"] ?? "") + "/_lima"]
    return homes.map { "\($0)/colima-\(profile)/ssh.sock\(suffix)" }.max { $0.utf8.count < $1.utf8.count } ?? ""
  }

  public var bin: URL { root.appendingPathComponent("bin", isDirectory: true) }
  var share: URL { root.appendingPathComponent("share", isDirectory: true) }

  public var env: [String: String] {
    ["PATH": "\(bin.path):/usr/bin:/bin:/usr/sbin:/sbin",
     "HOME": NSHomeDirectory(),
     "COLIMA_HOME": vmHome.appendingPathComponent("colima").path,
     "LIMA_HOME": vmHome.appendingPathComponent("lima").path]
  }

  static let tools = ["colima", "limactl", "docker"]

  var isComplete: Bool {
    Self.tools.allSatisfy { FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent($0).path) }
      && FileManager.default.fileExists(atPath: share.appendingPathComponent("lima").path)
  }

  public func check() -> MachineCheck {
    let mem = Int(ProcessInfo.processInfo.physicalMemory / (1 << 30))
    let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    let free = Int((values?.volumeAvailableCapacityForImportantUsage ?? 0) / 1_000_000_000)
    var found: [String] = []
    let fm = FileManager.default
    if fm.fileExists(atPath: "/Applications/Docker.app") { found.append("Docker Desktop") }
    if fm.fileExists(atPath: "/Applications/OrbStack.app") { found.append("OrbStack") }
    let userPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
    if userPath.split(separator: ":").contains(where: { fm.isExecutableFile(atPath: "\($0)/colima") }) { found.append("Colima") }
    return MachineCheck(memoryGB: mem, freeDiskGB: free, found: found, runtimeInstalled: isComplete)
  }

  public func install(progress: @escaping @Sendable (Double) -> Void) async throws {
    if isComplete { progress(1); return }
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    let work = root.appendingPathComponent(".install-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: work) }

    // Download and verify everything first: a bad hash installs nothing.
    let total = Double(max(manifest.count, 1))
    var files: [(PinnedDownload, URL)] = []
    for (i, item) in manifest.enumerated() {
      let file = work.appendingPathComponent("dl-\(item.name)")
      let base = Double(i)
      try await downloader.download(item.url, to: file) { progress((base + $0) / total * 0.9) }
      guard try Self.sha256(of: file) == item.sha256 else { throw RuntimeError.hashMismatch(item.name) }
      files.append((item, file))
    }

    // Extract into a staging tree laid out like the final one.
    let stage = work.appendingPathComponent("stage", isDirectory: true)
    let stageBin = stage.appendingPathComponent("bin", isDirectory: true)
    try fm.createDirectory(at: stageBin, withIntermediateDirectories: true)
    for (item, file) in files {
      switch item.kind {
      case .binary:
        try fm.moveItem(at: file, to: stageBin.appendingPathComponent(item.name))
      case .tarGz:
        let out = work.appendingPathComponent("x-\(item.name)", isDirectory: true)
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        let r = try await runner.run(["/usr/bin/tar", "-xzf", file.path, "-C", out.path], stdin: nil, env: [:]) { _ in }
        guard r.status == 0 else { throw RuntimeError.extractFailed(item.name) }
        if item.name == "docker" {
          try fm.moveItem(at: out.appendingPathComponent("docker/docker"), to: stageBin.appendingPathComponent("docker"))
        } else {
          for sub in ["bin", "share"] where fm.fileExists(atPath: out.appendingPathComponent(sub).path) {
            try Self.merge(out.appendingPathComponent(sub), into: stage.appendingPathComponent(sub))
          }
        }
      }
    }
    for t in Self.tools {
      let p = stageBin.appendingPathComponent(t)
      guard fm.fileExists(atPath: p.path) else { throw RuntimeError.missing(t) }
      chmod(p.path, 0o755)
      removexattr(p.path, "com.apple.quarantine", 0)
    }

    // Move into place, each top-level entry replacing any older copy.
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    for name in try fm.contentsOfDirectory(atPath: stageBin.path) {
      try Self.place(stageBin.appendingPathComponent(name), at: bin.appendingPathComponent(name))
    }
    if fm.fileExists(atPath: stage.appendingPathComponent("share").path) {
      try fm.createDirectory(at: share, withIntermediateDirectories: true)
      for name in try fm.contentsOfDirectory(atPath: stage.appendingPathComponent("share").path) {
        try Self.place(stage.appendingPathComponent("share/\(name)"), at: share.appendingPathComponent(name))
      }
    }
    progress(1)
  }

  private static func place(_ src: URL, at dst: URL) throws {
    let fm = FileManager.default
    if fm.fileExists(atPath: dst.path) { _ = try fm.replaceItemAt(dst, withItemAt: src) } else { try fm.moveItem(at: src, to: dst) }
  }

  private static func merge(_ src: URL, into dst: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: dst, withIntermediateDirectories: true)
    for name in try fm.contentsOfDirectory(atPath: src.path) {
      let to = dst.appendingPathComponent(name)
      if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
      try fm.moveItem(at: src.appendingPathComponent(name), to: to)
    }
  }

  static func sha256(of file: URL) throws -> String {
    let h = try FileHandle(forReadingFrom: file)
    defer { try? h.close() }
    var hasher = SHA256()
    while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { hasher.update(data: d) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
