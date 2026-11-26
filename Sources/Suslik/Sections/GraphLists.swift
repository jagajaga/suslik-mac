import SwiftUI
import SuslikKit

// feature: graphs
/// Who is new in his life, who he drifted from, who he talks to now: three lists side by side (one at a time with a
/// switch where they do not fit), each person with a year of active days as bars.
struct PulsePage: View {
  @Bindable var sections: Sections
  @State private var width: CGFloat = 900
  @State private var only = "rising"

  private var model: GraphsModel { sections.graphs }
  private static let lists = ["rising", "fading", "lately"]

  var body: some View {
    Group {
      if let p = model.pulse.value {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            ForEach(p.lagging(), id: \.source) { lag in
              GraphCard(padding: 12) {
                Label {
                  Text("\(GraphText.source(lag.source)) data ends \(GraphText.day(lag.asOf)), so people you talk to there look quieter than they are.")
                    .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
              }
            }
            if width >= 820 {
              HStack(alignment: .top, spacing: 14) {
                ForEach(Self.lists, id: \.self) { list(p, $0) }
              }
            } else {
              Picker("", selection: $only) { ForEach(Self.lists, id: \.self) { Text(title($0)).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().frame(maxWidth: .infinity)
              list(p, only)
            }
            footer(p)
          }
          .padding(20)
          .frame(maxWidth: 1180)
          .frame(maxWidth: .infinity)
        }
      } else if let problem = model.pulse.problem {
        GraphProblemView(problem: problem, tab: .pulse, model: model)
      } else {
        ProgressView()
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .navigationTitle("Pulse")
    .navigationSubtitle(model.pulse.value.map { p in
      [String(localized: "\(p.rising.count) new"), String(localized: "\(p.fading.count) fading"), String(localized: "\(p.counts["lately"] ?? p.lately.count) lately")]
        .joined(separator: " · ")
    } ?? "")
    .task { await model.load(.pulse) }
  }

  private func title(_ list: String) -> String {
    switch list {
    case "rising": String(localized: "New in Your Life")
    case "fading": String(localized: "Drifting Away")
    default: String(localized: "Lately")
    }
  }

  private func icon(_ list: String) -> String {
    switch list {
    case "rising": "arrow.up.right"
    case "fading": "arrow.down.right"
    default: "clock"
    }
  }

  private func items(_ p: PulseAnswer, _ list: String) -> [PulseAnswer.Item] {
    switch list {
    case "rising": p.rising
    case "fading": p.fading
    default: p.lately
    }
  }

  private func list(_ p: PulseAnswer, _ list: String) -> some View {
    let rows = items(p, list)
    return GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          Image(systemName: icon(list)).foregroundStyle(list == "fading" ? Color.orange : list == "rising" ? Color.green : Color.secondary)
          Text(title(list)).font(.headline)
          Spacer()
          Text("\(rows.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        if rows.isEmpty {
          Text("Nobody here now.").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 14)
        }
        ForEach(rows) { item in
          Divider().padding(.leading, 14)
          PulseRow(item: item, list: list, months: p.months, model: model)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .top)
  }

  private func footer(_ p: PulseAnswer) -> some View {
    let parts = p.asOf.sorted { $0.key < $1.key }.map { "\(GraphText.source($0.key)) \(GraphText.day($0.value))" }
    return Text("Data up to: \(parts.joined(separator: " · ")). An active day is a day with a message, an email or a meeting with them.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }
}

struct PulseRow: View {
  let item: PulseAnswer.Item
  let list: String
  let months: [String]
  let model: GraphsModel
  @State private var hover = false

  var body: some View {
    Button { model.showPerson(item.id, name: item.name) } label: {
      HStack(alignment: .center, spacing: 10) {
        Badge(text: PeopleBook.initials(item.name), color: Badge.color(item.id), size: 28)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.name).lineLimit(1)
          Text(GraphText.why(item, list: list)).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .trailing, spacing: 3) {
          Sparkline(values: item.months, accent: list == "fading" ? .orange : list == "rising" ? .green : .accentColor)
            .frame(width: 72, height: 18)
            .help(sparkHelp)
          if let last = item.last { Text(GraphText.day(last)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 8)
      .background(hover ? Color.primary.opacity(0.05) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .contextMenu {
      Button("Show Their Network") { model.showPerson(item.id, name: item.name) }
      Button("How You Know Them") { model.showIntro(to: item.id, name: item.name) }
      if let l = item.link { Button("Open in People") { Sections.follow(l) } }
    }
  }

  /// "Dec: 11 · Jan: 9 · …" (active days a month), for the bars.
  private var sparkHelp: String {
    zip(months, item.months).map { m, v in "\(monthName(m)): \(v)" }.joined(separator: " · ")
  }

  private func monthName(_ ym: String) -> String {
    let p = ym.split(separator: "-").compactMap { Int($0) }
    guard p.count == 2, let d = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: 15)) else { return ym }
    return d.formatted(.dateTime.month(.abbreviated))
  }
}

/// A year of active days, a bar a month (the newest on the right), flat colours: nothing to band.
struct Sparkline: View {
  let values: [Int]
  var accent: Color = .accentColor

  var body: some View {
    Canvas { ctx, size in
      guard !values.isEmpty else { return }
      let top = Double(max(values.max() ?? 1, 4))
      let gap: CGFloat = 1.5
      let w = (size.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
      for (i, v) in values.enumerated() {
        let h = max(1.5, size.height * CGFloat(Double(v) / top))
        let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
        let recent = i >= values.count - 2
        ctx.fill(Path(roundedRect: r, cornerRadius: min(1.5, w / 2)),
                 with: .color(v == 0 ? Color.primary.opacity(0.12) : recent ? accent : accent.opacity(0.45)))
      }
    }
    .accessibilityLabel(Text(values.map(String.init).joined(separator: ", ")))
  }
}

// MARK: data health

// feature: graphs.debug
/// "Is the database right?": each source's freshness, the counts, and every issue with its fix.
struct HealthPage: View {
  @Bindable var sections: Sections
  @State private var kind = "all"
  @State private var renaming: (issue: GraphIssue, action: GraphIssue.Action)?
  @State private var newName = ""
  @State private var confirming: (issue: GraphIssue, action: GraphIssue.Action)?

  private var model: GraphsModel { sections.graphs }
  private var memory: MemoryImportFeed { .shared }
  /// The sources still off, to turn on from here (MemoryImportOptIns).
  private var optIns: some View {
    MemoryImportOptIns(sources: memory.optIns, backend: model.backend) { Task { await memory.refresh(model.backend) } }
  }

  var body: some View {
    Group {
      if let h = model.health.value {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            ForEach(h.shownWarnings, id: \.text) { w in
              GraphCard(padding: 12) {
                Label { Text(w.text).fixedSize(horizontal: false, vertical: true) } icon: {
                  Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
              }
            }
            // feature: memory.import
            if let m = memory.shown, m.state != .off {
              InspectorSection("Memory import") {
                GraphCard(padding: 12) {
                  VStack(alignment: .leading, spacing: 12) {
                    MemoryImportStatus(status: m)
                    if !memory.optIns.isEmpty { Divider(); optIns }
                  }
                }
              }
            } else if !memory.optIns.isEmpty {
              InspectorSection("Memory import") { GraphCard(padding: 12) { optIns } }
            }
            InspectorSection("Sources") {
              LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                ForEach(h.sources) { SourceCard(source: $0) }
              }
            }
            if !h.catalog.isEmpty {
              InspectorSection("Everything Суслик Has") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                  ForEach(h.catalog) { CatalogCard(entry: $0) }
                }
              }
            }
            InspectorSection("Totals") {
              Text(totals(h)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            issuesSection
          }
          .padding(20)
          .frame(maxWidth: 980, alignment: .leading)
          .frame(maxWidth: .infinity)
        }
      } else if let p = model.health.problem {
        GraphProblemView(problem: p, tab: .health, model: model)
      } else {
        ProgressView()
      }
    }
    .navigationTitle("Data Health")
    .navigationSubtitle(model.issues.value.map { String(localized: "\($0.count) issues") } ?? "")
    .task { await model.load(.health) }
    .task(id: model.store.session.token) { await memory.follow(model.backend, account: model.store.session.token) }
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
                  IssueRow(issue: issue, busy: model.fixing.contains(issue.id)) { act($0, issue) }
                }
              }
            }
          }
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
          Text(entry.label).font(.headline).lineLimit(1)
          Spacer(minLength: 4)
          Text(statusText).font(.caption.weight(.semibold)).foregroundStyle(statusColor)
        }
        if let n = entry.note { Text(n).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        if let w = entry.exportLastWrite {
          Text(String(localized: "Backup last wrote \(GraphText.day(w))") + (entry.exportWhere.map { " · " + $0 } ?? ""))
            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
    }
  }

