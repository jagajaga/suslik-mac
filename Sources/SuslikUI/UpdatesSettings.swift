import SwiftUI
import SuslikKit

// feature: updates
/// Settings ▸ Updates: the server's version and whether a newer one is out (GET /api/v1/updates), its update channel
/// (UpdateChannelRow) and the install's own local changes under it (LocalChangesRows), this app's version
/// with the newer build the server offers, then, at the end, what's new: what each server release after the running
/// one brings (or, up to date, what the running one brought), then this app's notes. A server without the call says
/// so and the app's version still shows.
///
/// Built from the shared pieces of Settings (ConnectorRowLayout rows, SecretsBadge states, the standard grouped Form),
/// as Settings ▸ Connections is.
public struct UpdatesSettings: View {
  let backend: Backend
  let appSymbol: String
  let appVersion: String
  let appBuild: String?
  let checkForUpdates: (() -> Void)?
  let canCheck: Bool
  /// Why the app's updater cannot check now (the demo, a copy outside Suslik.app, a check already running).
  let cannotCheck: String?
  /// What the app knows of its own updater (the Mac's), nil where it has none: with the server's word on this device it
  /// makes the warning at the top ("This Mac is 34 versions behind.").
  let local: UpdateHealth.Local?
  /// "Install the update" on that warning.
  let installNow: (() -> Void)?

  @State private var phase: Phase = .loading

  enum Phase: Equatable {
    case loading
    /// nil: a server older than the call (404).
    case loaded(UpdatesInfo?)
    case failed(String)
  }

  /// [checkForUpdates]: the app's own updater (Sparkle on the Mac), nil where the app has none; [cannotCheck]: why it
  /// cannot check now, said where its button would be.
  public init(backend: Backend, appSymbol: String, appVersion: String, appBuild: String?, checkForUpdates: (() -> Void)? = nil,
              canCheck: Bool = false, cannotCheck: String? = nil, local: UpdateHealth.Local? = nil, installNow: (() -> Void)? = nil) {
    self.backend = backend; self.appSymbol = appSymbol; self.appVersion = appVersion; self.appBuild = appBuild
    self.checkForUpdates = checkForUpdates; self.canCheck = canCheck; self.cannotCheck = cannotCheck
    self.local = local; self.installNow = installNow
  }

  public var body: some View {
    VStack(spacing: 0) {
      // This app's own warning, above the page and not in a section: the banner is its own card (in a section, the
      // form drew a second card around it). Lined up with the form's cards.
      if let warning = ownWarning {
        UpdateWarningBanner(warning: warning, install: installNow, download: UpdateHealth.macDownload)
          .frame(maxWidth: Self.formCardWidth)
          .padding(.horizontal, 20).padding(.top, 14)
      }
      form
    }
    .task { await load() }
    // The app's own updater checked (Sparkle on the Mac): the page reads the server again, so "Version x is available"
    // here and the updater's answer come from the same, fresh list.
    .onReceive(NotificationCenter.default.publisher(for: Self.appChecked)) { _ in Task { await load() } }
  }

  /// The widest a grouped form's cards grow on the Mac (measured: 600 points in a 640-point window, 704 in a wider one).
  /// The banner above the form keeps to it, so its edges line up with the cards under it.
  static let formCardWidth: CGFloat = 704

