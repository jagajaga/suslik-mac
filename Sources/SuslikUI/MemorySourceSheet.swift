import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

// feature: memory.sources, memory.sources.settings
/// Memory ▸ Data health ▸ a source: its setup, from GET /api/v1/memory/sources (docs/API.md "Memory sources"). Only what
/// the source says it offers is drawn: why it is behind and the one fix; feeding it into memory, from when, its priority,
/// Feed Now; its backup or sync, Back Up Now, its phones or accounts; what it includes (view only; Gmail's mail filter as
/// a part of its own); its sign-in in Settings ▸ Connections; a Timeline export to send; what is not offered and why; and
/// at the bottom, apart, removing it from memory behind a confirmation that names the episodes. A change is sent at once.
/// Built from the page's pieces only: the Settings sheet (SecretsSheet), InspectorSection and GraphCard, SecretsBadge for
/// every state (GraphsComponentGuardTests).
/// The Mac opens it as a sheet over the Memory page; the iPhone pushes the same parts as a page of its own (`pushed`).
public struct MemorySourceSheet: View {
  @State var editor: MemorySourceEditor
  /// Sends a Timeline export to the server (POST /api/v1/uploads, as a chat's attachment).
  var upload: ((URL) async throws -> Void)?
  /// The tallest the sheet's scrolling part grows, to fit the window it is on; infinity: no scrolling, all of it at
  /// once (the pictures).
  var maxHeight: CGFloat = 600
  /// Wide enough for a line's words, its switch or choice and its value side by side (a Settings sheet is 460).
  var width: CGFloat = 560
  /// Reads the source again while it is open (an action under way, changes waiting): off for the pictures, whose
  /// windows outlive them.
  var follows = true
  /// A page in a navigation stack (the iPhone), not a sheet: the parts scroll at the screen's width under its title.
  var pushed = false
  /// Opens its sign-in in Settings ▸ Connections (the connection's id).
  var openConnection: (String) -> Void
  let close: () -> Void

  public init(editor: MemorySourceEditor, upload: ((URL) async throws -> Void)? = nil, maxHeight: CGFloat = 600, width: CGFloat = 560,
              follows: Bool = true, pushed: Bool = false, openConnection: @escaping (String) -> Void = { _ in }, close: @escaping () -> Void) {
    _editor = State(initialValue: editor)
    self.upload = upload; self.maxHeight = maxHeight; self.width = width; self.follows = follows; self.pushed = pushed
    self.openConnection = openConnection; self.close = close
  }

  @State private var height: CGFloat = 0
  /// What "Remove…" asks to confirm: the whole source, or `other`'s namespaces.
  @State private var removing: Removal?
  /// "Remember from": the day picked, sent once he stops changing it.
  @State private var since: Date?
  @State private var sending: Upload?
  /// The file picker for a Timeline export, while it is open.
  @State private var picking = false

  struct Removal: Equatable {
    var episodes: Int
    var name: String
    /// other: the namespace(s); nil: the whole source.
    var namespaces: [String]?
  }

  /// A Timeline export he sent: sending, then sent at a time (followed until the import ends), or refused.
  enum Upload: Equatable { case sending, sent(Date), failed(String) }

  private var s: MemorySource { editor.source }
  /// Its name as the server's catalog says it (Everything Суслик Has names it so).
  private var name: String { HealthWords.name(s) }

  public var body: some View {
    container
    .fileImporter(isPresented: $picking, allowedContentTypes: [.json]) { result in
      if case .success(let url) = result { send(url) }
    }
    #if os(macOS)
    .fileDialogMessage(Text("Choose the Timeline export from your phone."))
    #endif
    .confirmationDialog(removeTitle, isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
      if let r = removing {
        Button("Remove", role: .destructive) { Task { await editor.act(.remove, namespaces: r.namespaces) } }
        Button("Cancel", role: .cancel) {}
      }
    } message: {
      Text(removeMessage)
    }
    .task { if follows { await editor.follow() } }
    .task(id: since) {
      guard let since else { return }
      try? await Task.sleep(for: .milliseconds(800))
      if Task.isCancelled { return }
      let day = SourceDay.string(since)
      guard day != s.memory?.since else { return }
      await editor.set(.since(day))
      if editor.source.memory?.since != day { self.since = nil }   // refused: the picker shows what the server has
    }
  }

