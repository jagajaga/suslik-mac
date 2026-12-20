import SwiftUI
import SuslikKit

// feature: contours.review, contours.edit, contours.floors, contours.quote, statements.edit
/// Memory ▸ Contours, every screen of it, on the Mac (its Memory part, in the detail column) and the iPhone (pushed):
/// the page (the first run's steps, then his contours, "Not sorted yet", the links and the cost), the proposal, a
/// contour's page, its review queue, "Find items to quote", the source floors and the statements. Every word is the
/// server's (ContoursPage's `title`, `text`, `line`, `words`…); the app adds only symbols, numbers it formats and times
/// in this device's zone. Built from the Memory page's pieces only (MemoryRows, MemoryRow, GraphCard, SourceRow, the
/// Settings sheet): no style of its own (GraphsComponentGuardTests, ContoursWordsGuardTests).
public struct ContoursPlace: View {
  @Bindable var model: ContoursModel
  let route: ContourRoute
  var open: (ContourRoute) -> Void
  /// Back to the screen before (a contour merged away or deleted, the proposal saved).
  var back: () -> Void

  public init(model: ContoursModel, route: ContourRoute, open: @escaping (ContourRoute) -> Void, back: @escaping () -> Void) {
    self.model = model; self.route = route; self.open = open; self.back = back
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      #if os(macOS)
      // The iPhone says it in its navigation bar.
      let title = Self.title(route, model)
      if !title.isEmpty {
        Text(title).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
          .contrastProbe("contours title")
      }
      #endif
      if let n = model.notice { ContourNotice(notice: n) }
      switch route {
      case .page: ContoursPageView(model: model, open: open)
      case .proposal: ContourProposalView(model: model, back: back)
      case .contour(let id): ContourDetailView(model: model, id: id, open: open, back: back)
      case .review(let id): ContourItemsView(model: model, contour: id, search: false)
      case .quote(let id): ContourItemsView(model: model, contour: id, search: true)
      case .floors: ContourFloorsView(model: model)
      case .statements: ContourStatementsView(model: model)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    // The page is read again while the host proposes or sorts, and changes made offline are tried again.
    .task { await model.follow() }
    .onChange(of: route) { _, _ in model.dismissNotice() }
  }

  public static let spacing: CGFloat = 18

  /// The captures' own first step on a screen as it opens (taken once): "query:<text>" typed into "Find items to quote",
  /// "preview:delete" a contour's Delete… as clicked (its preview), "statement:<text>" a new statement written and saved.
  @MainActor public static var captureFirst: String?

  /// [prefix]'s rest when the captures asked for it on this screen (and forgets it).
  @MainActor static func takeCapture(_ prefix: String) -> String? {
    guard let c = captureFirst, c.hasPrefix(prefix) else { return nil }
    captureFirst = nil
    return String(c.dropFirst(prefix.count))
  }

  /// The screen's title, as the server says it (the iPhone's navigation bar, the Mac's heading).
  @MainActor public static func title(_ route: ContourRoute, _ model: ContoursModel) -> String {
    switch route {
    case .page: model.shown?.title ?? ""
    case .proposal: model.proposal?.title ?? ""
    case .contour(let id): model.contour(id)?.name ?? ""
    case .review: model.items?.title ?? ""
    // Before he types, the page's own words for it.
    case .quote: model.items?.title ?? model.shown?.link("quote")?.title ?? ""
    case .floors: model.floors?.title ?? ""
    case .statements: model.statements?.title ?? ""
    }
  }
}

/// A line the server wrote about what just happened: a refusal's reason, a conflict, "this needs your server".
struct ContourNotice: View {
  let notice: ContoursModel.Notice
  /// The sign beside a line that is not a refusal: the cloud only where the line says the server can't be reached.
  var icon = "icloud.slash"
  var body: some View {
    Label {
      Text(notice.text).fixedSize(horizontal: false, vertical: true).contrastProbe("contours notice")
    } icon: {
      Image(systemName: notice.bad ? "exclamationmark.circle" : icon)
    }
    .font(.callout)
    .foregroundStyle(notice.bad ? SecretsBadge.badText : SecretsBadge.quietText)
  }
}

/// A sentence of the server's under a heading (a screen's `text`), in the second rank's words.
struct ContourIntro: View {
  let text: String
  var body: some View {
    if !text.isEmpty {
      Text(text).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("contours intro")
    }
  }
}

/// A button whose words are the server's; with none (a key it did not send), its symbol alone.
struct ContourButtonLabel: View {
  let text: String
  let symbol: String
  var body: some View {
    if text.isEmpty { Image(systemName: symbol) } else { Text(text).lineLimit(1).fixedSize() }
  }
}

// MARK: - the Memory page's entry

/// The Memory page's rows for Contours and "Things people may know about me", shown only where the server has them.
public struct ContoursEntry: View {
  @Bindable var model: ContoursModel
  var open: (ContourRoute) -> Void

