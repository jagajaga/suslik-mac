import Foundation
import Testing
@testable import SuslikKit

private final class States: @unchecked Sendable {
  private let lock = NSLock()
  private var v: [FunnelState] = []
  func add(_ s: FunnelState) { lock.withLock { v.append(s) } }
  var all: [FunnelState] { lock.withLock { v } }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var n = 0
  func next() -> Int { lock.withLock { n += 1; return n } }
  var value: Int { lock.withLock { n } }
}

@Suite struct FunnelTests {
  @Test func readsTheSignInURL() {
    #expect(Funnel.authURL(in: #"{"AuthURL":"https://login.tailscale.com/a/abc"}"#) == URL(string: "https://login.tailscale.com/a/abc"))
    #expect(Funnel.authURL(in: #"  "AuthURL": "https://login.tailscale.com/a/abc","#) == URL(string: "https://login.tailscale.com/a/abc"))
    #expect(Funnel.authURL(in: "To authenticate, visit:") == nil)
    #expect(Funnel.authURL(in: "To authenticate, visit: https://login.tailscale.com/a/abc") == URL(string: "https://login.tailscale.com/a/abc"))
    #expect(Funnel.authURL(in: "\thttps://login.tailscale.com/a/abc") == URL(string: "https://login.tailscale.com/a/abc"))
    #expect(Funnel.authURL(in: #"{"AuthURL":"http://evil.example/a"}"#) == nil)
    #expect(Funnel.authURL(in: #"{"BackendState":"Running","AuthURL":""}"#) == nil)
  }