  /// A sheet over the Mac's window, or the iPhone's page.
  @ViewBuilder private var container: some View {
    if pushed {
      ScrollView { parts.padding(20).frame(maxWidth: .infinity, alignment: .leading) }
        .navigationTitle(name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable { await editor.reload() }
    } else {
      SecretsSheet(title: name, width: width, close: close) {
        if maxHeight.isInfinite {
          parts
        } else {
          ScrollView {
            parts.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
          }
          .scrollBounceBehavior(.basedOnSize)
          .frame(height: min(max(height, 60), maxHeight))
        }
      }
    }
  }

  /// The sheet's parts, top to bottom: only what the source offers.
  private var parts: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
      header
      if let f = editor.failure {
        Label { Text(f).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.circle") }
          .font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe("source failure")
      }
      if let b = Self.why(s.feedState) { behind(b) }
      if s.showsMemory, let m = s.memory { memory(m) }
      if let b = s.backup { backup(b) }
      if !s.filter.isEmpty { filter }
      if !s.included.isEmpty { included }
      if let c = s.connection { signIn(c) }
      if let help = s.upload { timeline(help) }
      if !s.notesShown.isEmpty { notes }
      if s.offersRemove || !s.removableNamespaces.isEmpty { dangerZone }
    }
    .padding(.vertical, 2)
  }

  // MARK: header

