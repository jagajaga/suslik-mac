import Foundation
import Observation
import Security

// MARK: - Secrets

/// Where the setup keeps its secrets. The app uses the Keychain; tests use memory.
public protocol SecretVault: Sendable {
  func read(_ account: String) -> Data?
  @discardableResult func write(_ data: Data, account: String) -> Bool
  func delete(_ account: String)
}

/// Generic passwords under one service in the login keychain (as `SessionStore` keeps the device token).
public struct KeychainVault: SecretVault {
  public let service: String
  public init(service: String) { self.service = service }

  private func base(_ account: String) -> [CFString: Any] {
    [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
  }

  public func read(_ account: String) -> Data? {
    var q = base(account)
    q[kSecReturnData] = true
    q[kSecMatchLimit] = kSecMatchLimitOne
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }

  @discardableResult public func write(_ data: Data, account: String) -> Bool {
    SecItemDelete(base(account) as CFDictionary)
    var add = base(account)
    add[kSecValueData] = data
    add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
    return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
  }

  public func delete(_ account: String) { SecItemDelete(base(account) as CFDictionary) }
}

/// What "Run Suslik on this Mac" remembers. Non-secret state is JSON at `<dir>/local-setup.json`
/// (`dir` = `~/Library/Application Support/Suslik`); the setup code and the result (owner password, TOTP URI,
/// pair code) only in the Keychain.
public struct LocalSetupStore: Sendable {
  public static let defaultService = AppIdentity.current.keychainService("me.jagajaga.suslik.mac.setup")
  static let codeAccount = "setup-code"
  static let resultAccount = "setup-result"

  public let dir: URL
  let vault: any SecretVault

  public init(dir: URL, keychainService: String = LocalSetupStore.defaultService) {
    self.init(dir: dir, vault: KeychainVault(service: keychainService))
  }

  public init(dir: URL, vault: any SecretVault) { self.dir = dir; self.vault = vault }

  private struct State: Codable {
    var publicName: String?
    var done = false
    var doneSteps: [String] = []
  }

  var file: URL { dir.appendingPathComponent("local-setup.json") }

  private func load() -> State {
    guard let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(State.self, from: d) else { return State() }
    return s
  }

  private func update(_ change: (inout State) -> Void) {
    var s = load()
    change(&s)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(s) { try? d.write(to: file, options: .atomic) }
  }

  public var publicName: String? {
    get { load().publicName }
    nonmutating set { update { $0.publicName = newValue } }
  }

  public var done: Bool {
    get { load().done }
    nonmutating set { update { $0.done = newValue } }
  }

  public var doneSteps: Set<String> {
    get { Set(load().doneSteps) }
    nonmutating set { update { $0.doneSteps = MacSteps.ids.filter(newValue.contains) } }
  }

  public func keepCode(_ c: String) { vault.write(Data(c.utf8), account: Self.codeAccount) }
  public func code() -> String? { vault.read(Self.codeAccount).map { String(decoding: $0, as: UTF8.self) } }

  @discardableResult public func keepResult(_ r: SetupResult) -> Bool {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .secondsSince1970
    guard let d = try? e.encode(r) else { return false }
    return vault.write(d, account: Self.resultAccount)
  }

  public func result() -> SetupResult? {
    guard let d = vault.read(Self.resultAccount) else { return nil }
    let dec = JSONDecoder()
    dec.dateDecodingStrategy = .secondsSince1970
    return try? dec.decode(SetupResult.self, from: d)
  }

  public func forgetResult() { vault.delete(Self.resultAccount) }

  /// Everything: the JSON file and both Keychain items.
  public func forgetAll() {
    vault.delete(Self.codeAccount)
    vault.delete(Self.resultAccount)
    try? FileManager.default.removeItem(at: file)
  }
}

// MARK: - Downloads

public struct DownloadError: Error, Equatable, Sendable { public var message: String }

/// The runtime's downloads: https only (redirects too), streamed to `file`, progress 0...1.
public struct URLSessionDownloader: Downloader {
  private let session: URLSession

