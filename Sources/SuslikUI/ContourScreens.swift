import SwiftUI
import SuslikKit

// feature: contours.edit
/// The proposed starter set, edited before anything is sorted: rename, describe, delete, add, each flag with the
/// proposal's reason (`quotable_ok` starts off whatever the proposal says), then saved once.
struct ContourProposalView: View {
  @Bindable var model: ContoursModel
  var back: () -> Void
  @State private var drafts: [ContourDraft]?
  @State private var error: String?
  @State private var saving = false

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let p = model.proposal {
        ContourIntro(text: p.text)
        if let e = p.error ?? error { ContourNotice(notice: .init(text: e, bad: true)) }
        switch p.state {
        case .working, .none:
          ProgressView().controlSize(.small)
        case .failed:
          EmptyView()
        case .ready:
          if let drafts {
            ForEach(Binding(get: { drafts }, set: { self.drafts = $0 })) { $d in
              VStack(alignment: .trailing, spacing: 6) {
                ContourDraftFields(draft: $d, words: p.words)
                Button(role: .destructive) { self.drafts?.removeAll { $0.id == d.id } } label: {
                  ContourButtonLabel(text: p.words["delete"], symbol: "trash")
                }
                .buttonStyle(.borderless)
              }
            }
            HStack(spacing: 12) {
              Button { self.drafts?.append(ContourDraft()) } label: { Label(p.words["addContour"], systemImage: "plus") }
                .buttonStyle(.bordered)
              Spacer(minLength: 0)
              Button { save(drafts) } label: { ContourButtonLabel(text: p.words["save"], symbol: "checkmark") }
                .buttonStyle(.borderedProminent)
                .disabled(saving || drafts.isEmpty || !drafts.allSatisfy(\.named))
            }
          }
        }
      } else if model.proposalFresh.problem != nil {
        LoadProblemView(freshness: model.proposalFresh)
      } else {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task {
      await model.loadProposal()
      start()
      await model.followProposal()
      start()
    }
  }

  /// The list he edits, from the proposal once it is ready (kept as he changes it after).
  private func start() {
    guard drafts == nil, let p = model.proposal, p.state == .ready else { return }
    drafts = p.contours.map(ContourDraft.init)
  }

  private func save(_ list: [ContourDraft]) {
    saving = true
    Task {
      error = await model.saveProposal(list)
      saving = false
      if error == nil { back() }
    }
  }
}

// feature: contours.edit, contours.review
/// One contour: its description, counts and marks, who labelled its items, its flags, its review queue and "Find items
/// to quote", and rename, describe, merge, split and delete (each that sorts again shows what it costs first).
struct ContourDetailView: View {
  @Bindable var model: ContoursModel
  let id: String
  var open: (ContourRoute) -> Void
  var back: () -> Void
  @State private var sheet: Sheet?
  @State private var confirming: ContourConfirm?
  /// What the open sheet edits: a name or a description, the two contours of a split, the contour to merge into.
  @State private var text = ""
  @State private var drafts: [ContourDraft] = []
  @State private var into: String?

  enum Sheet: Identifiable {
    case rename, describe, merge, split
    var id: Self { self }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let c = model.contour(id), let p = model.shown {
        content(c, p)
      } else if model.page == nil {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task {
      if model.page == nil { await model.load() }
      if ContoursPlace.takeCapture("preview:") == "delete", let c = model.contour(id) { ask(.delete(c), title: c.name) }
    }
    .sheet(item: $sheet) { s in sheetView(s) }
    .sheet(item: $confirming) { c in
      ContourForms.confirm(c, cancel: model.words["cancel"]) { confirming = nil } act: {
        confirming = nil
        Task {
          guard await model.apply(c.change) else { return }
          // Merged away or deleted: its page is gone.
          switch c.change { case .merge, .delete, .split: back(); default: break }
        }
      }
    }
  }

