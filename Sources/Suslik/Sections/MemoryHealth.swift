import SwiftUI
import SuslikKit
import SuslikUI

// MARK: data health

// feature: graphs.debug, memory.page
/// "Is the database right?", on the Memory page: each source's freshness, everything Суслик has, the counts, and every
/// issue with its fix. No scroll view or title of its own: the page holds it, its parts beside the page's others.
struct DataHealthSection: View {
  @Bindable var sections: Sections
  /// Each source's setup (feature: memory.sources): a card with one opens its sheet; nil (a server without it, 501)
  /// leaves the cards as they were, read-only.
  var setup: MemorySourceList?
  /// The kept answer and the changes made offline: a sheet sends through it and keeps what it cannot send yet.
  var cache: MemorySourceCache?
  /// The tallest a source's sheet scrolls to: it fits the window.
  var sheetHeight: CGFloat = 600
  @State private var kind = "all"
  @State private var sheet: SourceSheetID?
  @State private var renaming: (issue: GraphIssue, action: GraphIssue.Action)?
  @State private var newName = ""
  @State private var confirming: (issue: GraphIssue, action: GraphIssue.Action)?

  private var model: GraphsModel { sections.graphs }

  var body: some View {
    VStack(alignment: .leading, spacing: MemoryPage.spacing) {
      if let h = model.health.value {
        InspectorSection("Data Health") {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(h.shownWarnings, id: \.text) { w in
              GraphCard(padding: 12) {
                Label { Text(w.text).fixedSize(horizontal: false, vertical: true) } icon: {
                  Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
              }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
              ForEach(h.sources) { src in
                let set = setup?.source(for: src, catalog: h.catalog)
                opening(set) { lit in SourceCard(source: src, state: set?.state, unconnected: set.flatMap(MemorySourceStates.unconnected), lit: lit) }
              }
            }
          }
        }
        .id(MemoryPart.health)
        if !h.catalog.isEmpty {
          InspectorSection("Everything Suslik Has") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
              ForEach(h.catalog) { e in
                let set = setup?[e.id]
                opening(set) { lit in CatalogCard(entry: e, state: set?.state, unconnected: set.flatMap(MemorySourceStates.unconnected), lit: lit) }
              }
            }
          }
        }
        InspectorSection("Totals") {
          Text(totals(h)).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            .contrastProbe("health totals")
        }
        issuesSection
      } else {
        InspectorSection("Data Health") {
          if let p = model.health.problem {
            HStack(spacing: 10) {
              Label(Self.say(p), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
              Spacer(minLength: 8)
              Button("Try Again") { Task { await model.loadHealth(force: true) } }
            }
          } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        .id(MemoryPart.health)
      }
    }
    .sheet(item: $sheet) { item in
      MemorySourceSheet(editor: item.editor, upload: upload, maxHeight: sheetHeight) { sheet = nil }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikShow)) { n in
      // "memory-source:<id>" (the demo captures): its sheet as a click on its card opens it.
      guard let t = n.object as? String else { return }
      if t == "dismiss" { sheet = nil }
      if t.hasPrefix("memory-source:"), let s = setup?[String(t.dropFirst("memory-source:".count))] { open(s) }
    }
    .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Name", text: $newName)
      Button("Rename") {
        guard let r = renaming else { return }
        let name = newName
        Task { await model.perform(r.action, on: r.issue, input: name) }
      }
      .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The name Суслик uses for them everywhere.")
    }
    .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
      if let c = confirming {
        Button(GraphText.action(c.action)) { Task { await model.perform(c.action, on: c.issue) } }
        Button("Cancel", role: .cancel) {}
      }
    } message: {
      Text(confirming?.action.kind == "merge" ? String(localized: "Their records become one: names, contacts and history together.")
           : String(localized: "Суслик stops asking whether they are one person."))
    }
  }

  /// [card], opening [source]'s setup when it has one: a click anywhere on it, lit under the pointer.
  @ViewBuilder private func opening<Card: View>(_ source: MemorySource?, @ViewBuilder card: @escaping (Bool) -> Card) -> some View {
    if let source {
      OpensSetup(name: HealthWords.name(source), open: { open(source) }, card: card)
    } else {
      card(false)
    }
  }

  private func open(_ s: MemorySource) {
    sheet = SourceSheetID(editor: MemorySourceEditor(source: s, backend: sections.backend, cache: cache))
  }

  /// A Timeline export sent as a chat's attachment is (POST /api/v1/uploads): the host's location feeder takes it.
  private var upload: (URL) async throws -> Void {
    let backend = sections.backend
    return { url in _ = try await backend.upload(fileURL: url, mimeType: "application/json") }
  }

  private var confirmTitle: String {
    guard let c = confirming, case .pair(let a, let b) = c.issue.subject else { return "" }
    return c.action.kind == "merge" ? String(localized: "Are «\(a.name)» and «\(b.name)» the same person?")
      : String(localized: "Are «\(a.name)» and «\(b.name)» different people?")
  }

  private func totals(_ h: GraphHealth) -> String {
    var lines: [String] = []
    let t = h.totals
    // A count the server did not send is not known: "—", never a 0 that reads as "none".
    let n = { (k: String) in t[k].map { $0.formatted() } ?? "—" }
    lines.append(String(localized: "\(n("episodes")) memories · \(n("entities")) people, places and things · \(n("facts")) facts · \(n("namespaces")) chats and threads"))
    if let r = h.registry {
      let m = { (k: String) in r[k].map { $0.formatted() } ?? "—" }
      lines.append(String(localized: "People: \(m("active")) · \(m("merged")) joined as duplicates · \(m("pendingQuestions")) questions for you"))
    }
    if !h.dates.isEmpty {
      let d = { (k: String) in h.dates[k].map { $0.formatted() } ?? "—" }
      lines.append(String(localized: "Dates: \(d("invalidBeforeValid")) end before they start · \(d("future")) in the future · \(d("undated")) undated"))
    }
    return lines.joined(separator: "\n")
  }

  // MARK: issues

  @ViewBuilder private var issuesSection: some View {
    if let issues = model.issues.value {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Issues").font(.title3.weight(.semibold))
          Text("\(issues.count)").font(.title3.monospacedDigit()).foregroundStyle(.secondary)
          Spacer()
          Picker("Show", selection: $kind) {
            Text("All").tag("all")
            Divider()
            ForEach(issues.byKind, id: \.kind) { g in Text("\(GraphText.kindTitle(g.kind)) (\(g.items.count))").tag(g.kind) }
          }
          .fixedSize()
        }
        if let e = model.fixError {
          Label(e, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout)
        }
        if !model.waiting.isEmpty {
          // Made offline: taken here, sent once the server can be reached (a note, never a spinner).
          Label(String(localized: "Waiting to sync: \(model.waiting.count). Sent when the server can be reached."), systemImage: "arrow.triangle.2.circlepath")
            .foregroundStyle(SecretsBadge.quietText).font(.callout).contrastProbe("issues waiting")
        }
        if issues.items.isEmpty {
          Label("Nothing to fix", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
        ForEach(issues.byKind.filter { kind == "all" || $0.kind == kind }, id: \.kind) { group in
          VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(GraphText.kindTitle(group.kind)).font(.headline)
              Text("\(group.items.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(GraphText.kindHelp(group.kind)).font(.callout).foregroundStyle(.secondary)
            GraphCard(padding: 0) {
              VStack(alignment: .leading, spacing: 0) {
                ForEach(group.items) { issue in
                  if issue.id != group.items.first?.id { Divider().padding(.leading, 30) }
                  IssueRow(issue: issue, busy: model.fixing.contains(issue.id), pending: pendingText(issue.id)) { act($0, issue) }
                }
              }
            }
          }
          .id("issues:" + group.kind)
        }
      }
    } else if let p = model.issues.problem {
      Label(Self.say(p), systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
    } else {
      ProgressView().frame(maxWidth: .infinity)
    }
  }

  static func say(_ p: GraphProblem) -> String {
    switch p {
    case .failed(let m), .offline(let m), .other(let m), .unknownPerson(let m), .ambiguous(let m, _): m
    case .restarting: String(localized: "Memory is restarting. Try again in a few minutes.")
    case .notOwner: String(localized: "Only the owner can see this.")
    case .notSetUp: String(localized: "Graphs are not set up on this server")
    }
  }

  /// A fix taken here and not confirmed yet, as its row says it: "Not a Person · waiting to sync".
  private func pendingText(_ id: String) -> String? {
    guard let kind = model.pending[id] else { return nil }
    let what = GraphText.action(GraphIssue.Action(kind: kind, label: kind))
    return model.waiting.contains(id) ? String(localized: "\(what) · waiting to sync, sent when the server can be reached")
      : String(localized: "\(what) · sending")
  }

  private func act(_ a: GraphIssue.Action, _ issue: GraphIssue) {
    switch a.kind {
    case "rename":
      newName = a.body["name"] ?? ""
      renaming = (issue, a)
    case "merge", "different": confirming = (issue, a)
    default: Task { await model.perform(a, on: issue) }
    }
  }
}

