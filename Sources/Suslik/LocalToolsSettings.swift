import AppKit
import SwiftUI
import SuslikKit

// feature: local_mcp.host
/// Settings ▸ Tools: the programs on this Mac the bot can use (local MCP servers). One switch for all of them, the
/// servers with their state, and the selected one's settings, tools and log. No approvals (owner): what the bot runs
/// shows under its reply and in the call log.
struct LocalToolsSettings: View {
  @Bindable var host: LocalToolsHost
  var callLog: URL?
  @State var selection: String?
  @State private var sheet: ToolsSheet?
  @State private var imported: String?
  @State private var removing: LocalServerConfig?
  /// His Firefox profiles (pictures give their own).
  @MainActor static var profiles: () -> [Firefox.Profile] = { Firefox.profiles() }

  enum ToolsSheet: Identifiable {
    case firefox, server(LocalServerConfig?)
    var id: String { switch self { case .firefox: "firefox"; case .server(let c): "server-\(c?.id ?? "new")" } }
  }

  var body: some View {
    Form {
      Section {
        Toggle(isOn: Binding(get: { !host.off }, set: { host.setOff(!$0) })) {
          Text("Local tools")
          Text("Programs on this Mac the bot can use while Suslik is running. What it runs shows under its reply and in the call log.")
        }
        NodeRow(host: host)
      }
      Section {
        if host.servers.isEmpty {
          Text("No local tools yet. Add Firefox to let the bot browse in your Firefox.").foregroundStyle(.secondary)
        }
        ForEach(host.servers) { s in
          ServerRow(config: s, runtime: host.runtime[s.id], off: host.off, selected: selection == s.id)
            .contentShape(Rectangle())
            .onTapGesture { selection = s.id }
        }
        HStack(spacing: 8) {
          if !host.servers.contains(where: { $0.firefox != nil }) {
            Button("Add Firefox…") { sheet = .firefox }
          }
          Button("Add Server…") { sheet = .server(nil) }
          Button("Import from Claude Desktop") { importClaude() }
          Spacer()
          if let callLog {
            Button("Show Call Log") { NSWorkspace.shared.activateFileViewerSelecting([callLog]) }
              .disabled(!FileManager.default.fileExists(atPath: callLog.path))
          }
        }
      } header: { Text("Servers") }
      if let id = selection ?? host.servers.first?.id, let s = host.config(id) {
        ServerDetail(host: host, config: s, edit: { sheet = .server(s) }, remove: { removing = s })
      }
    }
    .sheet(item: $sheet) { which in
      switch which {
      case .firefox:
        AddFirefoxSheet(profiles: LocalToolsSettings.profiles()) { settings in
          host.add(LocalServerConfig(id: "firefox", name: "Firefox", firefox: settings))
          selection = host.servers.last?.id
          sheet = nil
        } cancel: { sheet = nil }
      case .server(let c):
        EditServerSheet(original: c) { saved in
          if c == nil { host.add(saved); selection = host.servers.last?.id } else { host.update(saved) }
          sheet = nil
        } cancel: { sheet = nil }
      }
    }
    .alert("Import from Claude Desktop", isPresented: Binding(get: { imported != nil }, set: { if !$0 { imported = nil } })) {
      Button("OK") { imported = nil }
    } message: { Text(imported ?? "") }
    .confirmationDialog(removing.map { String(localized: "Remove \($0.name)?") } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
      Button("Remove", role: .destructive) {
        if let r = removing { host.remove(r.id); if selection == r.id { selection = nil } }
        removing = nil
      }
    } message: { Text("It stops, and the bot can no longer use its tools.") }
  }

