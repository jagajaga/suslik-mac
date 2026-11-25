import SwiftUI
import SuslikKit

/// One more thing a reply's ⋯ menu can do, from another part of the app (Delete comes from the chat actions).
struct MessageAction: Identifiable {
  var id: String { title }
  let title: String
  let systemImage: String
  var destructive = false
  let run: (Message) -> Void
}

private struct MessageActionsKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: [MessageAction] = [] }
extension EnvironmentValues {
  /// Extra items of the answer row's ⋯ menu (and the message's context menu), after Favourite and Forward.
  var messageActions: [MessageAction] {
    get { self[MessageActionsKey.self] }
    set { self[MessageActionsKey.self] = newValue }
  }
}

// feature: chat.answer_row
/// The row under a finished bot reply (Android SusAnswerRow, ChatGPT's and Mail's hover actions): Copy, Reply, Read
/// Aloud, Share, ⋯, the sources it read, and the time on the right. Shown while the pointer is over the reply, and
/// always under the newest one.
struct AnswerRow: View {
  let message: Message
  let store: Store
  let sources: [SourceLink]
  let visible: Bool
  let onReply: () -> Void
  /// Select Messages and Delete… from the chat (nil where they do not apply).
  var onSelect: (() -> Void)?
  var onDelete: (() -> Void)?
  @Environment(\.messageActions) private var extra
  @State private var copied = false
  @State private var showSources = false

  var body: some View {
    let reading = ReadAloud.shared.phase(of: message) != .idle
    HStack(spacing: 14) {
      Button {
        Pasteboard.copy(message.text)
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
      } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
        .help("Copy")
      Button(action: onReply) { Image(systemName: "arrowshape.turn.up.left") }
        .help("Reply")
      ReadAloudButton(message: message, backend: store.backend)
      ShareLink(item: message.text) { Image(systemName: "square.and.arrow.up") }
        .help("Share")
      Menu {
        Button(message.favourite ? "Remove from Favourites" : "Add to Favourites",
               systemImage: message.favourite ? "star.slash" : "star") {
          Task { await store.setFavourite(message, !message.favourite) }
        }
        Button("Forward…", systemImage: "arrowshape.turn.up.right") {
          NotificationCenter.default.post(name: .suslikForward, object: message)
        }
        if let run = store.finishedRun(chatId: message.chatId, messageId: message.id) {
          Divider()
          Button("Show Steps (\(run.stepsCount))", systemImage: "list.bullet") {
            NotificationCenter.default.post(name: .suslikShowSteps, object: message.id)
          }
        }
        if onSelect != nil || onDelete != nil { Divider() }
        if let onSelect { Button("Select Messages", systemImage: "checkmark.circle", action: onSelect) }
        if let onDelete { Button("Delete…", systemImage: "trash", role: .destructive, action: onDelete) }
        if !extra.isEmpty {
          Divider()
          ForEach(extra) { a in
            Button(a.title, systemImage: a.systemImage, role: a.destructive ? .destructive : nil) { a.run(message) }
          }
        }
      } label: { Image(systemName: "ellipsis") }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
      if !sources.isEmpty {
        Button { showSources.toggle() } label: {
          // The discs alone where the words do not fit beside the time (a narrow column, an open inspector): never
          // cut off ("3 sourc…", Looks run 43949826956, 14-answers).
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
              SourceDiscs(sources: sources)
              Text(sources.count == 1 ? "1 source" : "\(sources.count) sources").lineLimit(1)
            }
            .fixedSize()
            SourceDiscs(sources: sources)
          }
        }
        .help("What the answer is based on")
        .popover(isPresented: $showSources, arrowEdge: .bottom) { SourcesList(sources: sources) }
      }
      Spacer(minLength: 8)
      Text(Date(timeIntervalSince1970: message.date).formatted(date: .omitted, time: .shortened))
        .monospacedDigit()
      if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).help("In Favourites") }
    }
    .buttonStyle(.borderless)
    .font(.callout)
    .foregroundStyle(.secondary)
    .frame(height: 22)
    // Kept while it reads aloud (the progress ring is there) and while a popover is open.
    .opacity(visible || reading || showSources ? 1 : 0)
    .animation(.easeOut(duration: 0.15), value: visible)
  }
}

private extension SourceLink.Kind {
  var symbol: String {
    switch self {
    case .meeting: "calendar"
    case .inbox: "envelope.fill"
    case .note: "doc.text.fill"
    case .person: "person.fill"
    case .workspace: "doc.richtext.fill"
    }
  }

  /// The Android app's colours for each kind.
  var color: Color {
    switch self {
    case .meeting: Color(red: 0.49, green: 0.42, blue: 0.88)
    case .inbox: Color(red: 0.88, green: 0.33, blue: 0.50)
    case .note: Color(red: 0.88, green: 0.54, blue: 0.17)
    case .person: Color(red: 0.16, green: 0.62, blue: 0.69)
    case .workspace: Color(red: 0.36, green: 0.55, blue: 0.40)
    }
  }

  var name: String {
    switch self {
    case .meeting: String(localized: "Meeting")
    case .inbox: String(localized: "Email")
    case .note: String(localized: "Note")
    case .person: String(localized: "Person")
    case .workspace: String(localized: "Assistant workspace")
    }
  }
}

/// Up to three overlapping coloured discs, one per kind of source.
struct SourceDiscs: View {
  let sources: [SourceLink]
  var body: some View {
    HStack(spacing: -5) {
      ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { _, s in
        SourceDisc(kind: s.kind)
          .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
      }
    }
  }
}

