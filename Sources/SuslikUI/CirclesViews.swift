import CirclesCore
import SwiftUI
import SuslikKit

/// Where Settings ▸ Circles is.
public enum CirclesRoute: Hashable, Sendable {
  case home
  case circle(String)
  case person(String)
}

// feature: circles.edit, circles.preview, circles.settings, askers.list, askers.invite, askers.confirm, askers.revoke, approvers.manage
/// Settings ▸ Circles (spec §15.1), the Mac and the iPhone alike: the circles with their policies, the people who can
/// ask, the approving devices and the recovery code, then the settings. A circle opens its editor, a person their page.
/// Names come from this device's verified chains; intents and precisions are the app's own words for those ids. Built
/// from the Memory page's pieces and the standard sheet.
public struct CirclesPlace: View {
  @Bindable var model: CirclesModel
  let route: CirclesRoute
  var open: (CirclesRoute) -> Void
  var back: () -> Void
  /// A contour's name, from Memory ▸ Contours (the owner's own names).
  var contourName: (String) -> String?
  @State private var sheet: CirclesSheet?

  public init(model: CirclesModel, route: CirclesRoute, contourName: @escaping (String) -> String?, open: @escaping (CirclesRoute) -> Void,
              back: @escaping () -> Void) {
    self.model = model; self.route = route; self.contourName = contourName; self.open = open; self.back = back
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      #if os(macOS)
      let t = Self.title(route, model)
      if !t.isEmpty { Text(t).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader).contrastProbe("circles title") }
      #endif
      CirclesBanners(model: model)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
      switch route {
      case .home: home
      case .circle(let id): CircleEditor(model: model, id: id, contourName: contourName, back: back)
      case .person(let id): CirclePersonPage(model: model, id: id)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      if model.state == nil { await model.loadState() }
      await model.loadCircles()
      await model.loadAskers()
      await model.loadSettings()
    }
    .sheet(item: $sheet) { s in
      switch s {
      case .newCircle: NewCircleSheet(model: model) { sheet = nil; if let id = $0 { open(.circle(id)) } }
      case .invite: InviteNewSheet(model: model) { sheet = nil; if let id = $0 { open(.person(id)) } }
      case .genesis: GenesisSheet(flow: GenesisFlow(model: model), model: model) { sheet = nil }
      case .addDevice: AddDeviceSheet(model: model) { sheet = nil }
      case .recover: RecoverSheet(model: model) { sheet = nil }
      case .rotateRecovery: RotateRecoverySheet(model: model) { sheet = nil }
      case .addTrip: AddTripSheet(model: model) { sheet = nil }
      }
    }
  }

  @MainActor public static func title(_ r: CirclesRoute, _ m: CirclesModel) -> String {
    switch r {
    case .home: m.circlesAnswer?["title"]?.string ?? m.word("title.circles")
    case .circle(let id): m.circleName(id) ?? ""
    case .person(let id): m.personName(id)
    }
  }

  struct Line: Identifiable { let id: String }

  @ViewBuilder private var home: some View {
    let w = model.local
    ContourIntro(text: model.circlesAnswer?["text"]?.string ?? "")
    if model.state?["genesis"]?.string != "done" && model.state != nil {
      // the first run: enrol this device (the terminal's code, or trust on first use)
      Button { sheet = .genesis } label: { Text(model.word("enrol")).fixedSize(horizontal: false, vertical: true) }
        .buttonStyle(.borderedProminent)
    } else if !model.canApprove && model.state != nil {
      HStack {
        Button { sheet = .addDevice } label: { Text(model.word("addDevice")).fixedSize() }.buttonStyle(.borderedProminent)
        Button { sheet = .recover } label: { Text(model.word("recover")).fixedSize() }.buttonStyle(.bordered)
      }
    }
    let circles = model.ledger.circleIDs
    if circles.isEmpty { ContourIntro(text: model.circlesAnswer?["empty"]?.string ?? "") } else {
      MemoryRows(circles.map(Line.init), tap: { open(.circle($0.id)) }) { c in
        MemoryRow(symbol: "circle.circle", tint: MemoryRow.blue, title: model.circleName(c.id) ?? "", detail: policyLine(c.id), opens: true,
                  tags: model.ledger.circleUrgent(c.id) ? [model.word("urgent")] : [], pending: model.queue.isPending(c.id), probe: "circle row")
      }
    }
    if model.canApprove {
      Button { sheet = .newCircle } label: { Label(model.word("newCircle"), systemImage: "plus") }.buttonStyle(.bordered)
    }
    MemoryHeading(model.word("people"))
    let people = (model.askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    if people.isEmpty { ContourIntro(text: model.askersAnswer?["empty"]?.string ?? "") } else {
      MemoryRows(people.map(Line.init), tap: { open(.person($0.id)) }) { p in
        MemoryRow(symbol: "person.crop.circle", tint: MemoryRow.purple, title: model.personName(p.id),
                  detail: model.circleName(model.ledger.circle(of: p.id)) ?? model.word("noCircle"), opens: true, probe: "asker row")
      }
    }
    if model.canApprove, model.askersAnswer?["can_invite"]?.bool != false {
      HStack {
        Button { sheet = .invite } label: { Label(model.word("inviteNew"), systemImage: "person.badge.plus").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered)
        // feature: askers.reinvite
        if !people.isEmpty {
          Button { Task { await model.reinviteAll() } } label: {
            Label(model.word("reinviteAll"), systemImage: "arrow.triangle.2.circlepath").frame(maxHeight: .infinity)
          }
          .buttonStyle(.bordered)
        }
      }
      // one height for both, whatever their symbols' heights
      .fixedSize(horizontal: false, vertical: true)
    } else if let why = model.askersAnswer?["invite_refused"]?.string {
      ContourIntro(text: why)
    }
    MemoryHeading(model.word("approvers"))
    approvers
    MemoryHeading(model.settingsAnswer?["title"]?.string ?? "")
    settings
  }

  /// The circle's policy in the app's own words for its ids.
  private func policyLine(_ id: String) -> String {
    guard let p = model.ledger.policy(id) else { return "" }
    let w = model.local
    return p.intents.filter { $0.value != "none" }.sorted { $0.key < $1.key }.map { "\(w.intent($0.key)): \(w.precision($0.value))" }.joined(separator: "; ")
  }

  @ViewBuilder private var approvers: some View {
    let st = model.ledger.state
    // the devices first, the recovery code last
    let keys = (st?.approvers.values.filter { st?.keyValid($0.key) == true } ?? []).sorted { ($0.kind == "recovery" ? 1 : 0, $0.added) < ($1.kind == "recovery" ? 1 : 0, $1.added) }
    MemoryRows(keys.map { Line(id: $0.key) }) { a in
      let ap = st!.approvers[a.id]!
      let mine = a.id == model.device.keyID
      HStack {
        // suspended red, provisional amber until its date (the answer's state), as on Android
        let mark = model.approverMark(a.id)
        MemoryRow(symbol: ap.kind == "recovery" ? "key" : mine ? "checkmark.shield" : "iphone.and.arrow.forward",
                  tint: mark == "suspended" ? MemoryRow.red : mark == "provisional" || ap.kind == "recovery" ? MemoryRow.amber : MemoryRow.green,
                  title: ap.kind == "recovery" ? model.word("recoveryCode")
                    : model.ledger.approverName(a.id) ?? (mine ? ApproverDevice.localName : model.local("card.unverified_name")),
                  detail: model.approverLine(a.id), probe: "approver row")
        if ap.kind != "recovery", !mine, model.canApprove {
          Button(role: .destructive) { Task { await model.removeApprover(a.id) } } label: { ContourButtonLabel(text: model.word("removeDevice"), symbol: "minus.circle") }
            .buttonStyle(.borderless).padding(.trailing, 14)
        }
      }
    }
    // feature: approvers.recovery
    if let r = model.approversAnswer?["rotation"], !r.isNull {
      HStack {
        MemoryRow(symbol: "clock.badge.exclamationmark", tint: MemoryRow.amber, title: r["line"]?.string ?? model.local("banner.rotation_pending"),
                  probe: "rotation row")
        if model.canApprove, let seq = r["seq"]?.int {
          Button(role: .destructive) { Task { await model.cancelRotation(seq: Int(seq)) } } label: {
            ContourButtonLabel(text: model.word("cancelRotation"), symbol: "xmark.circle")
          }
          .buttonStyle(.borderless).padding(.trailing, 14)
        }
      }
    }
    if model.canApprove {
      HStack {
        Button { sheet = .addDevice } label: { Label(model.word("addDevice"), systemImage: "plus").frame(maxHeight: .infinity) }.buttonStyle(.bordered)
        Button { sheet = .rotateRecovery } label: { Label(model.word("newRecoveryCode"), systemImage: "key").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var settings: some View {
    let s = model.settingsAnswer
    let rows: [(String, String, String)] = [
      ("name", model.word("displayName"), model.ledger.ownerName ?? s?["owner_name"]?["value"]?.string ?? ""),
      ("digest", model.word("digestTimes"), (s?["digest"]?["times"]?.array ?? []).compactMap(\.string).joined(separator: ", ")),
      ("quiet", model.word("quietHours"), s?["quiet"].map { "\($0["from"]?.string ?? "")–\($0["to"]?.string ?? "")" } ?? ""),
      ("delivery", model.word("delivery"), s?["send_now_line"]?.string ?? ""),
      ("host", model.word("askerHost"), s?["asker_host"]?["line"]?.string ?? ""),
    ]
    MemoryRows(rows.map { Line(id: $0.0) }) { r in
      let x = rows.first { $0.0 == r.id }!
      MemoryRow(symbol: Self.symbol(r.id), tint: MemoryRow.grey, title: x.1, detail: x.2, probe: "circles setting \(r.id)")
    }
    // feature: circles.calendars
    let cals = s?["calendars"]?.array ?? []
    MemoryHeading(model.word("calendars"))
    if cals.isEmpty, s != nil {
      ContourIntro(text: model.word("empty.calendars"))
    } else {
      MemoryRows(cals.compactMap { $0["id"]?.string }.map(Line.init)) { c in
        let cal = cals.first { $0["id"]?.string == c.id }!
        VStack(alignment: .leading, spacing: 6) {
          MemoryRow(symbol: "calendar", tint: cal["class"]?.isNull == false ? MemoryRow.blue : MemoryRow.amber, title: cal["line"]?.string ?? "", probe: "calendar row")
          if model.canApprove, cal["class"]?.isNull != false {
            FlowButtons(items: [("mine", model.word("mine")), ("shared", model.word("shared")), ("not_mine", model.word("notMine"))]) { cls in
              Task { await model.classifyCalendar(c.id, cls) }
            }
            .padding(.leading, 54).padding(.bottom, 10)
          }
        }
      }
    }
    // feature: circles.trips
    let trips = s?["trips"]?.array ?? []
    MemoryHeading(model.word("trips"))
    if trips.isEmpty, s != nil {
      ContourIntro(text: model.word("empty.trips"))
    } else {
      MemoryRows(trips.compactMap { $0["id"]?.string }.map(Line.init)) { t in
        let trip = trips.first { $0["id"]?.string == t.id }!
        MemoryRow(symbol: "airplane", tint: MemoryRow.blue, title: trip["line"]?.string ?? "", detail: trip["detail"]?.string, probe: "trip row")
      }
    }
    if model.canApprove {
      Button { sheet = .addTrip } label: { Label(model.word("trips"), systemImage: "plus") }.buttonStyle(.bordered)
    }
    // feature: circles.stop_all
    // desk-core's word for it ("Stop all release"); no button from a server that does not name it
    if model.canSign("stop.all"), !model.word("stopAll").isEmpty {
      Button(role: .destructive) { Task { await model.stopAll() } } label: { Label(model.word("stopAll"), systemImage: "hand.raised") }
        .buttonStyle(.bordered)
    }
  }

  static func symbol(_ id: String) -> String {
    switch id {
    case "name": "person.text.rectangle"
    case "digest": "clock"
    case "quiet": "moon"
    case "delivery": "paperplane"
    default: "globe"
    }
  }
}

enum CirclesSheet: String, Identifiable {
  case newCircle, invite, genesis, addDevice, recover, rotateRecovery, addTrip
  var id: String { rawValue }
}

// MARK: - a circle

/// A circle's editor: its name and whether its asks are urgent, what its people can ask (each intent's precision in the
/// app's own words), which contours trips and quotes may come from, its members, and phase 3's switch per intent with
/// its recommendation line. One Save is one envelope; each switch is its own.
struct CircleEditor: View {
  @Bindable var model: CirclesModel
  let id: String
  var contourName: (String) -> String?
  var back: () -> Void
  @State private var draft: CircleDraft?
  /// The circle as the chains had it when the draft was last refreshed: an untouched draft follows the chains (they may
  /// still be loading when the page opens), an edited one is his until he saves.
  @State private var base: CircleDraft?
  @State private var confirmDelete = false

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let d = Binding($draft) {
        CircleFields(model: model, draft: d, contourName: contourName)
        if model.canApprove {
          HStack {
            Button(role: .destructive) { confirmDelete = true } label: { ContourButtonLabel(text: model.word("delete"), symbol: "trash") }
              .buttonStyle(.bordered)
            Spacer(minLength: 0)
            Button { save() } label: { ContourButtonLabel(text: model.word("save"), symbol: "checkmark") }
              .buttonStyle(.borderedProminent).disabled(draft == base)
          }
        }
        AutoSwitches(model: model, id: id)
      } else {
        ProgressView()
      }
    }
    .onAppear { refresh() }
    .onChange(of: model.ledger.heads) { _, _ in refresh() }
    .confirmationDialog(model.word("delete"), isPresented: $confirmDelete) {
      Button(model.word("delete"), role: .destructive) { Task { await model.deleteCircle(id); back() } }
    }
  }

  private func refresh() {
    let fresh = CircleDraft(model: model, id: id)
    if draft == nil || draft == base { draft = fresh }
    base = fresh
  }

  private func save() {
    guard let d = draft else { return }
    let was = CircleDraft(model: model, id: id)
    Task {
      await model.saveCircle(id, name: d.name != was.name ? d.name : nil, urgent: d.urgent != was.urgent ? d.urgent : nil,
                             policy: d.policy != was.policy ? d.policy : nil, members: d.members != was.members ? d.members : nil)
      draft = CircleDraft(model: model, id: id)
      base = draft
    }
  }
}

struct CircleDraft: Equatable {
  var name = ""
  var urgent = false
  var policy = CirclesLedger.Policy()
  var members: [String] = []

  init() {}
  @MainActor init(model: CirclesModel, id: String) {
    name = model.ledger.circleName(id) ?? ""
    urgent = model.ledger.circleUrgent(id)
    policy = model.ledger.policy(id) ?? CirclesLedger.Policy()
    members = model.ledger.members(id)
  }
}

/// The fields of a circle: its name, urgent, intents and precision, contours, members.
struct CircleFields: View {
  @Bindable var model: CirclesModel
  @Binding var draft: CircleDraft
  var contourName: (String) -> String?

  /// How much of an intent the circle may learn, as a menu of its precisions (its title is the caller's).
  private func intentChoice(_ intent: String) -> some View {
    let w = model.local
    let options = (model.circlesAnswer?["intents"]?.array ?? []).first { $0["id"]?.string == intent }?["precisions"]?.array?.compactMap(\.string) ?? ["none"]
    let value = draft.policy.intents[intent] ?? "none"
    return Picker(w.intent(intent), selection: Binding(get: { value }, set: { draft.policy.intents[intent] = $0 })) {
      ForEach(options, id: \.self) { Text(w.precision($0)).tag($0) }
    }
    .choiceMenu(w.precision(value))
  }

  var body: some View {
    let w = model.local
    // its name, labelled: the page's title says the same until he changes it
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(model.word("name"))
      TextField(model.word("name"), text: $draft.name).textFieldStyle(.roundedBorder).labelsHidden()
    }
    Toggle(model.word("urgent"), isOn: $draft.urgent)
    MemoryHeading(model.word("whatTheyCanAsk"))
    // "Start from": a preset fills what they can ask and where from; he changes it from there
    let presets = model.circlesAnswer?["presets"]?.array ?? []
    if !presets.isEmpty {
      Menu {
        ForEach(Array(presets.enumerated()), id: \.offset) { _, p in
          Button(p["line"]?.string ?? "") { if let v = p["policy"] { draft.policy = CirclesLedger.Policy(v) } }
        }
      } label: {
        Label(model.word("presets"), systemImage: "wand.and.stars")
      }
      .fixedSize()
    }
    let ids = (model.circlesAnswer?["intents"]?.array ?? []).compactMap { $0["id"]?.string }
    // each intent's title beside its choice, in one column, where every choice fits whole; each title above its choice
    // where one would not (a narrow window, a phone)
    GraphCard {
      ViewThatFits(in: .horizontal) {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
          ForEach(ids, id: \.self) { intent in
            GridRow {
              Text(w.intent(intent))
              // one width for every choice: the widest one's
              intentChoice(intent).frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: 12) {
          ForEach(ids, id: \.self) { intent in
            VStack(alignment: .leading, spacing: 4) {
              Text(w.intent(intent))
              intentChoice(intent)
            }
          }
        }
      }
    }
    MemoryHeading(model.word("whereFrom"))
    let contours = model.circlesAnswer?["contours"]?.array ?? []
    GraphCard {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(contours.compactMap { $0["id"]?.string }, id: \.self) { c in
          let never = contours.first { $0["id"]?.string == c }?["never_out"]?.bool == true
          Toggle(contourName(c) ?? model.local("card.unverified_name"), isOn: Binding(
            get: { draft.policy.contours.contains(c) },
            set: { on in if on { draft.policy.contours.append(c) } else { draft.policy.contours.removeAll { $0 == c } } }))
            .disabled(never)
        }
      }
    }
    // feature: circles.trips
    GraphCard {
      Stepper(value: $draft.policy.tripLeadDays, in: 0...30) {
        HStack {
          Text(model.word("tripLeadDays"))
          Spacer(minLength: 8)
          Text(draft.policy.tripLeadDays, format: .number).monospacedDigit().foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
    MemoryHeading(model.word("members"))
    let people = (model.askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    GraphCard {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(people, id: \.self) { p in
          Toggle(model.personName(p), isOn: Binding(get: { draft.members.contains(p) },
                                                   set: { on in if on { draft.members.append(p) } else { draft.members.removeAll { $0 == p } } }))
        }
      }
    }
  }
}

// feature: circles.edit
/// Phase 3 (spec §7.2, §19): the owner's own switch per intent of this circle, off by default, with the server's
/// explanation of what an automatic answer shows the asker and its "≥ 20 unedited sends" line beside each, a
/// recommendation and never a lock. Quote intents never switch on.
struct AutoSwitches: View {
  @Bindable var model: CirclesModel
  let id: String

  var body: some View {
    let rows = (model.circlesAnswer?["circles"]?.array ?? []).first { $0["id"]?.string == id }?["auto"]?.array ?? []
    if !rows.isEmpty {
      MemoryHeading(model.word("autoSwitch"))
      if let e = model.settingsAnswer?["auto_explainer"] { ContourIntro(text: e["text"]?.string ?? "") }
      GraphCard {
        VStack(alignment: .leading, spacing: 10) {
          ForEach(rows.compactMap { $0["intent"]?.string }, id: \.self) { intent in
            let r = rows.first { $0["intent"]?.string == intent }!
            let on = model.ledger.autoOn(id, intent)
            VStack(alignment: .leading, spacing: 2) {
              Toggle(model.local.intent(intent), isOn: Binding(get: { on }, set: { v in Task { await model.setAuto(id, intent, on: v) } }))
                .disabled(r["allowed"]?.bool != true || !model.canApprove)
              HStack(spacing: 6) {
                if r["recommended"]?.bool == true { Text(model.word("autoRecommended")).font(.footnote.weight(.semibold)).foregroundStyle(MemoryRow.green) }
                Text(r["line"]?.string ?? "").font(.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        }
      }
      if let s = model.autoSummary {
        MemoryHeading(model.word("dailySummary"))
        ContourIntro(text: model.word("summary.line", n: s.sentCount))
      }
    }
  }
}

/// A new circle: the same fields, saved once.
struct NewCircleSheet: View {
  @Bindable var model: CirclesModel
  let close: (String?) -> Void
  @State private var draft = CircleDraft()

  var body: some View {
    SecretsSheet(title: model.word("newCircle"), width: 520, action: model.word("save"),
                 canAct: !draft.name.trimmingCharacters(in: .whitespaces).isEmpty, act: save, closeTitle: model.word("cancel"), close: { close(nil) }) {
      CircleFields(model: model, draft: $draft, contourName: { _ in nil })
    }
    .sheetWidth(520)
  }

  private func save() {
    Task { close(await model.createCircle(name: draft.name, urgent: draft.urgent, policy: draft.policy, members: draft.members)) }
  }
}

// MARK: - a person

/// A person's page: their circle, their policy rendered by the app with their widenings, "What would they get for…?",
/// "Can ask my Suslik" (the link and its QR, the invite's state), their devices with commit-then-reveal confirmation,
/// and revoke.
struct CirclePersonPage: View {
  @Bindable var model: CirclesModel
  let id: String
  @State private var question = ""
  @State private var preview: AskCard?
  @State private var link: URL?
  /// The name the link carries, once he edits it (his display name until then).
  @State private var inviteName: String?
  @State private var code: [String: String] = [:]
  @State private var wrong: Set<String> = []
  @State private var history: [(at: Int64, text: String)] = []

  private var person: Value? { (model.askersAnswer?["people"]?.array ?? []).first { $0["id"]?.string == id } }

  var body: some View {
    let w = model.local
    let name = model.personName(id)
    let circle = model.ledger.circle(of: id)
    // their circle
    Picker(model.word("circle"), selection: Binding(get: { circle ?? "" }, set: { c in Task { await model.move(id, to: c.isEmpty ? nil : c) } })) {
      Text(model.word("noCircle")).tag("")
      ForEach(model.ledger.circleIDs, id: \.self) { Text(model.circleName($0) ?? "").tag($0) }
    }
    .titledOnPhone(model.word("circle"), choice: circle.flatMap { model.circleName($0) } ?? model.word("noCircle"))
    .disabled(!model.canApprove)
    .task(id: id) { history = await model.history(id) }
    // their policy, in the app's words
    MemoryHeading(model.word("policy"))
    let policy = circle.flatMap { model.ledger.policy($0) }
    let lines = (policy?.intents ?? [:]).filter { $0.value != "none" }.sorted { $0.key < $1.key }.map { "\(w.intent($0.key)): \(w.precision($0.value))" }
    ContourIntro(text: lines.joined(separator: "\n"))
    let widenings = model.ledger.widenings(id)
    if !widenings.isEmpty {
      MemoryRows(widenings.map { CirclesPlace.Line(id: $0.obj) }) { l in
        let x = widenings.first { $0.obj == l.id }!
        HStack {
          MemoryRow(symbol: "bookmark", tint: MemoryRow.purple, title: widenLine(x, name), probe: "widening row")
          if model.canApprove {
            Button(role: .destructive) { Task { await model.removeWidening(x) } } label: { ContourButtonLabel(text: model.word("revoke"), symbol: "minus.circle") }
              .buttonStyle(.borderless).padding(.trailing, 14)
          }
        }
      }
    }
    // "What would they get?": their question in the field, "Try a question", and that nothing is sent under it
    MemoryHeading(model.word("title.preview"))
    // the button beside the field where the prompt fits whole, under it where it would not (a phone)
    ViewThatFits(in: .horizontal) {
      HStack { previewField(name).frame(minWidth: 320); previewButton }
      VStack(alignment: .leading, spacing: 8) { previewField(name); previewButton }
    }
    ContourIntro(text: model.word("text.preview"))
    if let p = preview {
      GraphCard {
        VStack(alignment: .leading, spacing: 6) {
          Text(model.word("previewNothingSent")).font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
          if let b = p.body { Text(b).fixedSize(horizontal: false, vertical: true) }
          ForEach(p.parts.filter { !$0.draft }, id: \.n) { x in
            Text("\(w.intent(x.intent)): \(w.reason(x.reason ?? "other", person: name))").font(.callout).foregroundStyle(SecretsBadge.quietText)
          }
        }
      }
    }
    // "Can ask my Suslik"
    MemoryHeading(model.word("canAsk"))
      .task { if CirclesCapture.inviteFirst, link == nil { link = await model.invite(id) } }
    let invites = person?["invites"]?.array ?? []
    if !invites.isEmpty {
      MemoryRows(invites.compactMap { $0["asker"]?.string }.map(CirclesPlace.Line.init)) { l in
        let inv = invites.first { $0["asker"]?.string == l.id }!
        // "Invite link: Joined on Jan 12", in desk-core's words, its {date} the reader's day of opened_at
        MemoryRow(symbol: "link", tint: MemoryRow.blue, title: CirclesModel.inviteLine(inv, word: model.word, locale: model.wordsLocale), probe: "invite row")
      }
    }
    if let signed = link ?? model.ledger.askers(of: id).reversed().lazy.compactMap({ model.invites[$0] }).first {
      // the name it greets them with before sign-in: not signed, so an edit rebuilds the link and its QR in place
      let link = CirclesModel.named(signed, inviteName ?? model.inviteName)
      GraphCard {
        VStack(alignment: .leading, spacing: 10) {
          Text(model.word("invite.name_label")).font(.callout.weight(.semibold))
          TextField(model.word("invite.name_label"), text: Binding(get: { inviteName ?? model.inviteName }, set: { inviteName = $0 }))
            .textFieldStyle(.roundedBorder).labelsHidden()
          Text(model.word("invite.name_note")).font(.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          PairQR(text: link.absoluteString, points: 200, frameName: "invite-qr", label: model.word("qr"))
          Text(link.absoluteString).font(.footnote.monospaced()).textSelection(.enabled).lineLimit(3)
          Button { Platform.copy(link.absoluteString) } label: { ContourButtonLabel(text: model.word("link"), symbol: "doc.on.doc") }.buttonStyle(.bordered)
        }
      }
      .id(CirclesCapture.inviteCard)
    }
    if model.canSign("asker.revoke") {
      // Revoke here, beside the link it ends, so it is not taken for a device's Revoke further down
      HStack {
        if model.canApprove {
          Button { Task { link = await model.invite(id) } } label: {
            Label(model.inviteWord(id), systemImage: "qrcode").frame(maxHeight: .infinity)
          }
          .buttonStyle(.bordered)
        }
        if let asker = model.ledger.askers(of: id).last, !model.ledger.askerRevoked(asker) {
          // the person and all their devices (a device alone is revoked on its own row)
          Button(role: .destructive) { Task { await model.revoke(asker: asker) } } label: {
            Label(model.word("removePerson"), systemImage: "person.crop.circle.badge.xmark").frame(maxHeight: .infinity)
          }
          .buttonStyle(.bordered)
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    // their devices
    let devices = person?["devices"]?.array ?? []
    if !devices.isEmpty {
      MemoryHeading(model.word("devices"))
      MemoryRows(devices.compactMap { $0["cred_sha256"]?.string }.map(CirclesPlace.Line.init)) { l in
        device(devices.first { $0["cred_sha256"]?.string == l.id }!, hash: l.id)
      }
    }
    // feature: people.asks_history
    if !history.isEmpty {
      MemoryHeading(model.word("history"))
      MemoryRows(history.indices.map { CirclesPlace.Line(id: String($0)) }) { l in
        let h = history[Int(l.id)!]
        MemoryRow(symbol: "text.bubble", tint: MemoryRow.grey, title: h.text, detail: When.dayAndTime(Date(timeIntervalSince1970: Double(h.at) / 1000), locale: model.wordsLocale),
                  probe: "history row")
      }
    }
  }

  private func previewField(_ name: String) -> some View {
    TextField(model.word("previewAsk").replacingOccurrences(of: "{person}", with: name), text: $question,
              prompt: Text(model.word("previewAsk").replacingOccurrences(of: "{person}", with: name)))
      .textFieldStyle(.roundedBorder).onSubmit(runPreview)
  }

  private var previewButton: some View {
    // prominent: it is the page's one action here, and greyed only until there is a question to try
    Button(action: runPreview) { ContourButtonLabel(text: model.word("preview"), symbol: "play") }.buttonStyle(.borderedProminent)
      .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || !model.canApprove)
  }

  private func widenLine(_ x: CirclesLedger.Widening, _ name: String) -> String {
    let w = model.local
    if let c = x.contour { return w("widen.contour", ["person": name, "contour": c]) }
    // a standing Remember says what was remembered for whom (widen.confirm), not what it widened from
    return w("widen.confirm", ["person": name, "intent": w.intent(x.intent ?? "other"), "precision": w.precision(x.precision ?? "none")])
  }

  /// One of their devices: its state and when it registered, Revoke beside it, and below it the confirmation (send
  /// the code, then type the one they read out). One whose passkey may have been copied says so, in red, its Re-invite
  /// (their asker's token replaced) and Revoke in the action menu.
  @ViewBuilder private func device(_ d: Value, hash h: String) -> some View {
    let asker = d["asker"]?.string ?? ""
    let state = model.ledger.devices(asker)[h]
    let copied = CirclesModel.deviceCopied(d) && state != .revoked
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        // "Passkey · added 11 Dec", then its state and its key's fingerprint
        MemoryRow(symbol: copied ? "exclamationmark.triangle" : state == .confirmed ? "checkmark.seal" : "questionmark.circle",
                  tint: copied ? MemoryRow.red : state == .confirmed ? MemoryRow.green : MemoryRow.amber,
                  title: CirclesModel.deviceTitle(d, word: model.word, locale: model.wordsLocale), detail: CirclesModel.deviceLine(d, credSHA256: h), probe: "device row")
        if copied, model.canApprove || model.canSign("asker.revoke") {
          // its actions in the one action menu, opening with which passkey and why
          MoreMenu(model.word("more"), header: CirclesModel.copiedHeader(d, word: model.word, locale: model.wordsLocale)) {
            if model.canApprove { Button(model.word("asker.reinvite")) { Task { link = await model.invite(id) } } }
            if model.canSign("asker.revoke") { Button(model.word("revoke"), role: .destructive) { Task { await model.revoke(asker: asker, credSHA256: h) } } }
          }
          .padding(.trailing, 14)
        } else if model.canSign("asker.revoke"), state != .revoked {
          Button(role: .destructive) { Task { await model.revoke(asker: asker, credSHA256: h) } } label: {
            ContourButtonLabel(text: model.word("revoke"), symbol: "minus.circle")
          }
          .buttonStyle(.borderless).padding(.trailing, 14)
        }
      }
      if model.canApprove, state != .confirmed, state != .revoked, let pub = d["cred_pub"]?.string {
        Group {
          if state == .nonceSent {
            HStack {
              TextField(model.word("typeCode"), text: Binding(get: { code[h] ?? "" }, set: { code[h] = $0; wrong.remove(h) })).textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
              Button {
                Task { if await !model.confirmDevice(asker: asker, credSHA256: h, credPub: pub, typed: code[h] ?? "") { wrong.insert(h) } }
              } label: { ContourButtonLabel(text: model.word("confirm"), symbol: "checkmark") }.buttonStyle(.borderedProminent)
            }
            if wrong.contains(h) { Text(model.local("genesis.mismatch")).font(.callout).foregroundStyle(SecretsBadge.badText) }
          } else {
            Button { Task { await model.sendNonce(asker: asker, credSHA256: h) } } label: { ContourButtonLabel(text: model.word("confirmDevice"), symbol: "number") }
              .buttonStyle(.bordered)
          }
        }
        .padding(.leading, 54).padding(.bottom, 10)
      }
    }
  }

  private func runPreview() {
    let q = question
    Task { preview = await model.preview(id, text: q, lang: model.local.lang, tz: TimeZone.current.identifier) }
  }
}

/// "Invite someone new": the name he types and their circle (or none), then their page with the invite.
struct InviteNewSheet: View {
  @Bindable var model: CirclesModel
  let close: (String?) -> Void
  @State private var name = ""
  @State private var circle = ""

  var body: some View {
    SecretsSheet(title: model.word("inviteNew"), width: 460, action: model.word("invite"), canAct: !name.trimmingCharacters(in: .whitespaces).isEmpty,
                 act: save, closeTitle: model.word("cancel"), close: { close(nil) }) {
      TextField(model.word("name"), text: $name).textFieldStyle(.roundedBorder)
      Picker(model.word("circle"), selection: $circle) {
        Text(model.word("noCircle")).tag("")
        ForEach(model.ledger.circleIDs, id: \.self) { Text(model.circleName($0) ?? "").tag($0) }
      }
      .titledOnPhone(model.word("circle"), choice: circle.isEmpty ? model.word("noCircle") : model.circleName(circle) ?? "")
    }
    .sheetWidth(460)
  }

  private func save() {
    Task { close(await model.newPerson(name: name.trimmingCharacters(in: .whitespaces), circle: circle.isEmpty ? nil : circle)) }
  }
}

extension View {
  /// A picker as its choice alone, its title the caller's. The iPhone's own menu picker wraps a long choice over the next
  /// row, so there the choice is a Menu's label of our own, as Backups' destination rows.
  @ViewBuilder func choiceMenu(_ choice: String) -> some View {
    #if os(iOS)
    Menu { self } label: {
      HStack(spacing: 4) {
        Text(choice).multilineTextAlignment(.leading)
        Image(systemName: "chevron.up.chevron.down").imageScale(.small)
      }
    }
    #else
    labelsHidden()
    #endif
  }

  /// A picker with its title on the phone too: outside a Form the iPhone's menu picker shows its choice alone ("Nothing",
  /// but nothing of what), where the Mac's shows its title before it. Beside the title where both fit, under it where not.
  @ViewBuilder func titledOnPhone(_ title: String, choice: String) -> some View {
    #if os(iOS)
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(title).fixedSize()
        Spacer(minLength: 8)
        choiceMenu(choice).fixedSize()
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(title)
        choiceMenu(choice)
      }
    }
    #else
    self
    #endif
  }
}
