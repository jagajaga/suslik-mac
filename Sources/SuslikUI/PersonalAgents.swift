import SwiftUI
import Charts
import SuslikKit

// feature: agents
public struct AgentsEntry: View {
  let client: GatewayClient
  let store: Store
  let open: (Int64) -> Void
  @State private var showing = false
  @State private var agents: [PersonalAgent]?
  @State private var error: String?
  @State private var creating = false

  public init(client: GatewayClient, store: Store, open: @escaping (Int64) -> Void) {
    self.client = client
    self.store = store
    self.open = open
  }

  public var body: some View {
    Button { showing = true } label: {
      Label("Agents", systemImage: "sparkle.magnifyingglass")
    }
    .badge(agents?.count ?? 0)
    .task { await load() }
    .sheet(isPresented: $showing) {
      NavigationStack {
        List {
          if let error {
            Text(error)
            Button("Retry") { Task { await load() } }
          } else if let agents {
            if agents.isEmpty {
              ContentUnavailableView("No agents yet", systemImage: "clock",
                description: Text("Start a chat and describe what to watch, how often and when to stop."))
            }
            ForEach(agents) { agent in
              NavigationLink {
                AgentPage(client: client, id: agent.id) { id in showing = false; open(id) }
              } label: {
                VStack(alignment: .leading, spacing: 5) {
                  Text("\(agent.emoji) \(agent.title)").font(.headline)
                  Text(agent.goal).lineLimit(2)
                  Text("\(agent.state.capitalized) · Every \(agent.schedule.everyMinutes) min · \(agent.counts?.new ?? 0) new")
                    .font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 6)
              }
            }
          } else { ProgressView() }
        }
        .navigationTitle("Agents")
        .task { await load() }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Close") { showing = false } }
          ToolbarItem(placement: .primaryAction) {
            Button("New agent") {
              creating = true
              Task {
                defer { creating = false }
                if let chat = await store.newChat() {
                  if store.drafts[chat.id] == nil {
                    store.drafts.set(ChatDraft(text: "Create a personal agent to "), for: chat.id)
                  }
                  showing = false
                  open(chat.id)
                }
                else { error = "Could not create a chat." }
              }
            }.disabled(creating)
          }
        }
      }
      #if os(macOS)
      .frame(minWidth: 720, idealWidth: 890, minHeight: 480, idealHeight: 640)
      #endif
    }
  }

  private func load() async {
    do { agents = try await client.personalAgents(); error = nil }
    catch { if !Task.isCancelled { self.error = PlainReason.of(error) } }
  }
}

private struct AgentPage: View {
  let client: GatewayClient
  let id: String
  let open: (Int64) -> Void
  @State private var bundle: AgentResults?
  @State private var section = 0
  @State private var problem: String?
  @State private var reconnecting = false
  @State private var busy = false
  @State private var comparing = false
  @State private var editing = false
  @State private var goal = ""
  @State private var stopping = false
  @State private var detail: String?
  @State private var revision = 0

