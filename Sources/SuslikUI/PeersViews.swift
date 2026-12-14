import CirclesCore
import SwiftUI
import SuslikKit

/// Where Settings ▸ Connected Susliks is.
public enum PeersRoute: Hashable, Sendable {
  case home
  case peer(String)
}

// feature: peers.pair, peers.verify, peers.ask, peers.remove, peers.rejoin, peers.revoke
/// Settings ▸ Connected Susliks (circles phase 4, spec §10.4, §15.1), the Mac and the iPhone alike: "Connect a Suslik"
/// (this owner's invite as a QR and a link; on the iPhone also scanning theirs), federation's cards, each connected
/// Suslik with its person and whether its safety number was compared, and a Suslik's page: the safety number worked out
/// on this device, its QR, "Matches", "Ask their Suslik", Remove (and block). Built from the Memory page's pieces and
/// the standard sheet, as Settings ▸ Circles is. Reads open from what this device kept; every change needs the server
/// and says so.
public struct PeersPlace: View {
  @Bindable var model: PeersModel
  let route: PeersRoute
  var open: (PeersRoute) -> Void
  var back: () -> Void
  /// Whether the list names itself (Mac): yes in the main window's detail, as Circles does; no in the Settings tab,
  /// whose window title already says "Connected Susliks".
  var titled: Bool
  @State private var sheet: PeersSheet?

  public init(model: PeersModel, route: PeersRoute, titled: Bool = true, open: @escaping (PeersRoute) -> Void,
              back: @escaping () -> Void) {
    self.model = model; self.route = route; self.titled = titled; self.open = open; self.back = back
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      #if os(macOS)
      // a Suslik's page names it, and so does the list, as Circles' does, except under a window title saying the same
      if titled || route != .home {
        Text(Self.title(route, model)).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader).contrastProbe("peers title")
      }
      #endif
      CirclesBanners(model: model.circles)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
      if model.peersFresh.state == .offline {
        // the indicator says how old the list is; this says what cannot be done until the server is back
        ContourNotice(notice: .init(text: String(localized: "Connecting, comparing numbers and asking need your server."), bad: false))
      }
      switch route {
      case .home: home
      case .peer(let fp): PeerPage(model: model, fp: fp, sheet: $sheet, back: back)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      if model.circles.state == nil { await model.circles.loadState() }
      await model.load()
      if model.circles.askersAnswer == nil { await model.circles.loadAskers() }
    }
    .onChange(of: model.incoming, initial: true) { _, code in
      // an invite opened from a link (suslik://peer#…): ask whose Suslik it is
      guard let code else { return }
      model.incoming = nil
      sheet = Self.sheet(forCode: code, model: model)
    }
    .sheet(item: $sheet) { s in
      switch s {
      case .connect: ConnectSuslikSheet(model: model, accept: { sheet = Self.sheet(forCode: $0, model: model) }) { sheet = nil }
      case .accept(let inv): AcceptSuslikSheet(model: model, invite: inv) { fp in sheet = nil; if let fp { open(.peer(fp)) } }
      case .bind(let fp): WhoseSuslikSheet(model: model, fp: fp) { sheet = nil }
      case .ask(let fp): AskTheirSuslikSheet(model: model, fp: fp) { sheet = nil }
      case .remove(let fp): RemoveSuslikSheet(model: model, fp: fp) { removed in sheet = nil; if removed { back() } }
      case .revoke: RevokeSuslikSheet(model: model) { sheet = nil }
      #if os(iOS)
      // the camera as Circles' own scanning shows it (GenesisViews' CodeScanner): swiping it down closes it
      case .scanSafety(let fp):
        CodeScanner { text in sheet = model.scannedMatches(text, peer: fp) ? .matched(fp) : .mismatched }
      case .scanInvite:
        CodeScanner { text in sheet = Self.sheet(forCode: text, model: model) }
      #endif
      case .matched(let fp): SafetyMatchSheet(model: model, fp: fp, matched: true) { sheet = nil }
      case .mismatched: SafetyMatchSheet(model: model, fp: "", matched: false) { sheet = nil }
      case .invalid(let problem): InviteProblemSheet(problem: problem) { sheet = nil }
      }
    }
  }

  /// The sheet a link, a pasted text or a scanned code leads to: whose is it, or why it can't be used.
  @MainActor static func sheet(forCode text: String, model: PeersModel) -> PeersSheet {
    guard let code = PeerInvite.code(in: text) else { return .invalid(.malformed) }
    switch PeerInvite.read(code) {
    case .success(let inv): return .accept(inv)
    case .failure(let p): return .invalid(p)
    }
  }

  @MainActor public static func title(_ r: PeersRoute, _ m: PeersModel) -> String {
    switch r {
    case .home: String(localized: "Connected Susliks")
    case .peer(let fp): m.peer(fp).map { PeerWords.name($0, m) } ?? String(localized: "Connected Susliks")
    }
  }

  @ViewBuilder private var home: some View {
    ContourIntro(text: String(localized: "Susliks of people you know, connected to yours. You can ask their Suslik, and they can ask yours."))
    if model.circles.canApprove {
      ButtonRow {
        Button { sheet = .connect } label: { Label("Connect a Suslik", systemImage: "qrcode") }.buttonStyle(.borderedProminent)
        #if os(iOS)
        if CodeScanner.available {
          Button { sheet = .scanInvite } label: { Label("Scan an Invite", systemImage: "qrcode.viewfinder") }.buttonStyle(.bordered)
        }
        #endif
      }
    }
    if !model.cards.isEmpty {
      ForEach(model.cards) { c in PeerCardView(model: model, card: c, sheet: $sheet) }
    }
    MemoryHeading(String(localized: "Connected"))
    let shown = model.peers.filter { !$0.blocked }
    if shown.isEmpty {
      if model.peersFresh.hasData {
        ContourIntro(text: String(localized: "No Susliks connected yet. Connect one to ask its owner's Suslik."))
      } else if model.peersFresh.problem != nil {
        LoadProblemView(freshness: model.peersFresh)
      } else {
        ProgressView().frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      MemoryRows(shown, tap: { open(.peer($0.fp)) }) { p in
        MemoryRow(symbol: p.verified ? "checkmark.seal" : "exclamationmark.shield", tint: p.verified ? MemoryRow.green : MemoryRow.amber,
                  title: PeerWords.name(p, model), detail: PeerWords.line(p, model), opens: true, probe: "peer row")
      }
    }
    let blocked = model.peers.filter(\.blocked)
    if !blocked.isEmpty {
      MemoryHeading(String(localized: "Blocked"))
      MemoryRows(blocked) { p in
        MemoryRow(symbol: "nosign", tint: MemoryRow.grey, title: PeerWords.name(p, model), detail: p.host, probe: "blocked peer row")
      }
    }
    if model.peersFresh.hasData { RevocationSection(model: model, sheet: $sheet) }
  }
}