  private struct Row: Identifiable { let id: String; let route: ContourRoute; let symbol: String; let title: String; let detail: String }

  public var body: some View {
    let rows = Self.rows(model.shown)
    if !rows.isEmpty {
      MemoryRows(rows, tap: { open($0.route) }) { r in
        MemoryRow(symbol: r.symbol, tint: MemoryRow.purple, title: r.title, detail: r.detail, opens: true, probe: "memory \(r.id)")
      }
    }
  }

  private static func rows(_ p: ContoursPage?) -> [Row] {
    guard let p, !p.title.isEmpty else { return [] }
    var out = [Row(id: "contours", route: .page, symbol: "square.stack.3d.up", title: p.title, detail: ContoursHome.entryDetail(p))]
    if let s = p.link("statements") {
      out.append(Row(id: "statements", route: .statements, symbol: "text.quote", title: s.title, detail: s.line))
    }
    return out
  }

  public init(model: ContoursModel, open: @escaping (ContourRoute) -> Void) { self.model = model; self.open = open }
}

// MARK: - the page

/// The page: the first run's step (the estimate and "Suggest my contours", the proposal on its way, the proposal, the
/// floors, the sorting's progress), then his contours, the items not sorted yet, the links and what sorting has cost.
struct ContoursPageView: View {
  @Bindable var model: ContoursModel
  var open: (ContourRoute) -> Void
  @State private var adding: ContourDraft?
  @State private var confirming: ContourConfirm?

  var body: some View {
    // What this device kept is drawn at once; the server's follows.
    Group { content }.task { await model.load() }
  }

