import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

/// What a message row can ask of the chat around it.
struct ChatListActions {
  var reply: (Message) -> Void = { _ in }
  var comment: (TextComment) -> Void = { _ in }
  var quote: (Message, String) -> Void = { _, _ in }
  /// A reply's header clicked: show the original.
  var jump: (Int64) -> Void = { _ in }
  /// Select Messages (from the menu, or ⌘-click): Select mode with this one picked.
  var select: (Message) -> Void = { _ in }
  var delete: (Message) -> Void = { _ in }
  /// A click on a message in Select mode.
  var toggle: (Message) -> Void = { _ in }
  /// Double-click on a picture of a message: Quick Look.
  var openImage: (Message, String) -> Void = { _, _ in }
  /// "Load earlier messages" clicked.
  var loadOlder: () -> Void = {}
  /// Scrolled to (or away from) the top or the end.
  var edges: (ScrollEdges) -> Void = { _ in }
  var dropTargeted: (Bool) -> Void = { _ in }
  /// Files, promised files or a picture dropped on the list (FileIntake copies them into the composer).
  var drop: ([IncomingFile]) -> Void = { _ in }
}

/// The SwiftUI environment the chat gives its rows (an NSHostingView inside the list does not inherit it).
struct ChatEnvironment {
  var openURL: OpenURLAction?
  var messageActions: [MessageAction] = []
}

/// One message as its row's SwiftUI parts see it: what it is, and the little state that changes without a new layout.
@MainActor @Observable
final class RowModel {
  var message: Message
  var chat: Chat
  let store: Store
  /// The newest reply keeps its action row in view; the others show it on hover.
  var isLastReply: Bool
  var hover = false
  var stepsOpen = false
  /// Background tasks that finished after this message: their lines go under it.
  var background: [BackgroundWork] = []
  @ObservationIgnored var actions = ChatListActions()
  @ObservationIgnored var environment = ChatEnvironment()
  /// The height a part laid out at, when it is not what was measured (a popover opened, a card answered).
  @ObservationIgnored var report: ((RowEdge, CGFloat) -> Void)?
  /// A card's "Show all N" / "Show less" pressed: the list unfolds it and keeps it where he is looking.
  @ObservationIgnored var fold: ((Card) -> Void)?

  init(message: Message, chat: Chat, store: Store, isLastReply: Bool) {
    self.message = message; self.chat = chat; self.store = store; self.isLastReply = isLastReply
  }
}

/// Above a message's text (its thinking line, the reply it answers, voice and file tiles) or below it (cards, widgets,
/// sources, the answer row, the time).
enum RowEdge: Sendable { case top, bottom }

/// One SwiftUI part of a row, in the order MessageRow had them.
enum RowPart: Hashable {
  case thought
  case reply(ReplyTo)
  case voice(Attachment)
  case tiles([Attachment])
  /// His pictures and files inside the bubble with his text (MessageBubble; feature: chat.attach).
  case bubbleMedia([Attachment])
  case caret
  case card(Card)
  case widget
  /// What the bot ran on this Mac during the turn (feature: local_mcp.activity).
  case localTools([LocalToolRun])
  case sources([SourceLink])
  case answer
  case meta
  /// A background task that finished here (feature: chat.background_work).
  case background(BackgroundWork)

  /// What its height depends on, besides the width (the same key: measured once).
  var key: String {
    switch self {
    case .thought: "th"
    case .reply(let r): "re\(r.messageId):\(r.quote?.hashValue ?? 0)"
    case .voice: "vo"
    case .tiles(let a): "ti" + a.map(\.fileId).joined(separator: ",")
    case .bubbleMedia(let a): "bm" + a.map { "\($0.fileId):\($0.width)x\($0.height)" }.joined(separator: ",")
    case .caret: "ca"
    case .card(let c): "cd\(c.hashValue)"
    case .widget: "wi"
    case .localTools(let r): "lt\(r.hashValue)"
    case .sources(let s): "so\(s.hashValue)"
    case .answer: "an"
    case .meta: "me"
    case .background(let w): "bg\(w.id):\(w.status):\(w.title.hashValue):\(w.error?.hashValue ?? 0)"
    }
  }
}

extension RowModel {
  var voices: [Attachment] { message.attachments.filter { $0.mimeType.hasPrefix("audio/") && !$0.missing } }

  /// The bot's pictures are part of its message document (selectable with the text); other files are tiles.
  var tiles: [Attachment] {
    if MessageBubble.applies(message) { return [] } // in his one bubble (bubbleMedia)
    let others = message.attachments.filter { !($0.mimeType.hasPrefix("audio/") && !$0.missing) }
    return message.fromBot ? others.filter { !($0.isImage && !$0.missing) } : others
  }

