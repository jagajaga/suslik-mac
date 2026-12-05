import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.sources
// iOS only: a source's memory page on the iPhone (the Mac's is MemorySourceSheet), from the same answer
// (GET /api/v1/memory/sources/:id) and in the same words (HealthWords): its state, why it is not in memory yet or
// behind and the one fix, feeding into memory with its last run and Feed Now, its sync or backup, its sign-in and notes.
// Every time is this phone's own (the server sends unix times).

/// A source's page, opened from the Memory screen's list of sources.
struct MemorySourceRoute: Hashable { let id: String }

// iOS only: the Mac shows a source in MemorySourceSheet, an inspector sheet with its own windowing; the phone pushes a list page.
struct MemorySourceScreen: View {
  let store: Store
  let id: String
  var openConnections: () -> Void = {}
  @State private var editor: MemorySourceEditor?
  @State private var problem: String?

  var body: some View {
    Group {
      if let e = editor { page(e) }
      else if let problem { ContentUnavailableView(problem, systemImage: "exclamationmark.triangle") }
      else { ProgressView() }
    }
    .navigationTitle(editor.map { MemorySourceScreen.title($0.source) } ?? "")
    .navigationBarTitleDisplayMode(.inline)
    .task { await load() }
  }

  static func title(_ s: MemorySource) -> String { s.id == "other" ? HealthWords.source("other") : s.label }

  private func load() async {
    do {
      let s = try await store.backend.memorySource(id)
      let e = MemorySourceEditor(source: s, backend: store.backend)
      editor = e
      await e.follow()
    } catch {
      problem = (error as? GatewayError)?.message ?? error.localizedDescription
    }
  }

  @ViewBuilder private func page(_ e: MemorySourceEditor) -> some View {
    let s = e.source
    let st = s.feedState
    List {
      Section {
        let b = HealthWords.feed(st.feed)
        HStack(spacing: 10) {
          SecretsBadge(text: b.text, tone: b.tone, probe: "source status")
          Spacer(minLength: 4)
          if st.count > 0 { Text(HealthWords.count(st.count, st.unit)).foregroundStyle(SecretsBadge.quietText).monospacedDigit() }
        }
        if !s.how.isEmpty { Text(s.how).font(.callout).foregroundStyle(SecretsBadge.quietText) }
      }
      if let f = e.failure {
        Section { Label(f, systemImage: "exclamationmark.circle").foregroundStyle(SecretsBadge.badText) }
      }
      if let why = st.explained {
        Section(why.reason == "waiting" ? "Why it's not in memory yet" : why.reason == "failed" ? "Why it failed" : "Why it's behind") {
          Label { Text(why.text) } icon: {
            why.reason == "waiting" ? Image(systemName: "info.circle.fill").foregroundStyle(.blue)
              : Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
          }
          // Feed Now is in Memory below: one button for it.
          if let f = why.fix, !(f == .feedNow && s.memory?.on == true) {
            Button(Self.fixTitle(f, sync: s.backup?.isSync == true)) { Task { await e.fix(f) } }.disabled(e.sending)
          }
        }
      }
      if let m = s.memory, s.showsMemory { memory(e, m) }
      if let b = s.backup { backup(e, b) }
      if let c = s.connection {
        Section("Sign-in") {
          Button { openConnections() } label: {
            HStack { Text(c.title).foregroundStyle(.primary); Spacer(); Text("Settings ▸ Connections").foregroundStyle(SecretsBadge.quietText) }
          }
          .tint(.primary)
        }
      }
      if !s.notes.isEmpty {
        Section("Notes") { ForEach(s.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(SecretsBadge.quietText) } }
      }
    }
    .listStyle(.insetGrouped)
    .refreshable { await e.reload() }
  }

