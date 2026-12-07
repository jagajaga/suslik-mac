import Foundation

// feature: settings.backups
/// A copy's setup on its add-on's sheet (BackupCopies.swift): sign in (the catch listening first), the check read again
/// until it is done, Turn on and Pause (signed with this device's key, as his connectors' changes), Resume, Copy now,
/// and the sign-in's cancel. The demo signs in by itself: it opens nothing and listens for nothing.
@MainActor @Observable
public final class CopySetup {
  public enum Work: Sendable { case signIn, send, cancel, turnOn, pause, resume, copyNow }

  public let id: String
  /// The copy as last read (the list's, then each answer's).
  public private(set) var copy: BackupCopy?
  public private(set) var working: Work?
  /// Why the last step did not go through, in plain words.
  public private(set) var problem: String?
  /// What Copy now said.
  public private(set) var note: String?
  /// This device listens for the sign-in's answer.
  public private(set) var catching = false
  /// The check (or a sign-in) is read again every few seconds.
  public private(set) var watching = false
  @ObservationIgnored public let changes: ConnectorChanges
  @ObservationIgnored let backend: SectionsBackend
  @ObservationIgnored let connections: ConnectionsModel?
  @ObservationIgnored let demo: Bool
  @ObservationIgnored let port: UInt16
  @ObservationIgnored let every: Double
  @ObservationIgnored let limit: Double
  @ObservationIgnored private var catcher: CopyCatcher?
  @ObservationIgnored private var waiting: Task<Void, Never>?
  @ObservationIgnored private var watcher: Task<Void, Never>?
  @ObservationIgnored let now: () -> Date

  /// [every], [limit]: the check is read every 3 s for at most 2 minutes; [port]: the catch's (tests use their own).
  public init(id: String, copy: BackupCopy?, backend: SectionsBackend, connections: ConnectionsModel?, changes: ConnectorChanges, demo: Bool,
              port: UInt16 = CopyCatch.port, every: Double = 3, limit: Double = 120, now: @escaping () -> Date = Date.init) {
    self.id = id; self.copy = copy; self.backend = backend; self.connections = connections; self.changes = changes; self.demo = demo
    self.port = port; self.every = every; self.limit = limit; self.now = now
  }

  /// What the sheet draws; [canPaste]: this device may offer the paste field (not the iPhone).
  public func part(canPaste: Bool) -> CopyPart? { copy.map { CopyPart($0, canPaste: canPaste, now: now()) } }

  /// The list read again (the page's polling, a change signed elsewhere): its copy, unless a step here is under way.
  public func update(_ c: BackupCopy?) {
    guard let c, working == nil else { return }
    copy = c
  }

  public func load() async {
    do { take(try await backend.backupCopy(id)) } catch { problem = ConnectProblem(error).message }
  }

  private func take(_ c: BackupCopy) {
    copy = c
    if [.checking, .signingIn].contains(c.state), !catching { watch() }
  }

  private func run(_ w: Work, _ body: () async throws -> Void) async {
    guard working == nil else { return }
    working = w
    problem = nil
    defer { working = nil }
    do { try await body() } catch { problem = ConnectProblem(error).message }
  }

  // MARK: sign in

  /// Sign in: the catch listens on both loopback addresses first (when it can't, nothing is opened: another program
  /// holds the port), then the server starts the sign-in and its page goes to [open]; the one request of this sign-in
  /// that arrives is sent to the server, and [caught] closes what [open] opened (the iPhone's sign-in window).
  public func signIn(open: @escaping @MainActor (URL) -> Void, caught: @escaping @MainActor () -> Void = {}) async {
    stopCatching()
    if demo { await demoSignIn(); return }
    let expected = ExpectedState()
    let catcher = CopyCatcher(port: port) { expected.value }
    do { try await catcher.start() } catch {
      problem = CopyPart.portBusy
      return
    }
    self.catcher = catcher
    catching = true
    var page: URL?
    await run(.signIn) {
      let c = try await backend.startCopySignIn(id)
      copy = c
      page = c.login?.url
    }
    guard let page, let state = CopyCatch.state(of: page) else {
      if problem == nil { problem = String(localized: "The server did not give a page to sign in on. Try again.") }
      stopCatching()
      return
    }
    expected.value = state
    open(page)
    waiting = Task { [weak self] in
      let r = await catcher.redirect()
      guard let self, !Task.isCancelled else { return }
      self.waiting = nil
      self.stopCatching()
      caught()
      if let r { await self.send(r) }
    }
  }

