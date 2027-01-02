import SwiftUI
import SuslikKit

/// One more thing a reply's ⋯ menu can do, from another part of the app (Delete comes from the chat actions).
public struct MessageAction: Identifiable {
  public var id: String { title }
  public let title: String
  public let systemImage: String
  public var destructive = false
  public let run: (Message) -> Void

  public init(title: String, systemImage: String, destructive: Bool = false, run: @escaping (Message) -> Void) {
    self.title = title; self.systemImage = systemImage; self.destructive = destructive; self.run = run
  }
}

private struct MessageActionsKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: [MessageAction] = [] }
public extension EnvironmentValues {
  /// Extra items of the answer row's ⋯ menu (and the message's context menu), after Favourite and Forward.
  var messageActions: [MessageAction] {
    get { self[MessageActionsKey.self] }
    set { self[MessageActionsKey.self] = newValue }
  }
}

// feature: chat.answer_row
/// The row under a finished bot reply (Android SusAnswerRow, ChatGPT's and Mail's hover actions): Copy, Reply, Read
/// Aloud, Share, ⋯, the sources it read, and the time on the right. The Mac shows it while the pointer is over the
/// reply, and always under the newest one; the iPhone, with no pointer, under every reply (as Android does).
public struct AnswerRow: View {
  let message: Message
  let store: Store
  let sources: [SourceLink]
  let visible: Bool
  let onReply: () -> Void
  /// Forward… in the ⋯ menu.
  let onForward: () -> Void
  /// Show Steps in the ⋯ menu, when this iPhone or Mac saw the turn's steps.
  var onShowSteps: (() -> Void)?
  /// Select Messages and Delete… from the chat (nil where they do not apply).
  var onSelect: (() -> Void)?
  var onDelete: (() -> Void)?
  @Environment(\.messageActions) private var extra
  @State private var copied = false
  @State private var showSources = false

  public init(message: Message, store: Store, sources: [SourceLink], visible: Bool, onReply: @escaping () -> Void,
              onForward: @escaping () -> Void, onShowSteps: (() -> Void)? = nil, onSelect: (() -> Void)? = nil,
              onDelete: (() -> Void)? = nil) {
    self.message = message; self.store = store; self.sources = sources; self.visible = visible; self.onReply = onReply
    self.onForward = onForward; self.onShowSteps = onShowSteps; self.onSelect = onSelect; self.onDelete = onDelete
  }

  public var body: some View {
    let reading = ReadAloud.shared.phase(of: message) != .idle
    HStack(spacing: Self.spacing) {
      Button {
        Platform.copy(Markdown.words(message.text))
        copied = true
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
      } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc").answerTarget() }
        .help("Copy")
        .accessibilityLabel("Copy")
      Button(action: onReply) { Image(systemName: "arrowshape.turn.up.left").answerTarget() }
        .help("Reply")
        .accessibilityLabel("Reply")
      ReadAloudButton(message: message, backend: store.backend).answerTarget()
      ShareLink(item: Markdown.words(message.text)) { Image(systemName: "square.and.arrow.up").answerTarget() }
        .help("Share")
        .accessibilityLabel("Share")
      Menu {
        Button(message.favourite ? "Remove from Favourites" : "Add to Favourites",
               systemImage: message.favourite ? "star.slash" : "star") {
          let m = message, store = store
          Task { await store.setFavourite(m, !m.favourite) }
        }
        Button("Forward…", systemImage: "arrowshape.turn.up.right", action: onForward)
        if let onShowSteps, let run = store.finishedRun(chatId: message.chatId, messageId: message.id) {
          Divider()
          Button("Show Steps (\(run.stepsCount))", systemImage: "list.bullet", action: onShowSteps)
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
      } label: { Image(systemName: "ellipsis").answerTarget() }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden)
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
      if !sources.isEmpty {
        // feature: chat.sources
        Button { showSources.toggle() } label: {
          // The discs alone where the words do not fit beside the time (a narrow column, an open inspector, a small
          // iPhone): never cut off ("3 sourc…", Looks run 43949826956, 14-answers).
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) {
              SourceDiscs(sources: sources)
              Text(sources.count == 1 ? "1 source" : "\(sources.count) sources").lineLimit(1)
            }
            .fixedSize()
            SourceDiscs(sources: sources)
          }
          .answerTarget(square: false)
        }
        .help("What the answer is based on")
        .popover(isPresented: $showSources, arrowEdge: .bottom) {
          SourcesList(sources: sources).presentationCompactAdaptation(.popover)
        }
      }
      Spacer(minLength: 8)
      Text(When.time(Date(timeIntervalSince1970: message.date)))
        .monospacedDigit()
      if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).help("In Favourites").accessibilityLabel("In Favourites") }
    }
    .buttonStyle(.borderless)
    .font(Self.font)
    .foregroundStyle(.secondary)
    .frame(height: Self.height)
    // Kept while it reads aloud (the progress ring is there) and while a popover is open.
    .opacity(visible || reading || showSources ? 1 : 0)
    .animation(.easeOut(duration: 0.15), value: visible)
  }

  #if os(macOS)
  static var spacing: CGFloat { 14 }
  static var height: CGFloat { 22 }
  static var font: Font { .callout }
  #else
  // Each button a finger's square (answerTarget), closer together for it: the same gaps the eye sees as on the Mac.
  static var spacing: CGFloat { 6 }
  static var height: CGFloat { 32 }
  static var font: Font { .subheadline }
  #endif
}