/// One source of the graph: is it up to date, its newest data, its last import, how much there is.
/// One source the bot has: whether it is in the graph, how far back, and when its export last wrote.
struct CatalogCard: View {
  let entry: GraphHealth.CatalogEntry
  /// Its source's state (SourceState), the one every screen reads; nil: an entry the sources list does not have, said
  /// by data health's own status.
  var state: SourceState?
  /// The service it comes from, when that is not connected (HealthWords.badge).
  var unconnected: String? = nil
  /// Under the pointer, opening its setup.
  var lit = false

  var body: some View {
    GraphCard(padding: 12, lit: lit) {
      VStack(alignment: .leading, spacing: 6) {
        // One layout for every card: its name, then its state on a line of its own.
        Text(HealthWords.name(entry.id, label: entry.label)).font(.headline).lineLimit(1).contrastProbe("catalog \(entry.id) name")
        let b = state.map { HealthWords.badge($0, reading: MemorySourceStates.reading(entry.id), unconnected: unconnected) }
          ?? HealthWords.status(entry.status, inGraph: entry.inGraph, id: entry.id)
        SecretsBadge(text: b.text, tone: b.tone, probe: "catalog \(entry.id) status", wraps: true).help(state.map(HealthWords.help) ?? "")
        if let n = entry.note {
          Text(PlainText.flow(n)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("catalog \(entry.id) note")
        }
        if let w = entry.exportLastWrite {
          // Its export (a copy in his notes, or the file his phone sends), never a folder path.
          Text(entry.exportWhere?.hasPrefix("vault/") == true ? String(localized: "Last copied to your notes \(GraphText.day(w))")
               : String(localized: "Last export received \(GraphText.day(w))"))
            .font(.caption).foregroundStyle(SecretsBadge.quietText).lineLimit(1)
        }
        GoogleSetupOffer(id: entry.id)
      }
    }
  }

}

/// A Data health card that opens its source's setup (feature: memory.sources): a click anywhere on it, the card a shade
/// darker under the pointer, as a button for VoiceOver.
struct OpensSetup<Card: View>: View {
  let name: String
  let open: () -> Void
  @ViewBuilder let card: (Bool) -> Card
  @State private var hovering = false

