import CryptoKit
import Foundation
import Security
import Testing
@testable import SuslikKit

// feature: setup.local_mac

/// The Keychain, in memory: tests never touch the user's real items. [refuses]: accounts it does not take.
private final class MemoryVault: SecretVault, @unchecked Sendable {
  private let lock = NSLock()
  private var items: [String: Data] = [:]
  let refuses: Set<String>
  init(refuses: Set<String> = []) { self.refuses = refuses }
  var count: Int { lock.withLock { items.count } }
  func read(_ account: String) -> Data? { lock.withLock { items[account] } }
  func write(_ data: Data, account: String) -> Bool {
    if refuses.contains(account) { return false }
    lock.withLock { items[account] = data }
    return true
  }
  func delete(_ account: String) { lock.withLock { _ = items.removeValue(forKey: account) } }
}

/// Serves fixed bytes and counts downloads.
private final class CountingDownloader: Downloader, @unchecked Sendable {
  private let lock = NSLock()
  private var _count = 0
  var count: Int { lock.withLock { _count } }
  func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    lock.withLock { _count += 1 }
    try Data("#!/bin/sh\necho \(url.lastPathComponent)\n".utf8).write(to: file)
    progress(1)
  }
}

/// A clock that only moves when the run sleeps.
private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var t = Date(timeIntervalSince1970: 1_795_000_000)
  let start = Date(timeIntervalSince1970: 1_795_000_000)
  var now: Date { lock.withLock { t } }
  func advance(_ s: Double) { lock.withLock { t = t.addingTimeInterval(s) } }
}

private final class Opened: @unchecked Sendable {
  private let lock = NSLock()
  private var v: [URL] = []
  func add(_ u: URL) { lock.withLock { v.append(u) } }
  var all: [URL] { lock.withLock { v } }
}

private let signInURL = URL(string: "https://login.tailscale.com/a/abc")!
private let approvalURL = URL(string: "https://login.tailscale.com/f/funnel?node=n1")!
private let aiURL = URL(string: "https://claude.ai/oauth/authorize?code=true&state=s1")!
private let name = "suslik.tail1.ts.net"

private func script(_ stdin: Data?) -> String { stdin.map { String(decoding: $0, as: UTF8.self) } ?? "" }

