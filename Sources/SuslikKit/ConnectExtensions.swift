// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

/// What one extension's row and sheet show (spec §7; docs/API.md "Extensions", jagajaga/suslik), decided from the
/// `Extension` model alone, per kind and never per service: the sheet's sections in their one order, each only when the
/// model has it; one sign-in block per way, with the state of each (a 501 not_enabled from the server is that block's
/// "not available yet", the sheet stays); the row's line; the backup block's words, read-only in step 1, which never say
/// more than is true (a place is listed only once that destination is set up). ConnectionsExtension.swift draws these;
/// the Android app's ExtensionSheet decides the same.
public enum ExtensionLayout {
  /// The sheet's sections, in §7's order (the order of the cases is the order on screen).
  public enum Section: Int, CaseIterable, Hashable, Sendable { case header, signin, accounts, stores, runs, memory, backup, settings, end }

  /// A sign-in block's state: its kind's block (ready), its sign-in under way (waiting), answered 501 not_enabled by the
  /// server (notBuilt: "not available yet"), or a kind this app does not know (unknownKind).
  public enum BlockState: Hashable, Sendable { case ready, waiting, notBuilt, unknownKind }

  /// One way's block.
  public struct Block: Hashable, Sendable, Identifiable {
    public var way: SignIn.Way
    public var state: BlockState
    public var id: String { ExtensionLayout.key(way) }
  }

  /// What a way's 501 is remembered by: its kind as sent, and the owner's own client apart (built separately).
  public static func key(_ w: SignIn.Way) -> String { w.wire + (w.ownerClient ? "+owner" : "") }

  /// The kinds that sign in (none switches, keys are set in Secrets).
  static func signsIn(_ k: SignIn.Kind) -> Bool { k != .needsNothing && k != .keys && k != .unknown }

  /// The way whose sign-in runs now (signin.login's kind, else its first way that signs in); nil when none runs.
  public static func runningWay(_ e: Extension) -> SignIn.Way? {
    guard let l = e.login else { return nil }
    return e.ways.first { $0.kind == l.kind && signsIn($0.kind) } ?? e.ways.first { signsIn($0.kind) }
  }

  /// The sign-in blocks, in the server's order: none draws nothing; keys a block only while a key is missing (its
  /// "Set the …" buttons); a running sign-in only its own block; any other way a block while a sign-in is offered
  /// (`offersSignIn`), or "not available yet" once [notBuilt] (the keys of the ways answered 501) has it.
  public static func blocks(_ e: Extension, notBuilt: Set<String>) -> [Block] {
    let running = runningWay(e)
    let offered = offersSignIn(e)
    var out: [Block] = []
    for w in e.ways {
      switch w.kind {
      case .needsNothing: break
      case .keys: if !e.needs.isEmpty { out.append(Block(way: w, state: .ready)) }
      case .unknown: if running == nil && offered { out.append(Block(way: w, state: .unknownKind)) }
      case .token, .form, .oauth2, .deviceLink, .embeddedWeb:
        if let running {
          if w == running { out.append(Block(way: w, state: .waiting)) }
        } else if notBuilt.contains(key(w)) {
          out.append(Block(way: w, state: .notBuilt))
        } else if offered {
          out.append(Block(way: w, state: .ready))
        }
      }
    }
    return out
  }

  /// A sign-in is offered: the server's action, or it must be signed in again or failed. The server leaves the action
  /// out once a service with one account has it, and still takes a new sign-in for that account.
  public static func offersSignIn(_ e: Extension) -> Bool {
    e.offers(Extension.Action.signin) || e.state == .needsSignin || e.state == .failed
  }

  /// A sign-in adds another account: it has one and the server offers more. Without the action it signs the same one
  /// in again.
  public static func addsAccount(_ e: Extension) -> Bool { !e.accounts.isEmpty && e.offers(Extension.Action.signin) }

  /// The last run of its old connector (`more.connectors`), when the extension lists no runs of its own; nil when none.
  public static func lastRun(_ more: MoreConnections?, _ e: Extension) -> MoreConnector.Run? {
    guard runs(e).isEmpty else { return nil }
    return more?[e.id]?.lastRun
  }