  private var form: some View {
    Form {
      switch phase {
      case .loading:
        Section("Server") {
          HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) }
        }
      case .failed(let message):
        Section("Server") {
          HStack {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
            Spacer()
            Button("Try Again") { Task { await load() } }
          }
        }
      case .loaded(let info):
        if let server = info?.server {
          serverSection(server, channel: info?.channel)
        } else {
          Section("Server") {
            Label("This server doesn't report updates yet.", systemImage: "info.circle").foregroundStyle(SecretsBadge.quietText)
          }
        }
      }
      appSection
      devicesSection
      // What's new comes last, after the status and the controls: the server's, then this app's.
      if case .loaded(let info) = phase, let server = info?.server {
        whatsNew(server)
        releases(server)
      }
      appNotes
    }
    .formStyle(.grouped)
  }

  /// Posted when the app's own updater has checked (found an update or not).
  public static let appChecked = Notification.Name("suslik.updates.appChecked")

  private func load() async {
    if case .failed = phase { phase = .loading }
    do { phase = .loaded(try await backend.updates()) }
    catch { phase = .failed(PlainReason.of(error)) }
  }

  // MARK: Server

  private func serverSection(_ s: UpdatesInfo.Server, channel: UpdatesInfo.Channel?) -> some View {
    Section {
      ConnectorRowLayout(symbol: "server.rack", title: running(s), badge: Self.badge(s.state), probe: "updates server") {
        EmptyView()
      } below: {
        if let line = Self.checkedLine(s) {
          Text(line).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("updates checked")
        }
      }
      // An older server says no channel: no choice to show.
      if let channel {
        UpdateChannelRow(channel: channel, backend: backend) { await load() }
      }
      if let local = s.local {
        LocalChangesRows(local: local, backend: backend) { await load() }
      }
    } header: {
      Text("Server")
    } footer: {
      if let detail = Self.updateNowLine(s.updateNow) {
        Text(detail).font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("updates detail")
      }
    }
  }

  /// The server's own words on updating from the app, under the server; nil (no line at all) when it sends none.
  static func updateNowLine(_ u: UpdatesInfo.UpdateNow) -> String? {
    guard !u.available, let d = u.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else { return nil }
    return d
  }

  private func running(_ s: UpdatesInfo.Server) -> String {
    if s.running == "untagged" {
      // Its commit is a developer's word, not his.
      return String(localized: "Running a development build")
    }
    return String(localized: "Running \(s.running)")
  }

  static func badge(_ state: UpdatesInfo.Server.State) -> (text: String, tone: SecretsBadge.Tone)? {
    switch state {
    case .updateAvailable: (String(localized: "Update available"), .busy)
    case .upToDate: (String(localized: "Up to date"), .good)
    case .development: nil
    case .neverChecked: (String(localized: "Not checked yet"), .off)
    case .checkFailed: (String(localized: "Couldn't check"), .warn)
    }
  }

  /// The server's check for releases of itself, said as what it is: "Server update check: daily, last 08:44", "Latest
  /// v1.3.0 · checked daily, last yesterday 08:44"; what the server could not find out, said instead. Never a bare
  /// "Checked 9 hr. ago": This App's footer says the apps' versions are looked for every few minutes, and the two
  /// read as a contradiction.
  static func checkedLine(_ s: UpdatesInfo.Server, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                          locale: Locale = .autoupdatingCurrent) -> String? {
    let last = s.checkedAt.map { lastCheck(Date(timeIntervalSince1970: $0), now: now, calendar: calendar, locale: locale) }
    switch s.state {
    case .neverChecked: return String(localized: "Your server checks for new releases of itself once a day. It hasn't checked yet.")
    case .checkFailed:
      let when = last.map { String(localized: "Last daily check: \($0).") } ?? ""
      return [String(localized: "Your server couldn't reach the list of releases."), when].filter { !$0.isEmpty }.joined(separator: " ")
    case .updateAvailable, .upToDate, .development:
      let check = last.map { String(localized: "daily, last \($0)") } ?? String(localized: "daily, not run yet")
      guard let latest = s.latest else { return String(localized: "Server update check: \(check)") }
      return String(localized: "Latest \(latest) · checked \(check)")
    }
  }

  /// "08:44" today, "yesterday 08:44", "3 Dec, 08:44" this year, "3 Jan 2025" before (as When.moment).
  static func lastCheck(_ d: Date, now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
    let at = min(d, now)  // a server clock a little ahead: never a time still to come
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(at, inSameDayAs: y) {
      return String(localized: "yesterday \(When.time(at, calendar: calendar, locale: locale))")
    }
    return When.moment(at, now: now, calendar: calendar, locale: locale)
  }

  // MARK: What's new in this build

  /// A development build's changes since its release, a row per day (newest first); nothing at all without any.
  @ViewBuilder private func whatsNew(_ s: UpdatesInfo.Server) -> some View {
    if let w = s.whatsNew, !w.days.isEmpty {
      Section {
        ForEach(w.days) { d in
          NotesRow(symbol: "calendar", title: Self.dayTitle(d.day) ?? d.date, lines: d.items, probe: "whats new \(d.date)")
        }
      } header: {
        Text("What's New in This Build")
      } footer: {
        if let since = w.since, !since.isEmpty {
          Text("Changes since \(since)").font(.caption).foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
  }

  /// "Today", "Yesterday", "Monday, 30 November" (with the year when it is not this one), in the reader's language.
  static func dayTitle(_ day: Date?, now: Date = Date(), calendar: Calendar = .current) -> String? {
    guard let day else { return nil }
    // The server's day is a UTC date: read its parts as such, then place them in the reader's calendar.
    var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC") ?? .current
    let parts = utc.dateComponents([.year, .month, .day], from: day)
    guard let local = calendar.date(from: parts) else { return nil }
    if calendar.isDate(local, inSameDayAs: now) { return String(localized: "Today") }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(local, inSameDayAs: y) { return String(localized: "Yesterday") }
    return When.day(local, now: now, calendar: calendar)
  }

  // MARK: Releases

  @ViewBuilder private func releases(_ s: UpdatesInfo.Server) -> some View {
    if !s.changes.isEmpty {
      ForEach(s.changes) { r in
        ReleaseSection(release: r, title: String(localized: "What's New in \(r.version)"))
      }
    } else if let current = s.current, !current.isEmpty {
      ReleaseSection(release: current, title: String(localized: "In \(current.version)"))
    }
  }

  // MARK: Update health

  /// This app's warning about itself: the server says it is far behind, or it knows it can't install what is out.
  private var ownWarning: UpdateHealth.Warning? {
    guard let local, case .loaded(let info?) = phase else { return nil }
    return UpdateHealth.warning(me: info.me, newer: appNotesInfo.newer, local: local)
  }

  /// Every signed-in device and whether its app keeps up (the server's word, `devices`); nothing from an older server.
  @ViewBuilder private var devicesSection: some View {
    if case .loaded(let info?) = phase, !info.devices.isEmpty {
      Section {
        ForEach(info.devices) { d in
          let row = UpdateHealth.row(d)
          ConnectorRowLayout(symbol: Self.symbol(d.platform), title: d.isSelf ? String(localized: "\(d.name) (this device)") : d.name,
                             badge: row.badge.map { ($0.text, Self.tone($0.tone)) }, probe: "updates device \(d.id)") {
            EmptyView()
          } below: {
            VStack(alignment: .leading, spacing: 3) {
              ForEach(Array(row.lines.enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              }
            }
            .contrastProbe("updates device lines \(d.id)")
          }
        }
      } header: {
        Text("Your Devices")
      } footer: {
        Text("Each app tells your server its version. A device that is several versions behind is said here and in the Inbox.")
          .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  static func symbol(_ platform: String?) -> String {
    switch platform {
    case "mac": "macbook"
    case "ios": "iphone"
    case "android": "smartphone"
    default: "questionmark.circle"
    }
  }

  static func tone(_ t: UpdateHealth.Tone) -> SecretsBadge.Tone {
    switch t {
    case .good: .good
    case .busy: .busy
    case .warn: .warn
    }
  }

  // MARK: This app

  /// The newer Mac build the server offers, and the notes of that build and of the installed one.
  private var appNotesInfo: (newer: String?, coming: [String], installed: [String]) {
    // The server offers builds of the Mac app only (the iPhone's come from the App Store).
    #if os(macOS)
    let info: UpdatesInfo? = if case .loaded(let info?) = phase { info } else { nil }
    let newer = info?.newerMac(than: appVersion, build: appBuild)
    let coming = newer == nil ? [] : info?.newerMacNotes(than: appVersion, build: appBuild) ?? []
    let installed = info?.installedMacRelease(version: appVersion, build: appBuild)?.notes ?? []
    return (newer, coming, installed)
    #else
    return (nil, [], [])
    #endif
  }

  /// What This App's row offers, from the state it shows: a newer version is installed through the updater, else it
  /// checks; when the updater cannot do either, no greyed button but the reason (never "Check for Updates" greyed
  /// beside "Version 2.2.0 is available", the Mac demo of 5 Dec 2026).
  enum AppAction: Equatable {
    /// "Install Version 2.2.0…": the updater's window offers it.
    case install(String)
    case check
    /// No button: why not.
    case cannot(String)
  }

  static func appAction(newer: String?, canCheck: Bool, cannotCheck: String?) -> AppAction {
    guard canCheck else {
      let why = cannotCheck?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return .cannot(why.isEmpty ? String(localized: "This app can't look for updates right now.") : why)
    }
    return newer.map(AppAction.install) ?? .check
  }

  private var appSection: some View {
    let newer = appNotesInfo.newer
    let action = checkForUpdates == nil ? nil : Self.appAction(newer: newer, canCheck: canCheck, cannotCheck: cannotCheck)
    return Section {
      ConnectorRowLayout(symbol: appSymbol, title: String(localized: "Version \(appVersion)"),
                         badge: newer.map { (String(localized: "Version \($0) is available"), SecretsBadge.Tone.busy) }, probe: "updates app") {
        if let checkForUpdates {
          switch action {
          case .install(let v): Button(String(localized: "Install Version \(v)…")) { checkForUpdates(); Task { await load() } }
          case .check: Button("Check for Updates") { checkForUpdates(); Task { await load() } }
          default: EmptyView()
          }
        }
      } below: {
        if case .cannot(let why) = action {
          Text(why).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("updates app cannot")
        }
      }
    } header: {
      Text("This App")
    } footer: {
      // The truth of where builds come from (app-releases.js): GitHub, through his server, looked for every few minutes.
      Text("New versions of the apps are published on GitHub. Your server looks for them every few minutes and passes them on.")
        .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
    }
  }

  /// This app's notes, at the end of the page: what the newer build brings, then what the installed one brought.
  @ViewBuilder private var appNotes: some View {
    let (newer, coming, installed) = appNotesInfo
    if (newer != nil && !coming.isEmpty) || !installed.isEmpty {
      Section {
        if let newer, !coming.isEmpty {
          NotesRow(symbol: "sparkles", title: String(localized: "What's New in \(newer)"), lines: coming, probe: "updates app coming")
        }
        if !installed.isEmpty {
          NotesRow(symbol: "checkmark.seal", title: String(localized: "In This Version"), lines: installed, probe: "updates app installed")
        }
      } header: {
        Text("What's New in This App")
      }
    }
  }
}

// feature: updates
/// Settings ▸ Updates' "Update channel": Stable or Upstream, the server's (PUT /api/v1/updates/channel), then the page
/// is read again. While it is sent the choice shows the new channel and cannot be changed; a refusal puts it back and
/// says why under the row, in the sheets' error style. The same row as the rest of the page (ConnectorRowLayout).
struct UpdateChannelRow: View {
  let channel: UpdatesInfo.Channel
  let backend: Backend
  let reload: () async -> Void

  @State private var sending: UpdatesInfo.Channel?
  @State private var problem: String?

  static func title(_ c: UpdatesInfo.Channel) -> String {
    switch c {
    case .stable: String(localized: "Stable")
    case .upstream: String(localized: "Upstream")
    }
  }

  var body: some View {
    ConnectorRowLayout(symbol: "arrow.triangle.branch", title: String(localized: "Update channel"), probe: "updates channel") {
      Picker("Update channel", selection: Binding(get: { sending ?? channel }, set: { c in Task { await change(c) } })) {
        ForEach(UpdatesInfo.Channel.allCases) { c in Text(Self.title(c)).tag(c) }
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(sending != nil)
    } below: {
      Text("Stable gets tested releases. Upstream gets every new build as soon as it is out. Apps follow their server.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        .contrastProbe("updates channel caption")
      if let problem {
        Text(problem).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("updates channel problem")
      }
    }
  }

  private func change(_ c: UpdatesInfo.Channel) async {
    guard c != channel, sending == nil else { return }
    sending = c; problem = nil
    defer { sending = nil }
    do {
      _ = try await backend.setUpdateChannel(c)
      await reload()
    } catch {
      problem = UpdatesInfo.Channel.problem(error)
    }
  }
}

/// One release: its version and day, then its New, Fixed and Security lines, each kind a row with its symbol.
struct ReleaseSection: View {
  let release: UpdatesInfo.Release
  let title: String

  var body: some View {
    Section {
      kind("sparkles", String(localized: "New"), release.new)
      kind("wrench.and.screwdriver", String(localized: "Fixed"), release.fixed)
      kind("lock.shield", String(localized: "Security"), release.security)
    } header: {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
        Spacer()
        if let day = release.day {
          Text(When.serverDay(day))
            .fontWeight(.regular).foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
  }

  @ViewBuilder private func kind(_ symbol: String, _ name: String, _ lines: [String]) -> some View {
    NotesRow(symbol: symbol, title: name, lines: lines, probe: "release \(release.version) \(name)")
  }
}

/// A row of notes: its symbol and title, then one bulleted line each, as the server or the publisher wrote them
/// (`Text(verbatim:)`: never looked up as a key or read as Markdown). Nothing at all without lines.
struct NotesRow: View {
  let symbol: String
  let title: String
  let lines: [String]
  let probe: String

  var body: some View {
    if !lines.isEmpty {
      ConnectorRowLayout(symbol: symbol, title: title, probe: probe) {
        EmptyView()
      } below: {
        VStack(alignment: .leading, spacing: 5) {
          ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(verbatim: "•").font(.callout).foregroundStyle(SecretsBadge.quietText).accessibilityHidden(true)
              Text(verbatim: line).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
        .padding(.top, 2)
      }
    }
  }
}

// feature: updates
/// The install's local code changes (`server.local`), as rows under the server's version: "3 local changes", which
/// opens the list (open from the start when an update waits on one); the update a change holds back, at the list's
/// top, with that change's two ways out; and, apart from the list, a warning when the code was changed outside it.
/// Nothing at all from a server that sends no list. The same rows as the rest of the page (ConnectorRowLayout,
/// SecretsBadge).
struct LocalChangesRows: View {
  let local: UpdatesInfo.Local
  let backend: Backend
  let reload: () async -> Void

  @State private var open: Bool?
  @State private var dropping: UpdatesInfo.Local.Change?
  @State private var busy: String?
  /// Changes he asked Suslik to rework, kept across launches for an older server only (a newer one says it:
  /// `waiting.rework`, see `rework`): "id release" each, one per line, so a newer release's conflict asks again.
  @AppStorage("updates.reworkAsked") private var reworkAsked = ""
  private var reworking: Set<String> { Set(reworkAsked.split(separator: "\n").map(String.init)) }
  private func reworkKey(_ id: String) -> String { "\(id) \(local.waiting?.release ?? "")" }
  @State private var problem: String?

  /// Open from the start when an update waits on one of the changes.
  private var isOpen: Bool { open ?? (local.waiting != nil) }

  /// Every line of the list, from one place so they agree (Page).
  private var page: Page { Self.page(local, askedHere: { reworking.contains(reworkKey($0)) }) }

  var body: some View {
    let page = self.page
    if !local.changes.isEmpty {
      ConnectorRowLayout(symbol: "chevron.left.forwardslash.chevron.right", title: page.title,
                         badge: page.badge, probe: "updates local") {
        Button(isOpen ? String(localized: "Hide") : String(localized: "Show")) { open = !isOpen }
      } below: {
        EmptyView()
      }
      .confirmationDialog(Text(dropping.map { Self.dropQuestion($0, local.waiting) } ?? ""),
                          isPresented: Binding(get: { dropping != nil }, set: { if !$0 { dropping = nil } }), presenting: dropping) { c in
        Button("Update Without It", role: .destructive) { Task { await act(c, .drop) } }
      } message: { _ in
        Text("The change stays until the update and is left out after it. You can ask Suslik for it again later.")
      }
      .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
        Button("OK", role: .cancel) {}
      }
      if isOpen {
        if let line = page.waiting {
          ConnectorRowLayout(symbol: page.goesAhead ? "checkmark.circle" : "clock.badge.exclamationmark", title: line, probe: "updates local waiting") {
            EmptyView()
          } below: {
            if let d = page.waitingDetail {
              Text(verbatim: d).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
                .contrastProbe("updates local waiting detail")
            }
          }
        }
        ForEach(Array(zip(local.changes, page.rows)), id: \.0.id) { c, row in changeRow(c, row) }
      }
    }
    if local.drift {
      ConnectorRowLayout(symbol: "exclamationmark.octagon", title: String(localized: "Code was changed outside the list of local changes"),
                         badge: (String(localized: "Needs a look"), .bad), probe: "updates local drift") {
        EmptyView()
      } below: {
        EmptyView()
      }
    }
  }

  private func changeRow(_ c: UpdatesInfo.Local.Change, _ row: Page.Row) -> some View {
    ConnectorRowLayout(symbol: "doc.badge.gearshape", title: c.title, badge: (row.badge, row.tone), probe: "updates local \(c.id)") {
      EmptyView()
    } below: {
      if !c.reason.isEmpty {
        Text(verbatim: PlainText.flow(c.reason)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("updates local \(c.id) reason")
      }
      if let note = row.note {
        // Apart from the change's reason above it, as the buttons it replaces are.
        Text(verbatim: note).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4).contrastProbe("updates local \(c.id) rework")
      } else if row.canAct {
        // Side by side as the Mac's bordered buttons; on the iPhone, as links, one under the other (side by side they read
        // as one sentence).
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { actions(c) }
          VStack(alignment: .leading, spacing: 6) { actions(c) }
        }
        .disabled(busy != nil).padding(.top, 4)
        #else
        VStack(alignment: .leading, spacing: 8) { actions(c) }
          .disabled(busy != nil).padding(.top, 4)
        #endif
      }
    }
  }

  @ViewBuilder private func actions(_ c: UpdatesInfo.Local.Change) -> some View {
    Button("Update without it") { dropping = c }.fixedSize()
    Button("Ask Suslik to rework it") { Task { await act(c, .rework) } }.fixedSize()
  }

  private func act(_ c: UpdatesInfo.Local.Change, _ action: UpdatesInfo.Local.Action) async {
    busy = c.id
    defer { busy = nil }
    do {
      try await backend.localChange(id: c.id, action: action)
      if action == .rework { reworkAsked = (reworking.union([reworkKey(c.id)])).sorted().joined(separator: "\n") }
      await reload()
    } catch {
      problem = PlainReason.of(error)
    }
  }

  /// "3 local changes", "1 local change" (the catalog's plural; [bundle] for the tests).
  static func countTitle(_ n: Int, bundle: Bundle? = nil) -> String { String(localized: "\(n) local changes", bundle: bundle) }

  static func stateBadge(_ s: UpdatesInfo.Local.Change.State) -> (String, SecretsBadge.Tone) {
    switch s {
    case .applied: (String(localized: "Applied"), .good)
    case .retired: (String(localized: "In the release now"), .off)
    case .blocked: (String(localized: "Blocks the update"), .warn)
    case .reworked: (String(localized: "Reworked · the update can go ahead"), .good)
    case .dropped: (String(localized: "Left out at the next update"), .off)
    }
  }

  /// "Update to v1.4.0 is waiting: Retry Gmail sync conflicts with it" ("one of your own changes" when the list lacks it).
  static func waitingLine(_ w: UpdatesInfo.Local.Waiting, _ local: UpdatesInfo.Local) -> String {
    let title = local.changes.first { $0.id == w.patch }?.title ?? String(localized: "one of your own changes")
    return String(localized: "Update to \(w.release) is waiting: \(title) conflicts with it")
  }

  /// The rework he asked for: the server's (`waiting.rework`), the same on every device. An older server keeps none;
  /// there, and only there, this device's note that he asked stands in (asked, with no time).
  static func rework(_ w: UpdatesInfo.Local.Waiting?, askedHere: Bool) -> UpdatesInfo.Local.Waiting.Rework? {
    guard let w else { return nil }
    if w.saysRework { return w.rework }
    return askedHere ? .init(state: .asked) : nil
  }

  /// The list as it reads: the header's count and badge, the waiting update's line and each change's badge and note.
  /// One place, so they never disagree: once the change that held the update back is reworked (the server's `reworked`
  /// state, or an older server's `blocked` with its rework ready), nothing says it blocks or conflicts any more.
  struct Page: Equatable {
    struct Row: Equatable {
      var badge: String
      var tone: SecretsBadge.Tone
      /// Under its reason, instead of the two ways out.
      var note: String?
      /// It holds the update back and nothing was asked yet: "Update without it" and "Ask Suslik to rework it".
      var canAct: Bool
    }
    var title: String
    var badge: (String, SecretsBadge.Tone)?
    /// The waiting update's line (nil: none waits).
    var waiting: String?
    var waitingDetail: String?
    /// The change that held it back is reworked: the update can go ahead.
    var goesAhead: Bool
    /// One per change, in the list's order.
    var rows: [Row]

    static func == (a: Page, b: Page) -> Bool {
      a.title == b.title && a.badge?.0 == b.badge?.0 && a.badge?.1 == b.badge?.1 && a.waiting == b.waiting
        && a.waitingDetail == b.waitingDetail && a.goesAhead == b.goesAhead && a.rows == b.rows
    }
  }

  /// [askedHere]: this device's note that he asked for a change's rework (an older server's fallback only, see `rework`).
  static func page(_ local: UpdatesInfo.Local, askedHere: (String) -> Bool, now: Date = Date()) -> Page {
    let w = local.waiting
    let rework = w.flatMap { Self.rework($0, askedHere: askedHere($0.patch)) }
    let blocker = local.blocking
    let goesAhead = w != nil && (blocker?.state == .reworked || (blocker?.state == .blocked && rework?.state == .ready))
    let rows = local.changes.map { c -> Page.Row in
      let holds = c.id == w?.patch && (c.state == .blocked || c.state == .reworked)
      if c.state == .reworked || (holds && goesAhead) {
        let (badge, tone) = stateBadge(.reworked)
        return .init(badge: badge, tone: tone, note: holds ? String(localized: "The update uses the reworked version you approved.") : nil, canAct: false)
      }
      if holds, let r = rework, r.state == .asked {
        let badge = r.at.map { String(localized: "Being reworked since \(When.since($0, now: now))") } ?? String(localized: "Being reworked")
        return .init(badge: badge, tone: .warn,
                     note: String(localized: "Suslik is reworking it for the new release in its chat “Rework”, where you approve the result."),
                     canAct: false)
      }
      let (badge, tone) = stateBadge(c.state)
      return .init(badge: badge, tone: tone, note: nil, canAct: holds)
    }
    let title = blocker?.title ?? String(localized: "one of your own changes")
    return Page(
      title: countTitle(local.changes.count),
      badge: w.map { _ in goesAhead ? (String(localized: "Update can go ahead"), .good) : (String(localized: "Update waiting"), .warn) },
      waiting: w.map { goesAhead ? String(localized: "Update to \($0.release) can go ahead: \(title) was reworked for it") : waitingLine($0, local) },
      waitingDetail: goesAhead ? nil : w?.detail.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 },
      goesAhead: goesAhead, rows: rows)
  }

  static func dropQuestion(_ c: UpdatesInfo.Local.Change, _ w: UpdatesInfo.Local.Waiting?) -> String {
    if let w { return String(localized: "Update to \(w.release) without “\(c.title)”?") }
    return String(localized: "Update without “\(c.title)”?")
  }
}