  /// [protocols]: URLProtocol classes tried first (tests stub the network with them).
  public init(protocols: [AnyClass] = []) {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = 60
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    if !protocols.isEmpty { cfg.protocolClasses = protocols + (cfg.protocolClasses ?? []) }
    session = URLSession(configuration: cfg)
  }

  public func download(_ url: URL, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
    guard url.scheme?.lowercased() == "https" else { throw DownloadError(message: String(localized: "Only https downloads are allowed.")) }
    let (bytes, resp) = try await session.bytes(from: url, delegate: HTTPSOnlyRedirects())
    guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
      throw DownloadError(message: String(localized: "The download failed (\((resp as? HTTPURLResponse)?.statusCode ?? 0))."))
    }
    guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
      throw DownloadError(message: String(localized: "The download could not be saved."))
    }
    let h = try FileHandle(forWritingTo: file)
    defer { try? h.close() }
    let total = http.expectedContentLength
    var buf = Data()
    buf.reserveCapacity(1 << 16)
    var got: Int64 = 0
    for try await b in bytes {
      buf.append(b)
      if buf.count >= 1 << 16 {
        try h.write(contentsOf: buf)
        got += Int64(buf.count)
        buf.removeAll(keepingCapacity: true)
        if total > 0 { progress(min(Double(got) / Double(total), 0.99)) }
      }
    }
    if !buf.isEmpty { try h.write(contentsOf: buf) }
    progress(1)
  }
}

private final class HTTPSOnlyRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> URLRequest? {
    request.url?.scheme?.lowercased() == "https" ? request : nil
  }
}

// MARK: - The orchestrator

public enum BrowserReason: Sendable, Equatable {
  case tailscaleSignIn, funnelApproval
  case aiSignIn(provider: String, userCode: String?)
}

/// Why `LocalSetup.remove()` refused before it changed anything.
public enum LocalSetupRemoveError: LocalizedError, Equatable {
  /// The process was started with `--demo`, and the saved state says setup finished on this Mac.
  case demo

  public var errorDescription: String? {
    switch self {
    case .demo: String(localized: "Suslik was started in demo mode, so it did not remove Suslik from this Mac.")
    }
  }
}

/// Drives "Run Suslik on this Mac" from start to done: the Mac's own steps (runtime, boot, docker, certificate,
/// fetch), then the server's installer, read through its setup status endpoint until the result arrives.
@MainActor @Observable public final class LocalSetup {
  public enum Phase: Equatable, Sendable {
    case idle, checking, consent(MachineCheck), running, browser(URL, BrowserReason), failed(SetupFailure), done(SetupResult)
  }

  public private(set) var phase: Phase = .idle
  /// In `MacSteps.ids` order.
  public private(set) var steps: [SetupStep]
  /// The server's current hand-off (an AI sign-in); with `needsCode` the screen asks for the pasted code.
  public private(set) var action: SetupAction?
  /// Why the last pasted code did not go through; nil when it did.
  public private(set) var signInError: String?
  /// The runtime download, 0...1.
  public private(set) var downloadProgress: Double = 0
  /// The store says setup finished on this Mac.
  public private(set) var installed: Bool
  /// An earlier run stopped before it finished (the app quit, crashed, the Mac restarted, an update): the window
  /// offers "Continue Setup" (`resume()`) instead of starting over.
  public private(set) var canContinue: Bool
  /// The owner pressed "I saved these" (the kept copy is deleted): the done screen folds the details away for the
  /// rest of the session, however often the window is opened again.
  public private(set) var resultSaved = false
  /// The Keychain did not take the result: the done screen says to save the details now.
  public private(set) var resultNotKept = false
  /// A continued setup found the VM's answers gone (setup_boot.py deletes them after its install step): the window
  /// asks them again and `continueWithAnswers` goes on with the kept code and public name.
  public private(set) var needsAnswers = false