  var body: some View {
    VStack {
      if let bundle {
        header(bundle.agent)
        Picker("Section", selection: $section) {
          Text("Results").tag(0)
          #if os(iOS)
          Text("Stream").tag(1)
          #endif
          Text("Info").tag(2)
        }.pickerStyle(.segmented).padding(.horizontal)
        #if os(macOS)
        HSplitView {
          content(bundle).frame(minWidth: 340)
          stream(bundle).frame(minWidth: 270)
        }
        #else
        content(bundle)
        #endif
      } else if let problem { Text(problem).padding() }
      else { ProgressView() }
      if reconnecting { Text("Reconnecting…").foregroundStyle(.secondary) }
      if let problem, bundle != nil { Text(problem).foregroundStyle(.red).padding() }
    }
    .navigationTitle(bundle?.agent.title ?? "Agent")
    .task {
      while !Task.isCancelled {
        do {
          try await refresh()
          let cursor = (bundle?.runs ?? []).flatMap { $0.steps ?? [] }.compactMap { $0.id }.max() ?? 0
          try await client.watchAgent(id, after: cursor) { try await refresh() }
        } catch { reconnecting = true; if bundle == nil { problem = PlainReason.of(error) } }
        try? await Task.sleep(for: .seconds(5))
      }
    }
    .sheet(isPresented: Binding(get: { detail != nil }, set: { if !$0 { detail = nil } })) {
      if let bundle, let item = bundle.items?.first(where: { $0.id == detail }) {
        NavigationStack {
          List {
            MediaGallery(items: item.gallery(bundle.agent))
            fields(item, bundle.agent)
            ForEach(item.history.indices, id: \.self) { i in Text(item.history[i].text ?? "").font(.caption) }
            actions(item, bundle.agent)
            if let problem { Text(problem).foregroundStyle(.red) }
          }
          .navigationTitle("Result")
          .toolbar { Button("Done") { detail = nil } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 440)
        #endif
      } else { Button("Close") { detail = nil } }
    }
    .sheet(isPresented: $comparing) {
      if let b = bundle {
        VStack {
          ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
              ForEach(b.agent.fields, id: \.key) { field in
                GridRow {
                  Text(field.label).font(.headline)
                  ForEach(b.items ?? []) { item in
                    Text(item.fields[field.key]?.display ?? "—").frame(maxWidth: 180, alignment: .leading)
                  }
                }
              }
            }.padding()
          }
          Button("Done") { comparing = false }.padding()
        }
        #if os(macOS)
        .frame(minWidth: 540, minHeight: 420)
        #endif
      }
    }
    .alert("Edit goal", isPresented: $editing) {
      TextField("Goal", text: $goal)
      Button("Cancel", role: .cancel) {}
      Button("Save") { perform(.edit, ["goal": goal]) }
        .disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || goal.count > 4000)
    }
    .confirmationDialog("Stop this agent permanently?", isPresented: $stopping) {
      Button("Stop", role: .destructive) { perform(.stop) }
    }
  }

  private func refresh() async throws {
    let before = revision
    let value = try await client.agentResults(id)
    guard before == revision, !busy else { return }
    if bundle == nil {
      problem = nil
      if value.agent.state == "draft" { section = 2 }
    }
    bundle = value
    reconnecting = false
  }

  private func perform(_ command: GatewayClient.AgentCommand, _ body: [String: String] = [:]) {
    guard !busy else { return }
    revision += 1
    busy = true
    problem = nil
    Task {
      defer { busy = false; revision += 1 }
      do {
        bundle = try await client.agentResults(id, command: command, body: body)
        if command == .action {
          detail = nil
          if let item = bundle?.items?.first(where: { $0.id == body["item"] }),
             let agent = bundle?.agent, let chat = agent.chatId,
             ((agent.actions ?? []) + item.actions).contains(where: { $0.id == body["action"] && $0.kind == "act" }) {
            open(chat)
          }
        }
      } catch { problem = PlainReason.of(error) }
    }
  }

  private func header(_ agent: PersonalAgent) -> some View {
    VStack {
      Text(agent.state.capitalized + (agent.pauseReason.map { " · " + $0 } ?? ""))
        .font(.subheadline.bold())
      Text("Spent \(agent.budget.spentTotal.formatted(.currency(code: agent.budget.currency)))").font(.caption)
      if let ts = agent.nextRunAt { Text("Next run \(When.dateTime(Date(timeIntervalSince1970: ts)))").font(.caption) }
      HStack {
        switch agent.state {
        case "draft": Button("Start") { perform(.start) }
        case "running":
          Button("Pause") { perform(.pause) }
          Button("Run now") { perform(.run) }
        case "paused": Button("Resume") { perform(.resume) }
        default: EmptyView()
        }
        if ["draft", "paused"].contains(agent.state) {
          Button("Edit") { goal = agent.goal; editing = true }
        }
        if let chat = agent.askChatID { Button("Ask") { open(chat) } }
        if ["paused", "running"].contains(agent.state) {
          Button("Stop", role: .destructive) { stopping = true }
        }
      }.buttonStyle(.bordered).disabled(busy)
    }.padding(.horizontal)
  }

  @ViewBuilder private func content(_ b: AgentResults) -> some View {
    if section == 2 {
      List {
        Text(b.agent.goal)
        Text("Every \(b.agent.schedule.everyMinutes) minutes")
        if let hours = b.agent.schedule.activeHours {
          LabeledContent("Active hours", value: hours.from + " – " + hours.to)
        }
        if let days = b.agent.schedule.days { Text(days.map { $0.capitalized }.joined(separator: ", ")) }
        LabeledContent("Time zone", value: b.agent.schedule.timeZone ?? "Your current zone")
        if let date = b.agent.ends?.date { LabeledContent("End date", value: date) }
        if let condition = b.agent.ends?.condition { LabeledContent("Stop when", value: condition) }
        if let sources = b.agent.sources, !sources.isEmpty {
          LabeledContent("Sources", value: sources.map { $0.label }.joined(separator: ", "))
        }
        let budget = b.agent.budget
        if let perDay = budget.perDay { LabeledContent("Daily limit", value: perDay.formatted(.currency(code: budget.currency))) }
        LabeledContent("Today", value: budget.spentToday.formatted(.currency(code: budget.currency)))
        LabeledContent("Spent", value: budget.spentTotal.formatted(.currency(code: budget.currency)))
        if let total = budget.total { LabeledContent("Budget", value: total.formatted(.currency(code: budget.currency))) }
      }
    } else if section == 1 { stream(b) }
    else {
      List {
        if b.items?.contains(where: { $0.unread == true }) == true {
          Button("Mark all as read") { perform(.read) }.disabled(busy)
        }
        if b.items?.isEmpty ?? true { Text("No results yet").foregroundStyle(.secondary) }
        ForEach(b.items ?? []) { item in
          VStack(alignment: .leading, spacing: 9) {
            MediaGallery(items: item.gallery(b.agent))
            Button { detail = item.id } label: {
              AgentCard(agent: b.agent, item: item)
            }.buttonStyle(.plain)
            actions(item, b.agent)
          }.padding(.vertical, 8)
        }
      }
    }
  }

  private func fields(_ item: AgentResults.Item, _ agent: PersonalAgent) -> some View {
    ForEach(agent.fields, id: \.key) { field in
      if let value = item.fields[field.key], value.images.isEmpty {
        LabeledContent(field.label) {
          if let link = value.link { Link(value.display, destination: link) }
          else { Text(value.display).textSelection(.enabled) }
        }
      }
    }
  }

  private func actions(_ item: AgentResults.Item, _ agent: PersonalAgent) -> some View {
    AgentActionBar(agent: agent, item: item, show: { detail = item.id }, compare: {
      detail = nil
      comparing = true
    }) { body in
      perform(.action, body)
    }.disabled(busy)
  }

  private func stream(_ b: AgentResults) -> some View {
    List {
      if b.runs?.isEmpty ?? true { Text("No runs yet").foregroundStyle(.secondary) }
      ForEach(b.runs ?? []) { run in
        Section(run.summary.isEmpty ? run.status : run.summary) {
          ForEach(Array((run.steps ?? []).enumerated()), id: \.offset) { _, step in
            VStack(alignment: .leading, spacing: 5) {
              Text(When.time(Date(timeIntervalSince1970: step.ts))).font(.caption).foregroundStyle(.secondary)
              Text(step.text)
              if let item = step.itemId { Button("View result") { detail = item } }
              if let url = step.link.flatMap(AgentResults.webLink) { Link("Source", destination: url) }
              if let url = step.screenshot.flatMap(AgentResults.webLink) { Link("Screenshot", destination: url) }
              if let rule = step.ruleId { Button("Undo rule") { perform(.undo, ["rule": rule]) }.disabled(busy) }
            }.buttonStyle(.borderless)
          }
        }
      }
    }
  }
}