  /// The runs the sheet lists (a sign-in run is the sign-in block's).
  public static func runs(_ e: Extension) -> [Extension.Run] { e.runs.filter { $0.role != .signin } }

  /// Turn on, Turn off, Disconnect: what the server offers, or an account to remove.
  public static func hasEnd(_ e: Extension) -> Bool {
    e.offers(Extension.Action.on) || e.offers(Extension.Action.off) || !e.accounts.isEmpty
  }

  /// The sheet's sections, in their order, each only when the model has it; memory only once its state is [known] (the
  /// bundled catalogue always has it off).
  public static func sections(_ e: Extension, notBuilt: Set<String>, known: Bool = true) -> [Section] {
    Section.allCases.filter { s in
      switch s {
      case .header: true
      case .signin: !blocks(e, notBuilt: notBuilt).isEmpty
      case .accounts: !e.accounts.isEmpty
      case .stores: !e.stores.isEmpty
      case .runs: !runs(e).isEmpty
      case .memory: known && e.memory != nil
      case .backup: e.backup != nil
      case .settings: !e.settings.isEmpty
      case .end: hasEnd(e)
      }
    }
  }

  // MARK: The row

  /// A read-only row (a service shown before it moves, docs/API.md "Extensions"): no way to sign in and no action, and
  /// never one of his own (his own may have neither while off). It shows its state's word with the server's whole text,
  /// by its state alone: `on` says nothing of it, and a sign-in it needs is not a failure.
  public static func readOnly(_ e: Extension) -> Bool { !e.custom && e.ways.isEmpty && e.actions.isEmpty }

  /// A read-only row's state in a word: while it changes, never which way (the server's text says).
  public static func readOnlyWord(_ e: Extension) -> String {
    switch e.state.drawn {
    case .off: String(localized: "Off")
    case .connected: String(localized: "Connected")
    case .needsSignin: String(localized: "Needs sign-in")
    case .connecting: String(localized: "Changing")
    case .needsKeys: String(localized: "Needs a key")
    case .running: String(localized: "Running")
    case .late: String(localized: "Late")
    case .failed: String(localized: "Failed")
    case .unavailable, .unknown: String(localized: "Unavailable")
    }
  }

  /// What a read-only row says while no answer from the server in this visit of the page confirms its state.
  public static func unconfirmed(offline: Bool) -> String {
    offline ? String(localized: "Not confirmed yet. Your server can't be reached.") : String(localized: "Not confirmed yet")
  }

  /// Signed in (its state says connected or running) but turned off: it does nothing until he turns it on.
  public static func turnedOff(_ e: Extension) -> Bool { !e.on && (e.state == .connected || e.state == .running) }

  /// What its missing keys say, by their labels (never the variable); needs[] only says which are not set. A key it is
  /// known to need (`keyNeeded`): "Needs: Fireflies API key" when only one can be meant, else "Needs a key" with a keys
  /// way. Not known to need one: "" with a keys way (its rows list them). Without a keys way nothing else names the
  /// keys: "Not set: …", unless one is known to be needed.
  public static func needsLine(_ e: Extension) -> String {
    guard !e.needs.isEmpty else { return "" }
    let w = e.way(.keys)
    let needed = keyNeeded(e), one = e.needs.count == 1
    if w != nil && !needed { return "" }
    if let w, !(one && w.keys.count == 1 && w.keys.contains(e.needs[0].key)) { return String(localized: "Needs a key") }
    let labels = e.needs.map { $0.label.isEmpty || $0.label == $0.key ? String(localized: "a key") : $0.label }.joined(separator: ", ")
    return needed && one ? String(localized: "Needs: \(labels)") : String(localized: "Not set: \(labels)")
  }

  /// A key is known to be needed: its state says so, or it is off, keys are its only way in, it cannot be turned on now,
  /// and exactly the keys that way declares are missing (none is set).
  static func keyNeeded(_ e: Extension) -> Bool {
    if e.state == .needsKeys { return true }
    guard e.state == .off, let w = e.way(.keys), !w.keys.isEmpty, e.ways.count == 1, !e.offers(Extension.Action.on) else { return false }
    return Set(e.needs.map(\.key)) == Set(w.keys)
  }