/// The VM as the app sees it: every command succeeds unless [fail] says otherwise; `setup_boot.py`'s unit is active
/// only with [unitActive].
private func vmRunner(approval: Bool = true, unitActive: Bool = false,
                      fail: (@Sendable ([String], String) -> CommandResult?)? = nil) -> FakeRunner {
  FakeRunner(scripted: { argv, stdin in
    let s = script(stdin)
    if let r = fail?(argv, s) { return r }
    if s == LocalVM.unitActiveScript("suslik-setup") { return CommandResult(status: unitActive ? 0 : 3, tail: []) }
    if argv.starts(with: ["colima", "list"]) { return CommandResult(status: 0, tail: []) }
    if s.contains("tailscale up") { return CommandResult(status: 0, tail: [#"{"AuthURL":"\#(signInURL.absoluteString)"}"#]) }
    if s.contains("tailscale serve status") { return CommandResult(status: 0, tail: [#"{"AllowFunnel":{"\#(name):443":true}}"#]) }
    if s.contains("tailscale status") { return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"\#(name)."}}"#]) }
    if s.contains("tailscale funnel") {
      return CommandResult(status: 0, tail: approval ? ["To enable, visit: \(approvalURL.absoluteString)"] : [])
    }
    return CommandResult(status: 0, tail: [])
  })
}

private func tempDir() -> URL {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent("ls-\(UUID().uuidString)/Suslik", isDirectory: true)
  try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
  return d
}

private func pin(_ n: String) -> PinnedDownload {
  let body = Data("#!/bin/sh\necho \(n)\n".utf8)
  let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
  return PinnedDownload(name: n, url: URL(string: "https://example.invalid/\(n)")!, sha256: hash, bytes: Int64(body.count), kind: .binary)
}

@MainActor
private struct Rig {
  let setup: LocalSetup
  let runner: FakeRunner
  let downloader: CountingDownloader
  let store: LocalSetupStore
  let vault: MemoryVault
  let opened: Opened
  let clock: Clock
  let runtimeCache: URL?
}

@MainActor
private func rig(runner: FakeRunner = vmRunner(), store: LocalSetupStore? = nil, vault: MemoryVault = MemoryVault(),
                 env: [String: String] = [:], authKey: Data? = nil, demo: Bool = false, sleep: (@Sendable (Double) async -> Void)? = nil,
                 clock: Clock = Clock()) -> Rig {
  let base = tempDir()
  let dl = CountingDownloader()
  let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: dl, arch: .arm64,
                   manifest: [pin("colima"), pin("limactl"), pin("docker")], colimaCache: base.appendingPathComponent("Caches/colima"))
  let vm = LocalVM(runtime: rt, runner: runner)
  let st = store ?? LocalSetupStore(dir: base, vault: vault)
  let opened = Opened()
  let setup = LocalSetup(runtime: rt, vm: vm, funnel: Funnel(vm: vm, arch: .arm64, retryInterval: .milliseconds(1)),
                         status: { SetupStatusClient(publicName: $0, code: $1, protocols: [StubURLProtocol.self]) },
                         store: st, demo: demo, openURL: { opened.add($0) }, now: { clock.now },
                         sleep: sleep ?? { s in clock.advance(s); await Task.yield() }, environment: env,
                         tailscaleAuthKey: authKey)
  return Rig(setup: setup, runner: runner, downloader: dl, store: st, vault: vault, opened: opened, clock: clock, runtimeCache: rt.colimaCache)
}

private let answers = SetupAnswers(ownerName: "Ada", timeZone: "Europe/Berlin", provider: .anthropicKey,
                                   anthropicKey: "sk-ant-test", monthlyLimitUSD: "50")

private let resultJSON = """
{"server_url":"https://\(name)","pair_code":"K7M2QX9P","pair_expires":1795000900,
 "owner":{"username":"owner","password":"pw-1","totp_uri":"otpauth://totp/x?secret=ABC"},"graph":"off"}
"""

private func stepsJSON(_ state: String) -> String {
  ["boot", "docker", "fetch", "certificate", "install", "database", "assistant", "suslik"]
    .map { #"{"id":"\#($0)","state":"\#(state)"}"# }.joined(separator: ",")
}

private func status(steps: String = stepsJSON("running"), action: String = "null", failed: String = "null",
                    done: Bool = false) -> Data {
  Data(#"{"steps":[\#(steps)],"failed":\#(failed),"action":\#(action),"done":\#(done),"result":\#(done ? resultJSON : "null")}"#.utf8)
}

private let doneStatus = status(steps: stepsJSON("done"), done: true)

private func expectedResult() throws -> SetupResult {
  let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
  return try d.decode(SetupResult.self, from: Data(resultJSON.utf8))
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func next() -> Int { lock.withLock { n += 1; return n } }
  var value: Int { lock.withLock { n } }
}

/// Holds a setup between two polls until `open()`, or until its own task is cancelled.
private final class SetupGate: @unchecked Sendable {
  private let lock = NSLock()
  private var _entered = false, _open = false
  var entered: Bool { lock.withLock { _entered } }
  var isOpen: Bool { lock.withLock { _open } }
  func open() { lock.withLock { _open = true } }
  func wait() async {
    lock.withLock { _entered = true }
    while !isOpen && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(10)) }
  }
}

private func gets() -> [URLRequest] { StubURLProtocol.requests.filter { $0.httpMethod == "GET" } }
private func posts(_ path: String) -> [URLRequest] {
  StubURLProtocol.requests.filter { $0.httpMethod == "POST" && $0.url?.path == "/setup/\(path)" }
}

extension StubbedNetworkTests {
  @MainActor @Suite struct LocalSetupTests {
    init() { StubURLProtocol.reset() }

    @Test func happyPathEndsDone() async throws {
      let polls = Counter()
      StubURLProtocol.reply { _ in (200, polls.next() < 3 ? status() : doneStatus) }
      let r = rig()
      await r.setup.run(answers)
      let result = try expectedResult()
      #expect(r.setup.phase == .done(result))
      #expect(r.setup.steps.map(\.id) == MacSteps.ids)
      #expect(r.setup.steps.allSatisfy { $0.state == .done })
      #expect(r.setup.installed)
      #expect(r.store.publicName == name)
      #expect(gets().allSatisfy { $0.url?.host == name && $0.value(forHTTPHeaderField: "X-Setup-Code") == r.store.code() })
    }

    @Test func checkAsksForConsent() async {
      let r = rig()
      await r.setup.check()
      guard case .consent(let c) = r.setup.phase else { Issue.record("not consent: \(r.setup.phase)"); return }
      #expect(c.runtimeInstalled == false)
    }

    @Test func opensTheBrowserForEachHandOff() async throws {
      let polls = Counter()
      let action = #"{"kind":"sign-in","provider":"claude-subscription","url":"\#(aiURL.absoluteString)","user_code":null,"needs_code":false}"#
      StubURLProtocol.reply { _ in (200, polls.next() <= 3 ? status(action: action) : doneStatus) }
      let r = rig()
      var sawAI = false
      r.setup.onPhase = { p in if case .browser(aiURL, .aiSignIn(provider: "claude-subscription", userCode: nil)) = p { sawAI = true } }
      await r.setup.run(answers)
      #expect(polls.value >= 4)
      #expect(r.opened.all.first == signInURL)
      #expect(r.opened.all.filter { $0 == signInURL }.count == 1)
      #expect(r.opened.all.filter { $0 == approvalURL }.count == 1)
      #expect(r.opened.all.filter { $0 == aiURL }.count == 1)
      #expect(r.opened.all.count == 3)
      #expect(sawAI)
      #expect(r.setup.phase == .done(try expectedResult()))
    }

    @Test func aClaudeCodeIsPastedBack() async throws {
      let action = #"{"kind":"sign-in","provider":"claude-subscription","url":"\#(aiURL.absoluteString)","needs_code":true}"#
      let pasted = Counter()
      StubURLProtocol.reply { req in
        if req.httpMethod == "POST" { _ = pasted.next(); return (204, Data()) }
        return (200, pasted.value == 0 ? status(action: action) : doneStatus)
      }
      let r = rig(sleep: { _ in try? await Task.sleep(for: .milliseconds(5)) })
      let run = Task { await r.setup.run(answers) }
      await until("the code asked for") { r.setup.action?.needsCode == true }
      #expect(r.setup.action?.needsCode == true)
      await r.setup.sendSignInCode("abc#s")
      await run.value
      let sent = posts("signin")
      #expect(sent.count == 1)
      #expect(sent.first.flatMap(StubURLProtocol.json) == ["code": "abc#s"])
      #expect(r.setup.signInError == nil)
      #expect(r.setup.phase == .done(try expectedResult()))
    }

    @Test func writesTheContractsFiles() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(env: ["SUSLIK_FETCH_TOKEN": "ghp_test123", "SUSLIK_FETCH_TAG": "v1.2.3-e2e.9"])
      await r.setup.run(answers)
      let code = try #require(r.store.code())
      #expect(code.count == 52)
      let writes = r.runner.calls.filter { $0.argv.contains("/dev/stdin") }
      let answersCall = try #require(writes.first { $0.argv.last == "/etc/suslik/answers.env" })
      #expect(Array(answersCall.argv.suffix(6)) == ["install", "-D", "-m", "600", "/dev/stdin", "/etc/suslik/answers.env"])
      #expect(script(answersCall.stdin) == (try answers.answersFile(publicName: name, fetchToken: "ghp_test123")))
      let codeCall = try #require(writes.first { $0.argv.last == "/root/.suslik-setup-code" })
      #expect(Array(codeCall.argv.suffix(6)) == ["install", "-D", "-m", "600", "/dev/stdin", "/root/.suslik-setup-code"])
      #expect(script(codeCall.stdin) == code)
      for call in r.runner.calls {
        #expect(!call.argv.contains { $0.contains(code) || $0.contains("sk-ant-test") || $0.contains("ghp_test123") })
      }
      // The fetch token reaches the fetch script as a file, not in it.
      let fetch = try #require(r.runner.calls.first { script($0.stdin).contains("repo=jagajaga/suslik") })
      #expect(!script(fetch.stdin).contains("ghp_test123"))
      #expect(script(fetch.stdin).contains("tag='v1.2.3-e2e.9'"))
      // The answers were written after the fetch and before the installer started.
      let i = { (p: (FakeRunner.Call) -> Bool) in r.runner.calls.firstIndex(where: p) ?? -1 }
      let fetchAt = i { script($0.stdin).contains("repo=jagajaga/suslik") }
      let answersAt = i { $0.argv.last == "/etc/suslik/answers.env" }
      let installAt = i { script($0.stdin).contains("systemd-run --unit=suslik-setup") }
      #expect(fetchAt >= 0 && fetchAt < answersAt && answersAt < installAt)
    }

    @Test func fetchesThePinnedReleaseWhenNoTagIsSet() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(env: ["SUSLIK_FETCH_TOKEN": "ghp_test123"])
      await r.setup.run(answers)
      let fetch = try #require(r.runner.calls.first { script($0.stdin).contains("repo=jagajaga/suslik") })
      #expect(LocalSetup.releaseTag == "v0.9.0-setup.19")
      #expect(script(fetch.stdin).contains("tag='v0.9.0-setup.19'"))
    }

    @Test func theTailscaleAuthKeyOnlyComesFromTheInitAndTravelsOnStdin() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      // An environment variable of that name does nothing.
      let ignored = rig(env: ["SUSLIK_TS_AUTHKEY": "tskey-auth-env"])
      await ignored.setup.run(answers)
      #expect(!ignored.runner.calls.contains { $0.argv.contains("/dev/stdin") && $0.argv.last == "/root/.ts-authkey" })
      #expect(!ignored.runner.calls.contains { script($0.stdin).contains("--auth-key") })

      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(authKey: Data("tskey-auth-init".utf8))
      await r.setup.run(answers)
      let write = try #require(r.runner.calls.first { $0.argv.last == "/root/.ts-authkey" })
      #expect(script(write.stdin) == "tskey-auth-init")
      #expect(r.runner.calls.contains { script($0.stdin).contains("--auth-key=file:/root/.ts-authkey") })
      for call in r.runner.calls { #expect(!call.argv.contains { $0.contains("tskey-auth-init") }) }
    }

    @Test func theResultIsKeptBeforeItIsShown() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig()
      var keptWhenShown: Bool?
      r.setup.onPhase = { [store = r.store] p in if case .done = p { keptWhenShown = store.result() != nil } }
      await r.setup.run(answers)
      #expect(keptWhenShown == true)
      #expect(r.store.result() == (try expectedResult()))
      r.setup.confirmSaved()
      #expect(r.store.result() == nil)
      #expect(r.setup.installed)
    }

    @Test func aRelaunchAfterTheResultShowsItAgain() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let first = rig()
      await first.setup.run(answers)
      StubURLProtocol.reset()
      let again = rig(store: first.store)
      #expect(again.setup.phase == .done(try expectedResult()))
      #expect(again.setup.installed)
      #expect(again.setup.steps.allSatisfy { $0.state == .done })
      await never("a request or a command after the result", within: .milliseconds(50)) { !StubURLProtocol.requests.isEmpty || !again.runner.calls.isEmpty }
      #expect(StubURLProtocol.requests.isEmpty)
      #expect(again.runner.calls.isEmpty)
    }

    @Test func aSlowAddressWaitsThenFailsClearly() async throws {
      StubURLProtocol.fail(.cannotConnectToHost)
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      let clock = Clock()
      let phases = PhaseLog()
      let holder = Holder()
      let runner = vmRunner(approval: false)
      let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: CountingDownloader(),
                       arch: .arm64, manifest: [pin("colima"), pin("limactl"), pin("docker")])
      let vm = LocalVM(runtime: rt, runner: runner)
      let setup = LocalSetup(runtime: rt, vm: vm, funnel: Funnel(vm: vm, arch: .arm64, retryInterval: .milliseconds(1)),
                             status: { SetupStatusClient(publicName: $0, code: $1, protocols: [StubURLProtocol.self]) },
                             store: store, demo: false, openURL: { _ in }, now: { clock.now },
                             sleep: { s in
                               if let p = await MainActor.run(body: { holder.setup?.phase }) {
                                 phases.add(clock.now.timeIntervalSince(clock.start), p)
                               }
                               clock.advance(s)
                             }, environment: [:])
      holder.setup = setup
      await setup.run(answers)
      let seen = phases.all
      let before = seen.filter { $0.0 <= 19 * 60 }
      #expect(before.last.map { $0.0 >= 19 * 60 - 3 } == true)
      #expect(before.allSatisfy { $0.1 == .running })
      let message = "The secure address \(name) did not answer within 20 minutes. Check that Funnel is on at login.tailscale.com/admin, then Try Again."
      guard case .failed(let f) = setup.phase else { Issue.record("not failed: \(setup.phase)"); return }
      #expect(f.step == "certificate")
      #expect(f.message == message)
      #expect(clock.now.timeIntervalSince(clock.start) >= 20 * 60)
      #expect(clock.now.timeIntervalSince(clock.start) < 20 * 60 + 4)
      #expect(setup.steps.first { $0.id == "certificate" }?.state == .failed)
    }

    @Test func aProxyHandOverIsReconnectingNotAFailure() async throws {
      let clock = Clock()
      let base = clock.start
      // 502 from the Funnel proxy for 19 minutes (nothing listens behind it yet), then the server answers.
      StubURLProtocol.reply { _ in clock.now.timeIntervalSince(base) < 19 * 60 ? (502, Data()) : (200, doneStatus) }
      let r = rig(clock: clock)
      await r.setup.run(answers)
      #expect(r.setup.phase == .done(try expectedResult()))
      #expect(gets().count > LocalSetup.unreadableLimit)
    }

    @Test func aFailedInstallShowsItsTail() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let lines = (1...50).map { "line \($0)" }
      let r = rig(runner: vmRunner(fail: { _, s in s.contains("systemd-run --unit=suslik-setup") ? CommandResult(status: 1, tail: lines) : nil }))
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "install")
      #expect(f.logTail == lines.suffix(40).joined(separator: "\n"))
      #expect(r.setup.steps.first { $0.id == "install" }?.state == .failed)
      #expect(r.setup.steps.filter { $0.state == .done }.map(\.id) == ["runtime", "boot", "docker", "certificate", "fetch"])
    }

    @Test func aFailedBootShowsItsTail() async throws {
      let lines = (1...50).map { "colima \($0)" }
      let r = rig(runner: vmRunner(fail: { argv, _ in argv.starts(with: ["colima", "start"]) ? CommandResult(status: 1, tail: lines) : nil }))
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "boot")
      #expect(f.message == "The Linux system did not start.")
      #expect(f.logTail == lines.suffix(40).joined(separator: "\n"))
    }

    @Test func retryStartsAtTheFailedStep() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let prepares = Counter()
      let r = rig(runner: vmRunner(fail: { _, s in
        s.contains("docker compose version") && prepares.next() == 1 ? CommandResult(status: 1, tail: ["no compose"]) : nil
      }))
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "docker")
      #expect(f.logTail == "no compose")
      #expect(r.downloader.count == 3)
      await r.setup.retry()
      #expect(r.setup.phase == .done(try expectedResult()))
      #expect(r.runner.calls.filter { $0.argv.starts(with: ["colima", "start"]) }.count == 1)
      #expect(r.downloader.count == 3)
      #expect(prepares.value == 2)
    }

    @Test func removeUndoesEverything() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let runner = vmRunner(fail: { argv, _ in
        argv.starts(with: ["colima", "list"]) ? CommandResult(status: 0, tail: [#"{"name":"suslik","status":"Running"}"#]) : nil
      })
      let r = rig(runner: runner)
      await r.setup.run(answers)
      #expect(r.vault.count == 2)
      // What Colima downloaded into its cache while booting (the Linux image).
      let cache = try #require(r.runtimeCache)
      try FileManager.default.createDirectory(at: cache.appendingPathComponent("caches"), withIntermediateDirectories: true)
      try Data("image".utf8).write(to: cache.appendingPathComponent("caches/b0992ab8"))
      try await r.setup.remove()
      #expect(!FileManager.default.fileExists(atPath: cache.path), "Colima's image cache is deleted")
      let logout = r.runner.calls.firstIndex { script($0.stdin).contains("tailscale logout") }
      let delete = r.runner.calls.firstIndex { $0.argv == ["colima", "delete", "suslik", "--force"] }
      #expect(logout != nil && delete != nil && logout! < delete!)
      #expect(r.store.publicName == nil && !r.store.done && r.store.doneSteps.isEmpty)
      #expect(r.store.code() == nil && r.store.result() == nil)
      #expect(r.vault.count == 0)
      #expect(!r.setup.installed)
      #expect(r.setup.phase == .idle)
    }

    @Test func aRemoveWhoseListFailsDeletesNothing() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let listFails = Counter()
      let r = rig(runner: vmRunner(fail: { argv, _ in
        argv.starts(with: ["colima", "list"]) && listFails.value > 0 ? CommandResult(status: 1, tail: ["boom"]) : nil
      }))
      await r.setup.run(answers)
      _ = listFails.next()
      let root = r.store.dir.appendingPathComponent("runtime")
      await #expect(throws: CommandError.self) { try await r.setup.remove() }
      #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("bin/colima").path), "the runtime under the VM stays")
      #expect(!r.runner.calls.contains { $0.argv.starts(with: ["colima", "delete"]) })
      #expect(r.setup.installed && r.store.done)
    }

    @Test func removeSaysWhichServerItRemoved() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig()
      await r.setup.run(answers)
      #expect(try await r.setup.remove() == name)
    }

    /// A finished server in a `--demo` process: refused with the alert's words before anything changes.
    @Test func demoRefusesToRemoveAFinishedServer() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(demo: true)
      defer { try? FileManager.default.removeItem(at: r.store.dir.deletingLastPathComponent()) }
      await r.setup.run(answers)
      let expected = try expectedResult()
      #expect(r.setup.phase == .done(expected) && r.setup.installed && r.store.done)
      // The fake runtime folder is also the VM home here.
      let cache = try #require(r.runtimeCache)
      let markers = [r.store.dir.appendingPathComponent("runtime"), cache, r.store.dir.appendingPathComponent("vm-share")]
        .map { $0.appendingPathComponent("marker") }
      for m in markers {
        try FileManager.default.createDirectory(at: m.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: m)
      }
      let state = try Data(contentsOf: r.store.file)
      let code = try #require(r.store.code())
      let before = r.runner.calls.count
      do {
        try await r.setup.remove()
        Issue.record("the finished server was removed")
      } catch {
        #expect((error as? LocalSetupRemoveError) == .demo)
        #expect(error.localizedDescription == "Suslik was started in demo mode, so it did not remove Suslik from this Mac.")
        // What both Remove screens put in their alert.
        #expect(PlainReason.of(error) == "Suslik was started in demo mode, so it did not remove Suslik from this Mac.")
      }
      for m in markers { #expect((try? Data(contentsOf: m)) == Data("keep".utf8), "\(m.path) stays") }
      #expect((try? Data(contentsOf: r.store.file)) == state)
      #expect(r.vault.count == 2 && r.store.code() == code && r.store.result() == expected)
      #expect(r.setup.phase == .done(expected) && r.setup.installed)
      // The address task may still make its own calls after setup finished.
      #expect(!r.runner.calls.dropFirst(before).contains {
        script($0.stdin).contains("tailscale logout")
          || $0.argv.starts(with: ["colima", "list"]) || $0.argv.starts(with: ["colima", "delete"])
      })
    }

    /// Another copy finishes while this one's setup still runs: the saved state decides, and the setup goes on.
    @Test func demoReadsTheSavedStateAndLeavesSetupRunning() async throws {
      let expected = try expectedResult()  // the only call that can end the test early; nothing has started yet
      let gate = SetupGate(), clock = Clock()
      // One switch: opening the gate also makes every later answer "done".
      StubURLProtocol.reply { _ in (200, gate.isOpen ? doneStatus : status()) }
      let r = rig(demo: true, sleep: { s in await gate.wait(); clock.advance(s) }, clock: clock)
      defer {
        StubURLProtocol.reset()
        try? FileManager.default.removeItem(at: r.store.dir.deletingLastPathComponent())
      }
      let run = Task { await r.setup.run(answers) }
      let waiting = await until("setup is waiting") { gate.entered }
      if waiting {
        #expect(!r.setup.installed)
        LocalSetupStore(dir: r.store.dir, vault: r.vault).done = true
        let before = r.runner.calls.count
        await #expect(throws: LocalSetupRemoveError.demo) { try await r.setup.remove() }
        #expect(!r.runner.calls.dropFirst(before).contains {
          script($0.stdin).contains("tailscale logout")
            || $0.argv.starts(with: ["colima", "list"]) || $0.argv.starts(with: ["colima", "delete"])
        })
      }
      // Always reached: nothing above returns or throws out of the test once `run` has started.
      gate.open()
      await run.value
      #expect(r.setup.phase == .done(expected))
    }

    /// Reads the source only: making the app's own LocalSetup would read the real Keychain.
    @Test func onlyTheLaunchFlagSetsDemo() throws {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
      let app = root.appendingPathComponent("Sources/Suslik")
      let files = try #require(FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil))
      var makers = 0
      for case let url as URL in files where url.pathExtension == "swift" {
        makers += try String(contentsOf: url, encoding: .utf8).components(separatedBy: "LocalSetup(").count - 1
      }
      #expect(makers == 1, "the app makes one LocalSetup")
      #expect(try source("Sources/Suslik/Setup/LocalSetupView.swift")
        .contains("store: store, demo: LaunchOptions.current.demo, openURL: { Platform.open($0) })"))
      #expect(try source("Sources/SuslikKit/Setup/LocalSetup.swift")
        .contains("store: LocalSetupStore, demo: Bool, openURL: @escaping (URL) -> Void"), "required, with no default")
      for file in ["Sources/Suslik/Setup/LocalMacSettings.swift", "Sources/Suslik/Setup/LocalSetupView.swift"] {
        #expect(try source(file).contains("catch { removeError = PlainReason.of(error) }"), "\(file)")
      }
    }

    /// A setup that did not finish can still be removed in the demo: its failed screen may be the only way out.
    @Test func demoStillRemovesAnUnfinishedSetup() async throws {
      // Docker fails before the address task starts, so every call after the failure is remove()'s.
      let r = rig(runner: vmRunner(fail: { argv, s in
        if s.contains("docker compose version") { return CommandResult(status: 1, tail: ["no compose"]) }
        return argv.starts(with: ["colima", "list"]) ? CommandResult(status: 0, tail: [#"{"name":"suslik","status":"Running"}"#]) : nil
      }), demo: true)
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "docker")
      #expect(!r.store.done)
      let before = r.runner.calls.count
      try await r.setup.remove()
      let calls = Array(r.runner.calls.dropFirst(before))
      let logout = try #require(calls.firstIndex { script($0.stdin).contains("tailscale logout") })
      let list = try #require(calls.firstIndex { $0.argv.starts(with: ["colima", "list"]) })
      let delete = try #require(calls.firstIndex { $0.argv == ["colima", "delete", "suslik", "--force"] })
      #expect(logout < list && list < delete)
      #expect(r.setup.phase == .idle && !r.setup.installed)
    }

    @Test func aResultTheKeychainRefusesIsSaid() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let ok = rig()
      await ok.setup.run(answers)
      #expect(!ok.setup.resultNotKept)
      let r = rig(vault: MemoryVault(refuses: [LocalSetupStore.resultAccount]))
      await r.setup.run(answers)
      #expect(r.setup.phase == .done(try expectedResult()), "still shown")
      #expect(r.setup.resultNotKept)
    }

    @Test func savedStaysSavedForTheSession() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig()
      await r.setup.run(answers)
      #expect(!r.setup.resultSaved)
      #expect(r.setup.claimSelfSignIn())
      #expect(!r.setup.claimSelfSignIn(), "this Mac signs itself in once per session")
      r.setup.confirmSaved()
      #expect(r.setup.resultSaved)
      #expect(r.setup.phase == .done(try expectedResult()), "the rest of the done screen stays for the session")
      // The next launch shows the installed screen, not the details.
      let again = rig(store: r.store)
      #expect(again.setup.phase == .idle && again.setup.installed && !again.setup.canContinue)
    }

    /// A run the app did not see to the end (quit, crash, restart, update): nothing is redone, the kept code polls.
    @Test func anInterruptedSetupContinues() async throws {
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      store.doneSteps = ["runtime", "boot", "docker", "certificate", "fetch"]
      store.publicName = name
      let code = SetupCode.generate()
      store.keepCode(code)
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(runner: vmRunner(unitActive: true), store: store, vault: vault)
      #expect(r.setup.phase == .idle && !r.setup.installed)
      #expect(r.setup.canContinue)
      await r.setup.resume()
      #expect(r.setup.phase == .done(try expectedResult()))
      #expect(!r.setup.canContinue)
      let scripts = r.runner.calls.map { script($0.stdin) }
      #expect(r.runner.calls.contains { $0.argv.starts(with: ["colima", "start"]) }, "the VM is started again")
      #expect(!scripts.contains { $0.contains("repo=jagajaga/suslik") }, "no fetch under a running setup")
      #expect(!scripts.contains { $0.contains("systemd-run") }, "the running setup is not started twice")
      #expect(!r.runner.calls.contains { $0.argv.contains("/dev/stdin") }, "its files are not written again")
      #expect(!gets().isEmpty)
      #expect(gets().allSatisfy { $0.url?.host == name && $0.value(forHTTPHeaderField: "X-Setup-Code") == code })
      #expect(r.opened.all.filter { $0.host == "login.tailscale.com" && $0.path.hasPrefix("/a/") }.isEmpty, "no new Tailscale sign-in")
    }

    @Test func anInterruptedSetupWhoseUnitStoppedStartsItAgain() async throws {
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      store.doneSteps = ["runtime", "boot", "docker", "certificate", "fetch"]
      store.publicName = name
      store.keepCode(SetupCode.generate())
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(runner: vmRunner(unitActive: false), store: store, vault: vault)
      await r.setup.resume()
      #expect(r.setup.phase == .done(try expectedResult()))
      let scripts = r.runner.calls.map { script($0.stdin) }
      // The VM's answers file is used (the answers are not asked again); the code file and the unit come back.
      #expect(scripts.contains("[ -s /etc/suslik/answers.env ]"))
      #expect(r.runner.calls.contains { $0.argv.last == "/root/.suslik-setup-code" })
      #expect(!r.runner.calls.contains { $0.argv.last == "/etc/suslik/answers.env" })
      #expect(scripts.contains { $0.contains("systemd-run --unit=suslik-setup") })
    }

    /// A restart after setup_boot.py's install step (it deletes the answers, and runs that step again on a restart):
    /// the answers are asked again, then the unit starts with a fresh file; nothing is fetched or booted again.
    @Test func aContinuedSetupWithoutItsAnswersAsksThemAgain() async throws {
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      store.doneSteps = ["runtime", "boot", "docker", "certificate", "fetch"]
      store.publicName = name
      let code = SetupCode.generate()
      store.keepCode(code)
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(runner: vmRunner(unitActive: false, fail: { _, s in s == "[ -s /etc/suslik/answers.env ]" ? CommandResult(status: 1, tail: []) : nil }),
                  store: store, vault: vault)
      await r.setup.resume()
      #expect(r.setup.needsAnswers)
      #expect(r.setup.phase == .idle, "not a failure that only Remove escapes")
      #expect(!r.runner.calls.contains { script($0.stdin).contains("systemd-run") })
      await r.setup.continueWithAnswers(answers)
      #expect(r.setup.phase == .done(try expectedResult()))
      #expect(!r.setup.needsAnswers)
      let answersCall = try #require(r.runner.calls.first { $0.argv.last == "/etc/suslik/answers.env" })
      #expect(script(answersCall.stdin) == (try answers.answersFile(publicName: name, fetchToken: nil)))
      let scripts = r.runner.calls.map { script($0.stdin) }
      #expect(scripts.contains { $0.contains("systemd-run --unit=suslik-setup") })
      #expect(!scripts.contains { $0.contains("repo=jagajaga/suslik") }, "no fetch")
      #expect(r.runner.calls.filter { $0.argv.starts(with: ["colima", "start"]) }.count == 1, "booted once, by the resume")
      #expect(gets().allSatisfy { $0.value(forHTTPHeaderField: "X-Setup-Code") == code }, "the kept code")
    }

    @Test func anEarlySetupThatStoppedAsksTheAnswersAgain() async {
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      store.doneSteps = ["runtime", "boot"]
      store.keepCode(SetupCode.generate())
      let r = rig(store: store, vault: vault)
      #expect(r.setup.canContinue)
      await r.setup.resume()
      guard case .consent = r.setup.phase else { Issue.record("not consent: \(r.setup.phase)"); return }
    }

    /// New answers while an earlier run's setup_boot.py still runs in the VM (with the old answers): it is stopped
    /// before anything is fetched, then started again with the new answers, which are not ignored.
    @Test func aNewRunStopsAnEarlierSetupBeforeFetching() async throws {
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let stopped = Counter()
      let r = rig(runner: vmRunner(unitActive: true, fail: { _, s in
        if s == LocalVM.stopUnitScript("suslik-setup") { _ = stopped.next(); return CommandResult(status: 0, tail: []) }
        if s == LocalVM.unitActiveScript("suslik-setup") && stopped.value > 0 { return CommandResult(status: 3, tail: []) }
        return nil
      }))
      await r.setup.run(answers)
      #expect(r.setup.phase == .done(try expectedResult()))
      let scripts = r.runner.calls.map { script($0.stdin) }
      let stop = try #require(scripts.firstIndex(of: LocalVM.stopUnitScript("suslik-setup")), "the earlier setup is stopped")
      let fetch = try #require(scripts.firstIndex { $0.contains("rm -rf /opt/suslik") }, "then fetched")
      #expect(stop < fetch, "never fetched under the running setup")
      let answersCall = try #require(r.runner.calls.first { $0.argv.last == "/etc/suslik/answers.env" }, "the new answers are written")
      #expect(script(answersCall.stdin) == (try answers.answersFile(publicName: name, fetchToken: nil)))
      #expect(scripts.contains { $0.contains("systemd-run --unit=suslik-setup") }, "and the setup starts with them")
      #expect(stopped.value == 1)
    }

    /// A continued setup (no new answers) only watches a setup that still runs: nothing is stopped or fetched.
    @Test func aContinuedSetupNeverStopsTheRunningOne() async throws {
      let base = tempDir()
      let vault = MemoryVault()
      let store = LocalSetupStore(dir: base, vault: vault)
      store.doneSteps = ["runtime", "boot", "docker", "certificate", "fetch"]
      store.publicName = name
      store.keepCode(SetupCode.generate())
      StubURLProtocol.reply { _ in (200, doneStatus) }
      let r = rig(runner: vmRunner(unitActive: true), store: store, vault: vault)
      await r.setup.resume()
      #expect(r.setup.phase == .done(try expectedResult()))
      #expect(!r.runner.calls.contains { script($0.stdin) == LocalVM.stopUnitScript("suslik-setup") })
    }

    @Test func aRemoteRetryPostsRetry() async throws {
      let retried = Counter()
      let failed = #"{"step":"database","message":"Postgres did not start.","log_tail":"boom"}"#
      StubURLProtocol.reply { req in
        if req.httpMethod == "POST" { _ = retried.next(); return (204, Data()) }
        return (200, retried.value == 0 ? status(failed: failed) : doneStatus)
      }
      let r = rig()
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "database" && f.message == "Postgres did not start." && f.logTail == "boom")
      let installs = r.runner.calls.count
      await r.setup.retry()
      #expect(posts("retry").count == 1)
      #expect(r.setup.phase == .done(try expectedResult()))
      // Nothing local ran again.
      #expect(!r.runner.calls.dropFirst(installs).contains { script($0.stdin).contains("systemd-run") || $0.argv.contains("/dev/stdin") })
    }

    @Test func aRejectedCodeFailsInstall() async {
      StubURLProtocol.reply { _ in (403, Data()) }
      let r = rig()
      await r.setup.run(answers)
      #expect(r.setup.phase == .failed(SetupFailure(step: "install", message: "This Mac's setup code was not accepted by the new server.", logTail: "")))
    }

    @Test func aResultAlreadyReadFailsInstall() async {
      StubURLProtocol.reply { _ in (410, Data()) }
      let r = rig()
      await r.setup.run(answers)
      #expect(r.setup.phase == .failed(SetupFailure(
        step: "install",
        message: "The setup result was already read and cannot be shown again. Remove Suslik from this Mac and set it up again.",
        logTail: "")))
    }

    @Test func anUnreadableServerFailsAfterAFewPolls() async {
      StubURLProtocol.reply { _ in (200, Data("<html>".utf8)) }
      let r = rig()
      await r.setup.run(answers)
      guard case .failed(let f) = r.setup.phase else { Issue.record("not failed: \(r.setup.phase)"); return }
      #expect(f.step == "install")
      #expect(gets().count == LocalSetup.unreadableLimit)
    }
  }

  @Suite struct URLSessionDownloaderTests {
    init() { StubURLProtocol.reset() }

    @Test func downloadsOverHTTPSAndReportsProgress() async throws {
      let body = Data((0..<200_000).map { UInt8($0 % 251) })
      StubURLProtocol.reply { _ in (200, body, ["Content-Length": "\(body.count)"]) }
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
      defer { try? FileManager.default.removeItem(at: file) }
      let last = Counter()
      try await URLSessionDownloader(protocols: [StubURLProtocol.self])
        .download(URL(string: "https://example.invalid/x.tgz")!, to: file) { p in if p >= 1 { _ = last.next() } }
      #expect(try Data(contentsOf: file) == body)
      #expect(last.value >= 1)
    }

    @Test func refusesPlainHTTPAndErrors() async throws {
      StubURLProtocol.reply { _ in (404, Data()) }
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("dl-\(UUID().uuidString)")
      let d = URLSessionDownloader(protocols: [StubURLProtocol.self])
      await #expect(throws: (any Error).self) { try await d.download(URL(string: "http://example.invalid/x")!, to: file) { _ in } }
      #expect(StubURLProtocol.requests.isEmpty)
      await #expect(throws: (any Error).self) { try await d.download(URL(string: "https://example.invalid/x")!, to: file) { _ in } }
    }
  }
}

