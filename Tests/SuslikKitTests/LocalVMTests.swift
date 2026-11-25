import Foundation
import Testing
@testable import SuslikKit

private struct NoDownloads: Downloader {
  func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {}
}

func vmFixture(_ runner: CommandRunner) -> (LocalVM, Runtime, URL) {
  let base = FileManager.default.temporaryDirectory.appendingPathComponent("vm-\(UUID().uuidString)/Suslik", isDirectory: true)
  let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: NoDownloads(), arch: .arm64)
  return (LocalVM(runtime: rt, runner: runner), rt, base)
}

@Suite struct LocalVMTests {
  @Test func firstStartCreatesTheProfile() async throws {
    let runner = FakeRunner { _ in CommandResult(status: 0, tail: []) }
    let (vm, rt, base) = vmFixture(runner)
    try await vm.start()
    let start = try #require(runner.calls.last)
    let share = base.appendingPathComponent("vm-share").path
    #expect(start.argv == ["colima", "start", "suslik", "--runtime", "docker", "--vm-type", "vz", "--cpu", "2", "--memory", "4",
                           "--disk", "60", "--mount", "\(share):w"])
    #expect(start.env["COLIMA_HOME"] == rt.root.appendingPathComponent("colima").path)
    #expect(start.env["COLIMA_HOME"]?.hasPrefix(rt.root.path) == true)
    var isDir: ObjCBool = false
    #expect(FileManager.default.fileExists(atPath: share, isDirectory: &isDir) && isDir.boolValue)
  }

  @Test func laterStartsReuseIt() async throws {
    let runner = FakeRunner { argv in
      argv.prefix(2) == ["colima", "list"]
        ? CommandResult(status: 0, tail: [#"{"name":"suslik","status":"Stopped","arch":"aarch64"}"#])
        : CommandResult(status: 0, tail: [])
    }
    let (vm, _, _) = vmFixture(runner)
    #expect(await vm.state() == .stopped)
    try await vm.start()
    #expect(runner.calls.last?.argv == ["colima", "start", "suslik"])
  }

  @Test func stateReadsTheListing() async {
    func state(_ lines: [String], status: Int32 = 0) async -> VMState {
      let (vm, _, _) = vmFixture(FakeRunner { _ in CommandResult(status: status, tail: lines) })
      return await vm.state()
    }
    #expect(await state([#"{"name":"suslik","status":"Running"}"#]) == .running)
    #expect(await state([#"{"name":"default","status":"Running"}"#, #"{"name":"suslik","status":"Stopped"}"#]) == .stopped)
    #expect(await state([#"{"name":"default","status":"Running"}"#]) == .missing)
    #expect(await state([]) == .missing)
    #expect(await state([#"{"name":"suslik","status":"Running"}"#], status: 1) == .missing)
  }

  @Test func stopAndDelete() async throws {
    let runner = FakeRunner()
    let (vm, _, _) = vmFixture(runner)
    try await vm.stop()
    try await vm.delete()
    #expect(runner.calls.map(\.argv) == [["colima", "stop", "suslik"], ["colima", "delete", "suslik", "--force"]])
  }

  @Test func scriptsGoOnStdin() async throws {
    let runner = FakeRunner()
    let (vm, _, _) = vmFixture(runner)
    try await vm.root("echo hi") { _ in }
    let c = try #require(runner.calls.last)
    #expect(c.argv == ["colima", "ssh", "-p", "suslik", "--", "sudo", "bash", "-s"])
    #expect(c.stdin == Data("echo hi".utf8))
  }

  @Test func writeSendsTheDataOnStdin() async throws {
    let runner = FakeRunner()
    let (vm, _, _) = vmFixture(runner)
    try await vm.write(Data("secret".utf8), to: "/etc/suslik/answers.env", mode: "600")
    let c = try #require(runner.calls.last)
    #expect(c.argv == ["colima", "ssh", "-p", "suslik", "--", "sudo", "install", "-D", "-m", "600", "/dev/stdin", "/etc/suslik/answers.env"])
    #expect(c.stdin == Data("secret".utf8))
    await #expect(throws: CommandError.self) { try await vm.write(Data(), to: "/tmp/a b; rm -rf /", mode: "600") }
  }

  @Test func noSecretInAnyArgv() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("tailscale status") { return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#]) }
      return CommandResult(status: 0, tail: [])
    })
    let (vm, _, _) = vmFixture(runner)
    let code = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567ABCDEFGHIJKLMNOPQRST"
    try await vm.write(Data("ANTHROPIC_API_KEY=sk-ant-1\n".utf8), to: "/etc/suslik/answers.env", mode: "600")
    try await vm.write(Data(code.utf8), to: "/root/.suslik-setup-code", mode: "600")
    try await vm.write(Data("ghp_tokentoken".utf8), to: "/root/.suslik-fetch-token", mode: "600")
    let name = try await Funnel(vm: vm).signIn(authKey: Data("tskey-auth-k1".utf8)) { _ in }
    #expect(name == "suslik.tail1.ts.net")
    let all = runner.calls.flatMap(\.argv).joined(separator: "\n")
    for secret in ["sk-ant-1", code, "tskey-auth-k1", "ghp_tokentoken"] { #expect(!all.contains(secret)) }
    // the key file is written first, used by path, and removed
    let stdins = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }
    #expect(stdins.contains("tskey-auth-k1"))
    #expect(stdins.contains { $0.contains("--auth-key=file:/root/.ts-authkey") })
    #expect(stdins.contains { $0.contains("rm -f /root/.ts-authkey") })
  }

  @Test func scriptsParse() async throws {
    let scripts = [VMScripts.prepare, VMScripts.fetch(tokenFile: nil), VMScripts.fetch(tokenFile: "/root/.suslik-fetch-token"), VMScripts.fetch(tokenFile: nil, tag: "v1.2.3"),
                   VMScripts.install]
    for s in scripts {
      let r = try await ProcessRunner().run(["/bin/bash", "-n"], stdin: Data(s.utf8), env: [:]) { _ in }
      #expect(r.status == 0, "\(r.tail)")
    }
  }

  /// Runs `VMScripts.swap` under bash with `set -eu` and stub fallocate/mkswap/swapon/df that log their calls.
  private func runSwap(swapKB: Int, freeKB: Int, swaponFails: Bool = false, existing: Bool = false,
                       fstab: String = "") async throws -> (status: Int32, out: [String], calls: String, fstab: String, file: Bool) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swap-\(UUID().uuidString)", isDirectory: true)
    let bin = dir.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appendingPathComponent("calls").path, file = dir.appendingPathComponent("suslik.swap").path
    let stubs = [
      "fallocate": "echo \"fallocate $*\" >>'\(log)'; echo data >\"$3\"",
      "mkswap": "echo \"mkswap $*\" >>'\(log)'",
      "swapon": "echo \"swapon $*\" >>'\(log)'; exit \(swaponFails ? 1 : 0)",
      "df": "echo 'Filesystem 1024-blocks Used Available Capacity Mounted'; echo \"/dev/vda1 60000000 1 \(freeKB) 1% /\"",
    ]
    for (name, body) in stubs {
      let url = bin.appendingPathComponent(name)
      try "#!/bin/bash\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
    try "MemTotal:        3997696 kB\nSwapTotal:       \(swapKB) kB\n".write(to: dir.appendingPathComponent("meminfo"), atomically: true, encoding: .utf8)
    try fstab.write(to: dir.appendingPathComponent("fstab"), atomically: true, encoding: .utf8)
    if existing { try "old".write(toFile: file, atomically: true, encoding: .utf8) }
    let env = ["PATH": "\(bin.path):/usr/bin:/bin", "SUSLIK_MEMINFO": dir.appendingPathComponent("meminfo").path,
               "SUSLIK_FSTAB": dir.appendingPathComponent("fstab").path, "SUSLIK_SWAPFILE": file]
    let r = try await ProcessRunner().run(["/bin/bash", "-s"], stdin: Data(("set -eu\n" + VMScripts.swap + "\necho after\n").utf8),
                                          env: env) { _ in }
    let calls = (try? String(contentsOfFile: log, encoding: .utf8)) ?? ""
    let tab = try String(contentsOf: dir.appendingPathComponent("fstab"), encoding: .utf8)
    return (r.status, r.tail, calls, tab, FileManager.default.fileExists(atPath: file))
  }

  @Test func prepareAddsSwapFirst() {
    #expect(VMScripts.prepare.hasPrefix("set -eu\n" + VMScripts.swap))
    #expect(VMScripts.swap.contains("fallocate -l 2G"))
    #expect(VMScripts.swap.contains("${SUSLIK_SWAPFILE:-/suslik.swap}") && VMScripts.swap.contains("${SUSLIK_FSTAB:-/etc/fstab}"))
  }

  @Test func aVMWithoutSwapGetsAPersistentTwoGigabyteSwapFile() async throws {
    let r = try await runSwap(swapKB: 0, freeKB: 50_000_000, fstab: "LABEL=root / ext4 defaults 0 1\n")
    #expect(r.status == 0 && r.out.last == "after")
    #expect(r.calls.contains("fallocate -l 2G ") && r.calls.contains("mkswap ") && r.calls.contains("swapon "))
    #expect(r.file)
    let lines = r.fstab.split(separator: "\n")
    #expect(lines.count == 2 && lines[1].hasSuffix("suslik.swap none swap sw 0 0"))
  }

  @Test func aSecondRunAddsNothing() async throws {
    // After the first run the VM has swap: nothing is made, fstab is not touched.
    let tab = "/x/suslik.swap none swap sw 0 0\n"
    let r = try await runSwap(swapKB: 2_097_148, freeKB: 50_000_000, fstab: tab)
    #expect(r.status == 0 && r.out.last == "after")
    #expect(r.calls.isEmpty && r.fstab == tab)
  }

  @Test func anExistingSwapFileIsTurnedOnNotMadeAgainAndListedOnce() async throws {
    let first = try await runSwap(swapKB: 0, freeKB: 50_000_000, existing: true)
    #expect(first.status == 0 && !first.calls.contains("fallocate") && first.calls.contains("swapon "))
    #expect(first.fstab.components(separatedBy: "none swap sw").count == 2)
  }

  @Test func swapNeverFailsSetup() async throws {
    let full = try await runSwap(swapKB: 0, freeKB: 1_000_000)
    #expect(full.status == 0 && full.out.last == "after" && full.calls.isEmpty && full.fstab.isEmpty && !full.file)
    let broken = try await runSwap(swapKB: 0, freeKB: 50_000_000, swaponFails: true)
    #expect(broken.status == 0 && broken.out.last == "after" && broken.fstab.isEmpty && !broken.file)
  }

  @Test func fetchTrapsBeforeAnythingCanFail() {
    let s = VMScripts.fetch(tokenFile: "/root/.suslik-fetch-token")
    let trap = s.range(of: "trap ")!.lowerBound, tagCheck = s.range(of: "case \"$tag\"")!.lowerBound, mk = s.range(of: "mktemp")!.lowerBound
    #expect(trap < tagCheck && tagCheck < mk)
  }

  @Test func fetchCleansTheTokenAndPinsATag() {
    let s = VMScripts.fetch(tokenFile: "/root/.suslik-fetch-token")
    #expect(s.contains(#"trap 'rm -rf "${work:-}"; [ -z "$tokenfile" ] || rm -f "$tokenfile"' EXIT"#))
    #expect(s.contains("releases/download/$tag/$f"))
    #expect(!s.contains("releases/latest/download"))
    let t = VMScripts.fetch(tokenFile: nil, tag: "v1.2.3")
    #expect(t.contains("tag='v1.2.3'") && t.contains(#"rel="tags/$tag""#))
  }

  @Test func fetchChecksTheHashAndKeepsTheTokenOutOfArgv() {
    let s = VMScripts.fetch(tokenFile: "/root/.suslik-fetch-token")
    #expect(s.contains("sha256sum -c"))
    #expect(s.contains("application/octet-stream"))
    #expect(s.contains("tokenfile='/root/.suslik-fetch-token'"))
    #expect(VMScripts.install.contains("--code-file /root/.suslik-setup-code"))
    #expect(VMScripts.install.contains("--unit=suslik-setup --collect"))
  }
}