  private var header: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        let b = HealthWords.badge(s)
        SecretsBadge(text: b.text, tone: b.tone, probe: "source status", wraps: true).help(HealthWords.help(s.state))
        if let span = Self.span(s) {
          Text(span).font(.callout).monospacedDigit().foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("source span")
        }
      }
      // Why it is as it is (the state's own sentence), unless its "Why" part below says it.
      if s.behind == nil, s.state.feed != .current, let why = HealthWords.why(s.state) {
        Text(why).font(.callout).foregroundStyle(s.state.feed == .failed ? SecretsBadge.badText : SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("source why")
      }
      if !s.how.isEmpty {
        Text(PlainText.flow(s.how)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("source how")
      }
      // Drawn from what this Mac kept: offline, or an answer that is not fresh, says when it is from.
      if let c = editor.cache, c.dated(), let at = c.savedAt {
        Label(c.offline ? String(localized: "Offline · updated \(Self.ago(at))") : String(localized: "Updated \(Self.ago(at))"),
              systemImage: c.offline ? "wifi.slash" : "clock")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("source updated")
      }
    }
  }

  /// Between its parts: the Memory page's own spacing (MemoryPage.spacing on the Mac).
  public static let spacing: CGFloat = 18

  /// "5 minutes ago", in his language.
  static func ago(_ d: Date, now: Date = Date()) -> String {
    When.relative(d, now: now)
  }

  /// A change made offline, on its control's line until the server has it.
  static let waiting = String(localized: "Not sent yet: it goes once your server can be reached.")

  /// The same, when the last save that worked did not have it. It does not promise that it goes: it may be refused, or
  /// may already have been sent.
  static let unsaved = String(localized: "Waiting. May be lost if Suslik quits.")

  /// A setting's line: not saved, waiting, held (not confirmed, or changed elsewhere: MemorySourcePending.line), or its
  /// own words.
  private func detail(_ k: MemorySourcePending.Kind, _ otherwise: String?, account: String? = nil) -> String? {
    editor.isUnsaved(k, account: account) ? Self.unsaved : editor.isPending(k, account: account) ? Self.waiting : editor.unconfirmed(k, account: account) ?? otherwise
  }

  /// "12,345 conversations · Jan 1, 2019 – Nov 25": what is in memory, from its state (nothing for a source Suslik
  /// reads directly, or with nothing in memory: its badge says so).
  static func span(_ s: MemorySource) -> String? {
    let st = s.feedState
    guard st.feed != .direct, st.count > 0 else { return nil }
    var parts = [String(localized: "\(HealthWords.count(st.count, st.unit)) in memory")]
    if let o = st.oldest, let n = st.newest {
      let a = When.day(of: o), b = When.day(of: n)
      parts.append(a == b ? a : "\(a) – \(b)")
    }
    return parts.joined(separator: " · ")
  }

  static func why(_ st: MemorySource.FeedState) -> MemorySource.Behind? { st.explained }

  /// A source's state in the words and tones of the page's cards.
  static func badge(_ status: String, inGraph: Bool = true) -> (text: String, tone: SecretsBadge.Tone) {
    HealthWords.status(status, inGraph: inGraph)
  }

  // MARK: why it's behind

  private func behind(_ b: MemorySource.Behind) -> some View {
    InspectorSection(b.reason == "waiting" ? "Why It's Not in Memory Yet" : b.reason == "failed" ? "Why It Failed" : "Why It's Behind") {
      GraphCard(padding: 12) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          // Waiting for its first feed is not a fault: said, not warned of.
          Label { Text(b.text).fixedSize(horizontal: false, vertical: true).contrastProbe("source behind") } icon: {
            b.reason == "waiting" ? Image(systemName: "info.circle.fill").foregroundStyle(.blue)
              : Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
          Spacer(minLength: 8)
          // Feed Now is on the Memory card's own row below: one button for it, not two.
          if let f = b.fix, !(f == .feedNow && s.showsMemory && s.state.on == true) {
            Button(Self.fixTitle(f, sync: s.backup?.isSync == true)) { Task { await editor.fix(f) } }
              .disabled(editor.sending || s.removing)
          }
        }
      }
    }
  }

  /// The fix's button, in the app's words (the server's `label` is English only).
  static func fixTitle(_ f: MemorySource.Behind.Fix, sync: Bool = false) -> String {
    switch f {
    case .memoryOn: String(localized: "Turn On Feeding")
    case .backupOn: sync ? String(localized: "Resume the Sync") : String(localized: "Resume the Backup")
    case .backupNow: sync ? String(localized: "Sync Now") : String(localized: "Back Up Now")
    case .feedNow: String(localized: "Feed Now")
    }
  }

  // MARK: memory

  private func memory(_ m: MemorySource.Memory) -> some View {
    InspectorSection("Memory") {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          if let on = s.state.on {
            SourceRow(title: String(localized: "Feed into memory"), detail: detail(.memory, on ? HealthWords.schedule(s.state) : String(localized: "Paused: what is in memory stays.")),
                probe: "feed") {
              Toggle(String(localized: "Feed into memory"), isOn: Binding(get: { on }, set: { v in Task { await editor.set(.memory(v)) } }))
                .toggleStyle(.switch).labelsHidden().disabled(editor.sending || s.removing)
            }
          } else if let schedule = HealthWords.schedule(s.state) {
            SourceRow(title: String(localized: "Schedule"), probe: "feed schedule") { SourceValue(text: schedule) }
          }
          if m.sinceOffered {
            Divider().padding(.leading, 12)
            let fromDay = m.since != nil || since != nil
            SourceRow(title: String(localized: "Remember from"),
                      detail: detail(.since, fromDay ? nil : String(localized: "Everything there is.")), probe: "since") {
              Picker(String(localized: "Remember from"), selection: Binding<Bool>(get: { fromDay }, set: { pickDay($0) })) {
                Text("Everything").tag(false)
                Text("From a Date").tag(true)
              }
              .pickerStyle(.segmented).labelsHidden().disabled(editor.sending || s.removing)
            }
            if fromDay {
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                DatePicker(String(localized: "Remember from"), selection: Binding(get: { since ?? SourceDay.date(m.since) ?? Date() }, set: { since = $0 }),
                           in: ...Date(), displayedComponents: .date)
                  .fieldDatePicker().labelsHidden().fixedSize().disabled(editor.sending || s.removing)
                Text("Days before it stay out of memory.").font(.callout).foregroundStyle(SecretsBadge.quietText)
                  .fixedSize(horizontal: false, vertical: true).contrastProbe("source since day")
                Spacer(minLength: 0)
              }
              .padding(.horizontal, 12).padding(.bottom, 9)
            }
          }
          if let p = m.priority {
            Divider().padding(.leading, 12)
            SourceRow(title: String(localized: "Priority"), detail: detail(.priority, String(localized: "A source waits while one of a higher priority still has history to import.")),
                probe: "priority") {
              Picker(String(localized: "Priority"), selection: Binding(get: { p }, set: { v in Task { await editor.set(.priority(v)) } })) {
                Text("High").tag(MemorySource.Priority.high)
                Text("Normal").tag(MemorySource.Priority.normal)
                Text("Low").tag(MemorySource.Priority.low)
              }
              .pickerStyle(.segmented).labelsHidden().fixedSize().disabled(editor.sending || s.removing)
            }
          }
          if let w = m.waitsFor {
            Divider().padding(.leading, 12)
            SourceRow(title: String(localized: "Waiting for \(GraphText.source(w))"), detail: String(localized: "It has a higher priority and history left to import."),
                probe: "waits") { EmptyView() }
          }
          if m.lastRun != nil || m.canFeedNow || s.actions[.feedNow] != nil {
            Divider().padding(.leading, 12)
            let why = Self.cannotRun(.feedNow, s, offline: editor.offline)
            SourceRow(title: HealthWords.lastRunTitle(.feed), detail: Self.failure(m.lastRun) ?? (m.canFeedNow || s.state.on == true ? why : nil),
                      failed: m.lastRun?.failed == true, probe: "fed") {
              HStack(spacing: 10) {
                SourceValue(text: Self.when(m.lastRun, on: s.state.on))
                if m.canFeedNow || s.state.on == true {
                  Button("Feed Now") { Task { await editor.act(.feedNow) } }
                    .disabled(why != nil || editor.sending || s.outcome(.feedNow)?.active == true || editor.isPending(.feedNow)).help(why ?? "")
                }
              }
            }
            actionLine(.feedNow)
          }
        }
      }
    }
  }

  /// "Everything", or from a day he picks (a year ago to start with, never in the future): sent once he stops changing it.
  private func pickDay(_ fromDay: Bool) {
    if fromDay {
      since = Calendar.current.date(byAdding: .year, value: -1, to: Calendar.current.startOfDay(for: Date()))
    } else {
      since = nil
      Task { await editor.set(.since(nil)) }
    }
  }

  // MARK: backup

  private func backup(_ b: MemorySource.Backup) -> some View {
    InspectorSection(b.isSync ? "Sync" : "Backup") {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          SourceRow(title: b.isSync ? String(localized: "Sync") : String(localized: "Back up"),
              detail: detail(.backup, b.on ? HealthWords.schedule(b) : (b.isSync ? String(localized: "Paused: what was synced stays.") : String(localized: "Paused: what was backed up stays."))),
              probe: "backup") {
            Toggle(b.isSync ? String(localized: "Sync") : String(localized: "Back up"), isOn: Binding(get: { b.on }, set: { v in Task { await editor.set(.backup(v)) } }))
              .toggleStyle(.switch).labelsHidden().disabled(editor.sending)
          }
          Divider().padding(.leading, 12)
          let why = Self.cannotRun(.backupNow, s, offline: editor.offline)
          SourceRow(title: HealthWords.lastRunTitle(b.isSync ? .sync : .backup), detail: Self.failure(b.lastRun) ?? why,
                    failed: b.lastRun?.failed == true, probe: "backed up") {
            HStack(spacing: 10) {
              SourceValue(text: Self.when(b.lastRun, on: b.on))
              Button(b.isSync ? String(localized: "Sync Now") : String(localized: "Back Up Now")) { Task { await editor.act(.backupNow) } }
                .disabled(why != nil || editor.sending || s.outcome(.backupNow)?.active == true || editor.isPending(.backupNow)).help(why ?? "")
            }
          }
          actionLine(.backupNow)
          if let n = b.newest {
            Divider().padding(.leading, 12)
            SourceRow(title: String(localized: "Newest day backed up"), probe: "backup newest") { SourceValue(text: When.isoDay(n)) }
          }
          ForEach(b.phones) { p in
            Divider().padding(.leading, 12)
            SourceRow(title: String(localized: "Phone \(p.phone)"), probe: "phone \(p.phone)") {
              if p.needsKey {
                Text("Needs its 64-character key").font(.callout).foregroundStyle(SecretsBadge.warnText).contrastProbe("phone \(p.phone) key")
              } else {
                SourceValue(text: p.backupDate.map { String(localized: "Backed up \(When.isoDay($0))") } ?? String(localized: "No backup from this phone yet"))
              }
            }
          }
          if s.id == "gmail", let choices = b.accountChoices {
            GmailBackupAccounts(choices: choices, sending: editor.sending, detail: { detail(.backupAccount, nil, account: $0) }) { label, enabled in
              Task { await editor.set(.backupAccount(label: label, enabled: enabled)) }
            }
          } else if !b.accounts.isEmpty {
            Divider().padding(.leading, 12)
            SourceRow(title: String(localized: "Accounts"), probe: "accounts") {
              VStack(alignment: .trailing, spacing: 2) { ForEach(b.accounts, id: \.self) { SourceValue(text: $0) } }
            }
          }
        }
      }
    }
  }

  // MARK: what it includes

  /// Gmail's mail filter: what is kept, what is left out and why, in a part of its own.
  private var filter: some View {
    InspectorSection("Mail Filter") {
      GraphCard(padding: 12) {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(Array(s.filter.enumerated()), id: \.element.id) { i, r in
            if i > 0 { Divider() }
            VStack(alignment: .leading, spacing: 6) {
              HStack(alignment: .firstTextBaseline) {
                Text(r.label).font(.headline).contrastProbe("filter \(r.id)")
                Spacer(minLength: 8)
                // per-reason counts: their total formatted as the rows are, on the rows' right edge
                let total = r.counts.isEmpty ? r.value : r.counts.reduce(0) { $0 + $1.threads }.formatted()
                if !total.isEmpty { Text(total).monospacedDigit().contrastProbe("filter \(r.id) value") }
              }
              if let rule = s.rule(r) {
                Text(rule).font(.callout).foregroundStyle(r.value.isEmpty ? Color.primary : SecretsBadge.quietText)
                  .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("filter \(r.id) rule")
              }
              if !r.counts.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                  ForEach(r.counts, id: \.reason) { c in
                    GridRow {
                      Text(PlainText.flow(c.reason)).foregroundStyle(SecretsBadge.quietText).frame(maxWidth: .infinity, alignment: .leading)
                        .contrastProbe("filter \(r.id) \(c.reason)")
                      Text(c.threads.formatted()).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                  }
                }
                .font(.callout)
              } else if !r.items.isEmpty {
                ScopeItems(items: r.items)
              }
            }
          }
        }
      }
    }
  }

  private var included: some View {
    InspectorSection("What's Included") {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(s.included.enumerated()), id: \.element.id) { i, r in
            if i > 0 { Divider().padding(.leading, 12) }
            VStack(alignment: .leading, spacing: 4) {
              HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(r.label).fixedSize(horizontal: false, vertical: true).contrastProbe("scope \(r.id)")
                Spacer(minLength: 8)
                if !r.value.isEmpty { SourceValue(text: When.isoDay(r.value)) }   // a day as days are written here
              }
              if let rule = s.rule(r) {
                Text(rule).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
                  .contrastProbe("scope \(r.id) rule")
              }
              if !r.items.isEmpty { ScopeItems(items: r.items) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
          }
        }
      }
    }
  }

  // MARK: sign-in, Timeline export, notes

  private func signIn(_ c: MemorySource.Link) -> some View {
    InspectorSection("Sign-In") {
      GraphCard(padding: 0) {
        SourceRow(title: c.title, probe: "sign-in") {
          Button("Open in Connections…") { openConnection(c.id) }
        }
      }
    }
  }

  private func timeline(_ help: String) -> some View {
    InspectorSection("Timeline Export") {
      GraphCard(padding: 12) {
        VStack(alignment: .leading, spacing: 10) {
          if !help.isEmpty {
            Text(help).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("timeline help")
          }
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            switch sending {
            case .sending: SecretsBadge(text: String(localized: "Sending"), tone: .busy)
            case .sent(let at): ActionStatusLine(Self.imported(sentAt: at, run: s.memory?.lastRun), probe: "timeline sent")
            case .failed(let e): Text(e).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
            case nil: EmptyView()
            }
            Spacer(minLength: 8)
            Button("Add Timeline Export…") { pickTimeline() }.disabled(upload == nil || sending == .sending)
          }
        }
      }
    }
  }

  private func pickTimeline() { picking = true }

  /// Sends the file picked (on the iPhone a file outside the app, read while its access is open).
  private func send(_ url: URL) {
    guard let upload else { return }
    sending = .sending
    Task {
      do {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try await upload(url)
        let at = Date()
        sending = .sent(at)
        // Followed until the import of it ends (its feed's next run), for up to ten minutes.
        for _ in 0..<120 {
          await editor.reload()
          if Self.imported(sentAt: at, run: editor.source.memory?.lastRun).settled { break }
          try? await Task.sleep(for: .seconds(5))
        }
      } catch {
        sending = .failed(PlainReason.of(error))
      }
    }
  }

  /// A sent export: going into memory since it was sent, until its feed's run after that ends with its result.
  static func imported(sentAt: Date, run: MemorySource.Run?) -> ActionStatus {
    guard let run, let at = run.at, at >= sentAt.addingTimeInterval(-1), !run.running else { return .running(since: sentAt) }
    return run.ok ? .done(at: at, result: run.message.isEmpty ? MemorySource.Request.noCount : PlainText.flow(run.message))
      : .failed(at: at, reason: ActionStatus.reason(run.reason ?? run.message))
  }

  private var notes: some View {
    InspectorSection("Notes") {
      VStack(alignment: .leading, spacing: 6) {
        ForEach(s.notesShown, id: \.self) { n in
          Text(PlainText.flow(n)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("source note")
        }
      }
    }
  }

  // MARK: removing

  /// At the bottom, apart from the rest: removing the source (or `other`'s namespaces) from memory.
  private var dangerZone: some View {
    VStack(alignment: .leading, spacing: Self.spacing) {
      Divider()
      InspectorSection("Remove from Memory") {
        if s.kind == .other {
          GraphCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
              ForEach(Array(s.removableNamespaces.enumerated()), id: \.element.id) { i, n in
                if i > 0 { Divider().padding(.leading, 12) }
                // Named by what is in it, never by its storage name.
                SourceRow(title: Self.groupTitle(n), detail: Self.namespaceDetail(n), probe: "namespace \(n.ns)") {
                  HStack(spacing: 10) {
                    SourceValue(text: GraphText.memories(n.episodes))
                    Button("Remove…", role: .destructive) {
                      removing = Removal(episodes: n.episodes, name: Self.groupTitle(n), namespaces: [n.ns])
                    }
                    .disabled(editor.sending || s.removing || editor.offline)
                  }
                }
              }
              actionLine(.remove)
            }
          }
        } else {
          GraphCard(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
              SourceRow(title: HealthWords.count(s.state) ?? GraphText.memories(s.state.count), detail: removeDetail, probe: "remove") {
                Button("Remove from Memory…", role: .destructive) { removing = Removal(episodes: s.state.count, name: name, namespaces: nil) }
                  .disabled(editor.sending || s.removing || editor.offline)
              }
              actionLine(.remove)
            }
          }
        }
      }
    }
  }

  private var removeDetail: String {
    // Never kept for later: removing needs the server there and then.
    editor.offline ? String(localized: "Removing needs a connection to your server.") : s.backup != nil ? String(localized: "The backup is kept: turning feeding back on feeds it all again.")
      : String(localized: "What it is fed from is kept.")
  }

  /// A group of memories outside the sources, by its first example: «Call summary: item 1».
  static func groupTitle(_ n: MemorySource.Namespace) -> String {
    n.examples.first.map { "«\($0)»" } ?? String(localized: "Memories from no source")
  }

  static func namespaceDetail(_ n: MemorySource.Namespace) -> String? {
    let parts = [n.examples.dropFirst().prefix(2).map { "«\($0)»" }.joined(separator: ", "), PlainText.flow(n.detail)].filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private var removeTitle: String {
    guard let r = removing else { return "" }
    return String(localized: "Remove \(r.episodes) memories of \(r.name)?")
  }

  private var removeMessage: String {
    guard let r = removing else { return "" }
    if r.namespaces != nil { return String(localized: "They belong to none of your sources, so nothing feeds them again.") }
    if s.backup != nil {
      return String(localized: "Feeding stops; the backup is kept. Turning feeding back on feeds it all again, which takes time and AI budget.")
    }
    return String(localized: "Feeding stops; what it is fed from is kept. Feeding it again takes time and AI budget.")
  }

  // MARK: pieces

  /// The state of [a] when it is the last action asked for (or one under way): queued, running, done or failed.
  @ViewBuilder private func actionLine(_ a: MemorySource.Action) -> some View {
    if let k = MemorySourcePending(source: s.id, action: a)?.kind, editor.isPending(k) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        SecretsBadge(text: String(localized: "Not sent yet"), tone: .off, probe: "action \(a.rawValue)")
        if editor.isUnsaved(k) {
          Text(Self.unsaved).font(.callout).foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("action \(a.rawValue) unsaved")
        } else {
          Text("It goes once your server can be reached.").font(.callout).foregroundStyle(SecretsBadge.quietText)
            .fixedSize(horizontal: false, vertical: true).contrastProbe("action \(a.rawValue) text")
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12).padding(.bottom, 9)
    } else if let k = MemorySourcePending(source: s.id, action: a)?.kind, editor.unconfirmed(k) != nil {
      // Sent, and the server's answer did not confirm it: it may have run. Never asked for again by itself.
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        SecretsBadge(text: String(localized: "Not confirmed"), tone: .warn, probe: "action \(a.rawValue)")
        Text(MemorySourcePending.mayHaveStartedDetail).font(.callout).foregroundStyle(SecretsBadge.quietText)
          .fixedSize(horizontal: false, vertical: true).contrastProbe("action \(a.rawValue) unconfirmed")
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 12).padding(.bottom, 9)
    } else if let r = s.outcome(a), r.active || s.lastAction?.action == a {
      // Queued, running since, done with its result or failed with its reason (ActionStatus), followed while it runs.
      ActionStatusLine(ActionStatus(r), probe: "action \(a.rawValue)")
        .padding(.horizontal, 12).padding(.bottom, 9)
    }
  }

  /// Why [a]'s button cannot be pressed now (nil: it can, or it is under way and its line says so).
  static func cannotRun(_ a: MemorySource.Action, _ s: MemorySource, offline: Bool) -> String? {
    if offline { return String(localized: "Needs a connection to your server.") }
    if s.removing { return String(localized: "Waits until the removal is done.") }
    switch a {
    case .feedNow:
      guard let m = s.memory, !m.canFeedNow else { return nil }
      return s.state.on == false ? String(localized: "Turn on feeding to feed it now.") : String(localized: "Your server has no way to feed it now.")
    case .backupNow:
      guard let b = s.backup, !b.canRunNow else { return nil }
      return !b.on ? (b.isSync ? String(localized: "Turn on syncing to sync it now.") : String(localized: "Turn on the backup to back it up now."))
        : String(localized: "Your server has no way to run it now.")
    case .remove: return nil
    }
  }

  /// The backup's schedule as the server says it, without its clock times (those are the server's zone, not this
  /// device's): "daily at 12:00" is "Daily". Nothing when there is no job; the feed's schedule is the state's.
  static func scheduled(_ s: String) -> String? { HealthWords.schedule(MemorySource.Backup(schedule: s)) }


  /// When it last ran; with no run yet, why: it is off, or its first run has not come.
  static func when(_ r: MemorySource.Run?, on: Bool? = nil) -> String {
    if let r, r.running { return String(localized: "Running now") }
    if let at = r?.at { return When.long(at) }
    return on == false ? String(localized: "Never: it is off") : String(localized: "Waiting for its first run")
  }

  static func failure(_ r: MemorySource.Run?) -> String? {
    guard let r, r.failed else { return nil }
    return r.message.isEmpty ? String(localized: "It failed.") : String(localized: "It failed: \(r.message)")
  }
}

