import SwiftUI
import SuslikKit
import SuslikUI

// feature: graphs
/// What ties two people (or puts someone in a circle), thing by thing: the strong first (a direct chat, a small group,
/// a meeting both attended), then, apart and folded, what only names them together. Each thing says when, and opens
/// where it happened (the chat, the meeting).
struct GraphEvidenceList: View {
  let evidence: [GraphEvidence]
  /// Fold the weak ones under a heading of their own (on: the details of a tie; off: a list that is all weak).
  var foldWeak = true
  @State private var weakOpen = false

  var body: some View {
    let sorted = GraphText.sorted(evidence)
    let strong = sorted.filter(\.strong), weak = sorted.filter { !$0.strong }
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(strong.enumerated()), id: \.offset) { _, ev in GraphEvidenceRow(evidence: ev) }
      if !weak.isEmpty {
        if foldWeak && !strong.isEmpty {
          DisclosureGroup(isExpanded: $weakOpen) {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(Array(weak.enumerated()), id: \.offset) { _, ev in GraphEvidenceRow(evidence: ev) }
            }
            .padding(.top, 4)
          } label: {
            Text("Also named together").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          }
        } else {
          if !strong.isEmpty || foldWeak {
            Text(GraphText.strength(false)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          }
          ForEach(Array(weak.enumerated()), id: \.offset) { _, ev in GraphEvidenceRow(evidence: ev) }
        }
      }
    }
  }
}

/// One thing behind a tie: what it is, when, the instances (meetings, facts) and a way to open it.
struct GraphEvidenceRow: View {
  let evidence: GraphEvidence

  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: GraphEvidenceRow.icon(evidence.kind))
        .foregroundStyle(evidence.strong ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
        .frame(width: 16)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 3) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(GraphText.line(evidence)).font(.callout).foregroundStyle(evidence.strong ? .primary : .secondary)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
          Spacer(minLength: 4)
          if let l = evidence.link {
            Button(GraphEvidenceRow.openTitle(evidence)) { Sections.follow(l) }.controlSize(.small).help(l)
          }
        }
        if let w = GraphText.when(evidence) { Text(w).font(.caption).foregroundStyle(.secondary) }
        ForEach(evidence.items.prefix(5)) { item in
          GraphEvidenceItem(item: item)
        }
        if evidence.items.count > 5 {
          Text("and \(evidence.items.count - 5) more").font(.caption).foregroundStyle(.secondary)
        }
      }
    }
  }

  static func icon(_ kind: String) -> String {
    switch kind {
    case "dm": "bubble.left.and.bubble.right"
    case "email": "envelope"
    case "group": "person.3"
    case "attended": "person.2.wave.2"
    case "org": "building.2"
    case "meeting": "waveform"
    case "fact": "text.quote"
    case "mention": "quote.bubble"
    default: "circle.dashed"
    }
  }

  static func openTitle(_ ev: GraphEvidence) -> String {
    switch ev.kind {
    case "dm", "group", "mention": String(localized: "Open Chat")
    case "attended", "meeting": String(localized: "Open Meeting")
    default: String(localized: "Open")
    }
  }
}

/// A meeting, a fact, a day: its date and title; a click opens it.
struct GraphEvidenceItem: View {
  let item: GraphEvidence.Item

  var body: some View {
    let row = HStack(alignment: .firstTextBaseline, spacing: 6) {
      if let d = item.date { Text(GraphText.day(d)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize() }
      Text(item.title).font(.caption).lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    if let l = item.link {
      Button { Sections.follow(l) } label: { row.contentShape(Rectangle()) }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .help(l)
    } else {
      row
    }
  }
}
