import SwiftUI
import SuslikKit
import SuslikUI

// feature: memory.page
/// Memory ▸ a screen pushed from the Memory page: Details, what Suslik knows with a subject and a card of it, a review
/// of one kind of problem, a source's page.
enum MemoryRoute: Hashable {
  case details
  case cards
  case subject(MemoryCards.Subject)
  case card(MemoryCards.Card)
  case review(String)
}

// iOS only: the Mac's Memory page is a list column and a detail column (MemoryView.swift); the phone pushes its parts.
/// The Memory page on the phone, the same as the Mac's and Android's: is memory working, what does it know, Ask, what
/// needs him (each a count that opens its screen), each source once (a tap opens its page), and Details.
struct MemoryScreen: View {
  let store: Store
  /// Pushes a part of Memory (Details, a review) or a source's page.
  var open: (AnyMemoryRoute) -> Void = { _ in }
  /// A chat opened in Chats (Ask: the new chat with the question as its draft).
  var openChat: (Int64) -> Void = { _ in }
  var openConnections: () -> Void = {}
  @State private var health: GraphHealth?
  @State private var issues: GraphIssues?
  @State private var cards: MemoryCards?
  @State private var healthProblem: String?
  @State private var cap: CapSheet?
  @State private var setup: MemorySourceList?
  @State private var asking = false
  /// How fresh data health is (what this iPhone kept shows at once); the import's is the feed's (feature: offline.cache).
  @State private var healthFresh = Freshness()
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
        let list = setup ?? feed.sources
        let status = MemoryHome.status(feed.status, setup: list)
        MemoryHomeTop(status: status, knows: MemoryHome.knows(health, setup: list, cards: cards), openStatus: {
          if status.opens == .cap, let c = feed.cap { cap = CapSheet(editor: editor(c)) } else { open(.memory(.details)) }
        }, openCards: { open(.memory(.cards)) }, ask: { asking = true })
        VStack(alignment: .leading, spacing: 10) {
          MemoryHeading(MemoryHome.needsHeader)
          MemoryNeeds(MemoryHome.needs(o, setup: list, issues: issues)) { n in
            if n.isReview { open(.memory(.review(n.kind))) }
            else if let id = n.source, list?[id] != nil { open(.source(MemorySourceRoute(id: id))) }
            else { openConnections() }
          }
        }
        if !o.sources.isEmpty {
          VStack(alignment: .leading, spacing: 10) {
            MemoryHeading(MemoryHome.sourcesHeader)
            MemorySources(sources: o.sources, backend: store.backend, connections: feed.connections != nil, refresh: {
              Task { await feed.refresh(store.backend) }
            }, openSource: list == nil ? nil : { id in if list?[id] != nil { open(.source(MemorySourceRoute(id: id))) } })
            .environment(\.openConnections, openConnections)
          }
        }
        if let p = healthProblem {
          Label(p, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(SecretsBadge.quietText)
        }
        MemoryDetailsRow { open(.memory(.details)) }
      }
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    // feature: offline.cache
    // The page draws what this iPhone kept at once; the one indicator says when it is not fresh (as the Mac's Memory).
    .freshness([feed.freshness, healthFresh])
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
    .sheet(isPresented: $asking) {
      MemoryAskPrompt(send: { prompt in asking = false; Task { await ask(prompt) } }, cancel: { asking = false })
        .presentationDetents([.medium])
    }
  }

  private func editor(_ c: MemoryCap) -> MemoryCapEditor {
    MemoryCapEditor(cap: c) { [backend = store.backend] a in try await backend.setMemoryImportCap(a) }
  }

  /// A new chat with the question as its draft; Chats opens it, he reads it and sends it.
  private func ask(_ prompt: String) async {
    guard let c = await store.newChat() else { return }
    store.drafts.set(ChatDraft(text: prompt), for: c.id)
    openChat(c.id)
  }

  private func followHealth() async {
    while !Task.isCancelled {
      await loadHealth()
      try? await Task.sleep(for: .seconds(300))
    }
  }

  private func loadHealth() async {
    // What the page's top says first (what it knows), then what needs him, then each source's setup: each as this
    // iPhone kept it at once, then the server's (offline: the kept one).
    let backend = store.backend
    healthFresh.keeps = backend.keepsAnswers
    // A server without data health (not the owner, not set up) says nothing here.
    healthFresh.words = { e in
      if let g = e as? GatewayError, [403, 404, 501].contains(g.status) { return "" }
      return PlainReason.of(e)
    }
    await healthFresh.load({ try await backend.graphHealth() }) { health = $0 }
    if health == nil, let p = healthFresh.problem, !Freshness.text(p).isEmpty { healthProblem = Freshness.text(p) } else { healthProblem = nil }
    // (as this iPhone kept them first: the row does not change its words a moment after it shows)
    if cards == nil, backend.keepsAnswers { cards = await CacheRead.only { try await backend.graphCards() }?.value }
    cards = (try? await CacheRead.reading(into: CacheRead.Log()) { try await backend.graphCards() }) ?? cards
    issues = (try? await CacheRead.reading(into: CacheRead.Log()) { try await backend.graphIssues() }) ?? issues
    setup = (try? await CacheRead.reading(into: CacheRead.Log()) { try await backend.memorySources() }) ?? setup
  }
}