  private func importClaude() {
    guard let data = try? Data(contentsOf: ClaudeDesktopImport.defaultFile) else {
      imported = String(localized: "Claude Desktop's settings were not found on this Mac.")
      return
    }
    let o = ClaudeDesktopImport.read(data, existing: host.servers)
    for c in o.added { host.add(c) }
    var lines: [String] = []
    let added = o.added.map(\.name).joined(separator: ", ")
    lines.append(o.added.isEmpty ? String(localized: "Nothing new to add.") : String(localized: "Added: \(added)."))
    if !o.skipped.isEmpty {
      let left = o.skipped.keys.sorted().map { name in name + " (" + (o.skipped[name] ?? "") + ")" }.joined(separator: ", ")
      lines.append(String(localized: "Left out: \(left)."))
    }
    imported = lines.joined(separator: "\n")
  }
}

/// Node.js, which most local servers (Firefox among them) run on.
private struct NodeRow: View {
  let host: LocalToolsHost
  var body: some View {
    LabeledContent("Node.js") {
      if let p = host.paths {
        if p.nodeOK {
          Text(verbatim: "\(p.nodeVersion ?? "") · \(p.node ?? "")").foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        } else {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(p.node == nil ? "Install Node.js 20.19 or newer: brew install node, or nodejs.org" : "Node.js \(p.nodeVersion ?? "") is too old: 20.19 or newer is needed")
              .foregroundStyle(.secondary).textSelection(.enabled)
            Button("Check Again") { Task { await host.refreshPaths(); host.startEnabled() } }
          }
        }
      } else {
        Text("Looking…").foregroundStyle(.secondary)
      }
    }
    .task { if host.paths == nil { await host.refreshPaths() } }
  }
}

extension LocalToolsHost.Status {
  var color: Color {
    switch self {
    case .running: .green
    case .starting, .waiting: .orange
    case .crashed: .red
    case .stopped: .secondary
    }
  }

  func words(tools: Int) -> String {
    switch self {
    case .stopped: String(localized: "Stopped")
    case .starting: String(localized: "Starting…")
    case .running: String(localized: "Running · \(tools) tools")
    case .waiting(let why): why
    case .crashed(let why, let at):
      at.map { String(localized: "Stopped: \(why) · starting again \($0.formatted(.relative(presentation: .numeric)))") } ?? String(localized: "Stopped: \(why)")
    }
  }
}

private struct ServerRow: View {
  let config: LocalServerConfig
  let runtime: LocalToolsHost.Runtime?
  let off: Bool
  let selected: Bool

  var body: some View {
    let status = runtime?.status ?? .stopped
    HStack(spacing: 10) {
      Circle().fill(off ? Color.secondary : status.color).frame(width: 8, height: 8)
      Image(systemName: config.firefox != nil ? "globe" : config.isHTTP ? "network" : "terminal")
        .frame(width: 18).foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 1) {
        Text(config.name)
        Text(off ? String(localized: "Off") : status.words(tools: runtime?.tools.count ?? 0))
          .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
      }
      Spacer(minLength: 8)
      if !config.enabled { Text("Starts by hand").font(.callout).foregroundStyle(.tertiary) }
    }
    .padding(.vertical, 2)
    .padding(.horizontal, 6)
    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.accentColor.opacity(0.14) : .clear))
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// The selected server: its controls, Firefox's choices, its tools and its log.
private struct ServerDetail: View {
  @Bindable var host: LocalToolsHost
  let config: LocalServerConfig
  let edit: () -> Void
  let remove: () -> Void

  var body: some View {
    let rt = host.runtime[config.id]
    Section {
      LabeledContent("Status") {
        Text(host.off ? String(localized: "Local tools are off") : (rt?.status ?? .stopped).words(tools: rt?.tools.count ?? 0))
          .foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
      }
      Toggle("Start with Suslik", isOn: Binding(get: { config.enabled }, set: { var c = config; c.enabled = $0; host.update(c) }))
      if let f = config.firefox {
        FirefoxRows(host: host, config: config, settings: f)
      } else {
        LabeledContent(config.isHTTP ? "Address" : "Command") {
          Text(verbatim: config.isHTTP ? (config.url ?? "") : ([config.command] + config.args).joined(separator: " "))
            .font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
            .lineLimit(3).multilineTextAlignment(.trailing)
        }
      }
      HStack(spacing: 8) {
        if host.isActive(config.id) {
          Button("Stop") { host.stop(config.id) }
          Button("Restart") { host.restart(config.id) }
        } else {
          Button("Start") { host.start(config.id) }.disabled(host.off)
        }
        Spacer()
        if config.firefox == nil { Button("Edit…", action: edit) }
        Button("Remove…", role: .destructive, action: remove)
      }
    } header: { Text(config.name) }

    if let tools = rt?.tools, !tools.isEmpty {
      Section {
        ForEach(tools) { t in
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: t.name).font(.system(.body, design: .monospaced))
            if !t.description.isEmpty {
              Text(verbatim: t.description).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
          }
          .padding(.vertical, 1)
        }
      } header: { Text("Tools (\(tools.count))") }
    }