  /// The row's one line: a running sign-in's words, "Off" once turned off, the server's sentence, else its state in
  /// words; "" while the state is not [known] (the bundled catalogue: nothing is said the server has not said). A
  /// read-only row says its state's word, then the server's whole text under it.
  public static func line(_ e: Extension, known: Bool) -> String {
    guard known else { return "" }
    if readOnly(e) { return e.detail.isEmpty ? readOnlyWord(e) : readOnlyWord(e) + "\n" + e.detail }
    if let l = e.login { return l.detail.isEmpty ? String(localized: "Signing in…") : l.detail }
    if turnedOff(e) { return String(localized: "Off") }
    if !e.detail.isEmpty { return e.detail }
    switch e.state.drawn {
    case .off:
      let keys = needsLine(e)
      if !keys.isEmpty { return keys }
      return e.kind == .needsNothing ? String(localized: "Off") : String(localized: "Not connected")
    case .needsKeys: return e.needs.isEmpty ? String(localized: "Needs a key") : needsLine(e)
    case .needsSignin: return String(localized: "Sign in again")
    case .connecting: return String(localized: "Connecting…")
    case .connected: return String(localized: "Connected")
    case .running: return String(localized: "Running now")
    case .late: return String(localized: "Late: its last run is overdue")
    case .failed: return String(localized: "Failed")
    case .unavailable, .unknown: return String(localized: "Not available on this server")
    }
  }

  // MARK: The sections' words

  /// A sign-in block's title, by its kind; "Or …" after the first (keys are no alternative: they come first). When it
  /// is [signedIn] already (`addsAccount`), a token or form way adds another account.
  public static func blockTitle(_ w: SignIn.Way, first: Bool, signedIn: Bool = false) -> String {
    if signedIn && (w.kind == .token || w.kind == .form) {
      return first ? String(localized: "Add another account") : String(localized: "Or add another account")
    }
    let t: String = switch w.kind {
    case .oauth2: w.ownerClient ? String(localized: "Set up your own sign-in") : String(localized: "Sign in in the browser")
    case .token: String(localized: "Paste a token")
    case .form: String(localized: "Your details")
    // The way alone does not say whether a key is still needed, or how many are.
    case .keys: String(localized: "Set a key")
    case .deviceLink: String(localized: "Link it as a device")
    case .embeddedWeb: String(localized: "Sign in on the service's page")
    case .needsNothing, .unknown: String(localized: "Another way to sign in")
    }
    if first || w.kind == .keys { return t }
    return String(localized: "Or \(t.prefix(1).lowercased() + t.dropFirst())")
  }

  /// A run's name by its role ("Copy", "Sync"); "Run" without a role (never its id); its id for a role this app does
  /// not know.
  public static func runTitle(_ r: Extension.Run) -> String {
    switch r.role {
    case nil: String(localized: "Run")
    case .copy: String(localized: "Copy")
    case .sync: String(localized: "Sync")
    case .import: String(localized: "Import")
    case .memory: String(localized: "Into memory")
    case .check: String(localized: "Check")
    case .signin, .unknown: r.id
    }
  }

  /// The button that starts a run now ("Copy Now").
  public static func nowLabel(_ r: Extension.Run) -> String {
    switch r.role {
    case .copy: String(localized: "Copy Now")
    case .sync: String(localized: "Sync Now")
    case .import: String(localized: "Import Now")
    case .memory: String(localized: "Add to Memory Now")
    case .check: String(localized: "Check Now")
    case .signin, .unknown, nil: String(localized: "Run Now")
    }
  }

  /// The backup block, read-only in step 1: on or not, its schedule, its last backup (its own, else the server's), and
  /// the places it goes, each only once that destination is set up. While every destination is off (step 1) none is
  /// listed, even when the server's whole backup leaves the server (`offServer`): the block never lists a place that
  /// is off next to "backed up".
  public struct BackupView: Hashable, Sendable {
    public var state: String
    /// nil: no schedule to show.
    public var schedule: String?
    /// nil: no backup yet.
    public var last: Extension.AtOk?
    public var places: [String]
  }