  static let pollEvery: Double = 3
  static let addressWait: TimeInterval = 20 * 60
  /// Polls in a row whose answer is not a setup status before `install` fails.
  static let unreadableLimit = 5
  static let answersPath = "/etc/suslik/answers.env"
  static let codePath = "/root/.suslik-setup-code"
  static let tokenPath = "/root/.suslik-fetch-token"
  /// `setup_boot.py`'s systemd unit in the VM (VMScripts.install).
  static let setupUnit = "suslik-setup"
  static let remoteIds: Set<String> = ["install", "database", "assistant", "suslik"]

  @ObservationIgnored private let runtime: Runtime
  @ObservationIgnored private let vm: LocalVM
  @ObservationIgnored private let funnel: Funnel
  @ObservationIgnored private let makeClient: (String, String) -> SetupStatusClient
  @ObservationIgnored private let store: LocalSetupStore
  /// This process was started with `--demo`: `remove()` leaves a finished server alone.
  @ObservationIgnored private let demo: Bool
  @ObservationIgnored private let openURL: (URL) -> Void
  @ObservationIgnored private let now: () -> Date
  @ObservationIgnored private let sleep: (Double) async -> Void
  @ObservationIgnored private let environment: [String: String]
  /// Only the end-to-end run (SuslikCheck --local-setup) passes one: a tagged, ephemeral key, so no browser sign-in.
  /// Never read from the environment: the app must not join a tailnet because of a variable someone set.
  @ObservationIgnored private let tailscaleAuthKey: Data?

  /// Tests watch every phase change at the moment it is made.
  @ObservationIgnored var onPhase: ((Phase) -> Void)?

  private enum Resume { case local, remoteRetry, poll, address }

  /// In memory only, for `retry`.
  @ObservationIgnored private var answers: SetupAnswers?
  @ObservationIgnored private var code: String?
  @ObservationIgnored private var local: [SetupStep]
  @ObservationIgnored private var remote: [SetupStep] = []
  @ObservationIgnored private var failedStep: String?
  @ObservationIgnored private var resume: Resume = .local
  @ObservationIgnored private var client: SetupStatusClient?
  @ObservationIgnored private var opened: Set<URL> = []
  @ObservationIgnored private var work: Task<Void, Never>?
  @ObservationIgnored private var turnOnTask: Task<Void, Never>?
  @ObservationIgnored private var turnOnError: (message: String, tail: [String])?
  /// The later of `turnOn`'s start and the last answer: `.unreachable` fails 20 minutes after it.
  @ObservationIgnored private var waitingSince: Date?
  @ObservationIgnored private var activity: NSObjectProtocol?
  /// `resume()` started this run: no answers in memory, the VM's own answers file is used.
  @ObservationIgnored private var resumed = false
  /// The user gave answers that no `setup_boot.py` has been started with yet: a setup still running in the VM from an
  /// earlier run has the old ones, so it is stopped (it resumes from its kept state) and started again with these.
  @ObservationIgnored private var freshAnswers = false
  @ObservationIgnored private var triedSelfSignIn = false
  /// The Tailscale machine name: "suslik" for the app; the end-to-end check passes its own so it never meets the owner's node.
  @ObservationIgnored private let hostname: String
  @ObservationIgnored private let log: (String) -> Void