  func parts(_ edge: RowEdge) -> [RowPart] {
    let m = message
    var out: [RowPart] = []
    switch edge {
    case .top:
      if m.fromBot, m.id > 0, store.finishedRun(chatId: chat.id, messageId: m.id) != nil { out.append(.thought) }
      if let r = m.replyTo { out.append(.reply(r)) }
      out += voices.map { .voice($0) }
      let t = tiles
      if !t.isEmpty { out.append(.tiles(t)) }
      // Last, so it ends where the bubble's text begins (ChatListController.layout puts the bubble around both).
      if MessageBubble.applies(m) { out.append(.bubbleMedia(MessageBubble.pictures(m) + MessageBubble.files(m))) }
    case .bottom:
      if m.fromBot {
        if m.streaming { out.append(.caret) }
        if let card = m.card, !m.streaming { out.append(.card(card)) }
        if !m.streaming, WidgetInfo(m.widget) != nil { out.append(.widget) }
        if !m.streaming, !m.localTools.isEmpty { out.append(.localTools(m.localTools)) }
        let sources = m.streaming ? [] : Markdown.sources(m.text)
        if !sources.isEmpty { out.append(.sources(sources)) }
        if !m.streaming, m.id > 0 { out.append(.answer) }
      }
      if !m.fromBot || m.streaming || m.id <= 0 { out.append(.meta) }
      out += background.map { .background($0) }
    }
    return out
  }

  /// The measuring key of an edge's parts at [width]: equal keys lay out to the same height.
  func partsKey(_ edge: RowEdge, width: CGFloat) -> String {
    let p = parts(edge)
    guard !p.isEmpty else { return "" }
    var key = (message.fromBot ? "b" : "o") + "\(Int(width))|"
    for part in p {
      key += part.key + ";"
      // A card's list unfolded in place is taller than the folded one (feature: chat.cards).
      if case .card(let c) = part, CardFolds.shared.isUnfolded(c) { key += "unfolded;" }
    }
    // The failed and waiting states of the time line say more (and can wrap).
    if p.contains(.meta) { key += (message.delivery ?? "") + (message.deliveryError?.error ?? "") }
    // The reply header shows the text of the message it answers.
    if case .reply(let r)? = p.first(where: { if case .reply = $0 { true } else { false } }), r.quote == nil {
      key += "\(store.messages[chat.id]?.first { $0.id == r.messageId }?.text.hashValue ?? 0)"
    }
    return key
  }
}

/// The SwiftUI parts above or below a message's text, as MessageRow laid them out (owner's: right-aligned, at most 620
/// wide, 80 clear of the left edge).
struct RowPartsView: View {
  let model: RowModel
  let edge: RowEdge
  /// Measuring off screen: no height reports.
  var measuring = false