  public static func backup(_ b: Extension.Backup, summary: Extensions.BackupSummary?, destinations: [Extensions.Destination]) -> BackupView {
    guard b.on else { return BackupView(state: String(localized: "Not backed up"), schedule: nil, last: nil, places: []) }
    let setUp: Set<ExtState> = [.connected, .running, .late, .failed]
    let places = b.destinations.compactMap { id in destinations.first { $0.id == id && setUp.contains($0.state) }.map { $0.title.isEmpty ? $0.id : $0.title } }
    let schedule = b.schedule.flatMap { $0.isEmpty ? nil : $0.prefix(1).uppercased() + $0.dropFirst() }
    return BackupView(state: String(localized: "Backed up with everything else"), schedule: schedule, last: b.last ?? summary?.last, places: places)
  }
}

// MARK: - Where the page draws them

/// One row of "Your Connectors": a catalogue extension's (ExtensionRow), or the old connector row (his own, one the
/// server does not list as an extension, every one on an older server).
public enum YourConnectorRow: Identifiable, Sendable {
  case ext(Extension)
  case old(MoreConnector)
  public var id: String { switch self { case .ext(let e): e.id; case .old(let c): c.id } }
}

public extension ExtensionLayout {
  /// In use, so listed on Your Connectors: on, signed in, a sign-in running, still feeding memory while off (as
  /// Connections always listed such a connector), or a state that needs him or is moving.
  static func inUse(_ e: Extension) -> Bool {
    if e.on || !e.accounts.isEmpty || e.login != nil || e.memory?.on == true { return true }
    switch e.state {
    case .connecting, .connected, .running, .late, .failed, .needsSignin, .needsKeys: return true
    case .off, .unavailable, .unknown: return false
    }
  }
}

public extension Connections {
  /// "Your Connectors": every connector he has touched, in the server's order, drawn as its extension when the
  /// server lists it as a catalogue one and as the old row otherwise (none is ever dropped); then each catalogue
  /// extension in use that the old list does not name. The legacy connections keep their own rows.
  func yourConnectors(_ more: MoreConnections?) -> [YourConnectorRow] {
    let touched = more?.touched ?? []
    let rows: [YourConnectorRow] = touched.map { c in extensions?[c.id].flatMap { $0.custom ? nil : $0 }.map(YourConnectorRow.ext) ?? .old(c) }
    let named = Set(touched.map(\.id))
    let extra = (extensions?.extensions ?? []).filter { !$0.custom && self[$0.id] == nil && !named.contains($0.id) && ExtensionLayout.inUse($0) }
    return rows + extra.map(YourConnectorRow.ext)
  }
}

public extension ConnectionsModel {
  /// [id]'s extension, for its sheet: a catalogue one the server lists; nil from an older server, and for his own
  /// (their sheet keeps its signed Turn On and Delete).
  func catalogExtension(_ id: String) -> Extension? { list?.extensions?[id].flatMap { $0.custom ? nil : $0 } }

  /// "Add a Service"'s Services, as extensions in the server's order: the catalogue's, but for the connections that
  /// keep their own rows until their migrations make them extensions too; nil from an older server (its connectors).
  var services: [Extension]? {
    guard let l = list, let x = l.extensions else { return nil }
    return x.extensions.filter { !$0.custom && l[$0.id] == nil }
  }
}

// MARK: - The sheet's state

/// One extension's sheet: its calls (sign in by its way's kind, the input it waits for, cancel, switch, memory, runs,
/// settings, an account removed, an owner client's setup checks) and what they answered. Each answer goes into the
/// page's list at once (`ConnectionsModel.list`), so the row under the sheet agrees. A 501 not_enabled from a sign-in
/// (its input, its setup checks) is that way's block saying "not available yet": the sheet stays. Values he typed pass
/// through once and are kept nowhere; nothing here logs one.
@MainActor @Observable
public final class ExtensionSheetModel {
  public let id: String
  /// The keys (`ExtensionLayout.key`) of the ways whose sign-in the server has not built.
  public private(set) var notBuilt: Set<String> = []
  /// What is being sent: a way's key or the call's name; nil when nothing is.
  public private(set) var sending: String?
  /// The server's sentence when it refused the last call.
  public private(set) var failure: String?
  /// The owner client's setup checks: passed (true) or not (false, `checkWhy` says why), and the one being checked.
  public private(set) var checked: [String: Bool] = [:]
  public private(set) var checkWhy: [String: String] = [:]
  public private(set) var checking: String?
  /// "Add to memory" sent and not answered yet: the switch shows where it goes.
  public private(set) var memoryGoing: Bool?
  /// The run he started with Run Now and when: its line follows the run until its last run is one after this.
  public private(set) var runAsked: RunAsk?
  public struct RunAsk: Equatable, Sendable { public var run: String; public var at: TimeInterval }