    Section {
      if (rt?.log ?? []).isEmpty {
        Text("Nothing logged yet.").foregroundStyle(.secondary)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
              ForEach(rt?.log ?? []) { line in
                Text(verbatim: "\(line.at.formatted(date: .omitted, time: .standard))  \(line.text)")
                  .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                  .frame(maxWidth: .infinity, alignment: .leading).id(line.id)
              }
            }
            .textSelection(.enabled)
          }
          .frame(height: 150)
          .onChange(of: rt?.log.last?.id) { _, last in if let last { proxy.scrollTo(last, anchor: .bottom) } }
          .onAppear { if let last = rt?.log.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
        HStack {
          Spacer()
          Button("Copy Log") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString((rt?.log ?? []).map { "\($0.at.formatted(.iso8601)) \($0.text)" }.joined(separator: "\n"), forType: .string)
          }
        }
      }
    } header: { Text("Log") }
  }
}

// feature: local_mcp.firefox
/// Firefox's choices: the profile (his own by default), firefox-mcp's tool set, and where his Firefox stands.
private struct FirefoxRows: View {
  @Bindable var host: LocalToolsHost
  let config: LocalServerConfig
  let settings: FirefoxSettings
  @State private var profiles: [Firefox.Profile] = LocalToolsSettings.profiles()
  @State private var working = false
  @State private var problem: String?

  private func save(_ change: (inout FirefoxSettings) -> Void) {
    var c = config
    var f = settings
    change(&f)
    c.firefox = f
    host.update(c)
  }

  var body: some View {
    ProfilePicker(profiles: profiles, selection: Binding(get: { settings.profilePath }, set: { p in
      save { $0.profilePath = p; $0.profileName = profiles.first { $0.path == p }?.name ?? String(localized: "Separate") }
    }))
    Text(settings.usesOwnProfile ? FirefoxWords.ownProfile : FirefoxWords.separateProfile)
      .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    PresetPicker(selection: Binding(get: { settings.toolPreset }, set: { p in save { $0.toolPreset = p } }))
    if settings.usesOwnProfile {
      remoteRow
    } else {
      Toggle("Without a window (headless)", isOn: Binding(get: { settings.headless }, set: { h in save { $0.headless = h } }))
    }
  }

  @ViewBuilder private var remoteRow: some View {
    let state = host.firefoxState
    HStack(spacing: 8) {
      Image(systemName: state == .ready ? "checkmark.circle.fill" : state == .closed ? "moon.zzz" : "exclamationmark.triangle.fill")
        .foregroundStyle(state == .ready ? .green : state == .closed ? .secondary : .orange)
      Text(FirefoxWords.remote(state)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 8)
      switch state {
      case .needsReopen:
        Button("Reopen Firefox") { act { try await host.reopenFirefox() } }.disabled(working)
      case .closed:
        Button("Open Firefox") { act { try await host.openFirefox(settings) } }.disabled(working)
      case .notInstalled:
        Link("Get Firefox", destination: URL(string: "https://www.firefox.com")!)
      case .ready:
        EmptyView()
      }
      if working { ProgressView().controlSize(.small) }
    }
    // Where his Firefox stands, kept current while the pane is open.
    .task {
      while !Task.isCancelled {
        await host.checkFirefox()
        try? await Task.sleep(for: .seconds(3))
      }
    }
    if let problem { Text(problem).font(.callout).foregroundStyle(.red) }
  }

