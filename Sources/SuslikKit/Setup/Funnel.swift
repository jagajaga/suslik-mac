import Foundation

// feature: setup.local_mac

public enum FunnelState: Sendable, Equatable { case needsSignIn(URL), needsApproval(URL), on(publicName: String) }

private final class Once: @unchecked Sendable {
  private let lock = NSLock()
  private var last: URL?
  func isNew(_ u: URL) -> Bool { lock.withLock { if last == u { return false }; last = u; return true } }
}

/// Tailscale inside the VM: the public address of the Mac's Suslik is a Funnel on a free tailnet.
public struct Funnel: Sendable {
  let vm: LocalVM
  let localPort: Int
  let arch: Arch
  let retryInterval: Duration
  let approvalTimeout: Duration
  let approvalGrace: Duration
  static let authKeyPath = "/root/.ts-authkey"

  public init(vm: LocalVM, localPort: Int = SetupAnswers.localHTTPPort, arch: Arch = .current,
              retryInterval: Duration = .seconds(5), approvalTimeout: Duration = .seconds(900), approvalGrace: Duration = .seconds(10)) {
    self.vm = vm; self.localPort = localPort; self.arch = arch
    self.retryInterval = retryInterval; self.approvalTimeout = approvalTimeout; self.approvalGrace = approvalGrace
  }

