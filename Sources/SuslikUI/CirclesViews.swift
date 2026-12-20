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
  @State private var sheet: CirclesSheet?

  public init(model: CirclesModel, route: CirclesRoute, open: @escaping (CirclesRoute) -> Void, back: @escaping () -> Void) {
    self.model = model; self.route = route; self.open = open; self.back = back
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      #if os(macOS)
      let t = Self.title(route, model)
      if !t.isEmpty { Text(t).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader).contrastProbe("circles title") }
      #endif
      CirclesBanners(model: model)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad), icon: n.offline ? "icloud.slash" : "info.circle") }
      StoppedCard(model: model)
      NarrowRows(model: model)
      switch route {
      case .home: home
      case .circle(let id): CircleEditor(model: model, id: id, back: back)
      case .person(let id): CirclePersonPage(model: model, id: id)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      if model.state == nil || model.notSetUp { await model.loadState() }
      await load()
      if sheet == nil, let s = CirclesCapture.circlesSheet.flatMap({ CirclesSheet(rawValue: $0) }) { sheet = s }
    }
    .onReceive(NotificationCenter.default.publisher(for: CirclesCapture.done)) { _ in sheet = nil }
    .sheet(item: $sheet) { s in
      switch s {
      case .newCircle: NewCircleSheet(model: model) { sheet = nil; if let id = $0 { open(.circle(id)) } }
      case .invite: InviteNewSheet(model: model) { sheet = nil; if let id = $0 { open(.person(id)) } }
      case .genesis: GenesisSheet(flow: GenesisFlow(model: model, shown: CirclesCapture.circlesSheet == s.rawValue ? .typeWritten : nil), model: model) { sheet = nil; Task { await load() } }
      case .addDevice: AddDeviceSheet(model: model) { sheet = nil }
      case .recover: RecoverSheet(model: model) { sheet = nil }
      case .rotateRecovery: RotateRecoverySheet(model: model) { sheet = nil }
      case .addTrip: AddTripSheet(model: model) { sheet = nil }
      case .name: AnswerNeedSheet(model: model, needs: [.name]) { sheet = nil }
      case .zone: AnswerNeedSheet(model: model, needs: [.zone]) { sheet = nil }
      case .answerNeeds: AnswerNeedSheet(model: model, needs: AnswerNeed.allCases, step: true) { sheet = nil }
      }
    }
  }

  private func load() async {
    await model.loadCircles()
    await model.loadAskers()
    await model.loadSettings()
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
    if model.circlesAnswer == nil {
      start
      // nothing of it is here: why, or that it is on its way, never an empty page (not set up, its banner says so)
      if model.notSetUp { EmptyView() } else if model.circlesFresh.problem != nil { LoadProblemView(freshness: model.circlesFresh) } else { ProgressView().frame(maxWidth: .infinity, alignment: .leading) }
    } else {
      content
    }
  }

  /// Why a part of the page is not here, under its heading.
  @ViewBuilder private func missing(_ f: Freshness, _ answer: Value?) -> some View {
    if answer == nil, let p = f.problem { ContourIntro(text: Freshness.text(p)) }
  }

  /// This device's way in, while it may not approve here yet.
  @ViewBuilder private var start: some View {
    if model.notSetUp {
      // the first run: enrol this device (the terminal's code, or trust on first use)
      Button { sheet = .genesis } label: { Text(model.word("enrol")).fixedSize(horizontal: false, vertical: true) }
        .buttonStyle(.borderedProminent)
    } else if !model.canApprove && model.state != nil {
      FlowRow {
        Button { sheet = .addDevice } label: { Text(model.word("addDevice")).frame(maxHeight: .infinity) }.buttonStyle(.borderedProminent)
        Button { sheet = .recover } label: { Text(model.word("recover")).frame(maxHeight: .infinity) }.buttonStyle(.bordered)
      }
    }
  }

  @ViewBuilder private var content: some View {
    let w = model.local
    ContourIntro(text: model.circlesAnswer?["text"]?.string ?? "")
    start
    ContourNamesCard(model: model)
    let circles = model.ledger.circleIDs
    if circles.isEmpty { ContourIntro(text: model.circlesAnswer?["empty"]?.string ?? "") } else {
      MemoryRows(circles.map(Line.init), tap: { open(.circle($0.id)) }) { c in
        // marked Blocked (or an old-form one that shares nothing): its people get nothing from any circle, in red
        MemoryRow(symbol: "circle.circle", tint: model.ledger.policy(c.id)?.blocked == true ? MemoryRow.red : MemoryRow.blue, title: model.circleName(c.id) ?? "",
                  detail: policyLine(c.id), opens: true,
                  tags: model.ledger.circleUrgent(c.id) ? [model.word("urgent")] : [], pending: model.queue.isPending(c.id), probe: "circle row")
      }
    }
    if model.canApprove {
      Button { sheet = .newCircle } label: { Label(model.word("newCircle"), systemImage: "plus") }.buttonStyle(.bordered)
    }
    MemoryHeading(model.word("people"))
    let people = (model.askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    missing(model.askersFresh, model.askersAnswer)
    if people.isEmpty { ContourIntro(text: model.askersAnswer?["empty"]?.string ?? "") } else {
      MemoryRows(people.map(Line.init), tap: { open(.person($0.id)) }) { p in
        MemoryRow(symbol: "person.crop.circle", tint: MemoryRow.purple, title: model.personName(p.id),
                  detail: model.circleName(model.ledger.circle(of: p.id)) ?? model.word("noCircle"), opens: true, probe: "asker row")
      }
    }
    if model.canApprove, model.askersAnswer?["can_invite"]?.bool != false {
      FlowRow {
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
    } else if let why = model.askersAnswer?["invite_refused"]?.string {
      ContourIntro(text: why)
    }
    MemoryHeading(model.word("approvers"))
    approvers
    MemoryHeading(model.settingsAnswer?["title"]?.string ?? "")
    missing(model.settingsFresh, model.settingsAnswer)
    settings
  }

  /// The circle's policy in the app's own words for its ids: Blocked, nothing yet, or what it shares.
  private func policyLine(_ id: String) -> String { PolicyText.shares(model, model.ledger.policy(id) ?? .init(), separator: "; ") }

  @ViewBuilder private var approvers: some View {
    let st = model.ledger.state, seen = Set(model.approverKeys)
    MemoryRows(model.approverKeys.map { Line(id: $0) }) { a in
      let ap = st!.approvers[a.id]!
      let mine = a.id == model.device.keyID
      // suspended red, provisional amber until its date (the answer's state), as on Android
      let mark = model.approverMark(a.id)
      RowWithAction(shown: ap.kind != "recovery" && !mine && model.canApprove) {
        MemoryRow(symbol: ap.kind == "recovery" ? "key" : mine ? "checkmark.shield" : "iphone.and.arrow.forward",
                  tint: mark == "suspended" ? MemoryRow.red : mark == "provisional" || ap.kind == "recovery" ? MemoryRow.amber : MemoryRow.green,
                  title: ap.kind == "recovery" ? model.word("recoveryCode")
                    : model.ledger.approverName(a.id) ?? (mine ? ApproverDevice.localName : model.local("card.unverified_name")),
                  detail: model.approverLine(a.id), probe: "approver row")
      } action: {
        // feature: approvers.recovery
        if model.stoppableRemoval(a.id) != nil {
          Button { Task { await model.keepApprover(a.id) } } label: { ContourButtonLabel(text: model.word("keepDevice"), symbol: "checkmark.shield") }
        }
        Button(role: .destructive) { Task { await model.removeApprover(a.id, seen: seen) } } label: { ContourButtonLabel(text: model.word("removeDevice"), symbol: "minus.circle") }
      }
    }
    // feature: approvers.recovery
    if let r = model.approversAnswer?["rotation"], !r.isNull {
      let seq = r["seq"]?.int
      RowWithAction(shown: model.canApprove && seq != nil) {
        MemoryRow(symbol: "clock.badge.exclamationmark", tint: MemoryRow.amber, title: model.rotationLine(r), probe: "rotation row")
      } action: {
        Button(role: .destructive) { if let seq { Task { await model.cancelRotation(seq: Int(seq), seen: seen) } } } label: {
          ContourButtonLabel(text: model.word("cancelRotation"), symbol: "xmark.circle")
        }
      }
    }
    if model.canApprove {
      FlowRow {
        Button { sheet = .addDevice } label: { Label(model.word("addDevice"), systemImage: "plus").frame(maxHeight: .infinity) }.buttonStyle(.bordered)
        Button { sheet = .rotateRecovery } label: { Label(model.word("newRecoveryCode"), systemImage: "key").frame(maxHeight: .infinity) }
          .buttonStyle(.bordered)
      }
    }
  }

  @ViewBuilder private var settings: some View {
    let s = model.settingsAnswer
    let needs = model.answerNeeds
    MemoryRows(AnswerNeed.allCases, tap: model.canApprove ? { sheet = $0 == .name ? .name : .zone } : nil) { n in
      let signed = n == .name ? model.ledger.ownerName : model.ledger.home?.tz.map(model.zoneName)
      MemoryRow(symbol: Self.symbol(n.rawValue), tint: needs.contains(n) ? MemoryRow.amber : MemoryRow.grey, title: model.needTitle(n),
                detail: signed ?? (needs.contains(n) ? model.needLine(n) : ""), opens: model.canApprove,
                pending: model.waits(for: n == .name ? "owner.name" : "home.set"), probe: "circles setting \(n.rawValue)")
    }
    let rows: [(String, String, String)] = [
      ("digest", model.word("digestTimes"), (s?["digest"]?["times"]?.array ?? []).compactMap(\.string).joined(separator: ", ")),
      ("quiet", model.word("quietHours"), s?["quiet"].map { "\($0["from"]?.string ?? "")–\($0["to"]?.string ?? "")" } ?? ""),
      ("delivery", model.word("delivery"), s?["send_now_line"]?.string ?? ""),
      ("host", model.word("askerHost"), ServerLine.filled(s?["asker_host"]) ?? ""),
    ]
    MemoryRows(rows.map { Line(id: $0.0) }) { r in
      let x = rows.first { $0.0 == r.id }!
      MemoryRow(symbol: Self.symbol(r.id), tint: MemoryRow.grey, title: x.1, detail: x.2, probe: "circles setting \(r.id)")
    }
    // feature: circles.calendars
    let cals = model.calendarRows
    MemoryHeading(model.word("calendars"))
    if cals.isEmpty, s != nil {
      ContourIntro(text: model.word("empty.calendars"))
    } else {
      MemoryRows(cals.map { Line(id: $0.id) }) { c in
        let cal = cals.first { $0.id == c.id }!
        VStack(alignment: .leading, spacing: 6) {
          MemoryRow(symbol: "calendar", tint: cal.cls == nil ? MemoryRow.amber : MemoryRow.blue, title: cal.title, detail: cal.detail, probe: "calendar row")
          // only a calendar a verified question named here: under its name, so a wrong tap can be put right
          if model.canApprove, cal.named {
            FlowButtons(items: ["mine", "shared", "not_mine"].filter { $0 != cal.cls }.map { ($0, model.classWord($0)) }) { cls in
              Task { await model.classifyCalendar(c.id, cls) }
            }
            .padding(.leading, 52).padding(.bottom, 10)
          }
        }
      }
    }
    // feature: circles.trips
    let trips = model.ledger.trips
    MemoryHeading(model.word("trips"))
    if trips.isEmpty, s != nil {
      ContourIntro(text: model.word("empty.trips"))
    } else {
      MemoryRows(trips.map { Line(id: $0.id) }) { t in
        let trip = trips.first { $0.id == t.id }!
        MemoryRow(symbol: "airplane", tint: MemoryRow.blue, title: Self.tripTitle(trip) ?? model.local("card.unverified_name"),
                  detail: Self.tripDays(trip, locale: model.wordsLocale), probe: "trip row")
      }
    }
    if model.canApprove {
      Button { sheet = .addTrip } label: { Label(model.word("trips"), systemImage: "plus") }.buttonStyle(.bordered)
    }
    // feature: circles.stop_all
    // desk-core's word for it ("Pause all answers"); no button from a server that does not name it
    if model.canSign("stop.all"), !model.stopped, !model.word("stopAll").isEmpty {
      Button(role: .destructive) { Task { await model.stopAll() } } label: { Label(model.word("stopAll"), systemImage: "hand.raised") }
        .buttonStyle(.bordered)
    }
  }

  /// A trip's place and days, from the content row he signed.
  static func tripTitle(_ t: CirclesLedger.Trip) -> String? {
    let place = [t.city, t.country].compactMap { $0 }.joined(separator: ", ")
    return place.isEmpty ? nil : place
  }
  static func tripDays(_ t: CirclesLedger.Trip, locale: Locale) -> String? {
    guard let f = t.from.flatMap(AskCardView.day), let to = t.to.flatMap(AskCardView.day) else { return nil }
    return "\(When.monthDay(f, locale: locale)) – \(When.monthDay(to, locale: locale))"
  }

  static func symbol(_ id: String) -> String {
    switch id {
    case "name": "person.text.rectangle"
    case "zone": "globe.europe.africa"
    case "digest": "clock"
    case "quiet": "moon"
    case "delivery": "paperplane"
    default: "globe"
    }
  }
}

enum CirclesSheet: String, Identifiable {
  case newCircle, invite, genesis, addDevice, recover, rotateRecovery, addTrip, name, zone
  /// The first set-up's last step by itself, for the captures.
  case answerNeeds
  var id: String { rawValue }
}

// MARK: - a circle

/// The contours' names that wait for his signature (CirclesModel.namesToConfirm), each on a line of its own as it will
/// be signed, and "Confirm name", or all of them in one save. Nothing where none waits.
struct ContourNamesCard: View {
  @Bindable var model: CirclesModel
  @State private var working = false

  var body: some View {
    let waiting = model.namesToConfirm
    if !waiting.isEmpty {
      ContourIntro(text: model.word("contour.name.text"))
      MemoryRows(waiting) { n in
        VStack(alignment: .leading, spacing: 6) {
          MemoryRow(symbol: n.locked ? "lock" : "tag", tint: n.locked ? MemoryRow.red : MemoryRow.amber, title: n.name, detail: model.nameLine(n),
                    tags: n.marks, probe: "contour name to confirm")
          // one by one where he may not want them all; the first set-up is one save
          if waiting.count > 1, !model.contoursToSign {
            FlowButtons(items: [(n.id, model.word("contour.name.confirm"))]) { _ in confirm([n]) }
              .disabled(working).padding(.leading, 52).padding(.bottom, 10)
          }
        }
      }
      Button { confirm(waiting) } label: {
        Text(model.word(waiting.count > 1 ? "contour.name.confirmAll" : "contour.name.confirm")).fixedSize(horizontal: false, vertical: true)
      }
      .buttonStyle(.borderedProminent).disabled(working)
    }
  }

  private func confirm(_ names: [CirclesModel.NameToConfirm]) {
    working = true
    Task { await model.confirmNames(names); working = false }
  }
}

/// A circle's editor: its name and whether its asks are urgent, what its people can ask (each intent's precision in the
/// app's own words), which contours trips and quotes may come from, its members, and phase 3's switch per intent with
/// its recommendation line. One Save is one envelope; each switch is its own.
struct CircleEditor: View {
  @Bindable var model: CirclesModel
  let id: String
  var back: () -> Void
  @State private var draft: CircleDraft?
  /// The circle as the chains had it when the draft was last refreshed: an untouched draft follows the chains (they may
  /// still be loading when the page opens), an edited one is his until he saves.
  @State private var base: CircleDraft?
  @State private var confirmDelete = false

  var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      if let d = Binding($draft) {
        CircleFields(model: model, draft: d, was: base?.policy, id: id)
        if model.canApprove {
          HStack {
            Button(role: .destructive) { confirmDelete = true } label: { ContourButtonLabel(text: model.word("delete"), symbol: "trash") }
              .buttonStyle(.bordered)
            Spacer(minLength: 0)
            Button { save() } label: { ContourButtonLabel(text: model.word("save"), symbol: "checkmark") }
              .buttonStyle(.borderedProminent).disabled(draft == base || !savable)
          }
        }
        // a Blocked circle answers nothing by itself: it shares nothing, so desk-core refuses any switch on it
        if Self.showsAuto(base, draft) { AutoSwitches(model: model, id: id) }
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

  /// Whether its automatic answers are shown: not on a circle that is Blocked, or is being made Blocked.
  static func showsAuto(_ base: CircleDraft?, _ draft: CircleDraft?) -> Bool { base?.policy.blocked != true && draft?.policy.blocked != true }

  /// Nothing is saved that the form does not show a row for, or that grants from something unnamed.
  private var savable: Bool { Self.savable(model, draft, base: base, id: id) }

  @MainActor static func savable(_ model: CirclesModel, _ draft: CircleDraft?, base: CircleDraft?, id: String) -> Bool {
    guard let d = draft, !d.name.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
    // a block it ends grants to whoever it frees: each by a signed name
    guard model.unshownEnvelope(d.changes(model, id: id, was: base?.policy), content: nil) == nil else { return false }
    return d.policy == base?.policy || model.maySave(d.policy, was: base?.policy)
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
                             policy: d.policy.signed != was.policy.signed ? d.policy.signed : nil, members: d.members != was.members ? d.members : nil)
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

  /// The same Save: the policy as it would be signed (marked Blocked, whatever else the form still holds is not).
  static func == (a: CircleDraft, b: CircleDraft) -> Bool {
    a.name == b.name && a.urgent == b.urgent && a.policy.signed == b.policy.signed && a.members == b.members
  }

  /// The policy and lists Save would sign for it (CirclesModel.saveLeaves), against the circle's signed [was].
  @MainActor func changes(_ model: CirclesModel, id: String?, was: CirclesLedger.Policy?) -> [Value] {
    model.saveLeaves(id, policy: policy.signed != was?.signed ? policy.signed : nil,
                     members: members != (id.map { model.ledger.members($0) } ?? []) ? members : nil)
  }

  init() {}
  @MainActor init(model: CirclesModel, id: String) {
    name = model.ledger.circleName(id) ?? ""
    urgent = model.ledger.circleUrgent(id)
    policy = model.ledger.policy(id) ?? CirclesLedger.Policy()
    members = model.ledger.members(id)
  }
}

/// A policy's lines as text, from the one place that makes them (CirclesModel.policyLines).
enum PolicyText {
  /// What a circle's policy shares, as the circles list and a person's page say it: marked Blocked (its people get
  /// nothing from any circle), nothing yet (no block: it only shares nothing), else its intents.
  @MainActor static func shares(_ m: CirclesModel, _ p: CirclesLedger.Policy?, separator: String) -> String {
    guard let p else { return "" }
    if p.blocked { return m.word("circle.blocks.line") }
    if p.sharesNothing { return m.word("circle.empty.line") }
    return intents(m, p).joined(separator: separator)
  }
  @MainActor static func intents(_ m: CirclesModel, _ p: CirclesLedger.Policy?) -> [String] {
    guard let p else { return [] }
    return (m.policyLines(p, signed: true) ?? []).filter { if case .intent = $0.kind { true } else { false } }.map { whole($0.text) }
  }
  /// [line] with the label before its colon never broken over two lines ("Где / я: Город").
  static func whole(_ line: String) -> String {
    guard let colon = line.range(of: ": ") else { return line }
    return line[..<colon.lowerBound].replacingOccurrences(of: " ", with: "\u{00A0}") + line[colon.lowerBound...]
  }
}

/// The fields of a circle: its name, urgent, intents and precision, contours, members. Every thing the policy says has a
/// row here, whether or not the server lists it, so what Save signs is what is on screen.
struct CircleFields: View {
  @Bindable var model: CirclesModel
  @Binding var draft: CircleDraft
  /// The circle's signed policy (nil: a new circle), for what may stay.
  var was: CirclesLedger.Policy?
  /// The circle; nil while it is being made.
  let id: String?

  /// How much of an intent the circle may learn, as a menu of its precisions (its title is the caller's).
  private func intentChoice(_ intent: String) -> some View {
    let w = model.local
    let value = draft.policy.intents[intent] ?? "none"
    return Picker(w.intent(intent), selection: Binding(get: { value }, set: { draft.policy.intents[intent] = $0 == "none" ? nil : $0 })) {
      ForEach(CirclesModel.choices(intent, signed: was?.intents[intent]), id: \.self) { Text(w.precision($0)).tag($0) }
    }
    .choiceMenu(w.precision(value))
  }

  /// The contours to switch: the server's list, and any the policy holds beside it.
  private var contours: [String] {
    let listed = (model.circlesAnswer?["contours"]?.array ?? []).compactMap { $0["id"]?.string }
    return listed + draft.policy.contours.filter { !listed.contains($0) }
  }

  private func neverOut(_ c: String) -> Bool {
    model.ledger.signedContours[c]?["never_out"]?.bool == true
      || (model.circlesAnswer?["contours"]?.array ?? []).first { $0["id"]?.string == c }?["never_out"]?.bool == true
  }

  var body: some View {
    let w = model.local
    // its name, labelled: the page's title says the same until he changes it
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(model.word("name"))
      TextField(model.word("name"), text: $draft.name).textFieldStyle(.roundedBorder).labelsHidden()
    }
    // "Urgent" is signed in one change with the circle's name, so a name this device can't show comes first
    let nameless = id.map { model.circleName($0) == nil } ?? false && draft.name.trimmingCharacters(in: .whitespaces).isEmpty
    // what Save does to a block: whom it frees (it widens), said where he did it
    let unblock = model.unblockLine(draft.changes(model, id: id, was: was))
    let unblocking = draft.policy.blocked != (was?.blocked ?? false)
    // "Tell me right away" does nothing on a Blocked circle: desk-core never marks a blocked person's question urgent
    if !draft.policy.blocked {
      GraphCard {
        VStack(alignment: .leading, spacing: 3) {
          Toggle(model.word("urgent"), isOn: $draft.urgent).disabled(nameless)
            .contrastProbe("circle urgent")
          if nameless {
            Text(model.word("circle.nameFirst")).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              .contrastProbe("circle name first")
          }
        }
      }
    }
    // marked Blocked: anyone on it gets nothing from any circle, their other circles too (ticks.blocks). Said plainly,
    // first, and what it would share is not shown: none of it is signed. One an older build saved in the old form with
    // nothing on blocks though nobody chose it: it says so
    if draft.policy.blocked {
      let old = draft.policy.oldBlock
      Label { Text(model.word(old ? "circle.blocks.old" : "circle.blocks")).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "nosign") }
        .font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe(old ? "circle blocks old" : "circle blocks")
    } else {
      MemoryHeading(model.word("whatTheyCanAsk"))
      // nothing ticked and no marker: it only shares nothing, and blocks no one
      if draft.policy.sharesNothing { ContourIntro(text: model.word("circle.empty")) }
      // "Start from": a preset fills what they can ask and where from; he changes it from there. Each is named by every
      // line of the policy it puts in the form, never by the server's own sentence for it
      let presets = (model.circlesAnswer?["presets"]?.array ?? []).compactMap { $0["policy"].flatMap(model.preset) }
      if !presets.isEmpty {
        Menu {
          ForEach(Array(presets.enumerated()), id: \.offset) { _, p in
            Button(p.lines.map(\.text).joined(separator: "\n")) { draft.policy = p.policy }
          }
        } label: {
          Label(model.word("presets"), systemImage: "wand.and.stars")
        }
        .fixedSize()
      }
      // each intent's title beside its choice, in one column, where every choice fits whole; each title above its choice
      // where one would not (a narrow window, a phone)
      GraphCard {
        ViewThatFits(in: .horizontal) {
          Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 8) {
            ForEach(CirclesModel.intentRows(was), id: \.self) { intent in
              GridRow {
                Text(w.intent(intent))
                // one width for every choice: the widest one's
                intentChoice(intent).frame(maxWidth: .infinity, alignment: .leading)
              }
            }
          }
          .fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 12) {
            ForEach(CirclesModel.intentRows(was), id: \.self) { intent in
              VStack(alignment: .leading, spacing: 4) {
                Text(w.intent(intent))
                intentChoice(intent)
              }
            }
          }
        }
      }
      GraphCard { Toggle(model.word("quotesAuto"), isOn: $draft.policy.quotesAuto) }
      MemoryHeading(model.word("whereFrom"))
      GraphCard {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(contours, id: \.self) { c in
            let on = draft.policy.contours.contains(c)
            // one without a signed name can only be switched off
            Toggle(model.contourName(c), isOn: Binding(
              get: { draft.policy.contours.contains(c) },
              set: { on in if on { draft.policy.contours.append(c) } else { draft.policy.contours.removeAll { $0 == c } } }))
              .disabled(!on && (neverOut(c) || model.ledger.contourName(c) == nil))
            if on, model.ledger.contourName(c) == nil { ContourIntro(text: model.word("name.unsigned")) }
          }
        }
      }
      ContourNamesCard(model: model)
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
    }
    // the Blocked marker (the registry's Blocked circle): on, it shares nothing and blocks everyone on it; off again
    // before Save, what the form held comes back
    GraphCard {
      VStack(alignment: .leading, spacing: 3) {
        Toggle(model.registryWord("circle.blocked"), isOn: $draft.policy.blocked)
        if !draft.policy.blocked {
          Text(model.word("circle.blocked.hint")).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("circle blocked hint")
        }
      }
    }
    if unblocking, let unblock { UnblockNote(text: unblock) }
    if let why = (draft.policy.signed != was?.signed ? model.policyRefusal(draft.policy, was: was) : nil)
      ?? model.unshownEnvelope(draft.changes(model, id: id, was: was), content: nil) {
      Label { Text(model.word(why)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle") }
        .font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe("policy refused")
    }
    MemoryHeading(model.word("members"))
    let people = (model.askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    let shown = people + draft.members.filter { !people.contains($0) }
    let leaving = model.leaving(draft.members, for: id)
    GraphCard {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(shown, id: \.self) { p in
          let on = draft.members.contains(p)
          Toggle(model.personName(p), isOn: Binding(get: { draft.members.contains(p) },
                                                   set: { on in if on { draft.members.append(p) } else { draft.members.removeAll { $0 == p } } }))
            .disabled(!on && model.ledger.personName(p) == nil)
          // one circle per person: which one this tick takes them out of
          ForEach(leaving.filter { $0.person == p }, id: \.self) { l in
            Text(model.leavingLine(l)).font(.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
              .contrastProbe("member leaves")
          }
        }
      }
    }
    // someone taken off a Blocked circle (or out of one into this): their block ends, said under the list
    if !unblocking, let unblock { UnblockNote(text: unblock) }
  }
}

/// A block a Save ends, said before he saves as the confirmation says it: "No longer Blocked: Marco Rossi gets what
/// their circles share again". It widens: what their circles share goes to them again.
struct UnblockNote: View {
  let text: String
  var body: some View {
    Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "lock.open") }
      .font(.callout).foregroundStyle(.primary).contrastProbe("circle unblocked")
  }
}

