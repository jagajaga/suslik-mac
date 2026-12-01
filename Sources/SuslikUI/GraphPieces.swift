import SwiftUI
import SuslikKit

// feature: graphs
/// The colour of a group slot (0...7, -1 grey): the system's own categorical colours, so they follow light and dark
/// and sit with the rest of the platform. The same slot is the same circle within one answer only.
public enum GraphColors {
  static let colors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .brown]
  public static func color(_ slot: Int) -> Color { colors.indices.contains(slot) ? colors[slot] : .gray }
}

/// A dot as the canvas draws it, for the legend, the details and the iPhone's lists of circles.
public struct GraphDot: View {
  public let slot: Int
  public var kind: GraphNode.Kind = .person
  public var size: CGFloat = 10
  public var body: some View {
    let c = GraphColors.color(slot)
    switch kind {
    case .place, .meeting: RoundedRectangle(cornerRadius: size * 0.3, style: .continuous).fill(c).frame(width: size, height: size)
    case .topic: Circle().fill(c.opacity(0.28)).overlay(Circle().strokeBorder(c, lineWidth: 2)).frame(width: size, height: size)
    default: Circle().fill(c).frame(width: size, height: size)
    }
  }

  public init(slot: Int, kind: GraphNode.Kind = .person, size: CGFloat = 10) {
    self.slot = slot
    self.kind = kind
    self.size = size
  }
}

/// Pulse's three lists: who is new in his life, who he drifted from, who he talks to now.
public enum PulseList: String, CaseIterable, Identifiable, Sendable {
  case rising, fading, lately
  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .rising: String(localized: "New in Your Life")
    case .fading: String(localized: "Drifting Away")
    case .lately: String(localized: "Lately")
    }
  }

  public var icon: String {
    switch self {
    case .rising: "arrow.up.right"
    case .fading: "arrow.down.right"
    case .lately: "clock"
    }
  }

  /// Its arrow's colour and its bars'.
  public var tint: Color {
    switch self {
    case .rising: .green
    case .fading: .orange
    case .lately: .accentColor
    }
  }

  public func items(_ p: PulseAnswer) -> [PulseAnswer.Item] {
    switch self {
    case .rising: p.rising
    case .fading: p.fading
    case .lately: p.lately
    }
  }
}

/// A person in a Pulse list: their picture, why they are in it, a year of active days as bars and the last day.
public struct PulseRowContent: View {
  public let item: PulseAnswer.Item
  public let list: PulseList
  public var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Badge(text: PeopleBook.initials(item.name), color: Badge.color(item.id), size: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.name).lineLimit(1)
        Text(GraphText.why(item, list: list.rawValue)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
          .fixedSize(horizontal: false, vertical: true)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      VStack(alignment: .trailing, spacing: 3) {
        Sparkline(values: item.months, accent: list.tint)
          .frame(width: 72, height: 18)
        if let last = item.last { Text(GraphText.day(last)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
      }
    }
  }

  public init(item: PulseAnswer.Item, list: PulseList) {
    self.item = item
    self.list = list
  }
}

/// A year of active days, a bar a month (the newest on the right), flat colours: nothing to band.
public struct Sparkline: View {
  public let values: [Int]
  public var accent: Color = .accentColor

  public var body: some View {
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

  public init(values: [Int], accent: Color = .accentColor) {
    self.values = values
    self.accent = accent
  }
}
