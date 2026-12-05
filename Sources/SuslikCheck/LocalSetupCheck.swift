import Foundation
import SuslikKit

// feature: setup.local_mac
// End-to-end run of "Run Suslik on this Mac" on a real Mac (.github/workflows/local-setup.yml, on the Mac builder):
//   E2E_AI_PROVIDER=openai SUSLIK_E2E_OPENAI_KEY=… SUSLIK_E2E_TS_AUTHKEY=… SUSLIK_FETCH_TOKEN=… \
//     swift run SuslikCheck --local-setup
// E2E_AI_PROVIDER picks the chat provider: `openai` (the default; `openai-key` with SUSLIK_E2E_OPENAI_KEY) or `anthropic`
// (`anthropic-key` with SUSLIK_E2E_ANTHROPIC_KEY). Only the chosen provider's key is required. OpenAI is only the chat
// provider here: the server's graph keeps its own local embedder, never OpenAI.
// Installs the runtime and a VM named `suslik-e2e` under $RUNNER_TEMP (a temp dir elsewhere), sets Suslik up through the
// app's own LocalSetup with a tagged ephemeral Tailscale key (no browser), pairs as this Mac, sends one chat message and
// waits for the reply, checks the TLS key is inside the VM, then removes everything. Remove runs on every way out.
// Secrets come from the environment only and are never printed (failure text is scrubbed of them).

enum LocalSetupCheck {
  /// Needed whatever the provider.
  static let common = ["SUSLIK_E2E_TS_AUTHKEY", "SUSLIK_FETCH_TOKEN"]
  /// E2E_AI_PROVIDER's values: the product's provider and the secret that holds its key.
  static let providers: [String: (variable: String, provider: AIProvider)] = [
    "openai": (variable: "SUSLIK_E2E_OPENAI_KEY", provider: .openaiKey),
    "anthropic": (variable: "SUSLIK_E2E_ANTHROPIC_KEY", provider: .anthropicKey),
  ]
  static let defaultProvider = "openai"
  /// Every secret the run may be given, whichever provider it uses: all of them are scrubbed from the log.
  static let secretVariables = providers.values.map(\.variable).sorted() + common