  private func act(_ work: @escaping @MainActor () async throws -> Void) {
    working = true
    problem = nil
    Task {
      do { try await work() } catch { problem = error.localizedDescription }
      await host.checkFirefox()
      working = false
    }
  }
}

enum FirefoxWords {
  static var ownProfile: String {
    String(localized: "Your own profile: the bot acts in everything you're signed in to, and while remote control is on, sites can tell Firefox is automated.")
  }
  static var separateProfile: String {
    String(localized: "A separate profile: the bot only reaches what you sign in to there.")
  }
  static func remote(_ s: FirefoxRemote) -> String {
    switch s {
    case .ready: String(localized: "Firefox is open for remote control.")
    case .closed: String(localized: "Firefox is closed: the bot opens it with this profile when it needs it.")
    case .needsReopen: String(localized: "Firefox is open without remote control. Reopen it once; your windows and tabs come back.")
    case .notInstalled: String(localized: "Firefox is not installed.")
    }
  }
}

private struct ProfilePicker: View {
  let profiles: [Firefox.Profile]
  @Binding var selection: String?
  var body: some View {
    Picker("Profile", selection: $selection) {
      ForEach(profiles) { p in
        Text(p.isDefault ? String(localized: "\(p.name) (your default)") : p.name).tag(Optional(p.path))
      }
      Divider()
      Text("Separate Suslik profile").tag(String?.none)
    }
  }
}

private struct PresetPicker: View {
  @Binding var selection: String
  var body: some View {
    Picker("Tools", selection: $selection) {
      Text("Slim").tag("slim")
      Text("Basic").tag("basic")
      Text("Developer").tag("developer")
    }
    .pickerStyle(.segmented)
  }
}

// feature: local_mcp.firefox
/// "Add Firefox": his default profile chosen, the basic tool set.
struct AddFirefoxSheet: View {
  let profiles: [Firefox.Profile]
  let add: (FirefoxSettings) -> Void
  let cancel: () -> Void
  @State private var profile: String?
  @State private var preset = "basic"
  @State private var headless = false

  init(profiles: [Firefox.Profile], add: @escaping (FirefoxSettings) -> Void, cancel: @escaping () -> Void) {
    self.profiles = profiles; self.add = add; self.cancel = cancel
    _profile = State(initialValue: profiles.first(where: \.isDefault)?.path ?? profiles.first?.path)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "globe").font(.title2).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 2) {
          Text("Add Firefox").font(.headline)
          Text("The bot browses with Mozilla's Firefox MCP.").font(.callout).foregroundStyle(.secondary)
        }
      }
      .padding([.horizontal, .top], 20)
      Form {
        ProfilePicker(profiles: profiles, selection: $profile)
        Text(profile != nil ? FirefoxWords.ownProfile : FirefoxWords.separateProfile)
          .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        PresetPicker(selection: $preset)
        if profile == nil { Toggle("Without a window (headless)", isOn: $headless) }
      }
      .formStyle(.grouped)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button("Add") {
          add(FirefoxSettings(profilePath: profile, profileName: profiles.first { $0.path == profile }?.name ?? String(localized: "Separate"),
                              toolPreset: preset, headless: profile == nil && headless))
        }
        .keyboardShortcut(.defaultAction)
      }
      .padding([.horizontal, .bottom], 20)
    }
    .frame(width: 480)
  }
}

// feature: local_mcp.host
/// Add or edit a server: a command (arguments one per line, environment KEY=value per line) or a local URL.
struct EditServerSheet: View {
  let original: LocalServerConfig?
  let save: (LocalServerConfig) -> Void
  let cancel: () -> Void
  @State private var name: String
  @State private var http: Bool
  @State private var command: String
  @State private var args: String
  @State private var env: String
  @State private var directory: String
  @State private var url: String
  @State private var headers: String