struct AgentCard: View {
  let agent: PersonalAgent
  let item: AgentResults.Item

  var body: some View {
    let layout = agent.layouts.first { $0.id == item.layout } ?? agent.layouts.first
    let title = layout?.titleField ?? agent.fields.first?.key ?? ""
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(item.fields[title]?.display ?? item.status).font(.headline)
        Spacer()
        Image(systemName: "chevron.right").foregroundStyle(.secondary)
      }
      if let key = layout?.subtitleField, let subtitle = item.fields[key] { Text(subtitle.display) }
      if let key = layout?.primaryField, let price = item.fields[key] {
        Text(price.display).font(.title3.bold())
      }
      if layout?.type == "checklist" {
        Image(systemName: item.status == layout?.doneStatus ? "checkmark.circle.fill" : "circle")
      }
      let keys = layout?.metaFields ?? layout?.columns ?? []
      ForEach(keys, id: \.self) { key in
        if let value = item.fields[key] {
          LabeledContent(agent.fields.first(where: { $0.key == key })?.label ?? key, value: value.display)
            .font(.caption)
        }
      }
      if layout?.type == "tracker" {
        ForEach(layout?.series ?? [], id: \.field) { series in
          if let points = item.points?[series.field], !points.isEmpty {
            Text(item.fields[series.field]?.display ?? series.field).font(.subheadline.bold())
            Chart {
              ForEach(points.indices, id: \.self) { i in
                LineMark(x: .value("Time", Date(timeIntervalSince1970: points[i].ts)),
                         y: .value("Value", points[i].value))
              }
              if let limit = layout?.threshold {
                RuleMark(y: .value("Limit", limit.value)).foregroundStyle(.orange)
              }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXAxis(.hidden)
            .frame(height: 104)
            if let first = points.first, let last = points.last {
              HStack {
                Text(When.date(Date(timeIntervalSince1970: first.ts)))
                Spacer()
                Text(When.date(Date(timeIntervalSince1970: last.ts)))
              }.font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      Text(item.status.capitalized).foregroundStyle(.secondary).font(.caption)
    }.contentShape(Rectangle())
  }
}

struct AgentActionBar: View {
  let agent: PersonalAgent
  let item: AgentResults.Item
  let show: () -> Void
  let compare: () -> Void
  let perform: ([String: String]) -> Void
  @Environment(\.openURL) private var openURL
  @State private var asking: PersonalAgent.Action?
  @State private var text = ""

  var body: some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 135))], alignment: .leading) {
      ForEach((agent.actions ?? []) + item.actions) { action in
        if agent.permissions.contains(action.kind) {
          if action.kind == "look" {
            let command = action.lookCommand(item: item.id)
            if action.payload?.compare == true {
              Button(action.label) {
                if let command { perform(command) }
                compare()
              }
            } else if let key = action.payload?.open, let url = item.fields[key]?.link {
              if let command {
                Button(action.label) { perform(command); openURL(url) }
              } else { Link(action.label, destination: url) }
            } else if let command {
              Button(action.label) { perform(command) }
            } else if action.payload?.open == nil {
              Button(action.label, action: show)
            }
          } else if action.kind == "teach" || action.kind == "act" {
            Button(action.label) {
              if action.payload?.ask == true || action.kind == "act" { text = ""; asking = action }
              else { submit(action) }
            }
          }
        }
      }
    }
    .buttonStyle(.bordered)
    .alert(asking?.label ?? "", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }),
           presenting: asking) { action in
      if action.payload?.ask == true { TextField("Details", text: $text) }
      Button("Cancel", role: .cancel) {}
      Button(action.kind == "act" ? "Prepare" : "Save") { submit(action) }
    } message: { action in
      Text(action.kind == "act" ? "Review the approval card in chat before anything goes out." : "What should the agent remember?")
    }
  }

  private func submit(_ action: PersonalAgent.Action) {
    var body = ["item": item.id, "action": action.id]
    if action.payload?.ask == true && !text.isEmpty { body["text"] = text }
    perform(body)
  }
}