// feature: circles.stop_all
/// While a Stop all holds, above everything on Asks and on every Circles page: that no answer goes out, and the button
/// that ends it. It goes away only when the verified log holds no stop any more.
struct StoppedCard: View {
  @Bindable var model: CirclesModel
  @State private var lifting = false

  var body: some View {
    if model.stopped {
      GraphCard {
        VStack(alignment: .leading, spacing: 8) {
          Label { Text(model.word("stop.on")).font(.headline).fixedSize(horizontal: false, vertical: true).contrastProbe("stop on") } icon: {
            Image(systemName: "hand.raised.fill").foregroundStyle(MemoryRow.red)
          }
          ContourIntro(text: model.word("stop.detail"))
          if model.canSign("lift.stop"), !model.word("liftStop").isEmpty {
            Button {
              lifting = true
              Task { await model.liftStops(); lifting = false }
            } label: { Text(model.word("liftStop")).fixedSize(horizontal: false, vertical: true) }
              .buttonStyle(.borderedProminent).disabled(lifting).padding(.top, 4)
          }
        }
      }
    }
  }
}

/// A row with one quiet button: beside it where the row keeps room for a sentence, under its text where it would not (a
/// narrow window, a phone).
struct RowWithAction<Row: View, Action: View>: View {
  var shown = true
  @ViewBuilder let row: Row
  @ViewBuilder let action: Action