  private var statusText: String {
    switch entry.status {
    case "stale": entry.inGraph ? String(localized: "Behind") : String(localized: "Not in the graph yet")
    case "manual": String(localized: "As written")
    case "outside": String(localized: "Read directly")
    default: String(localized: "Up to date")
    }
  }

  private var statusColor: Color {
    switch entry.status {
    case "stale": .orange
    case "ok": .green
    default: .secondary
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
          Text(GraphText.source(source.id, label: source.label)).font(.headline).lineLimit(1)
          Spacer(minLength: 4)
          status
        }
        if let n = source.newest {
          line(String(localized: "Newest data"), when(n, days: source.dataAgeDays))
        }
        if let w = source.lastWrite {
          line(String(localized: "Last import"), when(w, days: source.ageDays))
        }
        Text("\(source.episodes.formatted()) episodes · \(String(localized: "\(source.written7d) new this week"))")
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
  }

  private func line(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(label).foregroundStyle(.secondary)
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
    let (text, color): (String, Color) = switch source.status {
    case "stale": (String(localized: "Behind"), .orange)
    case "manual": (String(localized: "As written"), .secondary)
    default: (String(localized: "Up to date"), .green)
    }
    Text(text).font(.caption.weight(.semibold)).foregroundStyle(color)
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
  let act: (GraphIssue.Action) -> Void

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Circle().fill(color).frame(width: 8, height: 8).padding(.top, 6).help(severity)
      VStack(alignment: .leading, spacing: 6) {
        Text(GraphText.title(issue)).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        if !issue.detail.isEmpty {
          Text(issue.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        FlowRow(spacing: 6) {
          ForEach(issue.actions) { a in
            Button(GraphText.action(a)) { act(a) }
              .disabled(!a.available || busy)
              .help(a.available ? help(a) : (a.why ?? String(localized: "Not possible yet")))
          }
          if busy { ProgressView().controlSize(.small) }
        }
        .controlSize(.small)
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
    case "open": a.link.map { DeepLink(string: $0) != nil ? String(localized: "Open it in Suslik") : $0 } ?? ""
    default: ""
    }
  }
}