  @ViewBuilder private var content: some View {
    if let p = model.shown {
      VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
        ContourIntro(text: p.text)
        ForEach(ContoursHome.parts(p), id: \.self) { part in self.part(part, p) }
      }
        .sheet(item: $adding) { _ in
          ContourForms.drafts(title: p.words["addContour"], drafts: Binding(get: { adding.map { [$0] } ?? [] }, set: { adding = $0.first }),
                              words: p.words, action: p.words["save"], flags: true) { list in
            guard let d = list.first else { return }
            adding = nil
            Task { if let pv = await model.preview(.add(d)) { confirming = ContourConfirm(title: d.name, change: .add(d), preview: pv) } }
          } close: { adding = nil }
        }
        .sheet(item: $confirming) { c in
          ContourForms.confirm(c, cancel: model.words["cancel"]) { confirming = nil } act: {
            confirming = nil
            Task { await model.apply(c.change) }
          }
        }
    } else if model.fresh.problem != nil {
      LoadProblemView(freshness: model.fresh)
    } else if model.available != false {
      ProgressView().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  @ViewBuilder private func part(_ part: ContoursHome.Part, _ p: ContoursPage) -> some View {
    switch part {
    case .banner:
      if let b = p.banner {
        MemoryRows([Line(id: "banner")]) { _ in
          MemoryRow(symbol: b.warning ? "exclamationmark.triangle" : "info.circle", tint: b.warning ? MemoryRow.amber : MemoryRow.blue,
                    title: b.text, probe: "contours banner")
        }
      }
    case .estimate:
      if let e = p.estimate {
        MemoryRows([Line(id: "estimate")]) { _ in
          MemoryRow(symbol: "hourglass", tint: MemoryRow.blue, title: e.text, probe: "contours estimate")
        }
      }
    case .waiting:
      ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
    case .action:
      if let a = p.action, let act = ContoursHome.action(a.id) {
        Button {
          switch act {
          case .propose: Task { await model.propose() }
          case .open(let r): open(r)
          }
        } label: { Text(a.label).fixedSize(horizontal: false, vertical: true) }
        .buttonStyle(.borderedProminent).controlSize(.large)
      }
    case .progress:
      if let pr = p.progress {
        MemoryRows([Line(id: "progress")]) { _ in
          MemoryRow(symbol: "arrow.triangle.2.circlepath", tint: MemoryRow.blue, title: pr.text, bar: pr.fraction ?? 0, probe: "contours progress")
        }
      }
    case .contours:
      MemoryRows(p.contours, tap: { open(.contour($0.id)) }) { c in ContourRow(contour: c, pending: model.isPending(c.id)) }
    case .unsorted:
      if let u = p.unsorted {
        MemoryRows([Line(id: "unsorted")], tap: { _ in open(.review("unsorted")) }) { _ in
          MemoryRow(symbol: "tray", tint: MemoryRow.grey, title: u.name, detail: u.line, opens: true, probe: "contours unsorted")
        }
      }
    case .links:
      MemoryRows(p.links, tap: { l in if let r = Self.route(l.id) { open(r) } }) { l in
        MemoryRow(symbol: Self.symbol(l.id), tint: MemoryRow.purple, title: l.title, detail: l.line, opens: Self.route(l.id) != nil, probe: "contours link \(l.id)")
      }
    case .add:
      Button { adding = ContourDraft() } label: { Label(p.words["addContour"], systemImage: "plus") }
        .buttonStyle(.bordered)
    case .cost:
      if let c = p.cost {
        Text(c.text).font(.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("contours cost")
      }
    }
  }

  private struct Line: Identifiable { let id: String }

  static func route(_ link: String) -> ContourRoute? {
    switch link {
    case "statements": .statements
    case "floors": .floors
    case "quote": .quote(nil)
    default: nil
    }
  }

  static func symbol(_ link: String) -> String {
    switch link {
    case "statements": "text.quote"
    case "floors": "square.3.layers.3d.down.right"
    case "quote": "quote.bubble"
    default: "link"
    }
  }
}

/// One contour in a list: its name, its counts line and its marks; locked when nothing of it ever leaves.
struct ContourRow: View {
  let contour: Contour
  var pending = false
  var body: some View {
    let locked = contour.flag(ContourFlag.neverOut)?.on == true
    MemoryRow(symbol: locked ? "lock" : "tag", tint: locked ? MemoryRow.red : MemoryRow.blue, title: contour.name, detail: contour.line,
              opens: true, tags: contour.badges, pending: pending, probe: "contour \(contour.id)")
  }
}

// MARK: - sheets

/// A change and what it will cost, waiting for his confirmation.
struct ContourConfirm: Identifiable {
  let id = UUID()
  let title: String
  let change: ContourChange
  let preview: ContourPreview
}

/// What Contours asks in the Settings sheet (SecretsSheet, the standard one): the preview to confirm, one or two
/// contours to write, a line to change, the contour to merge into. Each is the standard sheet with its fields, its
/// state held by the screen that opens it: no sheet of its own (ExtensionStandardGuardTests).
@MainActor enum ContourForms {
  /// The preview's sentence and what becomes stricter, with its own Confirm (POST …/preview's `text`, `narrows`,
  /// `confirm`).
  static func confirm(_ c: ContourConfirm, cancel: String, close: @escaping () -> Void, act: @escaping () -> Void) -> some View {
    SecretsSheet(title: c.title, width: 460, action: c.preview.confirm, act: act, closeTitle: cancel, close: close) {
      Text(c.preview.text).fixedSize(horizontal: false, vertical: true).contrastProbe("contours preview")
      ForEach(c.preview.narrows, id: \.self) { n in
        Label { Text(n).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "arrow.down.forward").foregroundStyle(MemoryRow.amber) }
          .font(.callout)
      }
    }
    .sheetWidth(460)
  }

  /// One or two contours to write (add one, split one in two): a name and a description each, and for a new one its
  /// two flags.
  static func drafts(title: String, drafts: Binding<[ContourDraft]>, words: ContourWords, action: String, flags: Bool = false,
                     done: @escaping ([ContourDraft]) -> Void, close: @escaping () -> Void) -> some View {
    SecretsSheet(title: title, width: 480, action: action, canAct: drafts.wrappedValue.allSatisfy(\.named), act: { done(drafts.wrappedValue) },
                 closeTitle: words["cancel"], close: close) {
      ForEach(drafts) { $d in ContourDraftFields(draft: $d, words: words, flags: flags) }
    }
    .sheetWidth(480)
  }

  /// One line to change (a contour's name, its description).
  static func text(title: String, field: String, text: Binding<String>, long: Bool = false, words: ContourWords, action: String,
                   done: @escaping (String) -> Void, close: @escaping () -> Void) -> some View {
    SecretsSheet(title: title, width: 460, action: action, canAct: !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                 act: { done(text.wrappedValue) }, closeTitle: words["cancel"], close: close) {
      if long {
        TextField(field, text: text, axis: .vertical).lineLimit(3...8).textFieldStyle(.roundedBorder)
      } else {
        TextField(field, text: text).textFieldStyle(.roundedBorder).onSubmit { done(text.wrappedValue) }
      }
    }
    .sheetWidth(460)
  }

  /// The contour [from] goes into: one of the others, picked from the same rows as the page's list.
  static func merge(from: Contour, others: [Contour], into: Binding<String?>, words: ContourWords, done: @escaping (Contour) -> Void,
                    close: @escaping () -> Void) -> some View {
    SecretsSheet(title: from.name, width: 460, action: words["merge"], canAct: into.wrappedValue != nil,
                 act: { if let c = others.first(where: { $0.id == into.wrappedValue }) { done(c) } }, closeTitle: words["cancel"], close: close) {
      MemoryRows(others, tap: { into.wrappedValue = $0.id }) { c in
        MemoryRow(symbol: into.wrappedValue == c.id ? "checkmark.circle.fill" : "circle", tint: into.wrappedValue == c.id ? MemoryRow.blue : MemoryRow.grey,
                  title: c.name, detail: c.line, probe: "merge into \(c.id)")
      }
    }
    .sheetWidth(460)
  }
}

/// A contour's name and description fields (and its flags, with the proposal's reasons when it has them).
struct ContourDraftFields: View {
  @Binding var draft: ContourDraft
  let words: ContourWords
  var flags = true
  var body: some View {
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        VStack(alignment: .leading, spacing: 8) {
          TextField(words["name"], text: $draft.name).textFieldStyle(.roundedBorder)
          TextField(words["description"], text: $draft.description, axis: .vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
        }
        .padding(12)
        if flags {
          Divider().padding(.leading, 12)
          SourceRow(title: words["neverOut"], detail: draft.neverOutReason.isEmpty ? nil : draft.neverOutReason, probe: "draft never out") {
            Toggle(words["neverOut"], isOn: $draft.neverOut).toggleStyle(.switch).labelsHidden()
          }
          Divider().padding(.leading, 12)
          SourceRow(title: words["quotableOk"], detail: draft.quotableOkReason.isEmpty ? nil : draft.quotableOkReason, probe: "draft quotable") {
            Toggle(words["quotableOk"], isOn: $draft.quotableOk).toggleStyle(.switch).labelsHidden()
          }
        }
      }
    }
  }
}