  @Test func readsTheApprovalURL() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("tailscale funnel") {
        return CommandResult(status: 0, tail: ["Funnel is not enabled on your tailnet.",
                                               "To enable, visit: https://login.tailscale.com/f/funnel?node=n1", "Available on the internet:"])
      }
      if s.contains("serve status") { return CommandResult(status: 0, tail: [#"{"AllowFunnel":{"suslik.tail1.ts.net:443":true}}"#]) }
      return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#])
    })
    let (vm, _, _) = vmFixture(runner)
    let states = States()
    try await Funnel(vm: vm, localPort: 8780, retryInterval: .milliseconds(1), approvalTimeout: .seconds(60)).turnOn { states.add($0) }
    #expect(states.all == [.needsApproval(URL(string: "https://login.tailscale.com/f/funnel?node=n1")!),
                           .on(publicName: "suslik.tail1.ts.net")])
    let script = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }.first { $0.contains("funnel") }
    #expect(script?.contains("tailscale funnel --bg --yes http://127.0.0.1:8780") == true)
  }

  /// Funnel forwards to the port the answers give the server as SUSLIK_HTTP_PORT, and to no other: the server's
  /// installer keeps its own ports (the auth proxy's 8080/8443) off it.
  @Test func forwardsToThePortTheAnswersGiveTheServer() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("serve status") { return CommandResult(status: 0, tail: [#"{"AllowFunnel":{"suslik.tail1.ts.net:443":true}}"#]) }
      return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#])
    })
    let (vm, _, _) = vmFixture(runner)
    try await Funnel(vm: vm, retryInterval: .milliseconds(1), approvalTimeout: .seconds(60)).turnOn { _ in }
    let script = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }.first { $0.contains("tailscale funnel") }
    let answers = try SetupAnswersTests.base.answersFile(publicName: "suslik.tail1.ts.net")
    let port = try #require(answers.split(separator: "\n").first { $0.hasPrefix("SUSLIK_HTTP_PORT=") }?.dropFirst("SUSLIK_HTTP_PORT=".count))
    #expect(Int(port) == SetupAnswers.localHTTPPort)
    #expect(script?.contains("tailscale funnel --bg --yes http://127.0.0.1:\(port) ") == true)
    #expect(script?.contains("8443") == false)
  }

  @Test func approvalThenOn() async throws {
    let n = Counter()
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("tailscale funnel") {
        return n.next() == 1
          ? CommandResult(status: 0, tail: ["Funnel is not enabled on your tailnet.", "To enable, visit: https://login.tailscale.com/f/funnel?node=n1"])
          : CommandResult(status: 0, tail: ["Available on the internet:"])
      }
      if s.contains("serve status") {
        return CommandResult(status: 0, tail: [n.value >= 2 ? #"{"AllowFunnel":{"suslik.tail1.ts.net:443":true}}"# : "{}"])
      }
      return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#])
    })
    let (vm, _, _) = vmFixture(runner)
    let states = States()
    try await Funnel(vm: vm, retryInterval: .milliseconds(1)).turnOn { states.add($0) }
    #expect(states.all == [.needsApproval(URL(string: "https://login.tailscale.com/f/funnel?node=n1")!),
                           .on(publicName: "suslik.tail1.ts.net")])
  }

  @Test func exitZeroButNotOnIsNeverOn() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("serve status") { return CommandResult(status: 0, tail: [#"{"AllowFunnel":{"suslik.tail1.ts.net:443":false}}"#]) }
      return CommandResult(status: 0, tail: ["To enable, visit: https://login.tailscale.com/f/funnel?node=n1"])
    })
    let (vm, _, _) = vmFixture(runner)
    let states = States()
    await #expect(throws: CommandError.self) {
      try await Funnel(vm: vm, retryInterval: .milliseconds(1), approvalTimeout: .milliseconds(30)).turnOn { states.add($0) }
    }
    #expect(states.all == [.needsApproval(URL(string: "https://login.tailscale.com/f/funnel?node=n1")!)])
  }

  @Test func aFunnelCommandThatNeverReturnsStillTimesOut() async throws {
    struct Hangs: CommandRunner {
      func run(_ argv: [String], stdin: Data?, env: [String: String],
               onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
        try await Task.sleep(for: .seconds(3600))
        return CommandResult(status: 0, tail: [])
      }
    }
    let (vm, _, _) = vmFixture(Hangs())
    let started = ContinuousClock.now
    await #expect(throws: CommandError.self) {
      try await Funnel(vm: vm, retryInterval: .milliseconds(1), approvalTimeout: .seconds(1), approvalGrace: .milliseconds(100)).turnOn { _ in }
    }
    // An hour's command, a second's limit: a minute tells them apart on a busy Mac too.
    #expect(ContinuousClock.now - started < .seconds(60))
  }

  @Test func theRemoteFunnelCommandIsBounded() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("serve status") { return CommandResult(status: 0, tail: [#"{"AllowFunnel":{"a.ts.net:443":true}}"#]) }
      return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"a.ts.net."}}"#])
    })
    let (vm, _, _) = vmFixture(runner)
    try await Funnel(vm: vm, approvalTimeout: .seconds(300)).turnOn { _ in }
    let s = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }.first { $0.contains("tailscale funnel") }
    #expect(s?.hasPrefix("timeout -k 5 300 tailscale funnel --bg --yes") == true || s?.hasPrefix("timeout -k 5 299 tailscale funnel") == true)
  }

  @Test func failuresCarryTheOutputTail() async throws {
    let runner = FakeRunner { _ in CommandResult(status: 1, tail: ["boom 1", "boom 2"]) }
    let (vm, _, _) = vmFixture(runner)
    do { try await vm.start(); Issue.record("expected a throw") } catch let e as CommandError { #expect(e.tail == ["boom 1", "boom 2"]) }
    do { try await Funnel(vm: vm).install(); Issue.record("expected a throw") } catch let e as CommandError { #expect(e.tail == ["boom 1", "boom 2"]) }
    do { _ = try await Funnel(vm: vm).signIn(authKey: nil) { _ in }; Issue.record("expected a throw") } catch let e as CommandError { #expect(e.tail == ["boom 1", "boom 2"]) }
  }

  @Test func signInNamesTheMachineAsGivenAndDefaultsToSuslik() async throws {
    for (given, expected) in [("suslik-e2e-123", "suslik-e2e-123"), (nil, "suslik")] {
      let runner = FakeRunner(scripted: { _, stdin in
        let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if s.contains("tailscale up") { return CommandResult(status: 0, tail: [#"{"BackendState":"Running"}"#]) }
        return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"x.tail1.ts.net."}}"#])
      })
      let (vm, _, _) = vmFixture(runner)
      if let given { _ = try await Funnel(vm: vm).signIn(authKey: nil, hostname: given) { _ in } }
      else { _ = try await Funnel(vm: vm).signIn(authKey: nil) { _ in } }
      let up = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }.first { $0.contains("tailscale up") }
      #expect(up?.contains("--hostname=\(expected) --json") == true)
    }
  }

  @Test func readsFunnelStatus() {
    #expect(Funnel.funnelIsOn(serveStatusJSON: #"{"AllowFunnel":{"a.ts.net:443":true}}"#))
    #expect(!Funnel.funnelIsOn(serveStatusJSON: #"{"AllowFunnel":{"a.ts.net:443":false}}"#))
    #expect(!Funnel.funnelIsOn(serveStatusJSON: "{}"))
  }

  @Test func signInReportsTheURLOnceThenTheName() async throws {
    let runner = FakeRunner(scripted: { _, stdin in
      let s = stdin.map { String(decoding: $0, as: UTF8.self) } ?? ""
      if s.contains("tailscale up") {
        return CommandResult(status: 0, tail: [#"{"AuthURL":"https://login.tailscale.com/a/abc"}"#,
                                               #"{"AuthURL":"https://login.tailscale.com/a/abc"}"#, #"{"BackendState":"Running"}"#])
      }
      return CommandResult(status: 0, tail: [#"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#])
    })
    let (vm, _, _) = vmFixture(runner)
    let states = States()
    let name = try await Funnel(vm: vm).signIn(authKey: nil) { states.add($0) }
    #expect(name == "suslik.tail1.ts.net")
    #expect(states.all == [.needsSignIn(URL(string: "https://login.tailscale.com/a/abc")!)])
    let up = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }.first { $0.contains("tailscale up") }
    #expect(up?.contains("tailscale up --timeout=15m --hostname=suslik --json") == true)
    #expect(up?.contains("exec") == false)
    #expect(up?.contains("trap 'rm -f /root/.ts-authkey' EXIT") == true)
    #expect(up?.contains("auth-key") == false)
  }

  @Test func readsThePublicName() {
    #expect(Funnel.publicName(statusJSON: #"{"Self":{"DNSName":"suslik.tail1.ts.net."}}"#) == "suslik.tail1.ts.net")
    #expect(Funnel.publicName(statusJSON: #"{"Self":{}}"#) == nil)
    #expect(Funnel.publicName(statusJSON: "nope") == nil)
  }

  /// A warning tailscale prints before its JSON (stderr is dropped in the VM, and parsing starts at the first `{`).
  @Test func aWarningBeforeTheJSONIsSkipped() async throws {
    let warning = "Warning: client version \"1.104.7\" != tailscaled server version \"1.104.6\""
    #expect(Funnel.publicName(statusJSON: warning + "\n" + #"{"Self":{"DNSName":"a.ts.net."}}"#) == "a.ts.net")
    #expect(Funnel.funnelIsOn(serveStatusJSON: warning + #"{"AllowFunnel":{"a.ts.net:443":true}}"#))
    let runner = FakeRunner(scripted: { _, stdin in
      let s = String(decoding: stdin ?? Data(), as: UTF8.self)
      if s.contains("tailscale status") { return CommandResult(status: 0, tail: [warning, #"{"Self":{"DNSName":"a.ts.net."}}"#]) }
      return CommandResult(status: 0, tail: [])
    })
    let (vm, _, _) = vmFixture(runner)
    #expect(try await Funnel(vm: vm).publicName() == "a.ts.net")
    let scripts = runner.calls.compactMap { $0.stdin.map { String(decoding: $0, as: UTF8.self) } }
    #expect(scripts.contains { $0.contains("tailscale status --json </dev/null 2>/dev/null |") })
  }

  @Test func installChecksThePinnedHashInsideTheVM() async throws {
    let runner = FakeRunner()
    let (vm, _, _) = vmFixture(runner)
    try await Funnel(vm: vm, arch: .arm64).install()
    let pin = RuntimeManifest.tailscaleLinux(.arm64)
    let s = String(decoding: try #require(runner.calls.last?.stdin), as: UTF8.self)
    #expect(s.contains(pin.url.absoluteString) && s.contains("\(pin.sha256)  tailscale.tgz") && s.contains("sha256sum -c"))
    #expect(s.contains("systemctl enable --now tailscaled"))
    let r = try await ProcessRunner().run(["/bin/bash", "-n"], stdin: Data(s.utf8), env: [:]) { _ in }
    #expect(r.status == 0)
  }

  @Test func signOutLogsOut() async throws {
    let runner = FakeRunner()
    let (vm, _, _) = vmFixture(runner)
    try await Funnel(vm: vm).signOut()
    #expect(String(decoding: try #require(runner.calls.last?.stdin), as: UTF8.self).contains("tailscale logout"))
  }
}