  @ObservationIgnored public let connections: ConnectionsModel
  /// The demo: no browser, no web page and no listener; the demo server finishes by itself.
  @ObservationIgnored public let demo: Bool
  @ObservationIgnored private var loopback: LoopbackListener?
  @ObservationIgnored private var catcher: CopyCatcher?
  @ObservationIgnored private let catchPort: UInt16
  /// The iPhone's sign-in window for the owner client's sign-in (guidedSignIn), and whether it is open.
  @ObservationIgnored private var window: SignInWindow?
  @ObservationIgnored private var windowOpen = false
  @ObservationIgnored private var waiting: Task<Void, Never>?

  public init(id: String, connections: ConnectionsModel, demo: Bool, catchPort: UInt16 = CopyCatch.port) {
    self.catchPort = catchPort
    self.id = id; self.connections = connections; self.demo = demo
  }

  /// The extension as last seen: the page's list, which every answer here updates.
  public var current: Extension? { connections.list?.extensions?[id] }
  private var backend: SectionsBackend { connections.backend }

  /// Something here moves (a sign-in, a switch, a call): the sheet looks again soon.
  public var moving: Bool {
    sending != nil || memoryGoing != nil || current.map { $0.login != nil || $0.state == .connecting } ?? false
  }

  /// [e] in the page's list (the row and the sheet draw it at once).
  func take(_ e: Extension) {
    guard let i = connections.list?.extensions?.extensions.firstIndex(where: { $0.id == e.id }) else { return }
    connections.list?.extensions?.extensions[i] = e
    if memoryGoing != nil && e.memory?.on == memoryGoing { memoryGoing = nil }
    if e.login == nil { stopListening() }
  }

  /// A 501 not_enabled: this kind of sign-in is not built on this server (not that Connections is off).
  static func notEnabled(_ error: Error) -> Bool {
    guard let g = error as? GatewayError, g.status == 501 else { return false }
    let code = g.body.flatMap { try? J.parse($0) }?["code"].str
    return code == nil || code == "not_enabled"
  }

  /// One call that answers the extension; a 501 for [way] is its block's "not available yet". nil when refused.
  @discardableResult
  private func call(_ key: String, way: SignIn.Way?, _ f: () async throws -> Extension) async -> Extension? {
    sending = key
    failure = nil
    defer { sending = nil }
    do {
      let e = try await f()
      take(e)
      if e.state == .failed { failure = e.detail.isEmpty ? String(localized: "It did not connect.") : e.detail }
      return e
    } catch {
      if let way, Self.notEnabled(error) { notBuilt.insert(ExtensionLayout.key(way)) } else { failure = ConnectionsModel.slowAnswer(error) }
      stopListening()
      return nil
    }
  }

  /// Reads it again (while something moves).
  public func refresh() async {
    guard sending == nil, let e = try? await backend.extensionDetail(id) else { return }
    take(e)
  }

  /// Starts [way]'s sign-in with what its fields asked for (taken from the form before this is called). oauth2: the
  /// page goes to [open] (the browser; never in the demo). embedded-web: the page shows in the sheet, which sends the
  /// cookie it waits for (`sendInput`); the demo sends its stand-in at once.
  public func signIn(_ way: SignIn.Way, values: [String: String] = [:], label: String? = nil, open: (URL) -> Void) async {
    let id = id, backend = backend
    guard let e = await call(ExtensionLayout.key(way), way: way, { try await backend.startExtensionSignIn(id, way: way.wire, values: values, label: label) })
    else { return }
    if way.kind == .oauth2, let u = e.login?.url, !demo { open(u) }
    if way.kind == .embeddedWeb, demo, let cookie = way.cookie ?? e.login?.input?.name {
      await sendInput([cookie: "demo-" + "session-cookie"])
    }
  }