  var body: some View {
    if shown {
      ViewThatFits(in: .horizontal) {
        HStack {
          row.frame(idealWidth: 260, maxWidth: .infinity, alignment: .leading)
          action.buttonStyle(.borderless).padding(.trailing, 14)
        }
        VStack(alignment: .leading, spacing: 0) {
          row
          // under the row's text: its padding, its symbol and the space beside it
          action.buttonStyle(.borderless).padding(.leading, 52).padding(.bottom, 12)
        }
      }
    } else {
      row
    }
  }
}

/// What he stopped or took back, until a path confirms it: what it was, and "Not sent yet" or which path has it.
struct NarrowRows: View {
  @Bindable var model: CirclesModel
  var body: some View {
    let lines = model.narrowLines.filter { !($0.stopLanded && model.stopped) } + model.waitingLines
    if !lines.isEmpty {
      MemoryRows(lines.map { CirclesPlace.Line(id: $0.id) }) { l in
        let x = lines.first { $0.id == l.id }!
        HStack {
          MemoryRow(symbol: x.refused ? "exclamationmark.triangle" : x.takenBack ? "arrow.uturn.backward" : x.confirmed ? "hand.raised.fill" : "clock.arrow.circlepath",
                    tint: x.confirmed ? MemoryRow.green : MemoryRow.amber,
                    title: x.title, detail: x.detail, probe: "narrowing row")
          if x.confirmed || x.refused {
            Button { model.dismiss(x) } label: { ContourButtonLabel(text: model.word("done"), symbol: "checkmark") }
              .buttonStyle(.borderless).padding(.trailing, 14)
          } else if !x.takenBack {
            Button(role: .destructive) { model.discard(x) } label: { ContourButtonLabel(text: model.word("queue.discard"), symbol: "trash") }
              .buttonStyle(.borderless).padding(.trailing, 14)
          }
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
                Text(ServerLine.filled(r) ?? "").font(.footnote).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
                  .contrastProbe("auto line \(intent)")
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
                 canAct: !draft.name.trimmingCharacters(in: .whitespaces).isEmpty && model.maySave(draft.policy, was: nil)
                   && model.unshownEnvelope(draft.changes(model, id: nil, was: nil), content: nil) == nil, act: save, closeTitle: model.word("cancel"), close: { close(nil) }) {
      CircleFields(model: model, draft: $draft, was: nil, id: nil)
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
  @State private var history: [CirclesModel.HistoryLine] = []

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
    ContourIntro(text: personLine(policy, circle))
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
      FlowRow {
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
      MemoryRows(history.map { CirclesPlace.Line(id: String($0.id)) }) { l in
        let h = history.first { String($0.id) == l.id }!
        MemoryRow(symbol: h.asked ? "bubble.left" : "paperplane", tint: h.asked ? MemoryRow.blue : MemoryRow.green, title: h.text,
                  detail: When.dayAndTime(Date(timeIntervalSince1970: Double(h.at) / 1000), locale: model.wordsLocale), probe: "history row")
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

  /// What their circle gives them: nothing from any circle when it is marked Blocked (named), nothing of his data when
  /// it shares nothing yet, else its intents.
  private func personLine(_ p: CirclesLedger.Policy?, _ circle: String?) -> String {
    guard let p else { return "" }
    if p.blocked {
      return ServerLine.filled(model.word("person.blocked"), ["circles": circle.flatMap { model.circleName($0) } ?? ""]) ?? model.word("circle.blocks.line")
    }
    return p.sharesNothing ? model.word("person.nothingOn") : PolicyText.shares(model, p, separator: "\n")
  }

  private func widenLine(_ x: CirclesLedger.Widening, _ name: String) -> String {
    let w = model.local
    if let c = x.contour { return w("widen.contour", ["person": name, "contour": model.contourName(c)]) }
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
            // the phone has no room for both in a row: the prompt was cut
            #if os(iOS)
            let row = AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            #else
            let row = AnyLayout(HStackLayout())
            #endif
            row {
              CodeField(label: model.word("typeCode"), text: Binding(get: { code[h] ?? "" }, set: { code[h] = $0; wrong.remove(h) }))
                .frame(maxWidth: 320)
              Button {
                Task { if await !model.confirmDevice(asker: asker, credSHA256: h, credPub: pub, typed: code[h] ?? "") { wrong.insert(h) } }
              } label: { ContourButtonLabel(text: model.word("confirm"), symbol: "checkmark") }.buttonStyle(.borderedProminent)
            }
            if wrong.contains(h) { Text(model.local("genesis.mismatch")).font(.callout).foregroundStyle(SecretsBadge.badText) }
          } else {
            Button { Task { await model.sendNonce(asker: asker, credSHA256: h) } } label: { ContourButtonLabel(text: model.word("sendNumber"), symbol: "number") }
              .buttonStyle(.bordered)
          }
        }
        .padding(.leading, 52).padding(.bottom, 10)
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
