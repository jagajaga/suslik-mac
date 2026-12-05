import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.page
// iOS only: the Memory page's container on the iPhone, one scrolling column (the Mac's MemoryPage sits in its
// sections' columns with a parts list beside it). What it shows is the shared pieces: MemoryImportStatus,
// MemoryCapSheet, MemorySources, SourceCard, from the server's precomputed answers (memory-import, connect,
// graphs/health).
struct MemoryScreen: View {
  let store: Store
  var openConnections: () -> Void = {}
  @State private var health: GraphHealth?
  @State private var healthProblem: String?
  @State private var cap: CapSheet?
  /// Each source's memory state (feature: memory.sources); nil where the server has none or he is not the owner.
  @State private var setup: MemorySourceList?
  /// The import reads live while the screen is open and the app is not in the background.
  @Environment(\.scenePhase) private var phase
  private var feed: MemoryImportFeed { .shared }

  private struct CapSheet: Identifiable {
    let editor: MemoryCapEditor
    var id: ObjectIdentifier { ObjectIdentifier(editor) }
  }

  private var overview: MemoryOverview {
    MemoryOverview(memoryImport: feed.status, connections: feed.connections, health: health, setup: setup ?? feed.sources)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        let o = overview
        if let status = feed.shown {
          part("Memory import") {
            GraphCard(padding: 14) {
              MemoryImportStatus(status: status, changeCap: feed.cap.map { c in { cap = CapSheet(editor: editor(c)) } })
            }
          }
        }
        if !o.sources.isEmpty {
          part("Sources") {
            MemorySources(sources: o.sources, backend: store.backend, connections: feed.connections != nil) {
              Task { await feed.refresh(store.backend) }
            }
            .environment(\.openConnections, openConnections)
          }
        }
        if let list = setup, !list.sources.isEmpty {
          part("Each source") { SourceStateLinks(sources: list.sources, imports: feed.status?.sources ?? []) }
        }
        part("Data Health") {
          // One line on what needs a look, the Mac list's words ("Paused · 4 sources behind"), never a long list.
          if let list = setup ?? feed.sources {
            Text(HealthWords.lookSummary(list.sources, importState: feed.status?.state))
              .font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("memory health summary")
          }
          if let h = health {
            VStack(alignment: .leading, spacing: 12) {
              ForEach(h.shownWarnings, id: \.text) { w in
                GraphCard(padding: 12) {
                  Label { Text(w.text).fixedSize(horizontal: false, vertical: true) } icon: {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                  }
                }
              }
              // The same words as the Mac's: each card's source state, where the sources list has it.
              ForEach(h.sources) { src in
                let set = (setup ?? feed.sources)?.source(for: src, catalog: h.catalog)
                SourceCard(source: src, state: set?.state, unconnected: set.flatMap(MemorySourceStates.unconnected))
              }
            }
          } else if let p = healthProblem {
            Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
          } else {
            ProgressView().frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle("Memory")
    .refreshable { await feed.refresh(store.backend); await loadHealth() }
    .task { await feed.follow(store.backend, account: store.session.server + store.session.token) }
    .task { await followHealth() }
    .task(id: phase == .background) {
      guard phase != .background else { return }
      await feed.watch(store.backend)
    }
    .sheet(item: $cap) { c in
      MemoryCapSheet(editor: c.editor, saved: { Task { await feed.refresh(store.backend) } }) { cap = nil }
    }
  }

  private func editor(_ c: MemoryCap) -> MemoryCapEditor {
    MemoryCapEditor(cap: c) { [backend = store.backend] a in try await backend.setMemoryImportCap(a) }
  }

  @ViewBuilder private func part(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title).font(.title3.weight(.semibold))
      content()
    }
  }

  /// Data health from the server, every five minutes (it keeps its answer that long).
  private func followHealth() async {
    while !Task.isCancelled {
      await loadHealth()
      try? await Task.sleep(for: .seconds(300))
    }
  }

  private func loadHealth() async {
    setup = (try? await store.backend.memorySources()) ?? setup
    do { health = try await store.backend.graphHealth(); healthProblem = nil }
    catch let e as GatewayError where [403, 404, 501].contains(e.status) { healthProblem = String(localized: "Data health is not on for this account.") }
    catch { if health == nil { healthProblem = PlainReason.of(error) } }
  }
}