  /// What the sign-in waits for (a two-step password, an emailed code, the page's cookie), sent once.
  public func sendInput(_ values: [String: String]) async {
    let id = id, backend = backend
    let way = current.flatMap(ExtensionLayout.runningWay)
    await call("input", way: way) { try await backend.sendExtensionInput(id, values: values) }
  }

  /// Stops the sign-in under way; what is signed in stays.
  public func cancel() async {
    stopListening()
    failure = nil
    do {
      _ = try await backend.cancelExtensionSignIn(id)
      if let e = try? await backend.extensionDetail(id) { take(e) }
    } catch {
      failure = ConnectProblem(error).message
    }
  }

  /// Turn on / Turn off (what the server offers); a switch answers `connecting` and is polled.
  public func setOn(_ on: Bool) async {
    let id = id, backend = backend
    await call("on", way: nil) { try await backend.changeExtension(id, ["on": on]) }
  }

  /// "Add to memory": drawn at once, put back with the server's words when it refuses.
  public func setMemory(_ on: Bool) async {
    let id = id, backend = backend
    memoryGoing = on
    if await call("memory", way: nil, { try await backend.changeExtension(id, ["memory": ["on": on]]) }) == nil { memoryGoing = nil }
  }

  /// Its settings, those he changed (each the server checks by its type).
  public func saveSettings(_ values: [String: String]) async {
    guard !values.isEmpty else { return }
    let id = id, backend = backend
    await call("settings", way: nil) { try await backend.changeExtension(id, ["settings": values]) }
  }

  /// Disconnect one account, after his yes.
  public func removeAccount(_ label: String) async {
    let id = id, backend = backend
    await call("account", way: nil) { try await backend.removeExtensionAccount(id, label: label) }
  }

  /// "Copy Now": the run starts; the next ones follow its schedule.
  public func run(_ r: Extension.Run) async {
    runAsked = nil
    failure = nil
    do {
      try await backend.runExtension(id, run: r.id)
      let ask = RunAsk(run: r.id, at: Date().timeIntervalSince1970.rounded(.down))
      runAsked = ask
      // Followed until it has run (its last run is this one), for up to ten minutes; then the line says it is unknown.
      for _ in 0..<200 {
        await refresh()
        if ran(ask) != nil || Task.isCancelled { break }
        try? await Task.sleep(for: .seconds(3))
      }
    } catch {
      failure = ConnectProblem(error).message
    }
  }

  /// [ask]'s run once it has run: its last run, when that began at or after he asked.
  public func ran(_ ask: RunAsk) -> Extension.AtOk? {
    guard let last = current?.runs.first(where: { $0.id == ask.run })?.last, last.at >= ask.at - 1 else { return nil }
    return last
  }

  /// One of the owner client's setup checks; a 501 is the guided block's "not available yet".
  public func setupCheck(_ check: String) async {
    guard checking == nil, let way = current?.ways.first(where: \.ownerClient) else { return }
    checking = check
    defer { checking = nil }
    do {
      take(try await backend.runExtensionSetupCheck(id, check: check))
      checked[check] = true
      checkWhy[check] = nil
    } catch {
      if Self.notEnabled(error) { notBuilt.insert(ExtensionLayout.key(way)); return }
      checked[check] = false
      checkWhy[check] = ConnectProblem(error).message
    }
  }

