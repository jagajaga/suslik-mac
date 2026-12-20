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
  @State private var listRevision = 0
  @State private var folder = Folder.agents

  private enum Folder: String, CaseIterable {
    case agents = "Agents", drafts = "Drafts", archive = "Archive"

    func contains(_ agent: PersonalAgent) -> Bool {
      switch self {
      case .agents: agent.onIndex
      case .drafts: agent.state == "draft"
      case .archive: agent.state == "finished" || agent.state == "stopped"
      }
    }
  }

  public init(client: GatewayClient, store: Store, open: @escaping (Int64) -> Void) {
    self.client = client
    self.store = store
    self.open = open
  }

  public var body: some View {
    Button { folder = .agents; showing = true } label: {
      Label("Agents", systemImage: "sparkle.magnifyingglass")
    }
    .badge(agents?.filter(\.onIndex).count ?? 0)
    .task { await load() }
    .sheet(isPresented: $showing) {
      NavigationStack {
        ScrollView {
          LazyVStack(spacing: 10) {
            if let error {
              Text(error)
              Button("Retry") { Task { await load() } }
            } else if let agents {
              let visible = agents.filter(folder.contains)
              if visible.isEmpty && folder != .agents {
                ContentUnavailableView(folder == .drafts ? "No drafts" : "No archived agents", systemImage: "tray")
              } else if visible.isEmpty {
                ContentUnavailableView("No agents yet", systemImage: "clock",
                  description: Text("Start a chat and describe what to watch, how often and when to stop."))
              }
              ForEach(visible) { agent in
                NavigationLink {
                  AgentPage(client: client, id: agent.id, earlier: false, deleted: {
                    listRevision += 1
                    self.agents?.removeAll { $0.id == agent.id }
                  }) { id in showing = false; open(id) }
                } label: { AgentIndexRow(agent: agent) }.buttonStyle(.plain)
              }
            } else { ProgressView() }
          }.padding(16).frame(maxWidth: 720)
        }.refreshable { await load() }
        .navigationTitle(folder.rawValue)
        .task { await load() }
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Close") { showing = false } }
          ToolbarItem(placement: .primaryAction) {
            Menu {
              Picker("Show", selection: $folder) {
                ForEach(Folder.allCases, id: \.self) { Text($0.rawValue).tag($0) }
              }
            } label: { Label("Drafts and archive", systemImage: "ellipsis.circle") }
          }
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
    let revision = listRevision
    do {
      let loaded = try await client.personalAgents()
      guard revision == listRevision else { return }
      agents = loaded
      error = nil
    } catch { if !Task.isCancelled, revision == listRevision { self.error = PlainReason.of(error) } }
  }
}

private struct AgentPage: View {
  let client: GatewayClient
  let id: String
  let earlier: Bool
  let deleted: () -> Void
  @Environment(\.dismiss) private var dismiss
  private var readOnly: Bool { earlier || bundle?.isEarlier == true }
  let open: (Int64) -> Void
  @State private var bundle: AgentResults?
  @State private var section = 0
  @State private var problem: String?
  @State private var reconnecting = false
  @State private var busy = false
  @State private var comparing = false
  @State private var editing: PersonalAgent?
  @State private var missing = false
  @State private var confirmingDelete = false
  @State private var deleting = false
  @State private var stopping = false
  @State private var detail: String?
  @State private var revision = 0
  @State private var selectedVersion: String?

  var body: some View {
    VStack {
      if let bundle {
        if readOnly {
          Label("Earlier version · Read only", systemImage: "clock.arrow.circlepath").font(.callout).foregroundStyle(.secondary)
        } else { header(bundle.agent) }
        Picker("Section", selection: $section) {
          Text("Results").tag(0)
          #if os(iOS)
          Text("Activity").tag(1)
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
      if deleting { ProgressView("Deleting agent…") }
      if reconnecting { Text("Reconnecting…").foregroundStyle(.secondary) }
      if let problem, bundle != nil { Text(problem).foregroundStyle(.red).padding() }
    }
    .navigationTitle(bundle?.agent.title ?? "Agent")
    .navigationDestination(item: $selectedVersion) { key in
      AgentPage(client: client, id: key, earlier: true, deleted: {}, open: open)
    }
    .task {
      // Chat workers update independently of run events.
      while !Task.isCancelled && !readOnly {
        do { try await Task.sleep(for: .seconds(10)) } catch { return }
        if bundle != nil, !readOnly, !busy { try? await refresh() }
      }
    }
    .task {
      while !Task.isCancelled {
        do {
          try await refresh()
          if readOnly { return }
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
            AgentResultState(item: item)
            fields(item, bundle.agent)
            ForEach(item.history.indices, id: \.self) { i in Text(item.history[i].text ?? "").font(.caption) }
            actions(item, bundle.agent)
            if let problem { Text(problem).foregroundStyle(.red) }
            let locations = item.locations
            if !locations.isEmpty {
              AgentResultMap(locations: locations).id(locations)
            }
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
                  ForEach(b.activeItems) { item in
                    Text(item.display(field.key, in: b.agent) ?? "—").frame(maxWidth: 180, alignment: .leading)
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
    .sheet(item: $editing, onDismiss: {
      if missing { dismiss(); deleted() }
    }) { agent in
      AgentTaskEditor(title: agent.title, goal: agent.goal, reload: {
        let latest = try await client.agentResults(id)
        bundle = latest
        return latest.agent.goal
      }) { goal, expectedGoal in
        guard !busy, !readOnly, bundle?.agent.canEditTask == true else {
          throw GatewayError(status: 409, message: "This task is no longer editable.")
        }
        busy = true
        revision += 1
        defer { busy = false; revision += 1 }
        do {
          bundle = try await client.editAgentTask(id, goal: goal, expectedGoal: expectedGoal)
          problem = nil
          editing = nil
        } catch let error as GatewayError where error.status == 404 {
          guard let list = try? await client.personalAgents(), !list.contains(where: { $0.id == id }) else { throw error }
          missing = true
          throw GatewayError(status: 404, message: "This agent is gone. You can still copy your edits.")
        }
      }
    }
    .alert("Delete agent?", isPresented: $confirmingDelete) {
      Button("Cancel", role: .cancel) {}
      Button("Delete agent", role: .destructive) { deleteAgent() }
    } message: {
      if let agent = bundle?.agent {
        Text("This stops future runs and deletes “\(agent.title)”, its results and earlier versions. The chat stays. You can’t undo this.")
      }
    }
    .confirmationDialog("Stop this agent permanently?", isPresented: $stopping) {
      Button("Stop", role: .destructive) { perform(.stop) }
    }
  }

  private func deleteAgent() {
    guard !busy, !readOnly else { return }
    busy = true
    deleting = true
    revision += 1
    problem = nil
    Task {
      do {
        try await client.deleteAgent(id)
        dismiss()
        deleted()
      } catch {
        problem = PlainReason.of(error)
        deleting = false
        busy = false
        revision += 1
      }
    }
  }

  private func refresh() async throws {
    let before = revision
    let value = try await client.agentResults(id)
    guard before == revision, !busy else { return }
    if bundle == nil {
      problem = nil
      if earlier || value.agent.state == "draft" { section = 2 }
    }
    bundle = value
    reconnecting = false
  }

  private func perform(_ command: GatewayClient.AgentCommand, _ body: [String: String] = [:]) {
    guard !busy, !readOnly else { return }
    revision += 1
    busy = true
    problem = nil
    Task {
      defer { busy = false; revision += 1 }
      do {
        let response = try await client.agentResults(id, command: command, body: body)
        bundle = response
        if command == .action {
          detail = nil
          if let item = bundle?.items?.first(where: { $0.id == body["item"] }),
             let agent = bundle?.agent, let chat = agent.chatId,
             ((agent.actions ?? []) + item.actions).contains(where: { $0.id == body["action"] && $0.kind == "act" }) {
            open(chat)
            return
          }
        }
        // Command responses on older servers omit workers and earlier versions.
        if let latest = try? await client.agentResults(id) { bundle = latest }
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
        if let chat = agent.askChatID { Button("Ask") { open(chat) } }
        Menu {
          if agent.canEditTask {
            Button("Edit task", systemImage: "pencil") { editing = agent }
          }
          if agent.onIndex {
            Button("Stop", systemImage: "stop.circle", role: .destructive) { stopping = true }
          }
          Button("Delete agent", systemImage: "trash", role: .destructive) { confirmingDelete = true }
        } label: {
          Label("Agent options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
        }
      }.buttonStyle(.bordered).disabled(busy)
    }.padding(.horizontal)
  }

  @ViewBuilder private func content(_ b: AgentResults) -> some View {
    if section == 1 { stream(b) }
    else {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          if section == 2 {
            AgentInfo(bundle: b, readOnly: readOnly, edit: { editing = b.agent },
                      delete: { confirmingDelete = true }) { selectedVersion = $0 }
              .disabled(busy)
          } else {
            if !readOnly, b.items?.contains(where: { $0.unread == true }) == true {
              Button("Mark all as read") { perform(.read) }.disabled(busy)
            }
            if b.items?.isEmpty ?? true {
              ContentUnavailableView("No results yet", systemImage: "tray")
            }
            AgentResultList(bundle: b, show: { detail = $0 }) { item in
              actions(item, b.agent)
            }
          }
        }.padding(14)
      }
    }
  }

  private func fields(_ item: AgentResults.Item, _ agent: PersonalAgent) -> some View {
    ForEach(agent.fields, id: \.key) { field in
      if let value = item.fields[field.key], value.images.isEmpty, value.location == nil {
        LabeledContent(field.label) {
          if let link = value.link { Link(value.formatted(for: field), destination: link) }
          else { Text(value.formatted(for: field)).textSelection(.enabled) }
        }
      }
    }
  }

  @ViewBuilder private func actions(_ item: AgentResults.Item, _ agent: PersonalAgent) -> some View {
    if !readOnly && !item.rejected {
      AgentActionBar(agent: agent, item: item, show: { detail = item.id }, compare: {
        detail = nil
        comparing = true
      }) { body in
        perform(.action, body)
      }.disabled(busy)
    }
  }

  private func stream(_ b: AgentResults) -> some View {
    ScrollView {
      AgentActivity(bundle: b, showResult: { detail = $0 },
                    undo: readOnly || busy ? nil : { perform(.undo, ["rule": $0]) })
        .padding(14)
    }
  }
}

struct AgentResultList<Actions: View>: View {
  let bundle: AgentResults
  let show: (String) -> Void
  @ViewBuilder let actions: (AgentResults.Item) -> Actions
  @State private var showRejected = false

  var body: some View {
    ForEach(bundle.activeItems) { item in
      AgentResultPanel(agent: bundle.agent, item: item, show: { show(item.id) }) { actions(item) }
    }
    let rejected = bundle.rejectedItems
    if !rejected.isEmpty {
      Button { showRejected.toggle() } label: {
        HStack {
          Text("Rejected (\(rejected.count))")
          Spacer()
          Image(systemName: showRejected ? "chevron.up" : "chevron.down")
        }.padding(.vertical, 10).contentShape(Rectangle())
      }.buttonStyle(.plain).foregroundStyle(.secondary)
      if showRejected {
        ForEach(rejected) { item in
          AgentResultPanel(agent: bundle.agent, item: item, show: { show(item.id) }) { EmptyView() }
        }
      }
    }
  }
}

struct AgentResultState: View {
  let item: AgentResults.Item

  var body: some View {
    HStack(spacing: 8) {
      if item.rejected {
        Label("Rejected", systemImage: "xmark.circle")
      } else {
        if let matched = item.match {
          Label(matched ? "Match" : "Unverified", systemImage: matched ? "checkmark.circle.fill" : "questionmark.circle")
            .foregroundStyle(matched ? Color.green : Color.primary)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background((matched ? Color.green : Color.orange).opacity(0.13), in: Capsule())
        }
        if item.status != "new" { Text(item.status.capitalized) }
        Spacer(minLength: 0)
        if item.unread == true {
          HStack(spacing: 5) {
            Circle().fill(.tint).frame(width: 6, height: 6)
            Text("Unread")
          }.foregroundStyle(.tint)
        }
      }
    }.foregroundStyle(.secondary).font(.caption.weight(.medium))
  }
}

struct AgentResultPanel<Actions: View>: View {
  let agent: PersonalAgent
  let item: AgentResults.Item
  let show: () -> Void
  @ViewBuilder let actions: () -> Actions

  var body: some View {
    AgentPanel {
      AgentResultState(item: item)
      MediaGallery(items: item.gallery(agent))
      Button(action: show) { AgentCard(agent: agent, item: item) }.buttonStyle(.plain)
      actions()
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
        Text(item.display(title, in: agent) ?? item.status).font(.headline)
        Spacer()
        Image(systemName: "chevron.right").foregroundStyle(.secondary)
      }
      if let key = layout?.subtitleField, let subtitle = item.display(key, in: agent) { Text(subtitle) }
      if let key = layout?.primaryField, let price = item.display(key, in: agent) {
        Text(price).font(.title3.bold())
      }
      if layout?.type == "checklist" {
        Image(systemName: item.status == layout?.doneStatus ? "checkmark.circle.fill" : "circle")
      }
      let keys = layout?.metaFields ?? layout?.columns ?? []
      ForEach(keys, id: \.self) { key in
        if let value = item.display(key, in: agent) {
          AgentFact(agent.fields.first(where: { $0.key == key })?.label ?? key, value: value)
            .font(.caption)
        }
      }
      if layout?.type == "tracker" {
        ForEach(layout?.series ?? [], id: \.field) { series in
          if let points = item.points?[series.field], !points.isEmpty {
            Text(item.display(series.field, in: agent) ?? series.field).font(.subheadline.bold())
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
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 124))], alignment: .leading) {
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