  public init(runtime: Runtime, vm: LocalVM, funnel: Funnel, status: @escaping (String, String) -> SetupStatusClient,
              store: LocalSetupStore, demo: Bool, openURL: @escaping (URL) -> Void, now: @escaping () -> Date = Date.init,
              sleep: @escaping (Double) async -> Void = { try? await Task.sleep(for: .seconds($0)) },
              environment: [String: String] = ProcessInfo.processInfo.environment, tailscaleAuthKey: Data? = nil,
              hostname: String = "suslik", log: @escaping (String) -> Void = { _ in }) {
    self.hostname = hostname; self.log = log
    self.tailscaleAuthKey = tailscaleAuthKey
    self.runtime = runtime; self.vm = vm; self.funnel = funnel; self.makeClient = status
    self.store = store; self.demo = demo; self.openURL = openURL; self.now = now; self.sleep = sleep; self.environment = environment
    let done = store.doneSteps
    local = MacSteps.ids.map { SetupStep(id: $0, state: done.contains($0) ? .done : .pending) }
    installed = store.done
    steps = MacSteps.merge(local: local, remote: [])
    let kept = store.result()
    canContinue = !store.done && kept == nil && !done.isEmpty
    // The pairing consumes setup on the server, so the kept result is the only copy: show it again, no polling.
    if let r = kept {
      steps = MacSteps.ids.map { SetupStep(id: $0, state: .done) }
      phase = .done(r)
    }
  }

  // MARK: Public

  public func check() async {
    show(.checking)
    let rt = runtime
    let c = await Task.detached { rt.check() }.value
    show(.consent(c))
  }

  public func run(_ answers: SetupAnswers) async {
    guard work == nil else { return }
    if case .done = phase { return }
    self.answers = answers
    canContinue = false; resumed = false; needsAnswers = false; freshAnswers = true
    // A fresh run redoes every Mac step (each is quick when already done; the VM may have stopped since).
    store.doneSteps = []
    local = MacSteps.ids.map { SetupStep(id: $0) }
    remote = []; opened = []; action = nil; signInError = nil; client = nil
    if code == nil { code = store.code() }
    if code == nil {
      let c = SetupCode.generate()
      store.keepCode(c)
      code = c
    }
    await go(.local)
  }

  /// Continues a run that stopped before it finished, with the kept code and public name. Once the Mac's own steps
  /// are done the server keeps the answers itself (the VM's answers file, then `setup_boot.py`'s state), so nothing
  /// is asked again: the VM is started, a setup still running in it is only watched, and polling goes on. Before
  /// that, nothing was handed over yet: the window asks the answers again (`check()`).
  public func resume() async {
    guard work == nil, canContinue else { return }
    guard store.doneSteps.contains("fetch"), let c = store.code(), store.publicName != nil else {
      canContinue = false
      await check()
      return
    }
    canContinue = false; resumed = true
    code = c; answers = nil
    // The VM may have stopped since (a restart): boot again; the other steps stay done.
    var d = store.doneSteps
    d.remove("boot")
    store.doneSteps = d
    local = MacSteps.ids.map { SetupStep(id: $0, state: d.contains($0) ? .done : .pending) }
    remote = []; opened = []; action = nil; signInError = nil; client = nil
    await go(.local)
  }

  /// The answers asked again for a continued setup: the Mac's steps stay done (no fetch), a fresh answers file is
  /// written and `setup_boot.py` starts again, resuming from its kept state.
  public func continueWithAnswers(_ answers: SetupAnswers) async {
    guard work == nil, needsAnswers else { return }
    needsAnswers = false; resumed = false; freshAnswers = true
    self.answers = answers
    await go(.local)
  }

  /// From the first step not done; a step the server failed is retried on the server.
  public func retry() async {
    guard work == nil, case .failed = phase else { return }
    if resume == .local && answers == nil && !resumed { return }
    await go(resume)
  }

  /// Sends the code the provider showed (Claude) back to the server.
  public func sendSignInCode(_ pasted: String) async {
    guard let client else { return }
    signInError = nil
    switch await client.sendSignInCode(pasted) {
    case .status(let s):
      // The poll loop makes the final moves (failed, done); this only shows the new state.
      remote = s.steps
      refresh()
      if s.failed == nil && !s.done { updateAction(s.action) }
    case .rejected(let c):
      signInError = c == 400 || c == 413
        ? String(localized: "The code was not accepted. Copy it again from the sign-in page and send it.")
        : String(localized: "The server refused the code (\(c)).")
    case .unreachable:
      signInError = String(localized: "The code could not be sent: the server did not answer. Try again.")
    case .forbidden, .gone, .unreadable:
      signInError = String(localized: "The code could not be sent.")
    }
  }

