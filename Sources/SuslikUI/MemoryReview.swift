import SwiftUI
import SuslikKit

// feature: memory.page, memory.review
/// One kind of data problem to answer (Memory ▸ Needs you ▸ a row): its problems, the answers he gave, the ones waiting
/// for the server. An answer takes its card away at once and is queued (kept in the defaults, sent again while there is
/// no network or no server); a refused one brings its card back with the server's reason. Mac and iPhone share it.
@MainActor @Observable
public final class MemoryReviewModel {
  public let kind: String
  public private(set) var issues: GraphIssues?
  public private(set) var problem: String?
  /// Answers sent and not confirmed yet (issue id → action kind), and those waiting for the network.
  public private(set) var pending: [String: String] = [:]
  public private(set) var waiting: Set<String> = []
  /// What the last answers did, said in a line ("Kept as is: «…»").
  public private(set) var done: [String] = []
  public var error: String?
  @ObservationIgnored private let backend: SectionsBackend
  @ObservationIgnored private let queue: GraphFixQueue
  @ObservationIgnored private var retry: Task<Void, Never>?

  public init(kind: String, backend: SectionsBackend, defaults: UserDefaults? = .standard) {
    self.kind = kind
    self.backend = backend
    queue = GraphFixQueue(defaults: defaults, key: "memory.review.pendingFixes")
    pending = Dictionary(queue.all.map { ($0.issueId, $0.kind) }, uniquingKeysWith: { a, _ in a })
  }

  /// This kind's problems, worst first; answered ones out.
  public var items: [GraphIssue] {
    (issues?.items ?? []).filter { $0.kind == kind && !(MemoryHome.primary($0).isEmpty && MemoryHome.more($0).isEmpty) }
      .sorted { ($0.severityRank, -$0.score) < ($1.severityRank, -$1.score) }
  }

  /// How many there are on the server (the list may hold fewer).
  public var total: Int { max(items.count, issues?.counts[kind] ?? 0) }

  public func load() async {
    do {
      issues = try await backend.graphIssues(kind: kind)
      for id in pending.keys { issues?.drop(id) }
      problem = nil
    } catch {
      if issues == nil { problem = PlainReason.of(error) }
    }
    await flush()
  }

  /// An answer: queued and sent; its card leaves at once.
  public func answer(_ a: GraphIssue.Action, on issue: GraphIssue, input: String? = nil) async {
    let fix: PendingGraphFix
    do { fix = try PendingGraphFix(a, issue: issue.id, input: input) } catch {
      self.error = PlainReason.of(error)
      return
    }
    queue.add(fix)
    pending[issue.id] = fix.kind
    issues?.drop(issue.id)
    done.insert(Self.outcome(fix.kind) + ": " + MemoryHome.cardTitle(issue), at: 0)
    if done.count > 3 { done.removeLast(done.count - 3) }
    await send(fix)
  }

  public static func outcome(_ kind: String) -> String {
    switch kind {
    case "fix_date": String(localized: "Date fixed")
    case "remove": String(localized: "Removed")
    case "fine": String(localized: "Kept as is")
    case "merge": String(localized: "Same person")
    case "different": String(localized: "Different people")
    case "not_person": String(localized: "Not a person")
    case "rename": String(localized: "Renamed")
    default: String(localized: "Done")
    }
  }

  private func send(_ fix: PendingGraphFix) async {
    do {
      try await backend.graphFix(fix)
      queue.remove(fix.issueId)
      waiting.remove(fix.issueId)
      pending[fix.issueId] = nil
      error = nil
    } catch let e where GraphFixQueue.retryable(e) {
      waiting.insert(fix.issueId)
      retryLater()
    } catch {
      queue.remove(fix.issueId)
      waiting.remove(fix.issueId)
      pending[fix.issueId] = nil
      self.error = PlainReason.of(error)
      await load()
    }
  }

  private func flush() async {
    for f in queue.all where waiting.contains(f.issueId) || pending[f.issueId] != nil { await send(f) }
  }

  private func retryLater() {
    guard retry == nil else { return }
    retry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(20))
      guard let self else { return }
      self.retry = nil
      if !self.waiting.isEmpty { await self.flush() }
    }
  }
}