/// A line of the sheet's cards: what it is (and a second line about it), and its switch, choice, value or button.
private struct SourceRow<Trailing: View>: View {
  let title: String
  var detail: String?
  var failed = false
  var monospaced = false
  let probe: String
  @ViewBuilder let trailing: Trailing

  var body: some View {
    #if os(iOS)
    // The iPhone: the title and its control on one line when both fit whole, else the control under the title (on the
    // SE, "Remember from" beside Everything | From a Date left the title a few letters a line); the second line under
    // both, at the card's width.
    VStack(alignment: .leading, spacing: 2) {
      ViewThatFits(in: .horizontal) {
        HStack(alignment: .center, spacing: 12) {
          titleText.fixedSize()
          Spacer(minLength: 8)
          trailing.fixedSize()
        }
        VStack(alignment: .leading, spacing: 8) {
          titleText.fixedSize(horizontal: false, vertical: true)
          trailing.fixedSize()
        }
      }
      detailText
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 12).padding(.vertical, 9)
    #else
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        titleText.fixedSize(horizontal: false, vertical: true)
        detailText
      }
      Spacer(minLength: 8)
      // Its switch, choice or button whole; the words beside it wrap instead.
      trailing.fixedSize()
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    #endif
  }

  private var titleText: some View {
    Text(title).font(monospaced ? .body.monospaced() : .body).contrastProbe("source \(probe)")
  }

  @ViewBuilder private var detailText: some View {
    if let detail {
      Text(detail).font(.callout).foregroundStyle(failed ? SecretsBadge.badText : SecretsBadge.quietText)
        .fixedSize(horizontal: false, vertical: true).contrastProbe("source \(probe) detail")
    }
  }
}

