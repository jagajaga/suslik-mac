import CryptoKit
import Darwin
import Foundation
import Testing
@testable import SuslikKit

/// Lines a command printed, from its output thread.
private final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ l: String) { lock.withLock { lines.append(l) } }
  var all: [String] { lock.withLock { lines } }
}

/// Serves fixture bytes (or others) instead of the network; counts downloads.
private final class FakeDownloader: Downloader, @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  let serve: @Sendable (URL) -> Data
  init(_ serve: @escaping @Sendable (URL) -> Data) { self.serve = serve }
  var count: Int { lock.withLock { _count } }
  func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    lock.withLock { _count += 1 }
    try serve(url).write(to: file)
    progress(1)
  }
}

private struct Fixture {
  let manifest: [PinnedDownload]
  let bytes: [String: Data]   // by URL string
}

private func hex(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

private func tempDir() throws -> URL {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent("rt-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

private func script(_ name: String) -> String { "#!/bin/sh\necho \(name)\n" }

private func makeTar(_ files: [String: String]) throws -> Data {
  let dir = try tempDir()
  defer { try? FileManager.default.removeItem(at: dir) }
  let src = dir.appendingPathComponent("src")
  for (path, body) in files {
    let f = src.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    try body.write(to: f, atomically: true, encoding: .utf8)
    chmod(f.path, 0o755)
  }
  let out = dir.appendingPathComponent("a.tgz")
  let p = Process()
  p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
  p.arguments = ["-czf", out.path, "-C", src.path, "."]
  try p.run(); p.waitUntilExit()
  return try Data(contentsOf: out)
}

private func fixture() throws -> Fixture {
  let colima = Data(script("colima").utf8)
  let lima = try makeTar(["bin/limactl": script("limactl"), "share/lima/agent": "agent"])
  let docker = try makeTar(["docker/docker": script("docker")])
  let items: [(String, String, Data, PinnedDownload.Kind)] = [
    ("colima", "https://github.com/x/colima", colima, .binary),
    ("lima", "https://github.com/x/lima.tar.gz", lima, .tarGz),
    ("docker", "https://download.docker.com/x/docker.tgz", docker, .tarGz),
  ]
  var bytes: [String: Data] = [:]
  var manifest: [PinnedDownload] = []
  for (n, u, d, k) in items {
    bytes[u] = d
    manifest.append(PinnedDownload(name: n, url: URL(string: u)!, sha256: hex(d), bytes: Int64(d.count), kind: k))
  }
  return Fixture(manifest: manifest, bytes: bytes)
}

@Suite struct RuntimeTests {
  @Test func manifestIsPinned() {
    for arch in [Arch.arm64, .x86_64] {
      let all = RuntimeManifest.mac(arch) + [RuntimeManifest.tailscaleLinux(arch)]
      #expect(RuntimeManifest.mac(arch).count == 3)
      for d in all {
        #expect(d.url.scheme == "https")
        #expect(["github.com", "download.docker.com", "pkgs.tailscale.com"].contains(d.url.host ?? ""))
        #expect(d.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
        #expect(d.bytes > 0)
      }
    }
  }

  @Test func aWrongHashInstallsNothing() async throws {
    let fx = try fixture()
    let root = try tempDir()
    let rt = Runtime(root: root, runner: ProcessRunner(), downloader: FakeDownloader { _ in Data("other".utf8) }, manifest: fx.manifest)
    await #expect(throws: (any Error).self) { try await rt.install { _ in } }
    #expect(!FileManager.default.fileExists(atPath: rt.bin.appendingPathComponent("colima").path))
  }

  @Test func installsRunnableUnquarantinedTools() async throws {
    let fx = try fixture()
    let bytes = fx.bytes
    let rt = Runtime(root: try tempDir(), runner: ProcessRunner(), downloader: FakeDownloader { bytes[$0.absoluteString]! }, manifest: fx.manifest)
    try await rt.install { _ in }
    for t in ["colima", "limactl", "docker"] {
      let p = rt.bin.appendingPathComponent(t).path
      #expect(FileManager.default.isExecutableFile(atPath: p))
      #expect(getxattr(p, "com.apple.quarantine", nil, 0, 0, 0) < 0)
    }
    #expect(FileManager.default.fileExists(atPath: rt.bin.deletingLastPathComponent().appendingPathComponent("share/lima/agent").path))
    #expect(rt.check().runtimeInstalled)
    let r = try await ProcessRunner().run([rt.bin.appendingPathComponent("docker").path], stdin: nil, env: rt.env) { _ in }
    #expect(r.tail == ["docker"])
  }

  @Test func aSecondInstallDownloadsNothing() async throws {
    let fx = try fixture()
    let bytes = fx.bytes
    let dl = FakeDownloader { bytes[$0.absoluteString]! }
    let rt = Runtime(root: try tempDir(), runner: ProcessRunner(), downloader: dl, manifest: fx.manifest)
    try await rt.install { _ in }
    let first = dl.count
    try await rt.install { _ in }
    #expect(first == 3 && dl.count == first)
  }

  @Test func envPointsAtTheAppsOwnCopy() throws {
    let root = try tempDir()
    let rt = Runtime(root: root, runner: FakeRunner(), downloader: FakeDownloader { _ in Data() })
    #expect(rt.env["PATH"] == "\(rt.bin.path):/usr/bin:/bin:/usr/sbin:/sbin")
    #expect(rt.env["COLIMA_HOME"] == root.appendingPathComponent("colima").path)
    #expect(rt.env["LIMA_HOME"] == root.appendingPathComponent("lima").path)
  }

  /// macOS allows 104 bytes in a socket path (sun_path). Lima's ssh control socket is `<LIMA_HOME>/colima-<profile>/
  /// ssh.sock` and OpenSSH adds a 17-character temp suffix while it makes it: with the app's layout and a 16-character
  /// user name it stays under the limit, and nothing in it has a space.
  @Test func theVMsSocketPathFitsMacOS() throws {
    let home = "/Users/" + String(repeating: "u", count: 16)
    let rt = Runtime(root: URL(fileURLWithPath: home + "/Library/Application Support/Suslik/runtime"), runner: FakeRunner(),
                     downloader: FakeDownloader { _ in Data() }, vmHome: Runtime.vmHome(home: home))
    #expect(rt.env["LIMA_HOME"] == home + "/.suslik/lima")
    #expect(rt.env["COLIMA_HOME"] == home + "/.suslik/colima")
    let sock = rt.longestSocketPath(profile: "suslik")
    #expect(sock.hasPrefix(home + "/.suslik/") && sock.hasSuffix("ssh.sock." + String(repeating: "X", count: 16)))
    #expect(sock.utf8.count < 104, "\(sock): \(sock.utf8.count) bytes")
    #expect(!sock.contains(" "))
    // The end-to-end run's layout too (profile suslik-e2e under ~/.suslik-e2e).
    let e2e = Runtime(root: URL(fileURLWithPath: "/tmp/x"), runner: FakeRunner(), downloader: FakeDownloader { _ in Data() },
                      vmHome: Runtime.vmHome(home: home, name: ".suslik-e2e")).longestSocketPath(profile: "suslik-e2e")
    #expect(e2e.utf8.count < 104, "\(e2e)")
    // The old layout under Application Support did not fit: the check can fail.
    let old = Runtime(root: URL(fileURLWithPath: home + "/Library/Application Support/Suslik/runtime"), runner: FakeRunner(),
                      downloader: FakeDownloader { _ in Data() }).longestSocketPath(profile: "suslik")
    #expect(old.utf8.count >= 104)
  }

  @Test func smallMacsAreTold() {
    let c = MachineCheck(memoryGB: 6, freeDiskGB: 5)
    #expect(c.problems == ["This Mac has 6 GB of memory; Suslik needs 8 GB (its Linux system uses 4 GB).",
                           "5 GB of disk is free; Suslik needs 6 GB to install."])
    #expect(MachineCheck(memoryGB: 16, freeDiskGB: 100).problems.isEmpty)
  }

  @Test func aTightDiskIsAllowedWithANote() {
    let tight = MachineCheck(memoryGB: 16, freeDiskGB: 12)
    #expect(tight.problems.isEmpty)
    #expect(tight.notes == ["Suslik fits, but 12 GB free is tight as your data grows."])
    #expect(MachineCheck(memoryGB: 16, freeDiskGB: 6).problems.isEmpty)
    #expect(MachineCheck(memoryGB: 16, freeDiskGB: 14).notes.count == 1)
    #expect(MachineCheck(memoryGB: 16, freeDiskGB: 15).notes.isEmpty)
    #expect(MachineCheck(memoryGB: 16, freeDiskGB: 5).notes.isEmpty)
  }

  @Test func processRunnerPassesStdinNotArgs() async throws {
    let r = try await ProcessRunner().run(["/bin/cat"], stdin: "x".data(using: .utf8), env: [:]) { _ in }
    #expect(r.status == 0)
    #expect(r.tail == ["x"])
  }

  /// Every process of every user running now, as `pid command`: all of them (a result's tail is its last 40 lines).
  /// `-ax`, as CI's runner has no terminal (plain `ps` lists only processes on one); no `-E`, as macOS shows no
  /// other process's environment, so a test marks its sleep by its own duration instead.
  static func processes() async throws -> [String] {
    let lines = Lines()
    _ = try await ProcessRunner().run(["/bin/ps", "-axww", "-o", "pid=,command="], stdin: nil, env: [:]) { lines.add($0) }
    return lines.all
  }

  /// A sleep of about five minutes that no other process has: its duration marks it in `ps`.
  static func marker() -> String { "300.\(Int.random(in: 100_000...999_999))" }

  /// Until a `sleep` of `marker` seconds runs (the cancel is then of a running command, however slow
  /// the Mac is to start it).
  static func sleeping(_ marker: String) async {
    func isSleep(_ line: String) -> Bool { line.contains(marker) && line.split(separator: " ").dropFirst().first == "/bin/sleep" }
    await until("the sleep with \(marker) running") { (try? await processes())?.contains(where: isSleep) == true }
  }

  // The children sleep for minutes and a cancel has a minute: one that waited for them is told from one that did
  // not on a busy Mac too.

  @Test func cancellingKillsTheChild() async throws {
    let marker = Self.marker()
    let task = Task { try await ProcessRunner().run(["/bin/sleep", marker], stdin: nil, env: [:]) { _ in } }
    await Self.sleeping(marker)
    let started = Date()
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(Date().timeIntervalSince(started) < 60)
    // the child is gone: no sleep of our marker left running
    #expect(!(try await Self.processes()).contains { $0.contains(marker) })
  }

  @Test func cancellingKillsAGrandchildThatHoldsTheOutput() async throws {
    // Like `colima ssh`: the child forks a process that inherits stdout, and that one outlives the child.
    let marker = Self.marker()
    let task = Task { try await ProcessRunner().run(["/bin/sh", "-c", "/bin/sleep \(marker); echo done"], stdin: nil, env: [:]) { _ in } }
    await Self.sleeping(marker)
    let started = Date()
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(Date().timeIntervalSince(started) < 60)
    #expect(!(try await Self.processes()).contains { $0.contains(marker) })
  }

  @Test func cancellingDoesNotWaitForAProcessOutsideTheTreeThatHoldsTheOutput() async throws {
    // Like ssh's ControlMaster behind `colima ssh`: a detached process (not our descendant) keeps stdout open.
    let marker = Self.marker()
    let task = Task { try await ProcessRunner().run(["/bin/sh", "-c", "(/bin/sleep \(marker) &); /bin/sleep \(marker)"], stdin: nil, env: [:]) { _ in } }
    await Self.sleeping(marker)
    let started = Date()
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(Date().timeIntervalSince(started) < 60)
    // The detached one outlives the cancel by design; not the test.
    for line in try await Self.processes() where line.contains(marker) {
      if let pid = Int32(line.split(separator: " ").first ?? "") { kill(pid, SIGKILL) }
    }
  }

  @Test func aChildThatNeverReadsStdinDoesNotCrashUs() async throws {
    let r = try await ProcessRunner().run(["/usr/bin/true"], stdin: Data(count: 1 << 20), env: [:]) { _ in }
    #expect(r.status == 0)
  }
}