struct SourceDisc: View {
  let kind: SourceLink.Kind
  var size: CGFloat = 16
  var body: some View {
    Circle().fill(kind.color).frame(width: size, height: size)
      .overlay(Image(systemName: kind.symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
  }
}

/// The sources as chips under the reply: click one to open it (meetings and people on the right, notes and mail in
/// their places).
struct SourceChips: View {
  let sources: [SourceLink]
  @Environment(\.openURL) private var openURL

  var body: some View {
    FlowLayout(spacing: 6) {
      ForEach(sources) { s in
        Button { openURL(s.url) } label: {
          HStack(spacing: 6) {
            SourceDisc(kind: s.kind, size: 16)
            Text(s.title).lineLimit(1).truncationMode(.middle)
          }
          .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 3)
          .frame(maxWidth: 260)
          .background(Capsule().fill(Color.primary.opacity(0.06)))
          .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
          .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .font(.callout)
        .help("\(s.kind.name): \(s.title)")
      }
    }
  }
}

// feature: chat.sources
/// The sources popover of the answer row.
struct SourcesList: View {
  let sources: [SourceLink]
  @Environment(\.openURL) private var openURL
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("Based on").font(.headline).padding(.horizontal, 8).padding(.bottom, 4)
      ForEach(sources) { s in
        Button { dismiss(); openURL(s.url) } label: {
          HStack(spacing: 8) {
            SourceDisc(kind: s.kind, size: 20)
            VStack(alignment: .leading, spacing: 0) {
              Text(s.title).lineLimit(1)
              Text(s.kind.name).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 8).padding(.vertical, 4)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(10)
    .frame(width: 280)
  }
}

/// "Thought for 14 s ›" above a reply whose steps this Mac saw: click for the steps.
struct ThoughtLine: View {
  let run: FinishedRun
  @Binding var open: Bool

  var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 4) {
        Text(run.thoughtFor)
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Show the steps")
    .popover(isPresented: $open, arrowEdge: .bottom) { StepsList(run: run) }
  }
}

/// A finished turn's steps: what the bot did, in order (Android SusThinkingSheet). A finished background task's too,
/// with what it reported ([note]).
struct StepsList: View {
  let title: String
  let subtitle: String
  var note: String? = nil
  let steps: [ActivityStep]

  init(run: FinishedRun) {
    title = run.thoughtFor
    subtitle = [run.stepsCount, run.startedAt > 0 ? Date(timeIntervalSince1970: run.startedAt / 1000).formatted(date: .omitted, time: .shortened) : nil]
      .compactMap { $0 }.joined(separator: " · ")
    steps = run.steps
  }

  init(title: String, subtitle: String, note: String?, steps: [ActivityStep]) {
    self.title = title; self.subtitle = subtitle; self.note = note; self.steps = steps
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(subtitle).font(.caption).foregroundStyle(.secondary)
      }
      if let note, !note.isEmpty { Text(note).font(.callout).fixedSize(horizontal: false, vertical: true) }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(steps) { s in StepRow(step: s) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 360)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(width: 340)
  }
}

struct StepRow: View {
  let step: ActivityStep

  static func symbol(_ kind: String) -> String {
    switch kind {
    case "thinking": "brain"
    case "memory": "clock.arrow.circlepath"
    case "note": "doc.text"
    case "command": "terminal"
    case "browse": "globe"
    case "agent": "person.2"
    case "wait": "hourglass"
    default: "wrench.and.screwdriver"
    }
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: step.status == "failed" ? "xmark.circle" : StepRow.symbol(step.kind))
        .foregroundStyle(step.status == "failed" ? Color.red : Color.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        // A thinking step says what it thought about, when the model gave a summary.
        Text(step.kind == "thinking" && !(step.summary ?? "").isEmpty ? step.summary! : (step.label.isEmpty ? "Step" : step.label))
          .fixedSize(horizontal: false, vertical: true)
        if step.status == "failed" { Text("Didn't work").font(.caption).foregroundStyle(.red) }
        else if step.kind != "thinking", let s = step.summary, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .font(.callout)
  }
}

/// Views in rows, wrapping to the next row when one is full (the chips).
struct FlowLayout: Layout {
  var spacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let w = rows.map { $0.width }.max() ?? 0
    let h = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: proposal.width.map { min($0, w) } ?? w, height: h)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var y = bounds.minY
    for row in arrange(width: bounds.width, subviews: subviews) {
      var x = bounds.minX
      for i in row.items {
        let s = subviews[i].sizeThatFits(.unspecified)
        subviews[i].place(at: CGPoint(x: x, y: y + (row.height - s.height) / 2), proposal: ProposedViewSize(s))
        x += s.width + spacing
      }
      y += row.height + spacing
    }
  }

  private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

  private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
    var rows: [Row] = [Row()]
    for (i, v) in subviews.enumerated() {
      let s = v.sizeThatFits(.unspecified)
      let w = min(s.width, width)
      if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + w > width { rows.append(Row()) }
      var r = rows[rows.count - 1]
      r.width += (r.items.isEmpty ? 0 : spacing) + w
      r.height = max(r.height, s.height)
      r.items.append(i)
      rows[rows.count - 1] = r
    }
    return rows.filter { !$0.items.isEmpty }
  }
}

extension Notification.Name {
  /// Open the steps of a reply (object: its message id).
  static let suslikShowSteps = Notification.Name("suslik.showSteps")
}