/// A value at a line's end, in the second rank's words.
private struct SourceValue: View {
  let text: String
  var body: some View {
    Text(text).font(.callout).monospacedDigit().foregroundStyle(SecretsBadge.quietText).lineLimit(1).fixedSize()
  }
}

/// A scope line's list (the groups left out, the folders fed): a short one as it is, a long one folded until asked for.
private struct ScopeItems: View {
  let items: [String]
  @State private var open = false
  /// Up to this many are listed as they are (Notes' two folders); more fold under "Which ones", as on Android (SCOPE_ITEMS).
  static let listed = 4
  var body: some View {
    if items.count <= Self.listed {
      VStack(alignment: .leading, spacing: 3) {
        ForEach(items, id: \.self) { Text($0).font(.callout).textSelection(.enabled).contrastProbe("scope item \($0)") }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      folded
    }
  }

  private var folded: some View {
    DisclosureGroup(isExpanded: $open) {
      VStack(alignment: .leading, spacing: 3) {
        ForEach(items, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.top, 4)
    } label: {
      Text("Which ones").font(.callout).foregroundStyle(SecretsBadge.quietText)
    }
  }
}

private struct GmailBackupAccounts: View {
  let choices: [MemorySource.Backup.Account]
  let sending: Bool
  let detail: (String) -> String?
  let update: (String, Bool) -> Void

  var body: some View {
    ForEach(choices, id: \.label) { account in
      Divider().padding(.leading, 12)
      SourceRow(title: account.email, detail: detail(account.label), probe: "accounts") {
        Toggle(account.email, isOn: Binding(get: { account.enabled }, set: { update(account.label, $0) }))
          .toggleStyle(.switch).labelsHidden().disabled(sending)
      }
    }
  }
}
