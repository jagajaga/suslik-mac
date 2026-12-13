import SwiftUI
import SuslikKit

// feature: graphs, graphs.circles.names, graphs.circles.lines
// The Graphs pieces both apps show over their canvas: what ties two people (a line's evidence), a circle's rename and
// what it is made of. Moved from the Mac app when the iPhone got the canvas.

/// Where a graph's link goes: the app's own (a chat, a meeting, a person) in the app, anything else to the system.
/// The Mac sets its section router at launch (Sections.follow).
@MainActor public enum GraphLinks {
  public static var follow: (String) -> Void = { s in if let u = URL(string: s) { Platform.open(u) } }
}

/// What renames a circle: the Mac's Graphs model, the iPhone's circles screen.
@MainActor public protocol CircleRenaming: AnyObject {
  /// The circle being renamed now (its key).
  var renaming: String? { get }
  var renameError: String? { get set }
  /// His own name for the circle (nil: the generated one again); whether it worked.
  func renameCircle(key: String, name: String?) async -> Bool
}

/// A titled part of a graph sheet.
struct GraphSheetSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      content
    }
  }
}

// feature: graphs
/// What ties two people (or puts someone in a circle), thing by thing: the strong first (a direct chat, a small group,
/// a meeting both attended), then, apart and folded, what only names them together. Each thing says when, and opens
/// where it happened (the chat, the meeting).
public struct GraphEvidenceList: View {
  let evidence: [GraphEvidence]
  /// Fold the weak ones under a heading of their own (on: the details of a tie; off: a list that is all weak).
  var foldWeak = true

  public init(evidence: [GraphEvidence], foldWeak: Bool = true) { self.evidence = evidence; self.foldWeak = foldWeak }
  @State private var weakOpen = false