  init(original: LocalServerConfig?, save: @escaping (LocalServerConfig) -> Void, cancel: @escaping () -> Void) {
    self.original = original; self.save = save; self.cancel = cancel
    let c = original ?? LocalServerConfig(id: "", name: "")
    _name = State(initialValue: c.name)
    _http = State(initialValue: c.isHTTP)
    _command = State(initialValue: c.command)
    _args = State(initialValue: c.args.joined(separator: "\n"))
    _env = State(initialValue: c.env.keys.sorted().map { "\($0)=\(c.env[$0]!)" }.joined(separator: "\n"))
    _directory = State(initialValue: c.directory ?? "")
    _url = State(initialValue: c.url ?? "")
    _headers = State(initialValue: c.headers.keys.sorted().map { "\($0): \(c.headers[$0]!)" }.joined(separator: "\n"))
  }

  static func pairs(_ text: String, separator: Character) -> [String: String] {
    var out: [String: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
      guard let i = line.firstIndex(of: separator) else { continue }
      let k = line[..<i].trimmingCharacters(in: .whitespaces)
      if !k.isEmpty { out[k] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces) }
    }
    return out
  }

  private var problem: String? {
    if name.trimmingCharacters(in: .whitespaces).isEmpty { return String(localized: "Give it a name.") }
    if http {
      guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)), HTTPTransport.isLocal(u) else {
        return String(localized: "Only servers on this Mac: http://127.0.0.1:… or http://localhost:…")
      }
    } else if command.trimmingCharacters(in: .whitespaces).isEmpty {
      return String(localized: "Enter the command that starts it, e.g. npx.")
    }
    return nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(original == nil ? "Add Server" : "Edit Server").font(.headline).padding([.horizontal, .top], 20)
      Form {
        TextField("Name", text: $name)
        Picker("Runs as", selection: $http) {
          Text("A program on this Mac").tag(false)
          Text("A local web address").tag(true)
        }
        .pickerStyle(.radioGroup)
        if http {
          TextField("Address", text: $url, prompt: Text(verbatim: "http://127.0.0.1:8931/mcp"))
          labeled("Headers") { editor($headers, prompt: "Authorization: Bearer …") }
        } else {
          TextField("Command", text: $command, prompt: Text(verbatim: "npx"))
          labeled("Arguments") { editor($args, prompt: "one per line") }
          labeled("Environment") { editor($env, prompt: "KEY=value, one per line") }
          TextField("Working folder", text: $directory, prompt: Text("optional"))
        }
        if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
      }
      .formStyle(.grouped)
      HStack {
        Spacer()
        Button("Cancel", role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
        Button(original == nil ? "Add" : "Save") {
          var c = original ?? LocalServerConfig(id: "", name: "")
          c.name = name.trimmingCharacters(in: .whitespaces)
          if http {
            c.url = url.trimmingCharacters(in: .whitespaces); c.headers = Self.pairs(headers, separator: ":")
            c.command = ""; c.args = []; c.env = [:]; c.directory = nil
          } else {
            c.url = nil; c.headers = [:]
            c.command = command.trimmingCharacters(in: .whitespaces)
            c.args = args.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            c.env = Self.pairs(env, separator: "=")
            c.directory = directory.trimmingCharacters(in: .whitespaces).isEmpty ? nil : directory.trimmingCharacters(in: .whitespaces)
          }
          save(c)
        }
        .keyboardShortcut(.defaultAction)
        .disabled(problem != nil)
      }
      .padding([.horizontal, .bottom], 20)
    }
    .frame(width: 520)
  }

  /// A label over a field that takes several lines (read left to right, as typed).
  private func labeled(_ title: LocalizedStringKey, @ViewBuilder _ field: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
      field()
    }
  }

  private func editor(_ text: Binding<String>, prompt: LocalizedStringKey) -> some View {
    TextField("", text: text, prompt: Text(prompt), axis: .vertical)
      .lineLimit(3...6)
      .font(.system(.callout, design: .monospaced))
      .multilineTextAlignment(.leading)
      .textFieldStyle(.roundedBorder)
      .labelsHidden()
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}