/// The sheets of Connected Susliks.
enum PeersSheet: Identifiable {
  case connect
  case accept(PeerInvite)
  case bind(String)
  case ask(String)
  case remove(String)
  case revoke
  #if os(iOS)
  case scanSafety(String)
  case scanInvite
  #endif
  case matched(String)
  case mismatched
  case invalid(PeerInvite.Problem)
  var id: String {
    switch self {
    case .connect: "connect"
    case .accept(let i): "accept:\(i.code)"
    case .bind(let fp): "bind:\(fp)"
    case .ask(let fp): "ask:\(fp)"
    case .remove(let fp): "remove:\(fp)"
    case .revoke: "revoke"
    #if os(iOS)
    case .scanSafety(let fp): "scan:\(fp)"
    case .scanInvite: "scan-invite"
    #endif
    case .matched(let fp): "matched:\(fp)"
    case .mismatched: "mismatched"
    case .invalid(let p): "invalid:\(p)"
    }
  }
}

/// How a connected Suslik is named and described: its person's name from the owner-signed chains (never words the
/// peer sent), or its host until he says whose it is.
@MainActor enum PeerWords {
  static func name(_ p: PeersModel.Peer, _ m: PeersModel) -> String {
    if let n = m.personName(p) { return String(localized: "\(n)'s Suslik") }
    return p.host.isEmpty ? String(localized: "A Suslik") : p.host
  }

  /// "Verified" / "Unverified", "Paused until it rejoins" for a quarantined group, and the host when the name above
  /// it is not the host already: a line each, as the Suslik's page has them. Joined by " · " they broke on a phone
  /// after the dot ("Unverified ·" over the host).
  static func line(_ p: PeersModel.Peer, _ m: PeersModel) -> String {
    var parts = [p.verified ? String(localized: "Verified") : String(localized: "Unverified")]
    if p.quarantined { parts.append(String(localized: "Paused until it rejoins")) }
    if !p.host.isEmpty, m.personName(p) != nil { parts.append(p.host) }
    return parts.joined(separator: "\n")
  }

  static func connected(_ p: PeersModel.Peer) -> String {
    String(localized: "Connected \(When.moment(Date(timeIntervalSince1970: Double(p.pairedAt))))")
  }
}

// MARK: - one Suslik

// feature: peers.verify, peers.ask, peers.remove
/// A connected Suslik's page: whose it is, the safety number worked out here with its QR and "Matches", asking it,
/// and removing it.
struct PeerPage: View {
  @Bindable var model: PeersModel
  let fp: String
  @Binding var sheet: PeersSheet?
  var back: () -> Void