  /// The owner client's sign-in: a one-off listener on this device (LoopbackListener) takes the answer; the server
  /// gets its address with the sign-in, then the code with the state it was issued for. The page goes to [open] (the
  /// browser). The demo listens for nothing: its server finishes by itself.
  /// [window]: the iPhone's sign-in window over the app instead (Safari would put the app, and its listener, in the
  /// background); closed once the answer came, and closing it by hand ends the sign-in.
  public func guidedSignIn(_ way: SignIn.Way, window: SignInWindow? = nil, open: @escaping @MainActor (URL) -> Void) async {
    stopListening()
    let id = id, backend = backend
    guard !demo else {
      await call(ExtensionLayout.key(way), way: way) { try await backend.startExtensionSignIn(id, way: way.wire) }
      return
    }
    let expected = ExpectedState()
    let l = LoopbackListener(expectedState: { expected.value }, page: { r in
      if case .code = r {
        return LoopbackRedirect.page(title: String(localized: "Signed in"), body: String(localized: "You can close this page and go back to Suslik."))
      }
      return LoopbackRedirect.page(title: String(localized: "Not signed in"), body: String(localized: "Go back to Suslik and try again."))
    })
    let port: UInt16
    do { port = try await l.start() } catch {
      failure = String(localized: "This device did not let Suslik listen for the sign-in's answer.")
      return
    }
    loopback = l
    guard let e = await call(ExtensionLayout.key(way), way: way, {
      try await backend.startExtensionSignIn(id, way: way.wire, values: ["redirect_uri": LoopbackListener.redirectURI(port: port)])
    }), let url = e.login?.url else { stopListening(); return }
    expected.value = LoopbackRedirect.state(of: url)
    self.window = window
    openPage(url, fallback: open)
    waiting = Task { [weak self] in
      let r = await l.redirect()
      self?.closeWindow()
      guard let self, !Task.isCancelled else { return }
      // The listener's work is done; this task is not cancelled (what follows is its answer to the server).
      self.waiting = nil
      self.stopListening()
      switch r {
      case .code(let code, let state): await self.sendInput(["state": state, "code": code])
      case .denied(let why):
        self.failure = why == "cancelled" ? String(localized: "The sign-in was cancelled.") : String(localized: "The sign-in did not give access (\(why)).")
        await self.cancel()
      case .stateMismatch, .ignore:
        self.failure = String(localized: "That answer was for another sign-in. Try again.")
        await self.cancel()
      }
    }
  }

  /// A sign-in with the copying tool's own client (Dropbox): this device listens where the service sends the browser,
  /// as for a backup copy, and hands what came to the server, which connects it. Nothing opens while another program
  /// holds the port. [window]: the iPhone's sign-in window, as in `guidedSignIn`.
  public func catchSignIn(_ way: SignIn.Way, window: SignInWindow? = nil, open: @escaping @MainActor (URL) -> Void) async {
    stopListening()
    guard !demo else { await signIn(way, open: open); return }
    let id = id, backend = backend
    let expected = ExpectedState()
    let c = CopyCatcher(port: catchPort) { expected.value }
    do { try await c.start() } catch {
      failure = CopyPart.portBusy
      return
    }
    catcher = c
    guard let e = await call(ExtensionLayout.key(way), way: way, { try await backend.startExtensionSignIn(id, way: way.wire) }),
          let url = e.login?.url, let state = CopyCatch.state(of: url) else { stopListening(); return }
    expected.value = state
    self.window = window
    openPage(url, fallback: open)
    waiting = Task { [weak self] in
      let answer = await c.redirect()
      guard let self, !Task.isCancelled else { return }
      self.waiting = nil
      self.stopListening()
      if let answer { await self.sendInput(["redirect": answer]) } else { await self.cancel() }
    }
  }

  /// Open the Page Again: in the sign-in window while this device listens and has one, else in the browser.
  public func reopenPage(_ url: URL, fallback: @escaping @MainActor (URL) -> Void) {
    guard loopback != nil || catcher != nil, window != nil else { fallback(url); return }
    closeWindow()
    openPage(url, fallback: fallback)
  }

  private func openPage(_ url: URL, fallback: @escaping @MainActor (URL) -> Void) {
    guard let window else { fallback(url); return }
    windowOpen = true
    window.open(url) { [weak self] in
      // He closed the window before the answer came: the listener's wait ends as a refusal.
      guard let self, self.windowOpen else { return }
      self.windowOpen = false
      self.loopback?.stop()
      self.catcher?.stop()
    }
  }

  private func closeWindow() {
    guard windowOpen else { return }
    windowOpen = false
    window?.close()
  }

  private func stopListening() {
    closeWindow()
    waiting?.cancel()
    waiting = nil
    loopback?.stop()
    loopback = nil
    catcher?.stop()
    catcher = nil
  }

  /// The sheet went away: no listener stays behind (the server's sign-in goes on until it times out or is cancelled).
  public func close() { stopListening() }

  /// The consent page's `state`, read by the listener's queue when the redirect arrives.
  private final class ExpectedState: @unchecked Sendable {
    private let lock = NSLock()
    private var v: String?
    var value: String? {
      get { lock.withLock { v } }
      set { lock.withLock { v = newValue } }
    }
  }
}