  @ViewBuilder private func content(_ c: Contour, _ p: ContoursPage) -> some View {
    let w = p.words
    ContourIntro(text: c.description)
    // Its counts and marks; a click opens its review queue.
    MemoryRows([c], tap: { _ in open(.review(c.id)) }) { c in
      MemoryRow(symbol: "checklist", tint: MemoryRow.blue, title: c.line, opens: true, tags: c.badges, pending: model.isPending(c.id), probe: "contour line")
    }
    if c.quotable, let q = p.link("quote") {
      MemoryRows([q], tap: { _ in open(.quote(c.id)) }) { q in
        MemoryRow(symbol: "quote.bubble", tint: MemoryRow.purple, title: q.title, detail: q.line, opens: true, probe: "contour quote")
      }
    }
    if let s = c.shares {
      let parts = [(w["byFloor"], s.floor), (w["byModel"], s.model), (w["byOwner"], s.owner)].filter { !$0.0.isEmpty }
      if !parts.isEmpty {
        GraphCard(padding: 0) {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
              if i > 0 { Divider().padding(.leading, 12) }
              SourceRow(title: part.0, probe: "share \(i)") { SourceValue(text: ContoursHome.percent(part.1)) }
            }
          }
        }
      }
    }
    if !c.flags.isEmpty {
      GraphCard(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(c.flags) { f in
            if f.id != c.flags.first?.id { Divider().padding(.leading, 12) }
            SourceRow(title: f.label, detail: f.help.isEmpty ? nil : f.help, probe: "flag \(f.id)") {
              Toggle(f.label, isOn: Binding(get: { f.on }, set: { v in Task { await model.setFlag(c, f.id, on: v) } }))
                .toggleStyle(.switch).labelsHidden()
            }
          }
        }
      }
    }
    FlowLayout(spacing: 8) {
      button(w["rename"], "pencil") { text = c.name; sheet = .rename }
      button(w["description"], "text.alignleft") { text = c.description; sheet = .describe }
      if p.contours.count > 1 { button(w["merge"], "arrow.triangle.merge") { into = nil; sheet = .merge } }
      button(w["split"], "arrow.triangle.branch") { drafts = [ContourDraft(name: c.name), ContourDraft()]; sheet = .split }
      Button(role: .destructive) { ask(.delete(c), title: c.name) } label: { ContourButtonLabel(text: w["delete"], symbol: "trash") }
        .buttonStyle(.bordered)
    }
  }

  private func button(_ text: String, _ symbol: String, _ act: @escaping () -> Void) -> some View {
    Button(action: act) { ContourButtonLabel(text: text, symbol: symbol) }.buttonStyle(.bordered)
  }

  @ViewBuilder private func sheetView(_ s: Sheet) -> some View {
    if let c = model.contour(id), let p = model.shown {
      let w = p.words
      switch s {
      case .rename:
        ContourForms.text(title: w["rename"], field: w["name"], text: $text, words: w, action: w["save"]) { name in
          sheet = nil
          Task { await model.rename(c, to: name) }
        } close: { sheet = nil }
      case .describe:
        ContourForms.text(title: c.name, field: w["description"], text: $text, long: true, words: w, action: w["save"]) { text in
          sheet = nil
          ask(.describe(c, text.trimmingCharacters(in: .whitespacesAndNewlines)), title: c.name)
        } close: { sheet = nil }
      case .merge:
        ContourForms.merge(from: c, others: p.contours.filter { $0.id != c.id }, into: $into, words: w) { into in
          sheet = nil
          ask(.merge(c, into: into), title: c.name)
        } close: { sheet = nil }
      case .split:
        ContourForms.drafts(title: w["split"], drafts: $drafts, words: w, action: w["split"]) { list in
          sheet = nil
          guard list.count == 2 else { return }
          ask(.split(c, list[0], list[1]), title: c.name)
        } close: { sheet = nil }
      }
    }
  }

  /// The change's cost first (needs the server), then his confirmation.
  private func ask(_ change: ContourChange, title: String) {
    Task { if let pv = await model.preview(change) { confirming = ContourConfirm(title: title, change: change, preview: pv) } }
  }
}

// feature: contours.review, contours.quote
/// A contour's review queue (or the items not sorted yet), or "Find items to quote" in one: each item's text, where it
/// comes from and when, its contours with how sure the labeller was, why it is here and its notes; Right, Move to…
/// and Also… in the queue, and May be quoted where it can be. An answer takes the item off the queue at once, online or
/// not; a mark is drawn as made.
struct ContourItemsView: View {
  @Bindable var model: ContoursModel
  /// The contour (or "unsorted"); nil in "Find items to quote" opened from the page: the first contour that may be quoted.
  let contour: String?
  let search: Bool
  @State private var query = ContoursPlace.takeCapture("query:") ?? ""
  @State private var picked: String?