/// The review screen: what this is in one sentence, then a card per problem with its answers as buttons.
public struct MemoryReviewView: View {
  @Bindable public var model: MemoryReviewModel
  /// A new chat with [prompt] for him to send (the card menu's Ask Suslik).
  public var ask: (String) -> Void
  /// A suslik:// link (a person's page, from the card menu's Open).
  public var follow: (String) -> Void
  @State private var dating: (issue: GraphIssue, action: GraphIssue.Action)?
  @State private var day = Date()
  @State private var confirming: (issue: GraphIssue, action: GraphIssue.Action)?
  @State private var renaming: (issue: GraphIssue, action: GraphIssue.Action)?
  @State private var newName = ""
  private struct Done: Identifiable { var id: String { "done" } }

  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let intro = MemoryHome.reviewIntro(model.kind) {
        Text(intro).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("memory review intro")
      }
      ForEach(model.done, id: \.self) { line in
        Label(line, systemImage: "checkmark.circle").font(.callout).foregroundStyle(SecretsBadge.quietText).lineLimit(2)
      }
      if !model.waiting.isEmpty {
        Label(String(localized: "Waiting to sync: \(model.waiting.count). Sent when the server can be reached."), systemImage: "arrow.triangle.2.circlepath")
          .font(.callout).foregroundStyle(SecretsBadge.quietText)
      }
      if let e = model.error { Label(e, systemImage: "exclamationmark.circle").font(.callout).foregroundStyle(SecretsBadge.badText) }
      if model.issues == nil {
        if let p = model.problem { Label(p, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText) }
        else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
      } else if model.items.isEmpty {
        MemoryRows([Done()]) { _ in
          MemoryRow(symbol: "checkmark", tint: MemoryRow.green, title: MemoryHome.reviewDone, probe: "memory review done")
        }
      } else {
        ForEach(model.items) { issue in card(issue) }
        if model.total > model.items.count {
          Text("Showing \(model.items.count.formatted()) of \(model.total.formatted()). Answer these and the next ones come.")
            .font(.callout).foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
    .sheet(isPresented: Binding(get: { dating != nil }, set: { if !$0 { dating = nil } })) {
      VStack(alignment: .leading, spacing: 12) {
        Text(MemoryHome.fixDateTitle).font(.headline)
        if let d = dating { Text(MemoryHome.fixDateHint(d.issue)).font(.callout).foregroundStyle(SecretsBadge.quietText) }
        DatePicker("", selection: $day, displayedComponents: .date).datePickerStyle(.graphical).labelsHidden()
        HStack {
          Spacer()
          Button("Cancel", role: .cancel) { dating = nil }.keyboardShortcut(.cancelAction)
          Button("Save") {
            guard let d = dating else { return }
            dating = nil
            Task { await model.answer(d.action, on: d.issue, input: Self.iso(day)) }
          }.keyboardShortcut(.defaultAction)
        }
      }
      .padding(20)
      .frame(minWidth: 320)
      .presentationDetents([.medium, .large])
    }
    .confirmationDialog(confirmTitle, isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), titleVisibility: .visible) {
      if let c = confirming {
        Button(GraphText.action(c.action).replacingOccurrences(of: "…", with: ""), role: c.action.kind == "remove" ? .destructive : nil) {
          Task { await model.answer(c.action, on: c.issue) }
        }
        Button("Cancel", role: .cancel) {}
      }
    }
    .alert("Rename", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Name", text: $newName)
      Button("Rename") {
        guard let r = renaming else { return }
        let name = newName
        Task { await model.answer(r.action, on: r.issue, input: name) }
      }
      .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
      Button("Cancel", role: .cancel) {}
    }
  }

  private var confirmTitle: String {
    guard let c = confirming else { return "" }
    switch c.action.kind {
    case "remove": return MemoryHome.removeConfirm
    case "merge", "different":
      if case .pair(let a, let b) = c.issue.subject {
        return c.action.kind == "merge" ? String(localized: "Are «\(a.name)» and «\(b.name)» the same person?")
          : String(localized: "Are «\(a.name)» and «\(b.name)» different people?")
      }
      return ""
    default: return ""
    }
  }

  @ViewBuilder private func card(_ issue: GraphIssue) -> some View {
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        MemoryRow(symbol: MemoryRow.needSymbol(issue.kind), tint: MemoryRow.amber, title: MemoryHome.cardTitle(issue),
                  detail: MemoryHome.cardDetail(issue), probe: "memory review card")
        Divider().padding(.leading, 52)
        // Side by side where they fit; else one under another (a phone's narrow card), each label whole, never broken.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { buttons(issue); Spacer(minLength: 0); moreMenu(issue) }
          HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) { buttons(issue) }
            Spacer(minLength: 0)
            moreMenu(issue)
          }
        }
        .padding(.leading, 52).padding(.trailing, 12).padding(.vertical, 10)
      }
    }
  }

  @ViewBuilder private func buttons(_ issue: GraphIssue) -> some View {
    ForEach(MemoryHome.primary(issue)) { a in
      Button { act(a, issue) } label: { Text(GraphText.action(a)).lineLimit(1).fixedSize() }
        .buttonStyle(.bordered)
        .tint(a.kind == "remove" || a.kind == "not_person" ? .red : nil)
    }
  }

  @ViewBuilder private func moreMenu(_ issue: GraphIssue) -> some View {
    let more = MemoryHome.more(issue)
    if !more.isEmpty {
      Menu {
        ForEach(more) { a in Button(GraphText.action(a)) { act(a, issue) } }
      } label: { Image(systemName: "ellipsis.circle").accessibilityLabel("More") }
        .menuIndicator(.hidden)
        .fixedSize()
    }
  }

  private func act(_ a: GraphIssue.Action, _ issue: GraphIssue) {
    switch a.kind {
    case "fix_date":
      day = a.body["date"].flatMap(Self.day) ?? Date()
      dating = (issue, a)
    case "remove", "merge", "different": confirming = (issue, a)
    case "rename":
      newName = a.body["name"] ?? ""
      renaming = (issue, a)
    case "ask": if let p = a.prompt { ask(p) }
    case "open": if let l = a.link { follow(l) }
    default: Task { await model.answer(a, on: issue) }
    }
  }

  /// "2026-12-01" ⇄ that calendar day (noon UTC, so no zone moves it).
  static func day(_ s: String) -> Date? {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
    let p = s.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return c.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
  }

  static func iso(_ d: Date) -> String {
    let c = Calendar.autoupdatingCurrent.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1)
  }

  public init(model: MemoryReviewModel, ask: @escaping (String) -> Void, follow: @escaping (String) -> Void) {
    self.model = model; self.ask = ask; self.follow = follow
  }
}