  /// Opens the current hand-off's page again.
  public func openAgain() {
    if case .browser(let u, _) = phase { openURL(u) }
  }

  /// The owner saved the sign-in details: the kept result is deleted from the Keychain, and the done screen stops
  /// showing them for the rest of the session.
  public func confirmSaved() {
    store.forgetResult()
    resultSaved = true
  }

  /// The done screen signs this Mac in with the setup's own code once per session; true the first time it asks.
  public func claimSelfSignIn() -> Bool {
    if triedSelfSignIn { return false }
    triedSelfSignIn = true
    return true
  }

  /// Signs the VM out of Tailscale, deletes it and forgets the runtime, the state and the Keychain items.
  /// Returns the public name the removed server had (nil when it never got one), so the app can sign out of it.
  /// With `demo`, a server the saved state calls finished is refused before anything changes (state that cannot be
  /// read counts as not finished).
  @discardableResult public func remove() async throws -> String? {
    guard !(demo && store.done) else { throw LocalSetupRemoveError.demo }
    work?.cancel()
    turnOnTask?.cancel()
    await work?.value
    await turnOnTask?.value
    work = nil; turnOnTask = nil
    let name = store.publicName
    // A VM that is not running cannot sign out; deleting it is what matters.
    do { try await funnel.signOut() } catch { log("tailscale logout failed (the VM is deleted anyway): \(error)") }
    // Without the app's colima there is no VM to delete; with it, a `colima list` that fails is an error, never
    // "missing" (the runtime under a running VM must not be deleted).
    let fm = FileManager.default
    if fm.isExecutableFile(atPath: runtime.bin.appendingPathComponent("colima").path),
       try await vm.checkedState() != .missing {
      try await vm.delete()
    }
    try? fm.removeItem(at: runtime.root)
    try? fm.removeItem(at: runtime.vmHome)
    // The downloaded Linux image. Only a cache: another Colima on this Mac would download it again for a new VM.
    if let cache = runtime.colimaCache { try? fm.removeItem(at: cache) }
    try? fm.removeItem(at: vm.shareDir)
    store.forgetAll()
    answers = nil; code = nil; client = nil; remote = []; opened = []; action = nil; signInError = nil
    failedStep = nil; resume = .local; downloadProgress = 0
    canContinue = false; resumed = false; freshAnswers = false; needsAnswers = false; resultSaved = false; resultNotKept = false; triedSelfSignIn = false
    local = MacSteps.ids.map { SetupStep(id: $0) }
    refresh()
    installed = false
    endActivity()
    show(.idle)
    return name
  }

  // MARK: The flow

  private func go(_ r: Resume) async {
    let t = Task { await self.perform(r) }
    work = t
    await t.value
    work = nil
  }

  private func perform(_ r: Resume) async {
    beginActivity()
    failedStep = nil
    refresh()
    show(.running)
    switch r {
    case .local:
      guard await localSteps(), await startInstall() else { return }
    case .remoteRetry:
      if let client, case .rejected(let c) = await client.retry() {
        fail("install", String(localized: "The new server did not start the step again (\(c))."), [], .remoteRetry)
        return
      }
      waitingSince = now()
    case .poll:
      waitingSince = now()
    case .address:
      // Sign-in is done; the address is tried again.
      mark("certificate", .done)
      startTurnOn()
    }
    await poll()
  }

  /// The server release this app sets up (pre-release period); `SUSLIK_FETCH_TAG` overrides it.
  public static let releaseTag = "v0.9.0-setup.19"

  private var token: String? { value("SUSLIK_FETCH_TOKEN") }
  private func value(_ key: String) -> String? {
    guard let v = environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
    return v
  }

