import SwiftUI
import SuslikKit

// feature: agents
struct AgentActivity: View {
  let bundle: AgentResults
  let showResult: (String) -> Void
  let undo: ((String) -> Void)?
  @State private var selected: String?
  @State private var expandedRuns: Set<String> = []

  var body: some View {
    let branches = bundle.branches
    let runs = bundle.runs ?? []
    LazyVStack(alignment: .leading, spacing: 14) {
      if !branches.isEmpty {
        AgentPanel {
          Label("Workers", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
          VStack(spacing: 0) {
            ForEach(Array(branches.enumerated()), id: \.element.id) { index, branch in
              worker(branch, following: branches.dropFirst(index + 1))
            }
          }
        }
      }
      if runs.isEmpty && branches.isEmpty {
        ContentUnavailableView("No runs yet", systemImage: "clock")
      }
      ForEach(runs) { run in
        let first = run.id == runs.first?.id
        let expanded = first != expandedRuns.contains(run.id)
        AgentPanel {
          Button {
            if expandedRuns.contains(run.id) { expandedRuns.remove(run.id) }
            else { expandedRuns.insert(run.id) }
          } label: {
            HStack {
              VStack(alignment: .leading, spacing: 4) {
                if let ts = run.startedAt {
                  Text(When.dateTime(Date(timeIntervalSince1970: ts))).font(.caption).foregroundStyle(.secondary)
                }
                Text(run.summary.isEmpty ? run.status.capitalized : run.summary)
                  .font(.headline).multilineTextAlignment(.leading)
              }
              Spacer()
              Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
          if expanded {
            let steps = run.steps ?? []
            if steps.isEmpty { Text("No steps reported yet").foregroundStyle(.secondary) }
            VStack(spacing: 0) {
              ForEach(steps.indices, id: \.self) { i in
                let step = steps[i]
                let last = i == steps.count - 1
                let active = last && run.status == "running"
                let key = run.id + "/" + String(step.id ?? i)
                node(key, symbol: symbol(step.kind), title: step.text,
                     caption: When.timeWithSeconds(Date(timeIntervalSince1970: step.ts)),
                     active: active, failed: step.kind == "error",
                     lines: BranchLines(incoming: i > 0, outgoing: !last)) {
                  Text(When.dateTime(Date(timeIntervalSince1970: step.ts))).foregroundStyle(.secondary)
                  if let item = step.itemId, bundle.items?.contains(where: { $0.id == item }) == true {
                    Button("View result") { showResult(item) }
                  }
                  if let url = step.link.flatMap(AgentResults.webLink) { Link("Source", destination: url) }
                  if let url = step.screenshot.flatMap(AgentResults.webLink) { Link("Screenshot", destination: url) }
                  if let rule = step.ruleId, let undo { Button("Undo rule") { undo(rule) } }
                }
              }
            }
          }
        }
      }
    }
  }

  private func symbol(_ kind: String?) -> String {
    switch kind {
    case "find": "magnifyingglass"
    case "skip": "arrow.turn.down.right"
    case "error": "exclamationmark.triangle"
    case "action": "bolt.fill"
    default: "circle.fill"
    }
  }

  private func worker(_ branch: AgentResults.Branch, following: ArraySlice<AgentResults.Branch>) -> some View {
    let w = branch.worker
    let name = w.title ?? ""
    let depth = min(branch.depth, 4)
    // Keep each ancestor's vertical line until its last child, including across nested branches.
    let continuing = (1...max(1, depth)).filter { level in
      level <= depth && following.first(where: { min($0.depth, 4) <= level }).map { min($0.depth, 4) == level } == true
    }
    let lines = BranchLines(outgoing: (following.first?.depth ?? 0) > depth && depth < 4,
                            depth: depth, continuing: continuing)
    return node("worker/" + w.id, symbol: "person.fill", title: name.isEmpty ? "Worker" : name,
                caption: w.status.capitalized, active: w.status == "running",
                failed: w.status == "failed", lines: lines) {
      if let step = w.step?.label, !step.isEmpty { Text(step) }
      if let n = w.stepCount { Text("\(n) steps").foregroundStyle(.secondary) }
      if let ts = w.startedAt { Text("Started \(When.clock(Date(timeIntervalSince1970: ts / 1000)))") }
      if let ts = w.endedAt { Text("Ended \(When.clock(Date(timeIntervalSince1970: ts / 1000)))") }
    }
  }

  private func node<Details: View>(_ key: String, symbol: String, title: String, caption: String,
                                   active: Bool, failed: Bool, lines: BranchLines,
                                   @ViewBuilder details: () -> Details) -> some View {
    let expanded = selected == key
    let color: Color = failed ? .red : active ? .green : .accentColor
    let indent = CGFloat(lines.depth) * 22
    return VStack(alignment: .leading, spacing: 6) {
      Button { selected = expanded ? nil : key } label: {
        HStack(alignment: .top, spacing: 9) {
          Image(systemName: symbol).font(.caption.bold()).foregroundStyle(color)
            .frame(width: 26, height: 26).background(color.opacity(0.13), in: Circle())
          VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
              if active { Circle().fill(.green).frame(width: 7, height: 7) }
              Text(caption).monospacedDigit()
              Spacer(minLength: 0)
              Image(systemName: expanded ? "chevron.up" : "chevron.down")
            }.font(.caption).foregroundStyle(.secondary)
            Text(title).lineLimit(expanded ? nil : 2).fixedSize(horizontal: false, vertical: true)
          }
        }.multilineTextAlignment(.leading).contentShape(Rectangle())
      }.buttonStyle(.plain)
      if expanded {
        VStack(alignment: .leading, spacing: 7, content: details)
          .font(.callout).buttonStyle(.borderless).padding(.leading, 35)
      }
    }
    .padding(9)
    .background((active ? Color.green : Color.accentColor).opacity(active ? 0.11 : expanded ? 0.07 : 0), in: .rect(cornerRadius: 12))
    .padding(.leading, indent)
    .padding(.vertical, 3)
    .background {
      lines.stroke(color.opacity(active ? 0.75 : 0.38), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        .allowsHitTesting(false)
    }
  }
}

private struct BranchLines: Shape {
  var incoming = false
  var outgoing = false
  var depth = 0
  var continuing: [Int] = []

  func path(in rect: CGRect) -> Path {
    var p = Path()
    let x = CGFloat(depth + 1) * 22
    if incoming {
      p.move(to: CGPoint(x: x, y: 0))
      p.addLine(to: CGPoint(x: x, y: 11))
    }
    if outgoing {
      p.move(to: CGPoint(x: x, y: 39))
      p.addLine(to: CGPoint(x: x, y: rect.height))
    }
    for level in continuing {
      let column = CGFloat(level) * 22
      p.move(to: CGPoint(x: column, y: 0))
      p.addLine(to: CGPoint(x: column, y: rect.height))
    }
    if depth > 0 {
      p.move(to: CGPoint(x: x - 22, y: 0))
      p.addLine(to: CGPoint(x: x - 22, y: 19))
      p.addQuadCurve(to: CGPoint(x: x - 16, y: 25), control: CGPoint(x: x - 22, y: 25))
      p.addLine(to: CGPoint(x: x - 14, y: 25))
    }
    return p
  }
}