  /// The address he pasted (or the one caught): the server finishes the sign-in with it, then checks the place.
  public func send(_ redirect: String) async {
    stopCatching()
    await run(.send) { take(try await backend.sendCopySignIn(id, redirect: redirect)) }
    watch()
  }

  /// Cancel: the catch stops and the server's sign-in with it.
  public func cancelSignIn() async {
    stopCatching()
    await run(.cancel) { copy = try await backend.cancelCopySignIn(id) }
    await connections?.load()
  }

  /// The browser window was closed before anything came back (the iPhone's): the sign-in stops.
  public func browserClosed() async {
    guard catching else { return }
    await cancelSignIn()
  }

  /// The demo: its server's page is never opened; the address it would send is sent at once.
  private func demoSignIn() async {
    var page: URL?
    await run(.signIn) {
      let c = try await backend.startCopySignIn(id)
      copy = c
      page = c.login?.url
    }
    guard let page, let state = CopyCatch.state(of: page) else { return }
    await send("http://localhost:\(CopyCatch.port)/?state=\(state)&code=demo")
  }

  private func stopCatching() {
    waiting?.cancel()
    waiting = nil
    catcher?.stop()
    catcher = nil
    catching = false
  }

  /// Reads the copy again every [every] seconds while it checks or signs in, for at most [limit] seconds.
  func watch() {
    watcher?.cancel()
    watching = true
    watcher = Task { [weak self] in
      guard let self else { return }
      let until = Date().addingTimeInterval(limit)
      defer { if !Task.isCancelled { watching = false } }
      while !Task.isCancelled, Date() < until {
        try? await Task.sleep(for: .seconds(every))
        guard !Task.isCancelled else { return }
        if let c = try? await backend.backupCopy(id) { copy = c }
        guard [.checking, .signingIn].contains(copy?.state) else { break }
        // A sign-in waits for this device only while it listens; one started elsewhere is not read forever.
        if copy?.state == .signingIn, !catching { break }
      }
      await connections?.load()
    }
  }

  // MARK: on, pause, resume, Copy now

  /// Turn on: signed `backup.copy.on` with the head he saw; true when the server took it.
  @discardableResult
  public func turnOn() async -> Bool {
    guard let c = copy, let change = ConnectorChanges.copyOn(c) else { return false }
    return await signed(.turnOn, change)
  }

  /// Pause: signed `backup.copy.pause` (never the add-on's unsigned off).
  @discardableResult
  public func pause() async -> Bool {
    await signed(.pause, ConnectorChanges.copyPause(id, title: copy?.title ?? id))
  }

  private func signed(_ w: Work, _ change: SecretChange) async -> Bool {
    guard working == nil else { return false }
    working = w
    problem = nil
    let ok = await changes.send(change)
    working = nil
    if ok || changes.problem != nil { await load(); await connections?.load() }
    return ok
  }

  /// This device set up with his authenticator's code, then the signed change that waited for it.
  public func setUpDevice(code: String, name: String) async -> Bool {
    let ok = await changes.setUpMac(code: code, name: name)
    if ok { await load(); await connections?.load() }
    return ok
  }

  /// Resume (unsigned, from paused).
  public func resume() async {
    await run(.resume) { copy = try await backend.resumeCopy(id) }
    await connections?.load()
  }

  /// Copy now: started, or why not (running; one an hour: "Try again after 15:10.").
  public func copyNow() async {
    guard working == nil else { return }
    working = .copyNow
    problem = nil
    note = nil
    defer { working = nil }
    do {
      try await backend.copyNow(id)
      note = CopyNowAnswer.started
    } catch {
      problem = CopyNowAnswer.refusal(error, after: copy?.copyNowAfter, now: now())
    }
    if let c = try? await backend.backupCopy(id) { copy = c }
  }

  /// The sheet went away: no listener and no reading stays behind (the server's sign-in goes on until it times out).
  public func close() {
    stopCatching()
    watcher?.cancel()
    watcher = nil
    watching = false
    changes.close()
  }

  /// The consent page's `state`, read by the catch's queue when a request arrives.
  private final class ExpectedState: @unchecked Sendable {
    private let lock = NSLock()
    private var v: String?
    var value: String? {
      get { lock.withLock { v } }
      set { lock.withLock { v = newValue } }
    }
  }
}
