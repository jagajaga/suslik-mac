import SwiftUI
import SuslikKit
import SuslikUI

// MARK: data health

// feature: graphs.debug, memory.page
/// "Is the database right?", on the Memory page: each source's freshness, everything Суслик has, the counts, and every
/// issue with its fix. No scroll view or title of its own: the page holds it, its parts beside the page's others.
struct DataHealthSection: View {
  @Bindable var sections: Sections
  @State private var kind = "all"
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
              ForEach(h.sources) { SourceCard(source: $0) }
            }
          }
        }
        .id(MemoryPart.health)
        if !h.catalog.isEmpty {
          InspectorSection("Everything Суслик Has") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
              ForEach(h.catalog) { CatalogCard(entry: $0) }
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

  private var confirmTitle: String {
    guard let c = confirming, case .pair(let a, let b) = c.issue.subject else { return "" }
    return c.action.kind == "merge" ? String(localized: "Are «\(a.name)» and «\(b.name)» the same person?")
      : String(localized: "Are «\(a.name)» and «\(b.name)» different people?")
  }

  private func totals(_ h: GraphHealth) -> String {
    var lines: [String] = []
    let t = h.totals
    let n = { (k: String) in (t[k] ?? 0).formatted() }
    lines.append(String(localized: "\(n("entities")) entities · \(n("facts")) facts · \(n("episodes")) episodes · \(n("namespaces")) chats and threads"))
    if let r = h.registry {
      lines.append(String(localized: "People: \((r["active"] ?? 0).formatted()) · merged \((r["merged"] ?? 0).formatted()) · \((r["pendingQuestions"] ?? 0).formatted()) questions waiting"))
    }
    if !h.dates.isEmpty {
      lines.append(String(localized: "Dates: \((h.dates["invalidBeforeValid"] ?? 0).formatted()) end before they start · \((h.dates["future"] ?? 0).formatted()) in the future · \((h.dates["undated"] ?? 0).formatted()) undated"))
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
    case .restarting: String(localized: "The graph is restarting. Try again in a few minutes.")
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

  var body: some View {
    GraphCard(padding: 12) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Text(entry.label).font(.headline).lineLimit(1).contrastProbe("catalog \(entry.id) name")
          Spacer(minLength: 4)
          SecretsBadge(text: statusText, tone: tone, probe: "catalog \(entry.id) status")
        }
        if let n = entry.note {
          Text(n).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("catalog \(entry.id) note")
        }
        if let w = entry.exportLastWrite {
          Text(String(localized: "Backup last wrote \(GraphText.day(w))") + (entry.exportWhere.map { " · " + $0 } ?? ""))
            .font(.caption).foregroundStyle(SecretsBadge.quietText).lineLimit(1)
        }
      }
    }
  }

  private var statusText: String {
    switch entry.status {
    case "stale": entry.inGraph ? String(localized: "Behind") : String(localized: "Not in the graph yet")
    case "manual": String(localized: "As written")
    case "off": String(localized: "Off")
    case "outside": String(localized: "Read directly")
    default: String(localized: "Up to date")
    }
  }

  /// The state as the page's other states are drawn (SecretsBadge): the system's orange and green words read under
  /// 4.5:1 on a light card.
  private var tone: SecretsBadge.Tone {
    switch entry.status {
    case "stale": .warn
    case "ok": .good
    default: .off
    }
  }
}

struct SourceCard: View {
  let source: GraphHealth.Source

  var body: some View {
    GraphCard(padding: 12) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: icon).foregroundStyle(.secondary).frame(width: 18)
          Text(GraphText.source(source.id, label: source.label)).font(.headline).lineLimit(1).contrastProbe("health \(source.id) name")
          Spacer(minLength: 4)
          status
        }
        if let n = source.newest {
          line(String(localized: "Newest data"), when(n, days: source.dataAgeDays))
        }
        if let w = source.lastWrite {
          // The backup's last write into the graph: not the import into memory (the Memory import card's).
          line(String(localized: "Last backup"), when(w, days: source.ageDays))
        }
        Text("\(source.episodes.formatted()) episodes · \(String(localized: "\(source.written7d) new this week"))")
          .font(.caption).foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("health \(source.id) counts")
      }
    }
  }

  private func line(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).foregroundStyle(SecretsBadge.quietText).contrastProbe("health \(source.id) \(label)")
      Spacer(minLength: 4)
      Text(value).monospacedDigit().lineLimit(1)
    }
    .font(.callout)
  }

  /// "Nov 11 · 8 days ago".
  private func when(_ iso: String, days: Double?) -> String {
    let day = GraphText.day(iso)
    guard let days else { return day }
    if days < 1 { return String(localized: "\(day) · today") }
    return String(localized: "\(day) · \(Int(days.rounded())) days ago")
  }

  @ViewBuilder private var status: some View {
    // As the page's other states (SecretsBadge): the system's orange and green words read under 4.5:1 on a light card.
    // Behind by how much its backup is ("8 days behind"); off: its module is off, nothing is expected from it.
    let (text, tone): (String, SecretsBadge.Tone) = switch source.status {
    case "stale": (source.dataAgeDays.map { $0 >= 1 ? String(localized: "\(Int($0.rounded())) days behind") : nil }.flatMap { $0 }
                   ?? String(localized: "Behind"), .warn)
    case "manual": (String(localized: "As written"), .off)
    case "off": (String(localized: "Off"), .off)
    default: (String(localized: "Up to date"), .good)
    }
    SecretsBadge(text: text, tone: tone, probe: "health \(source.id) status")
      .help(source.status == "manual" ? String(localized: "Written by hand or by Суслик, not by an import: never behind.") : "")
  }

  private var icon: String {
    switch source.id {
    case "telegram": "paperplane"
    case "groups": "person.3"
    case "email": "envelope"
    case "meetings": "waveform"
    case "assistant": "sparkles"
    case "location": "location"
    case "notes": "note.text"
    default: "tray"
    }
  }
}

/// An issue: how bad, what, why, and its fixes as buttons (one that cannot be done yet is greyed with the reason).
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
          Text(issue.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if let pending {
          Label(pending, systemImage: "arrow.triangle.2.circlepath").font(.callout).foregroundStyle(SecretsBadge.quietText)
            .contrastProbe("issue \(issue.id) pending")
        } else {
          FlowRow(spacing: 6) {
            ForEach(issue.actions) { a in
              Button(GraphText.action(a)) { act(a) }
                .disabled(!a.available || busy)
                .help(a.available ? help(a) : (a.why ?? String(localized: "Not possible yet")))
            }
            if busy { ProgressView().controlSize(.small) }
          }
          .controlSize(.small)
        }
        let why = issue.actions.filter { !$0.available }.compactMap(\.why)
        if !why.isEmpty {
          Text(why.joined(separator: " ")).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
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