  private func localSteps() async -> Bool {
    let runtime = self.runtime, vm = self.vm, funnel = self.funnel
    guard await step("runtime", {
      try await runtime.install { p in Task { @MainActor [weak self] in self?.downloadProgress = p } }
    }) else { return false }
    guard await step("boot", { try await vm.start() }) else { return false }
    guard await step("docker", {
      try await self.script(VMScripts.prepare, failure: String(localized: "The Linux system could not be prepared."))
    }) else { return false }
    let authKey = tailscaleAuthKey, hostname = self.hostname
    guard await step("certificate", {
      try await funnel.install()
      let name = try await self.withFunnelStates { report in try await funnel.signIn(authKey: authKey, hostname: hostname, onState: report) }
      self.store.publicName = name
      if case .browser(_, .tailscaleSignIn) = self.phase { self.show(.running) }
    }) else { return false }
    let token = self.token, tag = value("SUSLIK_FETCH_TAG") ?? Self.releaseTag
    return await step("fetch", {
      // Never under a running setup_boot.py (an earlier run of the app): the fetch replaces /opt/suslik.
      if try await self.setupRunning() { return }
      // The token reaches the script as a 0600 file (the script deletes it), never inside the script.
      if let token { try await vm.write(Data(token.utf8), to: Self.tokenPath, mode: "600") }
      try await self.script(VMScripts.fetch(tokenFile: token == nil ? nil : Self.tokenPath, tag: tag),
                            failure: String(localized: "Suslik could not be downloaded."))
    })
  }

  /// Whether `setup_boot.py` runs in the VM and is to be only watched. One started with older answers than the user
  /// just gave is stopped first, so the new answers are not ignored.
  private func setupRunning() async throws -> Bool {
    guard try await vm.unitActive(Self.setupUnit) else { return false }
    guard freshAnswers else { return true }
    log("stopping the earlier setup in the VM: new answers were given")
    try await vm.stopUnit(Self.setupUnit)
    return false
  }

  static var lostAnswers: String { String(localized: "Setup lost its answers. Remove Suslik from this Mac and set it up again.") }

  /// The Mac's part of `install`: the contract's two files, Funnel, then `setup_boot.py`. A setup already running in
  /// the VM (started by an earlier run of the app) has its files: it is only watched.
  private func startInstall() async -> Bool {
    guard let code, let name = store.publicName, answers != nil || resumed else {
      fail("install", Self.lostAnswers, [], .local)
      return false
    }
    mark("install", .running, started: now())
    let vm = self.vm, token = self.token, answers = self.answers
    var missingAnswers = false
    let ok = await attempt("install") {
      let running = try await self.setupRunning()
      if !running {
        if let answers {
          let file: String
          do { file = try answers.answersFile(publicName: name, fetchToken: token) } catch {
            throw CommandError(message: String(localized: "The answers are not complete. Go back, check them and try again."))
          }
          try await vm.write(Data(file.utf8), to: Self.answersPath, mode: "600")
        } else if try await vm.root("[ -s \(Self.answersPath) ]").status != 0 {
          // setup_boot.py deletes the answers once its install step ran, and on a restart runs that step again:
          // the answers are asked again (the code, the public name and the server's state are kept).
          missingAnswers = true
          return
        }
        try await vm.write(Data(code.utf8), to: Self.codePath, mode: "600")
      }
      self.client = self.makeClient(name, code)
      // Funnel first, so /setup/status is reachable the moment setup_boot.py serves it on 127.0.0.1:SetupAnswers.localHTTPPort.
      self.startTurnOn()
      if !running {
        try await self.script(VMScripts.install, failure: String(localized: "The installer did not start."))
        self.freshAnswers = false
      }
    }
    if ok && missingAnswers {
      mark("install", .pending)
      needsAnswers = true
      endActivity()
      show(.idle)
      return false
    }
    return ok
  }

