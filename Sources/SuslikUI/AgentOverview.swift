import SwiftUI
import SuslikKit

// feature: agents
struct AgentPanel<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    VStack(alignment: .leading, spacing: 12, content: content)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(14)
      .background(.background, in: .rect(cornerRadius: 16))
      .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.11)) }
      .contentShape(.rect(cornerRadius: 16))
  }
}

struct AgentIndexRow: View {
  let agent: PersonalAgent
  var body: some View {
    AgentPanel {
      HStack(spacing: 12) {
        Text(agent.emoji).font(.title2).frame(width: 44, height: 44)
          .background(.tint.opacity(0.09), in: .rect(cornerRadius: 13))
        VStack(alignment: .leading, spacing: 5) {
          Text(agent.title).font(.headline).fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 6) {
            Circle().fill(agent.state == "running" ? Color.green : .secondary).frame(width: 7, height: 7)
            Text(agent.state.capitalized)
            Text("· " + agent.frequency)
          }.font(.caption).foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        if let n = agent.counts?.new, n > 0 {
          Text("\(n) new").font(.caption.bold()).foregroundStyle(.tint)
            .padding(.horizontal, 8).padding(.vertical, 4).background(.tint.opacity(0.12), in: Capsule())
        }
        Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
      }
    }
  }
}

struct AgentInfo: View {
  let bundle: AgentResults
  let readOnly: Bool
  let edit: () -> Void
  let delete: () -> Void
  let showVersion: (String) -> Void

  var body: some View {
    let a = bundle.agent
    let budget = a.budget
    VStack(alignment: .leading, spacing: 14) {
      AgentPanel {
        HStack {
          Label("Task", systemImage: "scope").font(.headline)
          Spacer()
          if !readOnly && a.canEditTask {
            Button("Edit task", systemImage: "pencil", action: edit).buttonStyle(.bordered)
          }
        }
        AgentGoal(text: a.goal)
      }
      if !readOnly, let versions = bundle.revisions, !versions.isEmpty {
        AgentPanel {
          Label("Earlier versions", systemImage: "clock.arrow.circlepath").font(.headline)
          ForEach(versions) { version in
            Divider()
            Button { showVersion(version.id) } label: {
              HStack {
                VStack(alignment: .leading, spacing: 4) {
                  Text(version.title).font(.body.weight(.medium))
                  if let ts = version.createdAt {
                    Text(When.dateTime(Date(timeIntervalSince1970: ts))).font(.caption).foregroundStyle(.secondary)
                  }
                }
                Spacer()
                Text("\(version.counts?.items ?? 0) items").font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }
      }
      AgentPanel {
        Label("Schedule", systemImage: "calendar").font(.headline)
        AgentFact("Repeat", value: a.frequency)
        if let hours = a.schedule.activeHours { AgentFact("Active hours", value: hours.from + " – " + hours.to) }
        if let days = a.schedule.days { AgentFact("Days", value: days.map { $0.capitalized }.joined(separator: ", ")) }
        AgentFact("Time zone", value: a.schedule.timeZone ?? "Your current zone")
        if let date = a.ends?.date { AgentFact("End date", value: date) }
        if let condition = a.ends?.condition { AgentFact("Stop when", value: condition) }
        if let sources = a.sources, !sources.isEmpty {
          AgentFact("Sources", value: sources.map { $0.label }.joined(separator: ", "))
        }
      }
      AgentPanel {
        Label("Budget", systemImage: "chart.pie").font(.headline)
        if let total = budget.total, total > 0 {
          let ratio = min(1, max(0, budget.spentTotal / total))
          GeometryReader { proxy in
            Capsule().fill(.tint.opacity(0.13)).overlay(alignment: .leading) {
              Capsule().fill(.tint).frame(width: proxy.size.width * ratio)
            }
          }.frame(height: 7).accessibilityHidden(true)
        }
        AgentFact("Spent", value: budget.spentTotal.formatted(.currency(code: budget.currency)))
        if let total = budget.total { AgentFact("Limit", value: total.formatted(.currency(code: budget.currency))) }
        AgentFact("Today", value: budget.spentToday.formatted(.currency(code: budget.currency)))
        if let perDay = budget.perDay { AgentFact("Daily limit", value: perDay.formatted(.currency(code: budget.currency))) }
      }
      if !readOnly {
        Button("Delete agent", systemImage: "trash", role: .destructive, action: delete)
          .buttonStyle(.bordered)
      }
    }
  }
}


struct AgentGoal: View {
  let text: String
  @State private var expanded = false

  var needsDisclosure: Bool {
    text.count > 160 || text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).count > 3
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(text)
        .lineLimit(needsDisclosure && !expanded ? 3 : nil)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
      if needsDisclosure {
        Button { expanded.toggle() } label: {
          HStack(spacing: 5) {
            Text(expanded ? "Show less" : "Read more")
            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption)
          }
          .font(.callout.weight(.medium)).foregroundStyle(.tint)
          .frame(minHeight: 28).contentShape(Rectangle())
        }.buttonStyle(.plain)
      }
    }
  }
}

struct AgentFact: View {
  let label: String
  let value: String
  init(_ label: String, value: String) {
    self.label = label
    self.value = value
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(label).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      Text(value).multilineTextAlignment(.trailing).fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }
}