  public var body: some View {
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
public struct GraphEvidenceRow: View {
  let evidence: GraphEvidence
  public init(evidence: GraphEvidence) { self.evidence = evidence }

  public var body: some View {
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
            Button(GraphEvidenceRow.openTitle(evidence)) { GraphLinks.follow(l) }.controlSize(.small).help(l)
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

  public static func icon(_ kind: String) -> String {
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

  public static func openTitle(_ ev: GraphEvidence) -> String {
    switch ev.kind {
    case "dm", "group", "mention": String(localized: "Open Chat")
    case "attended", "meeting": String(localized: "Open Meeting")
    default: String(localized: "Open")
    }
  }
}

/// A meeting, a fact, a day: its date and title; a click opens it.
public struct GraphEvidenceItem: View {
  let item: GraphEvidence.Item
  public init(item: GraphEvidence.Item) { self.item = item }

  public var body: some View {
    let row = HStack(alignment: .firstTextBaseline, spacing: 6) {
      if let d = item.date { Text(GraphText.day(d)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize() }
      Text(item.title).font(.caption).lineLimit(3).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    if let l = item.link {
      Button { GraphLinks.follow(l) } label: { row.contentShape(Rectangle()) }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .help(l)
    } else {
      row
    }
  }
}

/// His own name for a circle (feature: graphs.circles.names): the gateway keeps it across changes of its people; an
/// empty name, or Use Suggested Name, gives it back the generated one.
public struct CircleRenameSheet: View {
  let group: GraphGroup
  let model: any CircleRenaming
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @FocusState private var focused: Bool

  private var clean: String? { GraphCircleName.clean(name) }
  private var tooLong: Bool { (clean?.count ?? 0) > GraphCircleName.maxLength }
  private var busy: Bool { model.renaming == group.key }

  public init(group: GraphGroup, model: any CircleRenaming) { self.group = group; self.model = model }

  public var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Rename Circle").font(.headline)
      VStack(alignment: .leading, spacing: 6) {
        TextField("Name", text: $name, prompt: Text(group.generatedName ?? group.label))
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .onSubmit { save(clean) }
        Text(tooLong ? String(localized: "At most \(GraphCircleName.maxLength) characters.") : hint)
          .font(.caption).foregroundStyle(tooLong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).fixedSize(horizontal: false, vertical: true)
        if let e = model.renameError { Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
      }
      HStack {
        if group.nameSource == "owner", group.generatedName != nil {
          Button("Use Suggested Name") { save(nil) }.disabled(busy)
        }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") { save(clean) }.keyboardShortcut(.defaultAction).disabled(busy || tooLong || clean == (group.nameSource == "owner" ? group.label : nil))
      }
    }
    .padding(20)
    #if os(macOS)
    .frame(width: 380)
    #endif
    .onAppear { name = group.nameSource == "owner" ? group.label : ""; model.renameError = nil; focused = true }
  }

  private var hint: String {
    if let g = group.generatedName { return String(localized: "Leave it empty for the suggested name, «\(g)».") }
    return String(localized: "Leave it empty for its chat's name.")
  }

  private func save(_ n: String?) {
    guard let key = group.key else { return }
    Task { if await model.renameCircle(key: key, name: n) { dismiss() } }
  }
}

/// What a circle is made of (feature: graphs.circles.names): its name and where the name comes from, the chat or
/// workplace it grew from, the chats folded into it and why, its people's newest meetings, and the chats that are no
/// circle at all, with why.
public struct CircleMadeOfSheet: View {
  let answer: GraphAnswer
  let group: GraphGroup

  public init(answer: GraphAnswer, group: GraphGroup) { self.answer = answer; self.group = group }
  @Environment(\.dismiss) private var dismiss
  @State private var droppedOpen = false

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 8) {
          GraphDot(slot: group.color, size: 12)
          Text(group.label).font(.title3.weight(.semibold)).lineLimit(2)
        }
        if let s = GraphText.nameSource(group) { Text(s).font(.callout).foregroundStyle(.secondary) }
      }
      .padding(20)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          GraphSheetSection(String(localized: "Grew from")) {
            GraphCard(padding: 10) {
              VStack(alignment: .leading, spacing: 2) {
                Text(group.title.map { "«\($0)»" } ?? group.placeLabel ?? group.label).lineLimit(2).textSelection(.enabled)
                Text(GraphText.circleAbout(group)).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
          if !group.merged.isEmpty {
            GraphSheetSection(String(localized: "Also made of")) {
              GraphCard(padding: 10) {
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(Array(group.merged.enumerated()), id: \.offset) { _, m in
                    VStack(alignment: .leading, spacing: 1) {
                      Text("«\(m.title)»").lineLimit(2).textSelection(.enabled)
                      Text([GraphText.mergedReason(m.reason), m.members.map(GraphText.people)].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    }
                  }
                }
              }
            }
          }
          if !group.meetings.isEmpty {
            GraphSheetSection(String(localized: "Its people's meetings")) {
              GraphCard(padding: 10) {
                VStack(alignment: .leading, spacing: 7) {
                  ForEach(group.meetings) { m in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                      VStack(alignment: .leading, spacing: 1) {
                        Text(m.title).lineLimit(2)
                        if !m.date.isEmpty { Text(GraphText.day(m.date)).font(.caption).foregroundStyle(.secondary) }
                      }
                      Spacer(minLength: 6)
                      if let l = m.link { Button("Open") { GraphLinks.follow(l) }.controlSize(.small) }
                    }
                  }
                }
              }
            }
          }
          if !answer.dropped.isEmpty {
            GraphSheetSection(String(localized: "Not circles")) {
              DisclosureGroup(isExpanded: $droppedOpen) {
                GraphCard(padding: 10) {
                  VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(answer.dropped.enumerated()), id: \.offset) { _, d in
                      VStack(alignment: .leading, spacing: 1) {
                        Text("«\(d.title)»").lineLimit(2).textSelection(.enabled)
                        Text([GraphText.droppedReason(d.reason), d.members.map(GraphText.people)].compactMap { $0 }.joined(separator: " · "))
                          .font(.caption).foregroundStyle(.secondary)
                      }
                    }
                  }
                }
                .padding(.top, 6)
              } label: {
                Text(String(localized: "\(answer.dropped.count) chats left out, and why")).font(.callout).foregroundStyle(.secondary)
              }
            }
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      Divider()
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(14)
    }
    #if os(macOS)
    .frame(width: 440, height: 520)
    #endif
  }
}