  @ViewBuilder private func memory(_ e: MemorySourceEditor, _ m: MemorySource.Memory) -> some View {
    let s = e.source
    Section("Memory") {
      if let on = m.on {
        Toggle(isOn: Binding(get: { on }, set: { v in Task { await e.set(.memory(v)) } })) {
          VStack(alignment: .leading, spacing: 2) {
            Text("Feed into memory")
            Text(on ? Self.scheduled(m.schedule) ?? String(localized: "On") : String(localized: "Paused: what is in memory stays."))
              .font(.footnote).foregroundStyle(SecretsBadge.quietText)
          }
        }
        .disabled(e.sending || s.removing)
      }
      if m.lastRun != nil || m.canFeedNow {
        HStack {
          VStack(alignment: .leading, spacing: 2) {
            Text("Last fed")
            Text(Self.when(m.lastRun)).font(.footnote).foregroundStyle(m.lastRun?.failed == true ? SecretsBadge.badText : SecretsBadge.quietText)
          }
          Spacer()
          if m.on == true {
            Button("Feed Now") { Task { await e.act(.feedNow) } }
              .buttonStyle(.bordered)
              .disabled(!m.canFeedNow || e.sending || s.actions[.feedNow]?.active == true)
          }
        }
      }
      if let r = s.actions[.feedNow], r.active || s.lastAction?.action == .feedNow { requestLine(r) }
    }
  }

  @ViewBuilder private func backup(_ e: MemorySourceEditor, _ b: MemorySource.Backup) -> some View {
    let s = e.source
    Section(b.isSync ? "Sync" : "Backup") {
      Toggle(isOn: Binding(get: { b.on }, set: { v in Task { await e.set(.backup(v)) } })) {
        VStack(alignment: .leading, spacing: 2) {
          Text(b.isSync ? "Sync" : "Back up")
          Text(b.on ? Self.scheduled(b.schedule) ?? String(localized: "On") : String(localized: "Paused: what was saved stays."))
            .font(.footnote).foregroundStyle(SecretsBadge.quietText)
        }
      }
      .disabled(e.sending)
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(b.isSync ? "Last sync" : "Last backup")
          Text(Self.when(b.lastRun)).font(.footnote).foregroundStyle(b.lastRun?.failed == true ? SecretsBadge.badText : SecretsBadge.quietText)
        }
        Spacer()
        Button(b.isSync ? String(localized: "Sync Now") : String(localized: "Back Up Now")) { Task { await e.act(.backupNow) } }
          .buttonStyle(.bordered)
          .disabled(!b.canRunNow || e.sending || s.actions[.backupNow]?.active == true)
      }
      if let r = s.actions[.backupNow], r.active || s.lastAction?.action == .backupNow { requestLine(r) }
    }
  }

  /// "Done 18:26 · nothing new": the action's real state, as the Mac's sheet says it.
  private func requestLine(_ r: MemorySource.Request) -> some View {
    let b = HealthWords.requestBadge(r)
    return HStack(alignment: .firstTextBaseline, spacing: 8) {
      SecretsBadge(text: b.text, tone: b.tone, probe: "action line")
      Text(HealthWords.requestText(r)).font(.callout).foregroundStyle(r.state == .failed ? SecretsBadge.badText : SecretsBadge.quietText)
    }
  }

  static func fixTitle(_ f: MemorySource.Behind.Fix, sync: Bool) -> String {
    switch f {
    case .memoryOn: String(localized: "Turn On Feeding")
    case .backupOn: sync ? String(localized: "Resume the Sync") : String(localized: "Resume the Backup")
    case .backupNow: sync ? String(localized: "Sync Now") : String(localized: "Back Up Now")
    case .feedNow: String(localized: "Feed Now")
    }
  }

  static func scheduled(_ s: String) -> String? { s.isEmpty ? nil : s.prefix(1).uppercased() + s.dropFirst() }

  static func when(_ r: MemorySource.Run?) -> String {
    guard let r else { return String(localized: "Not yet") }
    if r.running { return String(localized: "Running now") }
    let at = When.clock(r.at)
    guard r.failed else { return at.isEmpty ? String(localized: "Not yet") : at }
    return r.message.isEmpty ? String(localized: "Failed \(at)") : String(localized: "Failed \(at): \(r.message)")
  }
}

/// The Memory screen's list of sources, each with its state in the shared words; a tap opens its page.
// iOS only: the Mac opens a source from its Data health cards in a sheet; the phone needs a list of links to push its page.
struct SourceStateLinks: View {
  let sources: [MemorySource]

  var body: some View {
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(sources) { s in
          if s.id != sources.first?.id { Divider().padding(.leading, 14) }
          NavigationLink(value: MemorySourceRoute(id: s.id)) {
            HStack(spacing: 8) {
              Text(MemorySourceScreen.title(s)).foregroundStyle(.primary).lineLimit(1)
              Spacer(minLength: 6)
              let b = HealthWords.feed(s.feedState.feed)
              SecretsBadge(text: b.text, tone: b.tone, probe: "memory source \(s.id)")
              Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
  }
}