  private var id: String? {
    picked ?? contour ?? model.shown?.contours.first(where: \.quotable)?.id
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if let l = model.items, !l.text.isEmpty { ContourIntro(text: l.text) }
      if search { searchBar }
      if let l = model.items {
        let shown = model.shownItems
        if shown.isEmpty {
          if !l.empty.isEmpty {
            MemoryRows([Empty()]) { _ in MemoryRow(symbol: "checkmark", tint: MemoryRow.green, title: l.empty, probe: "contour items empty") }
          }
        } else {
          ForEach(shown) { item in ContourItemCard(model: model, item: item, review: !search) }
        }
      } else if model.itemsFresh.problem != nil {
        LoadProblemView(freshness: model.itemsFresh)
      } else if !search {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task(id: search ? "\(id ?? ""):\(query)" : (contour ?? "")) {
      guard let id else { if model.page == nil { await model.load() }; return }
      if search {
        // A pause while he types; each new letter asks again.
        if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        if Task.isCancelled { return }
        await model.search(id, query)
      } else {
        await model.loadReview(id)
      }
    }
  }

  private struct Empty: Identifiable { var id: String { "empty" } }

  @ViewBuilder private var searchBar: some View {
    let quotable = model.shown?.contours.filter(\.quotable) ?? []
    HStack(spacing: 10) {
      if contour == nil, quotable.count > 1 {
        Menu {
          ForEach(quotable) { c in Button(c.name) { picked = c.id } }
        } label: { Text(quotable.first { $0.id == id }?.name ?? "").lineLimit(1) }
        .fixedSize()
      }
      TextField(model.words["search"], text: $query).textFieldStyle(.roundedBorder)
    }
  }
}

/// One item and his answers to it.
struct ContourItemCard: View {
  @Bindable var model: ContoursModel
  let item: ContourItems.Item
  let review: Bool

  var body: some View {
    let w = model.words
    let others = model.shown?.contours ?? []
    // Why it cannot be quoted only where marks are what he is doing (Find items to quote), not in the review.
    let lines = [ContoursHome.labels(item), ContoursHome.itemLine(item), item.whyText, review ? "" : item.quote.flatMap { $0.can ? nil : $0.why } ?? ""]
      .filter { !$0.isEmpty }
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        MemoryRow(symbol: item.kind == "episode" ? "bubble.left.and.bubble.right" : "text.quote", tint: MemoryRow.blue, title: item.text,
                  detail: lines.joined(separator: "\n"), tags: item.notes, pending: model.isPending(item.ref), probe: "contour item")
        if review || item.quote?.can == true {
          Divider().padding(.leading, 52)
          FlowLayout(spacing: 8) {
            if review {
              Button { Task { await model.answer(item, .right) } } label: { ContourButtonLabel(text: w["right"], symbol: "checkmark") }
                .buttonStyle(.bordered)
              Menu {
                ForEach(others) { c in Button(c.name) { Task { await model.answer(item, .move, contour: c.id) } } }
              } label: { ContourButtonLabel(text: w["moveTo"], symbol: "arrow.right") }
              .menuStyle(.button).buttonStyle(.bordered).menuIndicator(.hidden).fixedSize()
              let more = others.filter { c in !item.contours.contains { $0.id == c.id } }
              if !more.isEmpty {
                Menu {
                  ForEach(more) { c in Button(c.name) { Task { await model.answer(item, .also, contour: c.id) } } }
                } label: { ContourButtonLabel(text: w["also"], symbol: "plus") }
                .menuStyle(.button).buttonStyle(.bordered).menuIndicator(.hidden).fixedSize()
              }
            }
            if let q = item.quote, q.can {
              Button { Task { await model.answer(item, q.on ? .unquote : .quote) } } label: {
                Label { ContourButtonLabel(text: q.on ? w["unquote"] : w["quote"], symbol: "quote.bubble") } icon: {
                  Image(systemName: q.on ? "quote.bubble.fill" : "quote.bubble")
                }
              }
              .buttonStyle(.bordered)
            }
          }
          .padding(.leading, 52).padding(.trailing, 12).padding(.vertical, 10)
        }
      }
    }
  }
}

// feature: contours.floors
/// Where things come from: each source with its suggested floor and why, the contours he picks for it, and Confirm. A
/// source others write is not sorted until he confirms; an empty floor is a choice too.
struct ContourFloorsView: View {
  @Bindable var model: ContoursModel
  /// His choice per source, while he picks (from its floor, else the suggestion).
  @State private var choice: [String: Set<String>] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let f = model.shownFloors {
        ContourIntro(text: f.text)
        ForEach(f.sources) { s in source(s, f) }
      } else if model.floorsFresh.problem != nil {
        LoadProblemView(freshness: model.floorsFresh)
      } else {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task { await model.loadFloors() }
  }