  var body: some View {
    if let p = model.peer(fp) {
      MemoryRows([p]) { p in
        MemoryRow(symbol: p.verified ? "checkmark.seal" : "exclamationmark.shield", tint: p.verified ? MemoryRow.green : MemoryRow.amber,
                  title: p.verified ? String(localized: "Verified") : String(localized: "Unverified"),
                  // when it was connected, and its host on a line of its own (a "·" left at a line's end where they
                  // did not fit on one)
                  detail: [PeerWords.connected(p), p.host].filter { !$0.isEmpty }.joined(separator: "\n"), probe: "peer state")
      }
      if p.person == nil {
        // the inviting side's question, until he answers it
        GraphCard {
          VStack(alignment: .leading, spacing: 10) {
            Text("Whose Suslik is this? Until you say, it can't ask yours and you can't ask it.").fixedSize(horizontal: false, vertical: true)
              .contrastProbe("peer whose")
            if model.circles.canApprove {
              Button { sheet = .bind(fp) } label: { Text("Choose Who It Belongs To").fixedSize() }.buttonStyle(.borderedProminent)
            }
          }
        }
      }
      SafetyNumberCard(model: model, peer: p, sheet: $sheet)
      // feature: peers.ask
      MemoryHeading(String(localized: "Ask their Suslik"))
      if p.person != nil {
        ContourIntro(text: String(localized: "Your question goes to their Suslik at the next delivery time. Their answer appears in Asks ▸ Asked by Me."))
        if model.circles.canApprove {
          Button { sheet = .ask(fp) } label: { Label("Ask Their Suslik…", systemImage: "questionmark.bubble") }.buttonStyle(.bordered)
        }
      } else {
        ContourIntro(text: String(localized: "Say whose Suslik this is first."))
      }
      // feature: peers.remove
      if model.circles.canApprove {
        Button(role: .destructive) { sheet = .remove(fp) } label: { Label("Remove This Suslik…", systemImage: "minus.circle") }.buttonStyle(.bordered)
          .padding(.top, 6)
      }
    } else if model.peersFresh.hasData {
      ContourIntro(text: String(localized: "This Suslik is no longer connected."))
    } else {
      ProgressView().frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

// feature: peers.verify
/// The safety number (spec §10.4): twelve groups of five digits worked out on this device from both Susliks' keys, and
/// the QR both owners' screens show. They compare in person or on a call they trust: the iPhone scans the other
/// screen's QR; the Mac, which can't scan, shows its QR to their phone, or they read the digits aloud. Only then
/// "Matches".
struct SafetyNumberCard: View {
  @Bindable var model: PeersModel
  let peer: PeersModel.Peer
  @Binding var sheet: PeersSheet?

  var body: some View {
    // (the heading carries the read: a view that draws nothing never appears, so its task would never run)
    MemoryHeading(String(localized: "Safety number")).task(id: peer.fp) { await model.loadSafety(peer.fp) }
    switch model.safety[peer.fp] {
    case .ready(let groups, let qr, _)?:
      #if os(macOS)
      ContourIntro(text: String(localized: "Compare this number with the one their Suslik shows, in person or on a call you trust. Their iPhone can scan this code, or you can read the digits aloud. If every digit matches, click Mark as Verified."))
      #else
      ContourIntro(text: String(localized: "Compare this number with the one their Suslik shows, in person or on a call you trust: scan the code on their screen, or read the digits aloud. If every digit matches, tap Mark as Verified."))
      #endif
      GraphCard {
        // the digits and their code as one pair in the middle of the card, side by side where they fit
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .center, spacing: 32) { digits(groups); code(qr) }
          VStack(alignment: .center, spacing: 16) { digits(groups); code(qr) }
        }
        .frame(maxWidth: .infinity)
      }
      if peer.verified {
        MemoryRows([peer]) { _ in
          MemoryRow(symbol: "checkmark.seal", tint: MemoryRow.green, title: String(localized: "You compared these numbers and they matched."), probe: "safety verified")
        }
      } else if model.circles.canApprove {
        ButtonRow {
          Button { Task { await model.verify(peer.fp) } } label: { Label("Mark as Verified", systemImage: "checkmark") }.buttonStyle(.borderedProminent)
            .disabled(model.working)
          #if os(iOS)
          if CodeScanner.available {
            Button { sheet = .scanSafety(peer.fp) } label: { Label("Scan Their Code", systemImage: "qrcode.viewfinder") }.buttonStyle(.bordered)
          }
          #endif
        }
      }
    case .mismatch?:
      MemoryRows([peer]) { _ in
        MemoryRow(symbol: "exclamationmark.octagon", tint: MemoryRow.red,
                  title: String(localized: "This number can't be checked: the keys your server sent don't belong to these Susliks. Don't mark it as matching."),
                  titleTone: .bad, probe: "safety mismatch")
      }
    case .unavailable?:
      ContourIntro(text: String(localized: "The safety number needs your server the first time. Try again when you're online."))
    case .loading?, nil:
      ProgressView().frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// Three rows of four groups, in a fixed-width face, so the columns line up for reading aloud.
  private func digits(_ groups: [String]) -> some View {
    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
      ForEach(0..<3, id: \.self) { row in
        GridRow {
          ForEach(0..<4, id: \.self) { col in
            Text(verbatim: groups[row * 4 + col]).font(.title3.monospacedDigit().monospaced()).textSelection(.enabled)
          }
        }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(Text("Safety number"))
    .contrastProbe("safety digits")
  }

  private func code(_ qr: String) -> some View {
    PairQR(text: qr, points: 150, frameName: "safety-qr", label: String(localized: "Safety code for their Suslik to scan"))
  }
}

/// After a scan: the numbers match (then "Matches" signs) or they don't (then nothing is signed).
struct SafetyMatchSheet: View {
  @Bindable var model: PeersModel
  let fp: String
  let matched: Bool
  let close: () -> Void

  var body: some View {
    SecretsSheet(title: matched ? String(localized: "The Numbers Match") : String(localized: "The Numbers Don't Match"), width: 440,
                 action: matched ? String(localized: "Mark as Verified") : nil, canAct: !model.working,
                 act: { Task { await model.verify(fp); close() } }, close: close) {
      if matched {
        Text("The code you scanned is the same as this Suslik's. Mark it as verified?").fixedSize(horizontal: false, vertical: true)
      } else {
        Text("The code you scanned is not this Suslik's. Don't mark it as verified: check that you scanned the right screen, or read the digits aloud instead.")
          .foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
      }
    }
    .sheetWidth(440)
  }
}

// MARK: - federation's cards

// feature: peers.pair, peers.rejoin
/// One of federation's cards: a Suslik that connected and waits to be told whose it is, a rejoin to accept after
/// checking with its owner, a restore to rejoin, and news to read and put away. A kind this version doesn't know is
/// shown as news, never acted on.
struct PeerCardView: View {
  @Bindable var model: PeersModel
  let card: PeersModel.Card
  @Binding var sheet: PeersSheet?

  var body: some View {
    let peer = card.peer.flatMap { model.peer($0) }
    let who = peer.map { PeerWords.name($0, model) } ?? String(localized: "A Suslik")
    // the row as Memory's rows draw it, its buttons under its words (52 pt: the row's icon column)
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        MemoryRow(symbol: symbol, tint: tint, title: title(who), detail: detail(peer), probe: "peer card")
        // side by side where they fit (the Mac, a wide phone), else one under the other, each at its full size
        ButtonRow { actions }
        .padding(.leading, 52).padding(.trailing, 12).padding(.bottom, 12)
      }
    }
  }

  @ViewBuilder private var actions: some View {
    switch card.kind {
    case .paired:
      if let fp = card.peer, model.circles.canApprove {
        Button { sheet = .bind(fp) } label: { Text("Choose Who It Belongs To").fixedSize() }.buttonStyle(.borderedProminent)
      }
    case .rejoin:
      if model.circles.canApprove {
        Button { Task { await model.acceptRejoin(card) } } label: { Text("Let It Rejoin").fixedSize() }.buttonStyle(.borderedProminent)
          .disabled(model.working)
      }
    case .restored, .quarantined:
      if model.circles.canApprove, !model.groupsToRejoin(card).isEmpty {
        Button { Task { await model.rejoin(groups: model.groupsToRejoin(card)) } } label: { Text("Rejoin").fixedSize() }
          .buttonStyle(.borderedProminent).disabled(model.working)
      }
    default: EmptyView()
    }
    // every card can be put away, a new Suslik's too (its owner may name it later from its page)
    Button { Task { await model.dismiss(card) } } label: { Text("Dismiss").fixedSize() }.buttonStyle(.bordered)
      .disabled(model.working)
  }

  private var symbol: String {
    switch card.kind {
    case .paired: "person.crop.circle.badge.questionmark"
    case .rejoin, .restored, .quarantined: "arrow.triangle.2.circlepath"
    case .removed: "minus.circle"
    case .epochMismatch: "exclamationmark.triangle"
    case .endpointMoved: "arrow.right.circle"
    case .other: "info.circle"
    }
  }

  private var tint: Color {
    switch card.kind {
    case .paired, .rejoin, .restored, .quarantined: MemoryRow.blue
    case .epochMismatch: MemoryRow.amber
    default: MemoryRow.grey
    }
  }

  private func title(_ who: String) -> String {
    switch card.kind {
    case .paired: String(localized: "New connected Suslik")
    // Android's words (#41): its one line, the first sentence here and the second in the detail
    case .rejoin: String(localized: "\(who) was restored and asks to rejoin.")
    case .restored: String(localized: "Your server was restored.")
    case .quarantined: card.peer.flatMap { model.peer($0) } == nil ? String(localized: "A connection is paused.")
      : String(localized: "The connection with \(who) is paused.")
    case .removed: String(localized: "\(who) is no longer connected")
    case .epochMismatch: String(localized: "\(who) and yours are out of step")
    case .endpointMoved: String(localized: "\(who) moved to a new address")
    case .other: String(localized: "News about \(who)")
    }
  }

  private func detail(_ peer: PeersModel.Peer?) -> String {
    let at = When.moment(Date(timeIntervalSince1970: Double(card.at)))
    switch card.kind {
    // the host and the time a line each: a phone's width left the "·" at a line's end
    case .paired: return [peer?.host ?? "", at].filter { !$0.isEmpty }.joined(separator: "\n")
    case .rejoin: return String(localized: "Check with its owner first.") + "\n" + at
    case .restored: return String(localized: "Connections are paused until you rejoin.") + "\n" + at
    case .epochMismatch: return String(localized: "Messages between them may wait until they catch up. \(at)")
    default: return at
    }
  }
}

// MARK: - connecting

// feature: peers.pair
/// "Connect a Suslik": this owner's invite, made when the sheet opens (it needs the server), as a QR and a link on his
/// own server; or theirs, pasted (and on the iPhone, scanned from the home screen).
struct ConnectSuslikSheet: View {
  @Bindable var model: PeersModel
  let accept: (String) -> Void
  let close: () -> Void
  @State private var pasted = ""

  var body: some View {
    SecretsSheet(title: String(localized: "Connect a Suslik"), width: 480, close: { model.forgetInvite(); close() }) {
      Text("Show this code to the other owner, or send them the link. It works once.").fixedSize(horizontal: false, vertical: true)
      if let inv = model.invite {
        GraphCard {
          VStack(alignment: .leading, spacing: 10) {
            PairQR(text: inv.link.absoluteString, points: 200, frameName: "peer-invite-qr", label: String(localized: "QR code of your invite"))
              .frame(maxWidth: .infinity)
            Text(verbatim: inv.link.absoluteString).font(.footnote.monospaced()).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
            HStack {
              Button { Platform.copy(inv.link.absoluteString) } label: { Label("Copy Link", systemImage: "doc.on.doc") }.buttonStyle(.bordered)
              Spacer()
              if inv.expires > 0 {
                Text("Works until \(When.moment(Date(timeIntervalSince1970: Double(inv.expires))))").font(.callout).foregroundStyle(SecretsBadge.quietText)
              }
            }
          }
        }
      } else if let n = model.notice {
        ContourNotice(notice: .init(text: n.text, bad: n.bad))
        Button { Task { await model.makeInvite() } } label: { Text("Try Again").fixedSize() }.buttonStyle(.bordered)
      } else {
        ProgressView().frame(maxWidth: .infinity)
      }
      Divider().padding(.vertical, 4)
      Text("Did they send you their link? Paste it here.").fixedSize(horizontal: false, vertical: true)
      HStack {
        TextField(String(localized: "Their link"), text: $pasted).textFieldStyle(.roundedBorder).onSubmit { if !blank { accept(pasted) } }
        Button { accept(pasted) } label: { Text("Open").fixedSize() }.buttonStyle(.bordered).disabled(blank)
      }
    }
    .sheetWidth(480)
    .task {
      model.notice = nil
      if model.invite == nil { await model.makeInvite() }
    }
  }

  private var blank: Bool { pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// Whose Suslik it is: someone he already has (people who can ask), or someone new by name.
struct WhosePicker: View {
  @Bindable var model: PeersModel
  @Binding var choice: String
  @Binding var newName: String
  static let someoneNew = "+new"

  var body: some View {
    let people = (model.circles.askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    Picker(String(localized: "Whose Suslik"), selection: $choice) {
      Text("Someone new").tag(Self.someoneNew)
      ForEach(people, id: \.self) { Text(verbatim: model.circles.personName($0)).tag($0) }
    }
    if choice == Self.someoneNew {
      TextField(String(localized: "Their name"), text: $newName).textFieldStyle(.roundedBorder)
    }
  }

  static func whose(_ choice: String, _ name: String) -> PeersModel.Whose? {
    if choice == someoneNew {
      let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
      return n.isEmpty ? nil : .new(name: n)
    }
    return .person(choice)
  }
}

// feature: peers.pair
/// Another owner's invite, from a link, a paste or a scan: whose Suslik it is, then one signature.
struct AcceptSuslikSheet: View {
  @Bindable var model: PeersModel
  let invite: PeerInvite
  let close: (String?) -> Void
  @State private var choice = WhosePicker.someoneNew
  @State private var name = ""

  var body: some View {
    SecretsSheet(title: String(localized: "Connect a Suslik"), width: 480, action: String(localized: "Connect"),
                 canAct: WhosePicker.whose(choice, name) != nil && !model.working, act: connect, close: { close(nil) }) {
      Text("Connect to the Suslik at \(invite.host)?").font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
      Text("Continue only if you know whose it is. It shows as Unverified until you both compare safety numbers.")
        .foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      WhosePicker(model: model, choice: $choice, newName: $name)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
    }
    .sheetWidth(480)
    .task {
      model.notice = nil
      if model.circles.askersAnswer == nil { await model.circles.loadAskers() }
    }
  }

  private func connect() {
    guard let w = WhosePicker.whose(choice, name) else { return }
    Task { if let fp = await model.accept(invite, whose: w) { close(fp) } }
  }
}

// feature: peers.pair
/// The inviting side: a Suslik connected with this one, and he says whose it is.
struct WhoseSuslikSheet: View {
  @Bindable var model: PeersModel
  let fp: String
  let close: () -> Void
  @State private var choice = WhosePicker.someoneNew
  @State private var name = ""

  var body: some View {
    SecretsSheet(title: String(localized: "Whose Suslik Is This?"), width: 460, action: String(localized: "Save"),
                 canAct: WhosePicker.whose(choice, name) != nil && !model.working, act: save, close: close) {
      if let p = model.peer(fp), !p.host.isEmpty {
        Text("A Suslik at \(p.host) connected with yours using your invite.").fixedSize(horizontal: false, vertical: true)
      }
      WhosePicker(model: model, choice: $choice, newName: $name)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
    }
    .sheetWidth(460)
    .task {
      model.notice = nil
      if model.circles.askersAnswer == nil { await model.circles.loadAskers() }
    }
  }

  private func save() {
    guard let w = WhosePicker.whose(choice, name) else { return }
    Task {
      await model.bind(fp, whose: w)
      if model.notice == nil { close() }
    }
  }
}

/// An invite that can't be used: cut or mistyped, or from an app that speaks another version.
struct InviteProblemSheet: View {
  let problem: PeerInvite.Problem
  let close: () -> Void
  var body: some View {
    SecretsSheet(title: String(localized: "Connect a Suslik"), width: 420, close: close) {
      switch problem {
      case .malformed: Text("This invite is incomplete. Ask them to send the link again.").fixedSize(horizontal: false, vertical: true)
      case .suite: Text("This invite is from a different version of Suslik. One of you needs to update the app.").fixedSize(horizontal: false, vertical: true)
      }
    }
    .sheetWidth(420)
  }
}

// MARK: - asking, removing

// feature: peers.ask
/// "Ask their Suslik": his question, as he types it, signed with exactly these words; and whether their owner must
/// answer it themselves.
struct AskTheirSuslikSheet: View {
  @Bindable var model: PeersModel
  let fp: String
  let close: () -> Void
  @State private var text = ""
  @State private var ownerOnly = false

  var body: some View {
    let name = model.peer(fp).flatMap { model.personName($0) } ?? model.peer(fp)?.host ?? ""
    let count = text.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.count
    SecretsSheet(title: String(localized: "Ask \(name)'s Suslik"), width: 500, action: String(localized: "Ask"),
                 canAct: count > 0 && count <= PeersModel.askMax && !model.working, act: send, close: close) {
      TextEditor(text: $text)
        .font(.body)
        .frame(height: 120)  // fixed: a growing editor in a sheet sized to fit never settles
        .scrollContentBackground(.hidden)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .accessibilityLabel(Text("Your question"))
      // its length against the limit, in numerals only ("120/1000")
      Text(verbatim: "\(count)/\(PeersModel.askMax)")
        .font(.footnote.monospacedDigit()).frame(maxWidth: .infinity, alignment: .trailing).foregroundStyle(count > PeersModel.askMax ? SecretsBadge.badText : SecretsBadge.quietText)
      Toggle(String(localized: "Ask \(name) to answer it themselves"), isOn: $ownerOnly)
      Text("It goes out at the next delivery time. Their answer appears in Asks ▸ Asked by Me.")
        .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
    }
    .sheetWidth(500)
    .task { model.notice = nil }
  }

  private func send() {
    let t = text, o = ownerOnly
    Task { if await model.ask(fp, text: t, ownerOnly: o) { close() } }
  }
}

// feature: peers.remove
/// Remove a Suslik, and if he likes block it from connecting again.
struct RemoveSuslikSheet: View {
  @Bindable var model: PeersModel
  let fp: String
  let close: (Bool) -> Void
  @State private var block = false

  var body: some View {
    let name = model.peer(fp).map { PeerWords.name($0, model) } ?? ""
    SecretsSheet(title: String(localized: "Remove \(name)?"), width: 460, action: String(localized: "Remove"), canAct: !model.working, act: remove,
                 close: { close(false) }) {
      Text("Their Suslik can no longer ask yours, and you can no longer ask theirs.").fixedSize(horizontal: false, vertical: true)
      Toggle(String(localized: "Also block it, so it can't connect again"), isOn: $block)
      if let n = model.notice { ContourNotice(notice: .init(text: n.text, bad: n.bad)) }
    }
    .sheetWidth(460)
    .task { model.notice = nil }
  }

  private func remove() {
    let b = block
    Task { if await model.remove(fp, block: b) { close(true) } }
  }
}

// MARK: if the server is taken over

// feature: peers.revoke
/// The pre-signed revocation (spec §10.7): kept on this device, sealed to its own key, so that if his server is ever
/// taken over he can tell every connected Suslik to stop trusting his, without that server.
struct RevocationSection: View {
  @Bindable var model: PeersModel
  @Binding var sheet: PeersSheet?

  var body: some View {
    MemoryHeading(String(localized: "If your server is taken over"))
    if model.revocationKept {
      // Android's words (#41), with this device's name
      ContourIntro(text: Self.kept(model.tally.connected))
      if let sent = model.revocationSent {
        MemoryRows([Line(id: "sent")]) { _ in
          MemoryRow(symbol: "paperplane", tint: sent.told == sent.of ? MemoryRow.green : MemoryRow.amber,
                    title: String(localized: "Sent to \(sent.told) of \(sent.of) Susliks."), probe: "revocation sent")
        }
      }
      Button(role: .destructive) { sheet = .revoke } label: { Label("Revoke My Suslik…", systemImage: "exclamationmark.octagon") }
        .buttonStyle(.bordered).disabled(model.working)
    } else {
      #if os(macOS)
      ContourIntro(text: String(localized: "Your server signs a statement that revokes your Suslik and seals it so only this Mac can open it. If the server is ever taken over, this Mac sends it to your connected Susliks without the server."))
      #else
      ContourIntro(text: String(localized: "Your server signs a statement that revokes your Suslik and seals it so only this iPhone can open it. If the server is ever taken over, this iPhone sends it to your connected Susliks without the server."))
      #endif
      if model.circles.canApprove {
        Button { Task { await model.keepRevocation() } } label: { Label("Keep It on This Device", systemImage: "lock.shield") }
          .buttonStyle(.bordered).disabled(model.working)
      }
    }
  }

  struct Line: Identifiable { let id: String }

  /// "Kept on this Mac. It goes straight to the 3 Susliks this Mac knows. …" (one: "the one Suslik … It closes …").
  static func kept(_ n: Int) -> String {
    #if os(macOS)
    String(localized: "Kept on this Mac. It goes straight to the \(n) Susliks this Mac knows. They close every connection with yours, and you pair again from a new Suslik.")
    #else
    String(localized: "Kept on this iPhone. It goes straight to the \(n) Susliks this iPhone knows. They close every connection with yours, and you pair again from a new Suslik.")
    #endif
  }
}

// feature: peers.revoke
/// The guarded "revoke my Suslik": only when his server was taken over; it can't be undone.
struct RevokeSuslikSheet: View {
  @Bindable var model: PeersModel
  let close: () -> Void
  @State private var sure = false

  var body: some View {
    SecretsSheet(title: String(localized: "Revoke Your Suslik?"), width: 480, action: String(localized: "Revoke"),
                 canAct: sure && !model.working, act: revoke, close: close) {
      Text("Every connected Suslik closes its connections with yours. This cannot be undone.")
        .fixedSize(horizontal: false, vertical: true)
      Toggle(String(localized: "Someone else has taken over my server"), isOn: $sure)
    }
    .sheetWidth(480)
  }

  private func revoke() {
    Task { await model.revokeMySuslik(); close() }
  }
}

// MARK: - the person page

// feature: peers.ask
/// "Ask their Suslik" on a person's page (Settings ▸ Circles ▸ a person), when a Suslik is connected for them. Shown
/// only where the app put the peers in the environment and found Suslik-to-Suslik on the server (the window's root
/// asks, with Circles' state).
public struct PersonPeersSection: View {
  let person: String
  @Environment(PeersModel.self) private var model: PeersModel?
  @State private var asking: String?

  public init(person: String) { self.person = person }

  public var body: some View {
    if let model, model.available == true {
      let theirs = model.peers(of: person)
      if !theirs.isEmpty {
        MemoryHeading(String(localized: "Their Suslik"))
        MemoryRows(theirs) { p in
          MemoryRow(symbol: p.verified ? "checkmark.seal" : "exclamationmark.shield", tint: p.verified ? MemoryRow.green : MemoryRow.amber,
                    title: PeerWords.name(p, model), detail: PeerWords.line(p, model), probe: "person peer row")
        }
        if model.circles.canApprove {
          Button { asking = theirs[0].fp } label: { Label("Ask Their Suslik…", systemImage: "questionmark.bubble") }.buttonStyle(.bordered)
            .sheet(item: Binding(get: { asking.map { AskTarget(id: $0) } }, set: { asking = $0?.id })) { t in
              AskTheirSuslikSheet(model: model, fp: t.id) { asking = nil }
            }
        }
      }
    }
  }

  struct AskTarget: Identifiable { let id: String }
}

// MARK: - Asks ▸ Asked by me

// feature: asks.outgoing
/// Asks ▸ Asked by me (spec §9.2, §15.1): his questions to other people's Susliks, with where each stands and their
/// answers. An answer is someone else's words: shown in the asked-by-someone-else component, never acted on. Opens from
/// what this device kept.
public struct AskedByMePlace: View {
  @Bindable var model: PeersModel

  public init(model: PeersModel) { self.model = model }

  public var body: some View {
    VStack(alignment: .leading, spacing: ContoursPlace.spacing) {
      ContourIntro(text: String(localized: "Your questions to other people's Susliks, and their answers."))
      if model.asked.isEmpty {
        if model.askedFresh.hasData {
          ContourIntro(text: String(localized: "You haven't asked another Suslik anything yet. Ask from a connected Suslik's page."))
        } else if model.askedFresh.problem != nil {
          LoadProblemView(freshness: model.askedFresh)
        } else {
          ProgressView().frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      ForEach(model.asked) { a in AskedRow(model: model, ask: a) }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .task {
      if model.circles.ledger.state == nil { await model.circles.loadLogs() }
      await model.loadAsked()
      if model.peers.isEmpty { await model.load() }
    }
  }
}

/// One question he asked: to whom, where it stands, his words, and their answer.
struct AskedRow: View {
  @Bindable var model: PeersModel
  let ask: PeersModel.OutgoingAsk

  var body: some View {
    // the row as Memory's rows draw it, the question and the answer under its words (52 pt: the row's icon column)
    GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        MemoryRow(symbol: symbol, tint: tint, title: String(localized: "To \(name)"), detail: state, probe: "asked row")
        VStack(alignment: .leading, spacing: 8) {
        if let t = ask.text {
          Text(verbatim: t).fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("asked question")
        } else {
          Text("The words of this question are no longer kept.").foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
        }
        if let answer = ask.answer, !answer.isEmpty {
          Text("Their answer").font(.caption.weight(.semibold)).foregroundStyle(SecretsBadge.quietText)
          TheirWords(text: answer, translations: [], translationLabel: "")
        }
        }
        .padding(.leading, 52).padding(.trailing, 14).padding(.bottom, 14)
      }
    }
  }

  private var name: String {
    if let p = ask.person { return model.circles.personName(p) }
    return model.peer(ask.peer).map { PeerWords.name($0, model) } ?? String(localized: "a connected Suslik")
  }

  private var symbol: String {
    switch ask.state {
    case .queued: "clock"
    case .waiting: "hourglass"
    case .answered: "checkmark.bubble"
    case .closed: "xmark.circle"
    case .unknown: "questionmark.bubble"
    }
  }

  private var tint: Color {
    switch ask.state {
    case .answered: MemoryRow.green
    case .queued, .waiting: MemoryRow.blue
    default: MemoryRow.grey
    }
  }

  private var state: String {
    let asked = When.moment(Date(timeIntervalSince1970: Double(ask.sentAt) / 1000))
    switch ask.state {
    case .queued:
      if let s = ask.sendAt { return String(localized: "Asked \(asked) · goes out \(When.moment(Date(timeIntervalSince1970: Double(s))))") }
      return String(localized: "Asked \(asked) · goes out at the next delivery time")
    case .waiting: return String(localized: "Asked \(asked) · waiting for their answer")
    case .answered:
      if let a = ask.answeredAt { return String(localized: "Answered \(When.moment(Date(timeIntervalSince1970: Double(a) / 1000)))") }
      return String(localized: "Answered")
    case .closed: return String(localized: "Asked \(asked) · closed without an answer")
    case .unknown: return String(localized: "Asked \(asked)")
    }
  }
}

/// Connected Susliks' sheets one by one, for the captures (`--captures peers`, each in a window of its own as a sheet
/// looks): Connect, another owner's invite, whose it is, Ask, Remove, Revoke, and a scan's two answers.
@MainActor public enum PeersSheetCaptures {
  public static func all(_ m: PeersModel) -> [(String, AnyView)] {
    let newcomer = m.peers.first { $0.person == nil }?.fp ?? ""
    let invitePayload: Value = ["v": 1, "endpoint": "https://fed.okafor.example.org/federation/v1", "group": .text(Bytes.b64u(Data(repeating: 7, count: 32))),
                                "token": .text(Bytes.b64u(Data(repeating: 8, count: 16))), "fp": .text(String(repeating: "7c", count: 32)), "suite": 77]
    var out: [(String, AnyView)] = [("connect", AnyView(ConnectSuslikSheet(model: m, accept: { _ in }) {}))]
    if let code = try? Bytes.b64u(DCBOR.encode(invitePayload)), case .success(let inv) = PeerInvite.read(code) {
      out.append(("accept", AnyView(AcceptSuslikSheet(model: m, invite: inv) { _ in })))
    }
    out.append(("whose", AnyView(WhoseSuslikSheet(model: m, fp: newcomer) {})))
    out.append(("ask", AnyView(AskTheirSuslikSheet(model: m, fp: DemoPeersShown.dana) {})))
    out.append(("remove", AnyView(RemoveSuslikSheet(model: m, fp: DemoPeersShown.marco) { _ in })))
    out.append(("revoke", AnyView(RevokeSuslikSheet(model: m) {})))
    out.append(("matched", AnyView(SafetyMatchSheet(model: m, fp: DemoPeersShown.marco, matched: true) {})))
    out.append(("mismatched", AnyView(SafetyMatchSheet(model: m, fp: "", matched: false) {})))
    out.append(("invite-suite", AnyView(InviteProblemSheet(problem: .suite) {})))
    return out
  }
}
