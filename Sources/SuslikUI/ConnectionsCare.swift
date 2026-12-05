import SwiftUI
import SuslikKit

// feature: connect.extensions
/// One of his own modules, below its status and Restart in its sheet (module doctor's `care`): each container's
/// processes, memory and CPU against its limits and its start, in the warning colour when it leaks or nears a limit;
/// what was done to it, newest first; and the fixes the assistant asks for, each opening Settings ▸ Secrets ▸ Requests,
/// where he approves it as every self-administration request (signed with this device's key). Nothing new without `care`.
struct ModuleCareSections: View {
  let care: ModuleCare
  /// Closes the sheet before Requests opens (a sheet would stand in its way).
  var before: () -> Void = {}
  @State private var allHistory = false

  /// History rows drawn before Show All.
  static let historyFirst = 5
  /// Where a waiting fix is approved: Settings ▸ Secrets ▸ Requests, on the Mac and the iPhone.
  static let requests = URL(string: "suslik://settings/secrets-requests")!

  var body: some View {
    if !care.usage.isEmpty {
      Divider()
      ConnectGroupHeader(title: String(localized: "Resources"))
      ForEach(care.usage) { u in usage(u) }
    }
    if !care.history.isEmpty {
      Divider()
      ConnectGroupHeader(title: String(localized: "History"))
      let shown = allHistory ? care.history : Array(care.history.prefix(Self.historyFirst))
      VStack(alignment: .leading, spacing: 8) {
        ForEach(Array(shown.enumerated()), id: \.offset) { _, e in event(e) }
      }
      if care.history.count > Self.historyFirst {
        Button(allHistory ? String(localized: "Show Fewer") : String(localized: "Show All \(care.history.count)")) { allHistory.toggle() }
          .buttonStyle(.borderless)
      }
    }
    if !care.pending.isEmpty {
      Divider()
      ConnectGroupHeader(title: String(localized: "Waiting for You"))
      ForEach(care.pending) { f in fix(f) }
      Text(SecretsWords.pick(String(localized: "You approve it in Settings ▸ Secrets ▸ Requests, with Touch ID or your password."),
                             String(localized: "You approve it in Settings ▸ Secrets ▸ Requests, with \(SecretsWords.unlock).")))
        .font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true).contrastProbe("care approve hint")
    }
  }

  // MARK: Resources

  @ViewBuilder private func usage(_ u: ModuleCare.Usage) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      // Its part's name only when it has several, and as words ("web", not "cx-example-web-1").
      if care.usage.count > 1 {
        Text(verbatim: Self.part(u.container)).font(.callout).foregroundStyle(SecretsBadge.quietText).contrastProbe("care container")
      }
      Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
        if let p = u.pids {
          row(String(localized: "Processes"), Self.pids(p, u.pidsLimit), start: u.pidsAtStart.map { String(localized: "was \($0) at start") }, high: u.pidsHigh)
        }
        if let m = u.memMb {
          row(String(localized: "Memory"), Self.memory(m, u.memLimitMb),
              start: u.memMbAtStart.map { String(localized: "was \(Self.mb($0)) at start") }, high: u.memHigh)
        }
        if let c = u.cpuPct { row(String(localized: "CPU"), Self.cpu(c), start: nil, high: false) }
      }
    }
  }

  private func row(_ title: String, _ value: String, start: String?, high: Bool) -> some View {
    GridRow {
      Text(title).font(.callout).foregroundStyle(SecretsBadge.quietText).gridColumnAlignment(.leading).contrastProbe("care \(title)")
      VStack(alignment: .leading, spacing: 1) {
        // Near its limit: the shared warning mark and colour (SecretsBadge), as every state is drawn.
        if high {
          SecretsBadge(text: value, tone: .warn, probe: "care \(title) value")
        } else {
          Text(verbatim: value).font(.callout.monospacedDigit()).contrastProbe("care \(title) value")
        }
        if let start {
          Text(start).font(.caption.monospacedDigit()).foregroundStyle(SecretsBadge.quietText).contrastProbe("care \(title) start")
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityHint(high ? String(localized: "Near its limit") : "")
    }
  }

  /// "498 of 512", or "498" without a limit.
  static func pids(_ p: Int, _ limit: Int?) -> String {
    guard let l = limit, l > 0 else { return p.formatted() }
    return String(localized: "\(p.formatted()) of \(l.formatted())")
  }

  /// "900 of 1,024 MB", or "900 MB" without a limit.
  static func memory(_ m: Double, _ limit: Double?) -> String {
    guard let l = limit, l > 0 else { return mb(m) }
    return String(localized: "\(Int(m.rounded()).formatted()) of \(mb(l))")
  }

  static func mb(_ v: Double) -> String { String(localized: "\(Int(v.rounded()).formatted()) MB") }

  /// "3.4%", "12%".
  static func cpu(_ c: Double) -> String { (c / 100).formatted(.percent.precision(.fractionLength(c < 10 ? 0...1 : 0...0))) }

  // MARK: History

  private func event(_ e: ModuleCare.Event) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(verbatim: Self.event(e.event)).font(.callout).fixedSize(horizontal: false, vertical: true).contrastProbe("care event")
        Spacer(minLength: 8)
        if let at = e.at {
          Text(Self.when(at)).font(.caption.monospacedDigit()).foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("care event when")
        }
      }
      let more = Self.detail(e)
      if !more.isEmpty {
        Text(verbatim: more).font(.caption).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled).contrastProbe("care event why")
      }
    }
    .accessibilityElement(children: .combine)
  }

  /// "memory 512 → 1024 MB (owner approved)": why, then who when the server names someone; as the server words it.
  static func detail(_ e: ModuleCare.Event) -> String {
    let why = PlainText.flow(e.why), by = Self.by(e.by)
    return switch (why.isEmpty, by.isEmpty) {
    case (false, false): "\(why) (\(by))"
    case (false, true): why
    case (true, false): by
    case (true, true): ""
    }
  }

  /// The server's short event names in words ("restarted" → "Restarted"); a sentence it wrote is kept as it is.
  static func event(_ e: String) -> String {
    switch e {
    case "restarted": String(localized: "Restarted")
    case "restart failed": String(localized: "Could not restart")
    case "recreated": String(localized: "Rebuilt")
    default: e.prefix(1).uppercased() + e.dropFirst()
    }
  }

  /// Who did it: the automatic check is "automatically", never its program's name.
  static func by(_ b: String) -> String {
    switch b {
    case "liveness", "modcare", "doctor": String(localized: "automatically")
    default: b
    }
  }

  /// A container's name as the part of the module it is: "cx-example-web-1" → "web".
  static func part(_ container: String) -> String {
    var words = container.split(whereSeparator: { "-_".contains($0) }).map(String.init)
    if words.first == "cx" || words.first == "suslik" { words.removeFirst() }
    if words.count > 1, Int(words.last ?? "") != nil { words.removeLast() }
    if words.count > 1 { words.removeFirst() }
    return words.joined(separator: " ")
  }

  static func when(_ at: TimeInterval) -> String {
    When.relative(at)
  }

  // MARK: Waiting for you

  private func fix(_ f: ModuleCare.Fix) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("The assistant asks to \(f.sentence)").fixedSize(horizontal: false, vertical: true).textSelection(.enabled).contrastProbe("care fix")
      HStack(alignment: .center, spacing: 8) {
        SecretsBadge(text: f.high ? String(localized: "HIGH risk: read it twice") : String(localized: "low risk"), tone: f.high ? .bad : .good,
                     probe: "care fix risk")
        if let e = f.expires {
          Text(Self.expiry(e)).font(.caption.monospacedDigit()).foregroundStyle(SecretsBadge.quietText).lineLimit(1).contrastProbe("care fix expiry")
        }
        Spacer(minLength: 8)
        // Not the sheet's default (Done is): it leaves the sheet for Requests.
        Button("Review…") { before(); Platform.open(Self.requests) }
          .help(String(localized: "Opens Settings ▸ Secrets ▸ Requests"))
      }
    }
  }

  /// "Expires in 47 min", "Expires in 2 h", as Requests says it.
  static func expiry(_ e: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> String {
    let min = max(0, Int((e - now) / 60))
    return min >= 60 ? String(localized: "Expires in \(min / 60) h") : String(localized: "Expires in \(min) min")
  }
}