  private func source(_ s: ContourFloors.Source, _ f: ContourFloors) -> some View {
    let picked = choice[s.id] ?? Set(s.start)
    let changed = !s.confirmed || picked != Set(s.floor)
    return GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        MemoryRow(symbol: s.confirmed ? "checkmark.circle" : "exclamationmark.circle", tint: s.confirmed ? MemoryRow.green : MemoryRow.amber,
                  title: s.label, detail: [s.line, s.reason ?? ""].filter { !$0.isEmpty }.joined(separator: "\n"),
                  pending: model.isPending(s.id), probe: "floor \(s.id)")
        Divider().padding(.leading, 52)
        VStack(alignment: .leading, spacing: 10) {
          FlowLayout(spacing: 14) {
            ForEach(f.contours) { c in
              Toggle(c.name, isOn: Binding(get: { picked.contains(c.id) }, set: { on in
                var p = picked
                if on { p.insert(c.id) } else { p.remove(c.id) }
                choice[s.id] = p
              }))
              .choiceToggle()
              .fixedSize()
            }
          }
          if changed {
            Button {
              let ids = f.contours.map(\.id).filter(picked.contains)
              Task { await model.confirmFloor(s.id, ids); choice[s.id] = nil }
            } label: { ContourButtonLabel(text: model.words["confirm"], symbol: "checkmark") }
            .buttonStyle(.bordered)
          }
        }
        .padding(.leading, 52).padding(.trailing, 12).padding(.vertical, 10)
      }
    }
  }
}

// feature: statements.edit
/// Things people may know about me: his own short sentences, each with its contours; add, change, delete. A sentence
/// that names someone else is refused with the server's words, the editor still open.
struct ContourStatementsView: View {
  @Bindable var model: ContoursModel
  @State private var editing: Draft?

  struct Draft: Identifiable {
    var id: String
    /// nil: a new one.
    var statement: String?
    var text: String
    var contours: Set<String>
    var error: String?
  }

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let s = model.statements {
        ContourIntro(text: s.text)
        let list = model.shownStatements
        if list.isEmpty {
          if !s.empty.isEmpty {
            MemoryRows([Empty()]) { _ in MemoryRow(symbol: "text.quote", tint: MemoryRow.grey, title: s.empty, probe: "statements empty") }
          }
        } else {
          MemoryRows(list, tap: { st in
            // One still on its way is changed once the server has it.
            guard !st.id.hasPrefix("new:") else { return }
            editing = Draft(id: st.id, statement: st.id, text: st.text, contours: Set(st.contours))
          }) { st in
            MemoryRow(symbol: "text.quote", tint: MemoryRow.purple, title: st.text, detail: ContoursHome.statementLine(st),
                      opens: !st.id.hasPrefix("new:"), pending: model.isPending(st.id), probe: "statement")
          }
        }
        Button { editing = Draft(id: UUID().uuidString, text: "", contours: []) } label: { Label(s.words["add"], systemImage: "plus") }
          .buttonStyle(.bordered)
      } else if model.statementsFresh.problem != nil {
        LoadProblemView(freshness: model.statementsFresh)
      } else {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task {
      await model.loadStatements()
      // The captures: a statement written and saved as he would (a refusal stays in the editor, with its words).
      if let text = ContoursPlace.takeCapture("statement:"), let s = model.statements {
        let d = Draft(id: UUID().uuidString, text: text, contours: Set(s.contours.prefix(1).map(\.id)))
        editing = d
        save(d)
      }
    }
    .sheet(item: $editing) { d in editor(d) }
  }

  private struct Empty: Identifiable { var id: String { "empty" } }

  @ViewBuilder private func editor(_ d: Draft) -> some View {
    let w = model.words
    let names = model.statements?.contours ?? []
    let binding = Binding<Draft>(get: { editing ?? d }, set: { editing = $0 })
    SecretsSheet(title: model.statements?.title ?? "", width: 480, action: w["save"],
                 canAct: !binding.wrappedValue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !binding.wrappedValue.contours.isEmpty,
                 act: { save(binding.wrappedValue) }, closeTitle: w["cancel"], close: { editing = nil }) {
      TextField(w["statement"], text: binding.text, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
      FlowLayout(spacing: 14) {
        ForEach(names) { c in
          Toggle(c.name, isOn: Binding(get: { binding.wrappedValue.contours.contains(c.id) }, set: { on in
            if on { binding.wrappedValue.contours.insert(c.id) } else { binding.wrappedValue.contours.remove(c.id) }
          }))
          .choiceToggle().fixedSize()
        }
      }
      if let e = binding.wrappedValue.error { ContourNotice(notice: .init(text: e, bad: true)) }
      if let id = d.statement {
        Button(role: .destructive) {
          editing = nil
          Task { await model.deleteStatement(id) }
        } label: { ContourButtonLabel(text: w["delete"], symbol: "trash") }
        .buttonStyle(.bordered)
      }
    }
    .sheetWidth(480)
  }

  private func save(_ d: Draft) {
    let ids = (model.statements?.contours ?? []).map(\.id).filter(d.contours.contains)
    Task {
      if let refusal = await model.saveStatement(id: d.statement, text: d.text, contours: ids) {
        editing?.error = refusal
      } else {
        editing = nil
      }
    }
  }
}
