import SwiftUI
import SuslikKit
import SuslikUI

/// The iPhone's Graphs pages: his circles, and Pulse.
enum GraphsPage: String, CaseIterable, Identifiable {
  case circles, pulse
  var id: String { rawValue }
  var title: String {
    switch self {
    case .circles: String(localized: "Circles")
    case .pulse: String(localized: "Pulse")
    }
  }
}

// feature: graphs
// iOS only: Graphs on the iPhone as lists of the shared GraphCard (the Mac draws the circles on a canvas a pointer
// explores, which a phone's width cannot hold legibly): his circles, each opening its people, and Pulse. The answers
// and their words are SuslikKit's and SuslikUI's (GraphText), the same as the Mac's; a person opens their page.
struct GraphsScreen: View {
  let store: Store
  @State private var page: GraphsPage
  @State private var circles: GraphAnswer?
  @State private var pulse: PulseAnswer?
  @State private var problem: GraphProblem?

  init(store: Store) {
    self.store = store
    // The captures' Pulse ("-screen graphs-pulse").
    _page = State(initialValue: PhoneLaunch.current.screen == "graphs-pulse" ? .pulse : .circles)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Picker("Show", selection: $page) { ForEach(GraphsPage.allCases) { Text($0.title).tag($0) } }
          .pickerStyle(.segmented).labelsHidden()
        switch page {
        case .circles: if let circles { circlesPage(circles) }
        case .pulse: if let pulse { pulsePage(pulse) }
        }
      }
      .padding(.horizontal, 16).padding(.vertical, 8)
    }
    .overlay {
      if let problem, shown == nil { GraphsProblem(problem: problem) }
      else if shown == nil { ProgressView() }
    }
    .navigationTitle("Graphs")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load(force: true) }
    .task(id: page) { await load(force: false) }
  }

  private var shown: Any? { page == .circles ? circles as Any? : pulse as Any? }

  // MARK: circles

  @ViewBuilder private func circlesPage(_ a: GraphAnswer) -> some View {
    Text(GraphText.stats(a)).font(.subheadline).foregroundStyle(.secondary)
    if a.groups.isEmpty {
      GraphCard { Text("No circles yet: they come from your group chats, meetings and workplaces.").foregroundStyle(.secondary) }
    }
    ForEach(a.groups, id: \.circleId) { g in
      NavigationLink { CircleScreen(answer: a, group: g) } label: { circleCard(g, in: a) }
        .buttonStyle(.plain)
    }
  }

  private func circleCard(_ g: GraphGroup, in a: GraphAnswer) -> some View {
    let names = a.members(of: g.circleId).compactMap { a.node($0)?.name }
    return GraphCard {
      HStack(alignment: .top, spacing: 12) {
        GraphDot(slot: g.color, size: 12).padding(.top, 5)
        VStack(alignment: .leading, spacing: 3) {
          Text(GraphText.circleTitle(g)).font(.headline).lineLimit(2)
          Text(GraphText.circleAbout(g)).font(.subheadline).foregroundStyle(.secondary)
          if !names.isEmpty {
            Text(names.prefix(6).joined(separator: ", ") + (names.count > 6 ? "…" : ""))
              .font(.subheadline).lineLimit(2).padding(.top, 2)
          }
        }
        Spacer(minLength: 4)
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).padding(.top, 4)
      }
      .contentShape(Rectangle())
    }
  }

  // MARK: pulse

  @ViewBuilder private func pulsePage(_ p: PulseAnswer) -> some View {
    ForEach(p.lagging(sources: MemorySourceStates.current), id: \.source) { lag in
      GraphCard(padding: 12) {
        Label {
          Text("\(GraphText.source(lag.source)) data ends \(GraphText.day(lag.asOf)), so people you talk to there look quieter than they are.")
            .font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
      }
    }
    ForEach(PulseList.allCases) { list in
      let rows = list.items(p)
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          HStack(spacing: 6) {
            Image(systemName: list.icon).foregroundStyle(list == .lately ? Color.secondary : list.tint)
            Text(list.title).font(.headline)
            Spacer()
            Text("\(rows.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          }
          .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
          if rows.isEmpty {
            Text("Nobody here now.").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 14)
          }
          ForEach(rows) { item in
            Divider().padding(.leading, 52)
            NavigationLink(value: PersonRoute(id: item.id, name: item.name)) {
              PulseRowContent(item: item, list: list)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
    let sources = p.asOf.sorted { $0.key < $1.key }.map { "\(GraphText.source($0.key)) \(GraphText.day($0.value))" }
    Text("Data up to: \(sources.joined(separator: " · ")). An active day is a day with a message, an email or a meeting with them.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }

  // MARK: loading

  private func load(force: Bool) async {
    guard force || shown == nil else { return }
    do {
      if let info = try? await store.backend.graphsInfo(), !info.enabled { problem = .notSetUp; return }
      switch page {
      case .circles: circles = try await store.backend.graph(.network(limit: 60))
      case .pulse: pulse = try await store.backend.graphPulse()
      }
      problem = nil
    } catch where !GraphProblem.isCancellation(error) {
      problem = GraphProblem(error)
    } catch {}
  }
}

// feature: graphs
// iOS only: one circle on its own screen (the Mac shows it in the floating details panel over its canvas): what it is,
// where its name comes from, and its people, most important first, each opening their page.
struct CircleScreen: View {
  let answer: GraphAnswer
  let group: GraphGroup

  var body: some View {
    let members = answer.members(of: group.circleId).compactMap { answer.node($0) }
    List {
      Section {
        HStack(spacing: 12) {
          GraphDot(slot: group.color, size: 14)
          VStack(alignment: .leading, spacing: 2) {
            Text(group.label).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(GraphText.circleAbout(group)).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        if let s = GraphText.circleSubtitle(group) { Text(s).font(.subheadline).foregroundStyle(.secondary) }
        if let s = GraphText.nameSource(group) { Text(s).font(.footnote).foregroundStyle(.secondary) }
      }
      if !group.places.isEmpty {
        Section("Where") { ForEach(group.places, id: \.self) { Text(GraphText.place($0)) } }
      }
      Section("People") {
        ForEach(members) { n in
          let row = HStack(spacing: 12) {
            Badge(text: PeopleBook.initials(n.name), color: Badge.color(n.personId ?? n.id), size: 36)
            VStack(alignment: .leading, spacing: 2) {
              Text(n.name).lineLimit(1)
              let line = GraphText.memberLine(n, circle: group.circleId, in: answer)
              if !line.isEmpty { Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
          }
          if let id = n.personId { NavigationLink(value: PersonRoute(id: id, name: n.name)) { row } } else { row }
        }
      }
    }
    .navigationTitle(GraphText.circleTitle(group))
    .navigationBarTitleDisplayMode(.inline)
  }
}

// iOS only: why Graphs shows nothing (the Mac's GraphProblemView offers its sidebar's search and its choices).
private struct GraphsProblem: View {
  let problem: GraphProblem
  var body: some View {
    switch problem {
    case .notSetUp: ContentUnavailableView("Graphs Are Not Set Up on This Server", systemImage: "point.3.connected.trianglepath.dotted")
    case .notOwner: ContentUnavailableView("Only the Owner Can See This", systemImage: "lock")
    case .restarting: ContentUnavailableView("Graphs Are Restarting", systemImage: "hourglass", description: Text("Pull down to try again in a minute."))
    case .offline(let m), .failed(let m), .other(let m), .unknownPerson(let m), .ambiguous(let m, _):
      ContentUnavailableView("Can't Load Graphs", systemImage: "exclamationmark.triangle", description: Text(m))
    }
  }
}