/// Where a tap on the Memory page goes: a part of Memory, or a source's page.
enum AnyMemoryRoute {
  case memory(MemoryRoute)
  case source(MemorySourceRoute)
}

// iOS only: the Mac shows Details in its detail column (MemoryView.swift); the phone pushes it as a screen.
/// Memory ▸ Details on the phone: how memory is filled (the import, its cap), then the few numbers worth knowing.
struct MemoryDetailsScreen: View {
  let store: Store
  @State private var health: GraphHealth?
  @State private var cap: CapSheet?
  private var feed: MemoryImportFeed { .shared }

  private struct CapSheet: Identifiable {
    let editor: MemoryCapEditor
    var id: ObjectIdentifier { ObjectIdentifier(editor) }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        if let m = feed.shown {
          VStack(alignment: .leading, spacing: 10) {
            MemoryHeading(MemoryHome.howTitle)
            GraphCard(padding: 14) {
              MemoryImportStatus(status: m, changeCap: feed.cap.map { c in { cap = CapSheet(editor: MemoryCapEditor(cap: c) { [backend = store.backend] a in try await backend.setMemoryImportCap(a) }) } })
            }
          }
        }
        MemoryNumbers(MemoryHome.details(health))
      }
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(MemoryHome.detailsTitle)
    .task { health = try? await store.backend.graphHealth() }
    .sheet(item: $cap) { c in
      MemoryCapSheet(editor: c.editor, saved: { Task { await feed.refresh(store.backend) } }) { cap = nil }
    }
  }
}

// iOS only: the Mac shows the subjects in its detail column (MemoryView.swift); the phone pushes them as a screen.
// feature: memory.cards
/// Memory ▸ What Suslik knows on the phone (the shared MemorySubjectsView).
struct MemorySubjectsScreen: View {
  let store: Store
  var open: (MemoryRoute) -> Void = { _ in }
  @State private var cards: MemoryCards?
  @State private var fresh = Freshness()

  var body: some View {
    ScrollView {
      MemorySubjectsView(cards: cards, problem: fresh.problem.map(Freshness.text)) { open(.subject($0)) }.padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .freshness([fresh])
    .navigationTitle(MemoryCards.title)
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task { await load() }
  }

  private func load() async {
    fresh.keeps = store.backend.keepsAnswers
    await fresh.load({ [backend = store.backend] in try await backend.graphCards() }) { cards = $0 }
  }
}

// iOS only: the Mac shows a subject in its detail column (MemoryView.swift); the phone pushes it as a screen.
/// A subject's cards on the phone (the shared MemorySubjectView), with the phone's own search.
struct MemorySubjectScreen: View {
  let subject: MemoryCards.Subject
  var open: (MemoryRoute) -> Void = { _ in }
  @State private var search = ""

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        MemorySubjectView(subject: subject, search: search) { open(.card($0)) }
      }
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .searchable(text: $search, prompt: "Search cards")
    .navigationTitle(subject.title)
    .navigationBarTitleDisplayMode(.inline)
  }
}

// iOS only: the Mac shows a card in its detail column (MemoryView.swift); the phone pushes it as a screen.
/// One card on the phone (the shared MemoryCardView). Its name is on the page, whole: a bar would cut a long one.
struct MemoryCardScreen: View {
  let card: MemoryCards.Card

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        MemoryCardView(card: card, follow: { link in if let u = URL(string: link) { Platform.open(u) } })
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle("")
    .navigationBarTitleDisplayMode(.inline)
  }
}

// iOS only: the Mac shows a review in its detail column (MemoryView.swift); the phone pushes it as a screen.
// feature: memory.review
/// A review of one kind of problem on the phone (the shared MemoryReviewView).
struct MemoryReviewScreen: View {
  let store: Store
  let kind: String
  var openChat: (Int64) -> Void = { _ in }
  @State private var model: MemoryReviewModel?

  var body: some View {
    ScrollView {
      Group {
        if let model {
          MemoryReviewView(model: model, ask: { prompt in
            Task {
              guard let c = await store.newChat() else { return }
              store.drafts.set(ChatDraft(text: prompt), for: c.id)
              openChat(c.id)
            }
          }, follow: { link in if let u = URL(string: link) { Platform.open(u) } })
        } else {
          ProgressView().frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .padding(16)
    }
    .background(Color(uiColor: .systemGroupedBackground))
    .navigationTitle(MemoryHome.reviewTitle(kind))
    .task {
      let m = MemoryReviewModel(kind: kind, backend: store.backend)
      model = m
      await m.load()
    }
  }
}