  private func startTurnOn() {
    turnOnTask?.cancel()
    turnOnError = nil
    waitingSince = now()
    let funnel = self.funnel
    turnOnTask = Task {
      do {
        try await self.withFunnelStates { report in try await funnel.turnOn(onState: report) }
      } catch is CancellationError {
      } catch {
        if !Task.isCancelled { self.turnOnError = (Self.describe(error), Self.tail(of: error)) }
      }
    }
  }

  private func poll() async {
    var unreadable = 0
    while !Task.isCancelled {
      if let e = turnOnError {
        fail("certificate", e.message, e.tail, .address)
        return
      }
      guard let client else { return }
      let reply = await client.fetch()
      if Task.isCancelled { return }
      switch reply {
      case .status(let s):
        unreadable = 0
        waitingSince = now()
        if handle(s) { return }
      case .unreachable:
        let since = waitingSince ?? now()
        if now().timeIntervalSince(since) >= Self.addressWait {
          let name = store.publicName ?? ""
          fail("certificate", String(localized: "The secure address \(name) did not answer within 20 minutes. Check that Funnel is on at login.tailscale.com/admin, then Try Again."), [], .address)
          return
        }
      case .forbidden:
        fail("install", String(localized: "This Mac's setup code was not accepted by the new server."), [], .poll)
        return
      case .gone:
        if let r = store.result() { finish(r) } else {
          fail("install", String(localized: "The setup result was already read and cannot be shown again. Remove Suslik from this Mac and set it up again."), [], .poll)
        }
        return
      case .unreadable(let m):
        unreadable += 1
        if unreadable >= Self.unreadableLimit {
          fail("install", String(localized: "The new server answered, but not with its setup status. \(m)"), [], .poll)
          return
        }
      case .rejected(let c):
        unreadable += 1
        if unreadable >= Self.unreadableLimit {
          fail("install", String(localized: "The new server answered \(c) instead of its setup status."), [], .poll)
          return
        }
      }
      await sleep(Self.pollEvery)
    }
  }

  /// True when the status ended the run (failed or done).
  private func handle(_ s: SetupStatus) -> Bool {
    remote = s.steps
    refresh()
    if let f = s.failed {
      let step = f.step.isEmpty ? "install" : f.step
      fail(SetupFailure(step: step, message: f.message, logTail: f.logTail), .remoteRetry)
      return true
    }
    if s.done, let r = s.result {
      finish(r)
      return true
    }
    updateAction(s.action)
    return false
  }

  private func updateAction(_ a: SetupAction?) {
    action = a
    guard let a, a.kind == "sign-in", let url = a.url, url.scheme?.lowercased() == "https" else {
      if case .browser(_, .aiSignIn) = phase { show(.running) }
      return
    }
    openOnce(url)
    let p = Phase.browser(url, .aiSignIn(provider: a.provider ?? "", userCode: a.userCode))
    if phase != p { show(p) }
  }

  private func finish(_ r: SetupResult) {
    // Kept before it is shown: after the Mac pairs, the server forgets it and this is the only copy.
    resultNotKept = !store.keepResult(r)
    store.done = true
    installed = true
    action = nil
    turnOnTask = nil
    let merged = MacSteps.merge(local: local, remote: remote)
    steps = merged.map { var s = $0; s.state = .done; return s }
    endActivity()
    show(.done(r))
  }

  // MARK: Funnel hand-offs

  private func withFunnelStates<T: Sendable>(
    _ body: (@escaping @Sendable (FunnelState) -> Void) async throws -> T
  ) async throws -> T {
    let (stream, cont) = AsyncStream.makeStream(of: FunnelState.self)
    let consumer = Task { for await s in stream { self.funnelState(s) } }
    do {
      let v = try await body { cont.yield($0) }
      cont.finish()
      await consumer.value
      return v
    } catch {
      cont.finish()
      await consumer.value
      throw error
    }
  }