  var body: some View {
    Button(action: open) { card(hovering).contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .help(String(localized: "Set Up \(name)…"))
      .accessibilityHint(Text("Opens its setup"))
  }
}

/// An issue: how bad, what, why, and its fixes as buttons (one that cannot be done yet is no button: its reason is a
/// plain line).
struct IssueRow: View {
  let issue: GraphIssue
  let busy: Bool
  /// Its fix, taken and not confirmed yet: said instead of the fixes (no spinner).
  var pending: String? = nil
  let act: (GraphIssue.Action) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Circle().fill(color).frame(width: 8, height: 8).padding(.top, 6).help(severity)
      VStack(alignment: .leading, spacing: 6) {
        Text(GraphText.title(issue)).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if !issue.detail.isEmpty {
          Text(PlainText.flow(issue.detail)).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if let pending {
          Label(pending, systemImage: "arrow.triangle.2.circlepath").font(.callout).foregroundStyle(SecretsBadge.quietText)
            .contrastProbe("issue \(issue.id) pending")
        } else {
          FlowRow(spacing: 6) {
            // Only what can be done is a button; what cannot is the plain line below, never a greyed button.
            ForEach(IssueRow.buttons(issue)) { a in
              Button(GraphText.action(a)) { act(a) }
                .disabled(busy)
                .help(help(a))
            }
            if busy { ProgressView().controlSize(.small) }
          }
          .controlSize(.small)
        }
        if let why = IssueRow.notPossible(issue) {
          Text(why).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("issue \(issue.id) not possible")
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
  }

  /// The fixes drawn as buttons: those this app can carry out now. An action the server marks unavailable (naming a
  /// group, 5 Dec 2026) is not a button at all: a button that cannot be pressed reads as broken.
  static func buttons(_ issue: GraphIssue) -> [GraphIssue.Action] { issue.actions.filter(\.available) }

  /// Why the other fixes cannot be done, as whole sentences ("Only the web People page can name a group for now."); nil
  /// when there is nothing to say.
  static func notPossible(_ issue: GraphIssue) -> String? {
    let lines = issue.actions.filter { !$0.available }.compactMap { a -> String? in
      let t = PlainText.flow(a.why ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard let first = t.first else { return nil }
      let s = first.uppercased() + t.dropFirst()
      return s.last.map { ".!?…".contains($0) } == true ? s : s + "."
    }
    return lines.isEmpty ? nil : lines.joined(separator: " ")
  }

  private var color: Color { issue.severity == "high" ? .red : issue.severity == "medium" ? .orange : .secondary }

  private var severity: String {
    switch issue.severity {
    case "high": String(localized: "Important")
    case "medium": String(localized: "Worth a look")
    default: String(localized: "Minor")
    }
  }

  private func help(_ a: GraphIssue.Action) -> String {
    switch a.kind {
    case "ask": String(localized: "A new chat with the question written for you: read it and send it yourself.")
    case "not_person": String(localized: "A bot, a channel, a group or junk: it leaves your people, graphs and suggestions for good. Ask Суслик to undo it.")
    case "open": a.link.map { DeepLink(string: $0) != nil ? String(localized: "Open it in Suslik") : $0 } ?? ""
    default: ""
    }
  }
}