private final class PhaseLog: @unchecked Sendable {
  private let lock = NSLock()
  private var v: [(Double, LocalSetup.Phase)] = []
  func add(_ t: Double, _ p: LocalSetup.Phase) { lock.withLock { v.append((t, p)) } }
  var all: [(Double, LocalSetup.Phase)] { lock.withLock { v } }
}

@MainActor private final class Holder { var setup: LocalSetup? }

/// The real Keychain wrapper, under a service of its own that is deleted afterwards. A session without a usable
/// login keychain (an ssh login, a launchd daemon) cannot write to it, so the test runs only where it can.
@Suite struct KeychainVaultTests {
  static let usable: Bool = {
    let v = KeychainVault(service: "me.jagajaga.suslik.mac.setup.test-probe-\(UUID().uuidString)")
    defer { v.delete("probe") }
    return v.write(Data("x".utf8), account: "probe") && v.read("probe") == Data("x".utf8)
  }()

  @Test(.enabled(if: KeychainVaultTests.usable, "no writable login keychain in this session"))
  func keepsReadsAndForgets() throws {
    let service = "me.jagajaga.suslik.mac.setup.test-\(UUID().uuidString)"
    let store = LocalSetupStore(dir: tempDir(), keychainService: service)
    defer { KeychainVault(service: service).delete("setup-code"); KeychainVault(service: service).delete("setup-result") }
    store.keepCode("CODE")
    #expect(store.code() == "CODE")
    let r = try expectedResult()
    store.keepResult(r)
    #expect(store.result() == r)
    store.forgetResult()
    #expect(store.result() == nil)
    store.forgetAll()
    #expect(store.code() == nil)
  }

  @Test func theDefaultServiceIsTheSetupOne() {
    #expect(LocalSetupStore.defaultService == "me.jagajaga.suslik.mac.setup")
  }
}