  private func funnelState(_ s: FunnelState) {
    switch s {
    case .needsSignIn(let u):
      openOnce(u)
      show(.browser(u, .tailscaleSignIn))
    case .needsApproval(let u):
      openOnce(u)
      switch phase {
      case .running, .browser(_, .funnelApproval): show(.browser(u, .funnelApproval))
      default: break
      }
    case .on:
      if case .browser(_, .funnelApproval) = phase { show(.running) }
    }
  }

  private func openOnce(_ u: URL) {
    if opened.insert(u).inserted { openURL(u) }
  }

  // MARK: Steps and failures

  private struct StepFailed: Error { var message: String; var tail: [String] }

  private func script(_ s: String, failure: String) async throws {
    let r = try await vm.root(s)
    guard r.status == 0 else { throw StepFailed(message: failure, tail: r.tail) }
  }

  private func step(_ id: String, _ body: () async throws -> Void) async -> Bool {
    if store.doneSteps.contains(id) { return true }
    mark(id, .running, started: now())
    guard await attempt(id, body) else { return false }
    mark(id, .done, finished: now())
    store.doneSteps.insert(id)
    return true
  }

  /// Runs [body]; a failure fails step [id] (cancellation fails nothing).
  private func attempt(_ id: String, _ body: () async throws -> Void) async -> Bool {
    do {
      try await body()
      return !Task.isCancelled
    } catch let e as StepFailed {
      fail(id, e.message, e.tail, .local)
    } catch {
      if Task.isCancelled || error is CancellationError { return false }
      fail(id, Self.describe(error), Self.tail(of: error), .local)
    }
    return false
  }

  /// A failed command's last lines (`CommandError.tail`); nothing for other errors.
  static func tail(of e: Error) -> [String] { (e as? CommandError)?.tail ?? [] }

  static func describe(_ e: Error) -> String {
    switch e {
    case let c as CommandError: return c.message
    case let d as DownloadError: return d.message
    case RuntimeError.hashMismatch(let n): return String(localized: "The download of \(n) did not match its pinned checksum.")
    case RuntimeError.extractFailed(let n): return String(localized: "The download of \(n) could not be unpacked.")
    case RuntimeError.missing(let n): return String(localized: "The download did not contain \(n).")
    case let u as URLError: return String(localized: "The download failed: \(PlainReason.network(u))")
    default: return String(localized: "Something went wrong (\(String(describing: type(of: e)))).")
    }
  }

  private func fail(_ id: String, _ message: String, _ tail: [String], _ r: Resume) {
    fail(SetupFailure(step: id, message: message, logTail: tail.suffix(40).joined(separator: "\n")), r)
  }

  private func fail(_ f: SetupFailure, _ r: Resume) {
    resume = r
    failedStep = f.step
    action = nil
    if r == .local { turnOnTask?.cancel(); turnOnTask = nil }
    if !Self.remoteIds.contains(f.step), let i = local.firstIndex(where: { $0.id == f.step }) { local[i].state = .failed }
    refresh()
    endActivity()
    show(.failed(f))
  }

  private func mark(_ id: String, _ state: SetupStep.State, started: Date? = nil, finished: Date? = nil) {
    guard let i = local.firstIndex(where: { $0.id == id }) else { return }
    local[i].state = state
    if let started { local[i].started = started; local[i].finished = nil }
    if let finished { local[i].finished = finished }
    refresh()
  }

  private func refresh() {
    var s = MacSteps.merge(local: local, remote: remote)
    if let id = failedStep, let i = s.firstIndex(where: { $0.id == id }) { s[i].state = .failed }
    steps = s
  }

  private func show(_ p: Phase) {
    phase = p
    onPhase?(p)
  }

  private func beginActivity() {
    if activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "Setting up Suslik on this Mac")
    }
  }

  private func endActivity() {
    if let a = activity { ProcessInfo.processInfo.endActivity(a) }
    activity = nil
  }
}