  var body: some View {
    let m = model.message
    let parts = model.parts(edge)
    let own = parts.filter { if case .background = $0 { false } else { true } }
    let column = VStack(alignment: m.fromBot ? .leading : .trailing, spacing: 6) {
      ForEach(own, id: \.self) { part in view(part) }
    }
    VStack(alignment: .leading, spacing: 6) {
      if !own.isEmpty {
        if m.fromBot {
          HStack(alignment: .top) {
            column.frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
          }
        } else {
          HStack(alignment: .top) {
            Spacer(minLength: 80)
            column.frame(maxWidth: 620, alignment: .trailing)
          }
        }
      }
      // Finished background tasks are the bot's: at the bot's side, whoever wrote the message above them.
      ForEach(parts.filter { if case .background = $0 { true } else { false } }, id: \.self) { part in
        view(part).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
      if !measuring { model.report?(edge, h) }
    }
    // In its row: at the top of the frame the row gives it. Measured: its own height (a flexible frame would take all).
    .frame(maxWidth: .infinity, maxHeight: measuring ? nil : .infinity, alignment: .top)
    .coordinateSpace(.named(CardView.space))
    .environment(\.cardFold, model.fold)
    .environment(\.measuringParts, measuring)
    .environment(\.backend, model.store.backend)
    .selectableCardText()
    .environment(\.messageActions, model.environment.messageActions)
    .modifier(OpenURLFromChat(action: model.environment.openURL))
  }

  @ViewBuilder private func view(_ part: RowPart) -> some View {
    let m = model.message
    let store = model.store
    let actions = model.actions
    switch part {
    case .thought:
      if let run = store.finishedRun(chatId: model.chat.id, messageId: m.id) {
        ThoughtLine(run: run, open: Bindable(model).stepsOpen)
      }
    case .reply(let r):
      ReplyHeader(reply: r, chat: model.chat, store: store) { actions.jump(r.messageId) }
    case .voice(let a):
      VoiceAttachmentView(attachment: a, backend: store.backend, onAccent: !m.fromBot)
    case .tiles(let t):
      AttachmentsView(attachments: t, store: store)
    case .bubbleMedia:
      BubbleMediaView(message: m, store: store)
    case .caret:
      StreamingCaret()
    case .card(let card):
      CardView(card: card, chatId: model.chat.id, store: store).id(card.id + card.state)
    case .widget:
      if let w = WidgetInfo(m.widget) {
        let chatId = model.chat.id
        // By widget: a row used again for another message starts afresh; a new document of the same widget does not.
        WidgetBlock(info: w, chatId: chatId, store: store) { WidgetWindow.open(info: w, chatId: chatId, store: store) }
          .id(w.id)
      }
    case .localTools(let runs):
      LocalToolsLines(runs: runs)
    case .sources(let s):
      SourceChips(sources: s)
    case .answer:
      AnswerRow(message: m, store: store, sources: Markdown.sources(m.text), visible: model.hover || model.isLastReply,
                onReply: { actions.reply(m) },
                onForward: { NotificationCenter.default.post(name: .suslikForward, object: m) },
                onShowSteps: { NotificationCenter.default.post(name: .suslikShowSteps, object: m.id) },
                onSelect: m.id > 0 ? { actions.select(m) } : nil,
                onDelete: m.id > 0 ? { actions.delete(m) } : nil)
    case .meta:
      Meta(message: m, store: store)
        .opacity(model.hover || m.favourite || m.delivery == "failed" || m.delivery == "sending" ? 1 : 0)
    case .background(let w):
      BackgroundLine(work: w)
    }
  }
}

/// The chat's link handling (people, meetings and chats open in the app), when the chat gave one.
private struct OpenURLFromChat: ViewModifier {
  let action: OpenURLAction?
  func body(content: Content) -> some View {
    if let action { content.environment(\.openURL, action) } else { content }
  }
}

/// The cards under the last message: the bot's background tasks still at work, then "Thinking…" while it works on a
/// turn; reporting their height when steps open.
struct ThinkingPart: View {
  var activity: Activity?
  /// Running background tasks (feature: chat.background_work).
  var background: [BackgroundWork] = []
  var store: Store? = nil
  var measuring = false
  var report: (CGFloat) -> Void = { _ in }

  var body: some View {
    VStack(alignment: .leading, spacing: ListMetrics.entrySpacing) {
      ForEach(background) { w in BackgroundCard(work: w, store: store) }
      if let activity { ThinkingView(activity: activity) }
    }
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { report($0) }
      .frame(maxWidth: .infinity, maxHeight: measuring ? nil : .infinity, alignment: .top)
  }
}

/// Heights of rows' SwiftUI parts, measured once per kind and width (the answer row and the time line are the same for
/// every message; a reply header or a card is measured for its own message).
@MainActor
final class PartsMeasure {
  static let shared = PartsMeasure()
  private var cache: [String: CGFloat] = [:]
  private let host = NSHostingController(rootView: AnyView(EmptyView()))
  /// How many layouts SwiftUI was asked for (the tests and the benchmark count them).
  private(set) var measured = 0

  func height(_ model: RowModel, _ edge: RowEdge, width: CGFloat) -> CGFloat {
    let key = model.partsKey(edge, width: width)
    guard !key.isEmpty else { return 0 }
    if let h = cache[key] { return h }
    measured += 1
    // A view of its own per key: the same model's parts again (a card just unfolded) were otherwise measured from the
    // last layout, SwiftUI not having run the change through yet (the unfolded card measured as folded).
    host.rootView = AnyView(RowPartsView(model: model, edge: edge, measuring: true).id(key))
    let h = ceil(host.sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
    cache[key] = h
    return h
  }

  /// A part laid out at another height than measured (its content changed in place): remembered for its key.
  func correct(_ model: RowModel, _ edge: RowEdge, width: CGFloat, height: CGFloat) {
    let key = model.partsKey(edge, width: width)
    if !key.isEmpty { cache[key] = ceil(height) }
  }

  func thinking(_ activity: Activity?, background: [BackgroundWork] = [], width: CGFloat) -> CGFloat {
    host.rootView = AnyView(ThinkingPart(activity: activity, background: background, measuring: true))
    return ceil(host.sizeThatFits(in: CGSize(width: width, height: 10_000)).height)
  }
}