  /// E2E_AI_PROVIDER, `openai` when unset or blank; nil for any other value.
  static func providerName(_ env: [String: String]) -> String? {
    let v = env["E2E_AI_PROVIDER"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
    let name = v.isEmpty ? defaultProvider : v
    return providers[name] == nil ? nil : name
  }

  /// The variables this run needs: the common ones and the chosen provider's key.
  static func required(_ env: [String: String]) -> [String] {
    guard let name = providerName(env), let p = providers[name] else { return common }
    return [p.variable] + common
  }
  static let profile = "suslik-e2e"
  /// Under the runner's home (local-setup.yml's cleanup step uses the same name).
  static let vmHomeName = ".suslik-e2e"

  /// Names of the variables that are missing or blank.
  static func missing(_ env: [String: String]) -> [String] {
    required(env).filter { env[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true }
  }

  /// The e2e machine's Tailscale name: `suslik-e2e-<GITHUB_RUN_ID>` (a short random id outside CI), never `suslik`.
  static func hostname(_ env: [String: String], random: () -> String = { String(UUID().uuidString.lowercased().prefix(8)) }) -> String {
    let id = env["GITHUB_RUN_ID"].flatMap { $0.range(of: "^[a-z0-9-]{1,40}$", options: .regularExpression) != nil ? $0 : nil } ?? random()
    let name = "suslik-e2e-\(id)"
    return name.range(of: "^[a-z0-9-]{1,63}$", options: .regularExpression) != nil ? name : "suslik-e2e-\(random())"
  }

  /// The setup answers for the chosen provider: its key only, a small monthly limit.
  static func answers(_ env: [String: String], provider name: String) -> SetupAnswers {
    let p = providers[name]!
    let key = env[p.variable] ?? ""
    return SetupAnswers(ownerName: "E2E", provider: p.provider,
                        anthropicKey: p.provider == .anthropicKey ? key : "",
                        openaiKey: p.provider == .openaiKey ? key : "",
                        monthlyLimitUSD: "5")
  }
}

@MainActor func runLocalSetupCheck(_ env: [String: String]) async -> Never {
  guard let providerName = LocalSetupCheck.providerName(env) else {
    print("FAIL E2E_AI_PROVIDER must be one of: \(LocalSetupCheck.providers.keys.sorted().joined(separator: ", ")) (unset means \(LocalSetupCheck.defaultProvider))")
    print("Nothing was installed.")
    exit(2)
  }
  let gone = LocalSetupCheck.missing(env)
  if !gone.isEmpty {
    print("FAIL --local-setup needs these environment variables, and they are not set: \(gone.joined(separator: ", "))")
    print("Nothing was installed.")
    exit(2)
  }
  // The secrets from the environment (both AI keys, whichever is used), then the setup code, the pair code, the owner's password and TOTP URI and the
  // device token as soon as they exist: none of them reaches the log, and nothing shaped like a key does either.
  final class Secrets: @unchecked Sendable { var values: [String] = [] }
  let secrets = Secrets()
  secrets.values = LocalSetupCheck.secretVariables.compactMap { env[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  func scrub(_ s: String) -> String { SetupDiagnostics.redact(s, secrets: secrets.values) }

  let started = Date()
  func log(_ s: String) {
    let t = Int(Date().timeIntervalSince(started))
    print(String(format: "[%02d:%02d] ", t / 60, t % 60) + scrub(s))
    fflush(stdout)
  }

  let runID = env["GITHUB_RUN_ID"].map { "\($0)-\(UUID().uuidString.prefix(8))" } ?? UUID().uuidString
  let tmp = env["RUNNER_TEMP"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? FileManager.default.temporaryDirectory
  // The workflow's cleanup step finds the colima binary under $RUNNER_TEMP/suslik-e2e/runtime/bin and COLIMA_HOME,
  // LIMA_HOME under ~/.suslik-e2e: the runner's temp dir is too long for the VM's ssh socket (Runtime.vmHome).
  let base = tmp.appendingPathComponent("suslik-e2e", isDirectory: true)
  let runner = ProcessRunner()
  let runtime = Runtime(root: base.appendingPathComponent("runtime", isDirectory: true), runner: runner, downloader: URLSessionDownloader(),
                        vmHome: Runtime.vmHome(home: NSHomeDirectory(), name: LocalSetupCheck.vmHomeName))
  let vm = LocalVM(runtime: runtime, runner: runner, profile: LocalSetupCheck.profile)
  let store = LocalSetupStore(dir: base.appendingPathComponent("store-\(runID)", isDirectory: true),
                              keychainService: "me.jagajaga.suslik.e2e.\(runID)")
  var injected = ["SUSLIK_FETCH_TOKEN": env["SUSLIK_FETCH_TOKEN"]!]
  if let tag = env["SUSLIK_FETCH_TAG"] { injected["SUSLIK_FETCH_TAG"] = tag }
  let setup = LocalSetup(runtime: runtime, vm: vm, funnel: Funnel(vm: vm), status: { SetupStatusClient(publicName: $0, code: $1) },
                         store: store, demo: false, openURL: { _ in }, environment: injected,
                         tailscaleAuthKey: Data(env["SUSLIK_E2E_TS_AUTHKEY"]!.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                         hostname: LocalSetupCheck.hostname(env), log: { log($0) })

  var removing = false
  var removeError: String?
  /// Nothing of the VM is left: no Colima or Lima state for the profile and no process running from this run's directory.
  /// Looked at on disk, so it does not depend on the colima binary that remove() deletes.
  func leftovers() -> [String] {
    let fm = FileManager.default
    var out = ["colima/\(LocalSetupCheck.profile)", "lima/colima-\(LocalSetupCheck.profile)", "colima/_lima/colima-\(LocalSetupCheck.profile)"]
      .map { runtime.vmHome.appendingPathComponent($0).path }.filter { fm.fileExists(atPath: $0) }
    for dir in [base.path, runtime.vmHome.path] {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
      p.arguments = ["-f", dir]
      let pipe = Pipe()
      p.standardOutput = pipe
      if (try? p.run()) != nil {
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        // pgrep matches this very process too (its argv or cwd path may name base): ignore our own pid.
        let pids = text.split(separator: "\n").compactMap { Int32($0) }.filter { $0 != getpid() }
        if !pids.isEmpty { out.append("processes \(pids.map(String.init).joined(separator: " "))") }
      }
    }
    return out
  }
  func cleanup() async {
    if removing { return }
    removing = true
    do { try await setup.remove(); log("removed") } catch { removeError = "\(error)"; log("remove failed: \(error)") }
    let left = leftovers()
    if removeError == nil && left.isEmpty { try? FileManager.default.removeItem(at: base) }
    else if !left.isEmpty { removeError = (removeError.map { $0 + "; " } ?? "") + "left behind: " + left.joined(separator: ", ") }
    // On a failure base stays: the workflow's cleanup step needs the colima binary in it.
  }
  /// What the VM looked like, before remove() takes it away: containers, logs, the setup journal, OpenClaw's config.
  var diagnosed = false
  func diagnose() async {
    if diagnosed || removing { return }
    diagnosed = true
    if let c = store.code() { secrets.values.append(c) }
    if let r = store.result() { secrets.values += [r.pairCode, r.owner.password, r.owner.totpURI] }
    guard await vm.state() == .running else { log("diagnostics: the VM is not running"); return }
    final class Out: @unchecked Sendable {
      private let lock = NSLock()
      private var all: [String] = []
      private var finished = false
      func add(_ l: String) { lock.withLock { all.append(l) } }
      func finish() { lock.withLock { finished = true } }
      var done: Bool { lock.withLock { finished } }
      var lines: [String] { lock.withLock { all } }
    }
    let out = Out()
    let job = Task {
      let r = try? await vm.root(SetupDiagnostics.script(), onLine: { out.add($0) })
      if r == nil { out.add("(the diagnostics could not run in the VM)") }
      out.finish()
    }
    for _ in 0..<600 where !out.done { try? await Task.sleep(for: .milliseconds(500)) }
    if !out.done { job.cancel(); out.add("(diagnostics stopped after 300 s)") }
    print("::group::VM diagnostics (secrets masked)")
    for l in out.lines { print(scrub(l)) }
    print("::endgroup::")
    fflush(stdout)
  }
  func finish(_ ok: Bool, _ why: String) async -> Never {
    log(ok ? "ok" : "FAIL \(why)")
    await diagnose()
    await cleanup()
    if let e = removeError { print("FAIL the \(LocalSetupCheck.profile) profile was not removed: \(scrub(e))"); exit(1) }
    exit(ok ? 0 : 1)
  }

  // SIGINT / SIGTERM (a cancelled workflow run): remove, then leave.
  var sources: [DispatchSourceSignal] = []
  for sig in [SIGINT, SIGTERM] {
    signal(sig, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
    src.setEventHandler { Task { @MainActor in log("signal \(sig)"); await cleanup(); exit(removeError == nil ? 130 : 1) } }
    src.resume()
    sources.append(src)
  }
  _ = sources

  log("start (AI provider \(providerName), profile \(LocalSetupCheck.profile), tailscale name \(LocalSetupCheck.hostname(env)), runtime \(runtime.root.path))")
  let answers = LocalSetupCheck.answers(env, provider: providerName)
  if !answers.problems().isEmpty { await finish(false, "the answers are not valid: \(answers.problems())") }

  // Every step with the time it started and ended.
  let watcher = Task { @MainActor in
    var seen: [String: SetupStep.State] = [:]
    while !Task.isCancelled {
      for s in setup.steps where seen[s.id] != s.state {
        seen[s.id] = s.state
        log("step \(s.id): \(s.state)")
      }
      try? await Task.sleep(for: .seconds(1))
    }
  }
  let deadline = Task { @MainActor in
    try? await Task.sleep(for: .seconds(80 * 60))
    if !Task.isCancelled { log("FAIL setup did not finish within 80 minutes"); await cleanup(); exit(1) }
  }

  let running = Task { await setup.run(answers) }
  var result: SetupResult?
  loop: while true {
    switch setup.phase {
    case .done(let r): result = r; break loop
    case .failed(let f):
      log("step \(f.step) failed: \(f.message)")
      for l in f.logTail.split(separator: "\n").suffix(15) { log("    \(l)") }
      await finish(false, "setup failed at \(f.step)")
    case .browser(let u, let why):
      // What the tailnet thinks of this node: its tags and whether it holds the funnel and https capabilities
      // (Funnel needs a nodeAttrs "funnel" grant that covers the e2e key's tag). Nothing secret is in these.
      log("browser URL path: \(u.path)")
      final class Lines: @unchecked Sendable { var text = "" }
      let lines = Lines()
      if let r = try? await vm.root("tailscale status --self --peers=false --json </dev/null 2>/dev/null", onLine: { lines.text += $0 + "\n" }),
         r.status == 0, let i = lines.text.firstIndex(of: "{"),
         let obj = (try? JSONSerialization.jsonObject(with: Data(lines.text[i...].utf8))) as? [String: Any],
         let me = obj["Self"] as? [String: Any] {
        let caps = ((me["CapMap"] as? [String: Any])?.keys).map { Array($0).filter { $0.contains("funnel") || $0.contains("https") }.sorted() } ?? []
        log("tailnet node: name \(me["DNSName"] ?? "?"), tags \(me["Tags"] ?? "none"), capabilities \(caps)")
      } else { log("tailscale status could not be read") }
      await finish(false, "setup needs a browser (\(why)) at \(u.host ?? "?"): the e2e key should make that unnecessary")
    default: break
    }
    try? await Task.sleep(for: .seconds(1))
  }
  _ = await running.value
  watcher.cancel(); deadline.cancel()
  guard let result else { await finish(false, "no result") }
  log("setup done")

  // The graph's state is the server's to report (its own local embedder, no key from the Mac): logged, not required.
  log("graph \"\(result.graph)\"")

  // Pair as this Mac.
  let session: Session
  do {
    session = try await GatewayClient(server: result.serverURL, token: nil)
      .pair(code: result.pairCode, deviceName: "suslik-e2e", deviceID: UUID().uuidString.lowercased())
    secrets.values.append(session.token)
    log("paired (bot \(session.botName))")
  } catch { await finish(false, "pairing failed: \(error)") }

  // A chat message gets a streamed reply.
  let api = GatewayClient(server: session.server, token: session.token)
  final class Flag: @unchecked Sendable { var hello = false; var reply = false; var botError: String? }
  let flag = Flag()
  // Every event is logged by kind (a message by chat, role, streaming and length, never its text), and a stream that
  // ends is opened again: what the server sends, and when, is the evidence when no reply comes.
  let listener = Task { @MainActor in
    while !Task.isCancelled {
      do {
        for try await ev in api.events() {
          switch ev {
          case .hello(let c): flag.hello = true; log("event hello (assistant connected \(c))")
          case .status(let c): log("event status (assistant connected \(c))")
          case .message(let m):
            log("event message chat \(m.chatId) id \(m.id) role \(m.role) streaming \(m.streaming) delivery \(m.delivery ?? "-") \(m.text.count) chars")
            if m.fromBot && !m.streaming && !m.text.isEmpty {
              // The bot's own words are no secret; scrubbed like every line. An error (⚠️ …) is not a reply.
              log("    bot: \(m.text.prefix(300).replacingOccurrences(of: "\n", with: " "))")
              if let e = SetupDiagnostics.botError(m.text) { flag.botError = e } else if m.text.localizedCaseInsensitiveContains("OK") { flag.reply = true }
            }
          case .typing(let c, let a): log("event typing chat \(c) \(a)")
          case .activity: log("event activity")
          case .chat(let c): log("event chat \(c.id)")
          case .inbox(let id): log("event inbox \(id)")
          case .unknown(let t): log("event \(t)")
          default: log("event \(String(describing: ev).prefix(40))")
          }
        }
        log("event stream ended")
      } catch { log("event stream failed: \(error.localizedDescription)") }
      try? await Task.sleep(for: .seconds(2))
    }
  }
  for _ in 0..<100 where !flag.hello { try? await Task.sleep(for: .milliseconds(100)) }
  if !flag.hello { log("no hello on the event stream in 10 s") }
  let waitSeconds = 600
  var chatID: Int64 = 0
  do {
    let chat = try await api.createChat(title: "E2E")
    chatID = chat.id
    log("chat \(chat.id) created")
    let sent = try await api.send(chatId: chat.id, clientId: UUID().uuidString, text: "Reply with exactly: OK", fileIds: [], replyTo: nil)
    log("sent message \(sent.id), delivery \(sent.delivery ?? "-")")
    let t0 = Date()
    while !flag.reply && flag.botError == nil && Date().timeIntervalSince(t0) < Double(waitSeconds) {
      try? await Task.sleep(for: .seconds(1))
      let s = Int(Date().timeIntervalSince(t0))
      if s > 0 && s % 60 == 0 {
        // The history and the chat list, in case the reply came by another way than the stream.
        if let page = try? await api.messages(chatId: chat.id, after: 0, limit: 50) {
          log("after \(s) s: chat \(chat.id) holds " + page.messages.map { "\($0.role)/\($0.delivery ?? "-")/\($0.text.count)" }.joined(separator: ", "))
        }
      }
    }
    if flag.reply { log("reply after \(Int(Date().timeIntervalSince(t0))) s") }
  } catch { listener.cancel(); await finish(false, "chat failed: \(error)") }
  listener.cancel()
  if let e = flag.botError { await finish(false, "the assistant answered with an error: \(e)") }
  if !flag.reply {
    if let page = try? await api.messages(chatId: chatID, after: 0, limit: 50) {
      log("chat \(chatID) holds " + page.messages.map { "\($0.role)/\($0.delivery ?? "-")/\($0.text.count)" }.joined(separator: ", "))
    }
    if let chats = try? await api.chats() { log("chats: " + chats.map { "\($0.id)" }.joined(separator: ", ")) }
    await finish(false, "no reply in \(waitSeconds) s")
  }
  log("reply received")

  // TLS ends in the VM: Tailscale's certificate key for the public name is inside it.
  guard let name = store.publicName else { await finish(false, "no public name was kept") }
  do {
    let r = try await vm.root("test -s '/var/lib/tailscale/certs/\(name).key'")
    guard r.status == 0 else { await finish(false, "no TLS key for \(name) in /var/lib/tailscale/certs/") }
  } catch { await finish(false, "could not look in the VM: \(error)") }
  log("TLS key in the VM")

  await finish(true, "")
}
