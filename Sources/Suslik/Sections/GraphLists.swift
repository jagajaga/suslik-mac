import SwiftUI
import SuslikKit
import SuslikUI

// feature: graphs
/// Who is new in his life, who he drifted from, who he talks to now: three lists side by side (one at a time with a
/// switch where they do not fit), each person with a year of active days as bars.
struct PulsePage: View {
  @Bindable var sections: Sections
  @State private var width: CGFloat = 900
  @State private var only = "rising"

  private var model: GraphsModel { sections.graphs }
  private static let lists = ["rising", "fading", "lately"]

  var body: some View {
    Group {
      if let p = model.pulse.value {
        DetailScroll {
          VStack(alignment: .leading, spacing: 16) {
            ForEach(p.lagging(), id: \.source) { lag in
              GraphCard(padding: 12) {
                Label {
                  Text("\(GraphText.source(lag.source)) data ends \(GraphText.day(lag.asOf)), so people you talk to there look quieter than they are.")
                    .fixedSize(horizontal: false, vertical: true)
                } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
              }
            }
            if width >= 820 {
              HStack(alignment: .top, spacing: 14) {
                ForEach(Self.lists, id: \.self) { list(p, $0) }
              }
            } else {
              Picker("", selection: $only) { ForEach(Self.lists, id: \.self) { Text(title($0)).tag($0) } }
                .pickerStyle(.segmented).labelsHidden().fixedSize().frame(maxWidth: .infinity)
              list(p, only)
            }
            footer(p)
          }
          .padding(20)
          .frame(maxWidth: 1180)
          .frame(maxWidth: .infinity)
        }
      } else if let problem = model.pulse.problem {
        GraphProblemView(problem: problem, tab: .pulse, model: model)
      } else {
        ProgressView()
      }
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .navigationTitle("Pulse")
    .navigationSubtitle(model.pulse.value.map { p in
      [String(localized: "\(p.rising.count) new"), String(localized: "\(p.fading.count) fading"), String(localized: "\(p.counts["lately"] ?? p.lately.count) lately")]
        .joined(separator: " · ")
    } ?? "")
    .task { await model.load(.pulse) }
  }

  private func title(_ list: String) -> String {
    switch list {
    case "rising": String(localized: "New in Your Life")
    case "fading": String(localized: "Drifting Away")
    default: String(localized: "Lately")
    }
  }

  private func icon(_ list: String) -> String {
    switch list {
    case "rising": "arrow.up.right"
    case "fading": "arrow.down.right"
    default: "clock"
    }
  }

  private func items(_ p: PulseAnswer, _ list: String) -> [PulseAnswer.Item] {
    switch list {
    case "rising": p.rising
    case "fading": p.fading
    default: p.lately
    }
  }

  private func list(_ p: PulseAnswer, _ list: String) -> some View {
    let rows = items(p, list)
    return GraphCard(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 6) {
          Image(systemName: icon(list)).foregroundStyle(list == "fading" ? Color.orange : list == "rising" ? Color.green : Color.secondary)
          Text(title(list)).font(.headline)
          Spacer()
          Text("\(rows.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
        if rows.isEmpty {
          Text("Nobody here now.").foregroundStyle(.secondary).padding(.horizontal, 14).padding(.bottom, 14)
        }
        ForEach(rows) { item in
          Divider().padding(.leading, 14)
          PulseRow(item: item, list: list, months: p.months, model: model)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .top)
  }

  private func footer(_ p: PulseAnswer) -> some View {
    let parts = p.asOf.sorted { $0.key < $1.key }.map { "\(GraphText.source($0.key)) \(GraphText.day($0.value))" }
    return Text("Data up to: \(parts.joined(separator: " · ")). An active day is a day with a message, an email or a meeting with them.")
      .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
  }
}

struct PulseRow: View {
  let item: PulseAnswer.Item
  let list: String
  let months: [String]
  let model: GraphsModel
  @State private var hover = false

  var body: some View {
    Button { model.showPerson(item.id, name: item.name) } label: {
      HStack(alignment: .center, spacing: 10) {
        Badge(text: PeopleBook.initials(item.name), color: Badge.color(item.id), size: 28)
        VStack(alignment: .leading, spacing: 2) {
          Text(item.name).lineLimit(1)
          Text(GraphText.why(item, list: list)).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        VStack(alignment: .trailing, spacing: 3) {
          Sparkline(values: item.months, accent: list == "fading" ? .orange : list == "rising" ? .green : .accentColor)
            .frame(width: 72, height: 18)
            .help(sparkHelp)
          if let last = item.last { Text(GraphText.day(last)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
      }
      .padding(.horizontal, 14).padding(.vertical, 8)
      .background(hover ? Color.primary.opacity(0.05) : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .contextMenu {
      Button("Show Their Network") { model.showPerson(item.id, name: item.name) }
      Button("How You Know Them") { model.showIntro(to: item.id, name: item.name) }
      if let l = item.link { Button("Open in People") { Sections.follow(l) } }
    }
  }

  /// "Dec: 11 · Jan: 9 · …" (active days a month), for the bars.
  private var sparkHelp: String {
    zip(months, item.months).map { m, v in "\(monthName(m)): \(v)" }.joined(separator: " · ")
  }

  private func monthName(_ ym: String) -> String {
    let p = ym.split(separator: "-").compactMap { Int($0) }
    guard p.count == 2, let d = Calendar.current.date(from: DateComponents(year: p[0], month: p[1], day: 15)) else { return ym }
    return d.formatted(.dateTime.month(.abbreviated))
  }
}

/// A year of active days, a bar a month (the newest on the right), flat colours: nothing to band.
struct Sparkline: View {
  let values: [Int]
  var accent: Color = .accentColor

  var body: some View {
    Canvas { ctx, size in
      guard !values.isEmpty else { return }
      let top = Double(max(values.max() ?? 1, 4))
      let gap: CGFloat = 1.5
      let w = (size.width - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
      for (i, v) in values.enumerated() {
        let h = max(1.5, size.height * CGFloat(Double(v) / top))
        let r = CGRect(x: CGFloat(i) * (w + gap), y: size.height - h, width: w, height: h)
        let recent = i >= values.count - 2
        ctx.fill(Path(roundedRect: r, cornerRadius: min(1.5, w / 2)),
                 with: .color(v == 0 ? Color.primary.opacity(0.12) : recent ? accent : accent.opacity(0.45)))
      }
    }
    .accessibilityLabel(Text(values.map(String.init).joined(separator: ", ")))
  }
}