  public func install() async throws {
    let pin = RuntimeManifest.tailscaleLinux(arch)
    let script = #"""
    set -eu
    if [ -x /usr/local/bin/tailscale ] && [ -x /usr/local/bin/tailscaled ] && systemctl is-enabled --quiet tailscaled 2>/dev/null; then
      systemctl start tailscaled
      exit 0
    fi
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cd "$work"
    curl -fsSL --retry 3 -o tailscale.tgz '\#(pin.url.absoluteString)'
    echo '\#(pin.sha256)  tailscale.tgz' | sha256sum -c -
    mkdir x
    tar -xzf tailscale.tgz -C x --strip-components=1
    install -m 755 x/tailscale x/tailscaled /usr/local/bin/
    cat > /etc/systemd/system/tailscaled.service <<'UNIT'
    [Unit]
    Description=Tailscale node agent
    After=network-online.target
    Wants=network-online.target

    [Service]
    ExecStart=/usr/local/bin/tailscaled --state=/var/lib/tailscale/tailscaled.state --socket=/run/tailscale/tailscaled.sock --port=41641
    Restart=on-failure
    RuntimeDirectory=tailscale
    StateDirectory=tailscale

    [Install]
    WantedBy=multi-user.target
    UNIT
    systemctl daemon-reload
    systemctl enable --now tailscaled
    """#
    let r = try await vm.root(script)
    guard r.status == 0 else { throw CommandError(message: String(localized: "Tailscale could not be installed in the Linux system."), tail: r.tail) }
  }

  public func signIn(authKey: Data?, hostname: String = "suslik", onState: @escaping @Sendable (FunnelState) -> Void) async throws -> String {
    var flags = "--hostname=\(hostname) --json"
    if let authKey {
      try await vm.write(authKey, to: Self.authKeyPath, mode: "600")
      flags += " --auth-key=file:\(Self.authKeyPath)"
    }
    let seen = Once()
    let result: CommandResult
    do {
      result = try await vm.root("trap 'rm -f \(Self.authKeyPath)' EXIT\ntailscale up --timeout=15m \(flags) </dev/null") { line in
        if let u = Self.authURL(in: line), seen.isNew(u) { onState(.needsSignIn(u)) }
      }
    } catch {
      _ = try? await vm.root("rm -f \(Self.authKeyPath)")
      throw error
    }
    if authKey != nil { _ = try? await vm.root("rm -f \(Self.authKeyPath)") }
    guard result.status == 0 else { throw CommandError(message: String(localized: "Tailscale sign-in did not finish."), tail: result.tail) }
    return try await publicName()
  }

  /// Turns Funnel on and returns only once it really is on. While the tailnet has not approved Funnel,
  /// `tailscale funnel` prints the approval URL and exits without applying anything: keep reporting the URL
  /// and try again every `retryInterval`, for at most `approvalTimeout`.
  public func turnOn(onState: @escaping @Sendable (FunnelState) -> Void) async throws {
    let seen = Once()
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: approvalTimeout)
    while true {
      // `tailscale funnel` waits for the approval with no limit of its own: bound it in the VM, and here as well.
      let remaining = max(1, Int((deadline - clock.now).components.seconds))
      let script = "timeout -k 5 \(remaining) tailscale funnel --bg --yes http://127.0.0.1:\(localPort) </dev/null"
      let r = try await Self.race(after: .seconds(remaining) + approvalGrace) {
        try await vm.root(script) { line in
          if let u = Self.authURL(in: line), seen.isNew(u) { onState(.needsApproval(u)) }
        }
      }
      if r.status == 0, try await funnelIsOn() {
        onState(.on(publicName: try await publicName()))
        return
      }
      guard clock.now < deadline else {
        throw CommandError(message: String(localized: "Tailscale Funnel was not approved in time. Approve it in the Tailscale admin page and try again."), tail: r.tail)
      }
      try await Task.sleep(for: retryInterval)
    }
  }

  static func race(after limit: Duration, _ work: @escaping @Sendable () async throws -> CommandResult) async throws -> CommandResult {
    try await withThrowingTaskGroup(of: CommandResult.self) { group in
      group.addTask { try await work() }
      group.addTask {
        try await Task.sleep(for: limit)
        throw CommandError(message: String(localized: "Tailscale Funnel was not approved in time. Approve it in the Tailscale admin page and try again."))
      }
      defer { group.cancelAll() }
      return try await group.next()!
    }
  }

  func funnelIsOn() async throws -> Bool {
    let box = LineBox()
    let r = try await vm.root("set -o pipefail; tailscale serve status --json </dev/null 2>/dev/null | tr -d '\\n'") { box.add($0) }
    return r.status == 0 && Self.funnelIsOn(serveStatusJSON: box.text)
  }

  /// The JSON object in [text]: from its first `{` (a warning line printed before it does not break the parse).
  static func object(in text: String) -> [String: Any]? {
    guard let i = text.firstIndex(of: "{") else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(text[i...].utf8))) as? [String: Any]
  }

  static func funnelIsOn(serveStatusJSON: String) -> Bool {
    guard let obj = object(in: serveStatusJSON),
          let allow = obj["AllowFunnel"] as? [String: Any] else { return false }
    return allow.contains { $0.key.hasSuffix(":443") && ($0.value as? Bool) == true }
  }

  public func signOut() async throws {
    let r = try await vm.root("tailscale logout </dev/null")
    guard r.status == 0 else { throw CommandError(message: String(localized: "Tailscale could not sign out."), tail: r.tail) }
  }

  func publicName() async throws -> String {
    let box = LineBox()
    let r = try await vm.root("set -o pipefail; tailscale status --json </dev/null 2>/dev/null | tr -d '\\n'") { box.add($0) }
    guard r.status == 0, let name = Self.publicName(statusJSON: box.text) else {
      throw CommandError(message: String(localized: "Tailscale did not report this computer's address."))
    }
    return name
  }

  static func authURL(in line: String) -> URL? {
    let patterns = [#""AuthURL"\s*:\s*"(https://[^"\s]+)""#, #"visit:?\s*(https://\S+)"#, #"^\s*(https://login\.tailscale\.com/\S+)\s*$"#]
    for p in patterns {
      guard let re = try? NSRegularExpression(pattern: p),
            let m = re.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
            let r = Range(m.range(at: 1), in: line),
            let u = URL(string: String(line[r])), u.scheme == "https", u.host?.isEmpty == false else { continue }
      return u
    }
    return nil
  }

  static func publicName(statusJSON: String) -> String? {
    guard let obj = object(in: statusJSON),
          let me = obj["Self"] as? [String: Any], var name = me["DNSName"] as? String else { return nil }
    while name.hasSuffix(".") { name.removeLast() }
    return name.isEmpty ? nil : name
  }
}

final class LineBox: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ l: String) { lock.withLock { lines.append(l) } }
  var text: String { lock.withLock { lines.joined(separator: "\n") } }
}