private extension View {
  /// The iPhone's tap target around an answer row button (32 points square, or as tall for the sources); the Mac's
  /// buttons are their symbols.
  @ViewBuilder func answerTarget(square: Bool = true) -> some View {
    #if os(macOS)
    self
    #else
    if square {
      frame(width: 32, height: 32).contentShape(Rectangle())
    } else {
      frame(minHeight: 32).contentShape(Rectangle())
    }
    #endif
  }
}

public extension SourceLink.Kind {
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
public struct SourceDiscs: View {
  let sources: [SourceLink]
  public init(sources: [SourceLink]) { self.sources = sources }
  public var body: some View {
    HStack(spacing: -5) {
      ForEach(Array(sources.prefix(3).enumerated()), id: \.offset) { _, s in
        SourceDisc(kind: s.kind)
          .overlay(Circle().stroke(Self.ring, lineWidth: 1.5))
      }
    }
  }

  /// The page behind the discs, as the ring between them.
  private static var ring: Color {
    #if os(macOS)
    Color(nsColor: .windowBackgroundColor)
    #else
    Color(uiColor: .systemBackground)
    #endif
  }
}

public struct SourceDisc: View {
  let kind: SourceLink.Kind
  var size: CGFloat = 16
  public init(kind: SourceLink.Kind, size: CGFloat = 16) { self.kind = kind; self.size = size }
  public var body: some View {
    Circle().fill(kind.color).frame(width: size, height: size)
      .overlay(Image(systemName: kind.symbol).font(.system(size: size * 0.5, weight: .semibold)).foregroundStyle(.white))
  }
}

// feature: chat.sources
/// The sources as chips under the reply: click or tap one to open it (on the Mac meetings and people on the right,
/// notes and mail in their places; on the iPhone each where it lives in the app).
public struct SourceChips: View {
  let sources: [SourceLink]
  @Environment(\.openURL) private var openURL
  public init(sources: [SourceLink]) { self.sources = sources }

  public var body: some View {
    FlowLayout(spacing: 6) {
      ForEach(sources) { s in
        Button { openURL(s.url) } label: {
          HStack(spacing: 6) {
            SourceDisc(kind: s.kind, size: 16)
            Text(s.title).lineLimit(1).truncationMode(.middle)
          }
          .padding(.leading, 4).padding(.trailing, 10).padding(.vertical, 3)
          .frame(maxWidth: 260)
          .background(Capsule().fill(Color.primary.opacity(SourceChipLook.fill)))
          .overlay(Capsule().strokeBorder(Color.primary.opacity(SourceChipLook.edge)))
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
public struct SourcesList: View {
  let sources: [SourceLink]
  @Environment(\.openURL) private var openURL
  @Environment(\.dismiss) private var dismiss
  public init(sources: [SourceLink]) { self.sources = sources }

  public var body: some View {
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

/// Views in rows, wrapping to the next row when one is full (the chips).
public struct FlowLayout: Layout {
  var spacing: CGFloat = 6
  public init(spacing: CGFloat = 6) { self.spacing = spacing }

  public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
    let w = rows.map { $0.width }.max() ?? 0
    let h = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, rows.count - 1))
    return CGSize(width: proposal.width.map { min($0, w) } ?? w, height: h)
  }

  public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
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
