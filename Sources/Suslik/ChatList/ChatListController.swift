import AppKit
import SwiftUI
import TGUIKit
import SuslikKit
import SuslikUI

/// What the chat shows in its list, given to it by ChatView on every update.
struct ChatListConfig {
  var chat: Chat
  var entries: [TimelineEntry] = []
  var lastReply: Int64?
  var hasOlder = false
  var loadingOlder = false
  /// The bot's steps while it works ("Thinking…" at the end).
  var thinking: Activity?
  /// Background tasks at work: their cards at the end, above "Thinking…" (feature: chat.background_work).
  var background: [BackgroundWork] = []
  /// The messages picked in Select mode (nil when not selecting).
  var selected: Set<Int64>?
  var highlighted: Int64?
  /// View ▸ Bigger / Smaller.
  var scale: CGFloat = 1
  var scrollRequest: ScrollRequest?
  /// What the composer covers at the bottom (the list scrolls under its glass).
  var bottomInset: CGFloat = 0
}

/// The chat's messages in TGUIKit's TableView, Telegram for macOS's list (owner: "scroll is laggy as fuck,
/// it's not macOS experience"). As Telegram does it: each message is a row item whose height comes from a layout made
/// off the main thread and kept for its width; row views are reused, and a row scrolling into view only adopts its
/// laid-out text and places its parts. The rest of the app stays SwiftUI.
struct ChatListView: NSViewRepresentable {
  let store: Store
  let config: ChatListConfig
  let actions: ChatListActions

  func makeCoordinator() -> ChatListController { ChatListController(store: store) }
  func makeNSView(context: Context) -> ChatListContainer { context.coordinator.container }
  func updateNSView(_ v: ChatListContainer, context: Context) {
    context.coordinator.update(config, actions: actions,
                               environment: ChatEnvironment(openURL: context.environment.openURL, messageActions: context.environment.messageActions))
  }
  static func dismantleNSView(_ v: ChatListContainer, coordinator: ChatListController) { coordinator.teardown() }
}

/// Holds the table; takes files dropped onto the chat and the trackpad's pinch (text size).
final class ChatListContainer: NSView {
  weak var controller: ChatListController?
  override init(frame: NSRect) {
    super.init(frame: frame)
    registerForDraggedTypes(IncomingFile.dragTypes)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    for v in subviews where v.frame != bounds { v.frame = bounds }
    controller?.containerLaidOut()
  }

  override func magnify(with event: NSEvent) { controller?.pinch(event) }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard IncomingFile.canTake(sender.draggingPasteboard) else { return [] }
    controller?.actions.dropTargeted(true)
    return .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { controller?.actions.dropTargeted(false) }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    controller?.actions.dropTargeted(false)
    // Read now: promised files (Photos, Mail, the screenshot thumbnail) can only be asked for during the drop.
    let items = IncomingFile.read(sender.draggingPasteboard)
    if !items.isEmpty { controller?.actions.drop(items) }
    return !items.isEmpty
  }
}

@MainActor
final class ChatListController: NSObject, NSTextViewDelegate {
  /// The chat on screen (the scroll benchmark drives it).
  static weak var current: ChatListController?

  let store: Store
  let container = ChatListContainer()
  let table: TableView
  private(set) var actions = ChatListActions()
  private var environment = ChatEnvironment()
  private var config: ChatListConfig?
  private var items: [MessageItem] = []
  private let topItem = TopItem(NSSize(width: 0, height: 8), stableId: AnyHashable("top"))
  private let bottomItem = BottomItem(NSSize(width: 0, height: 10), stableId: AnyHashable("bottom"))
  /// Select mode's picked messages, and the message highlighted (a jump, Find): drawn by the rows, no new layout.
  private(set) var picked: Set<Int64>?
  private(set) var highlighted: Int64?
  /// The text size laid out, and a pinch in progress.
  private var scale: CGFloat = 1
  private var pinchScale: CGFloat?
  private var selecting = false
  /// Following the end: new text keeps it in view while he is there, and only then ("when new text is appearing — don't
  /// block the scroll").
  private(set) var following = true
  private var edges: ScrollEdges?
  private var pending: ScrollRequest?
  private var handledRequest: UUID?
  /// A batch of layouts being made off the main thread: updates wait for it (the newest config is applied after).
  private var busy = false
  /// Scrolling we do ourselves (keeping the place, following the end): not him scrolling.
  private var programmatic = 0
  private var widthLaidOut: CGFloat = 0
  private var relayoutWork: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []

  init(store: Store) {
    self.store = store
    SiteIcons.shared.backend = store.backend
    TelegramUI.prepare()
    table = TableView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), isFlipped: true)
    super.init()
    container.controller = self
    table.getBackgroundColor = { .clear }
    table.layer?.backgroundColor = .clear
    table.backgroundColor = .clear
    table.appearance = nil
    table.hasVerticalScroller = true
    table.automaticallyAdjustsContentInsets = false
    container.addSubview(table)
    topItem.list = self
    table.beginTableUpdates()
    _ = table.addItem(item: topItem)
    _ = table.addItem(item: bottomItem)
    table.endTableUpdates()
    table.clipView.postsBoundsChangedNotifications = true
    observers.append(NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: table.clipView, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.scrolled() }
    })
    // Following the end means staying at it whenever the rows' height changes, whoever changed it: the table measures
    // rows again by itself when its width settles (a wide window's columns find their widths after the chat has its
    // rows), and nothing brought the end back then. At 1728 the last reply's action row sat under the composer and a
    // chat with two pictures stopped 150 points short (Looks run 43953860867, 14-answers and 15-suggestions).
    table.view.postsFrameChangedNotifications = true
    observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: table.view, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.heightChanged() }
    })
    // And whenever the view itself has a new size. The scroll view resizes its clip view after the container was laid
    // out (the snap there still measured the old height), and says so only here.
    table.clipView.postsFrameChangedNotifications = true
    observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: table.clipView, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.viewResized() }
    })
    // His own wheel: a mouse's wheel scrolls in small animated steps after its event was handled (see scrollIsHis).
    wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
      MainActor.assumeIsolated { if let self, e.window != nil, e.window === self.container.window { self.lastWheel = CACurrentMediaTime() } }
      return e
    }
    observers.append(NotificationCenter.default.addObserver(forName: ChatImages.loadedNotification, object: nil, queue: .main) { [weak self] n in
      let id = n.object as? String
      MainActor.assumeIsolated { if let id { self?.imageLoaded(id) } }
    })
    observers.append(NotificationCenter.default.addObserver(forName: .suslikShowSteps, object: nil, queue: .main) { [weak self] n in
      let id = n.object as? Int64
      MainActor.assumeIsolated { self?.items.first { $0.message.id == id }?.model.stepsOpen = true }
    })
    ChatListController.current = self
    TextDiagnostics.shared.register(self)
    TextDiagnostics.shared.note("chat list created")
  }

  func teardown() {
    TextDiagnostics.shared.note("chat list torn down (\(config.map { "\($0.chat.id)" } ?? "-"))")
    for o in observers { NotificationCenter.default.removeObserver(o) }
    observers = []
    if let m = wheelMonitor { NSEvent.removeMonitor(m); wheelMonitor = nil }
    relayoutWork?.cancel()
    textCheck?.cancel()
  }

  /// An inline picture's file, downloaded (Show in Finder, Save As…): named as its message names it.
  func fileURL(_ id: String) async -> URL? {
    let name = table.allItems.lazy.compactMap { ($0 as? MessageItem)?.message.attachments.first { $0.fileId == id }?.name }.first
    return try? await FileCache.shared.url(fileId: id, name: name ?? "\(id).png", backend: store.backend)
  }

  var openURL: ((URL) -> Void)? {
    guard let open = environment.openURL else { return { Platform.open($0) } }
    return { url in open(url) }
  }

  // MARK: updates

  func update(_ c: ChatListConfig, actions: ChatListActions, environment: ChatEnvironment) {
    if config?.chat.id != c.chat.id { TextDiagnostics.shared.noteAndCheck("chat \(c.chat.id) shown") }
    self.actions = actions
    self.environment = environment
    config = c
    if busy { return }
    apply(c)
  }

  private func apply(_ c: ChatListConfig) {
    if abs(table.contentInsets.bottom - c.bottomInset) > 0.5 {
      table.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: c.bottomInset, right: 0)
      table.scrollerInsets = NSEdgeInsets(top: 0, left: 0, bottom: c.bottomInset, right: 0)
      if following { snapToEnd() }
    }
    picked = c.selected
    let wantsScale = pinchScale ?? c.scale
    if (c.selected != nil) != selecting || wantsScale != scale {
      selecting = c.selected != nil
      scale = wantsScale
      relayoutAll()
    }
    if busy { return }
    syncEntries(c)
    if busy { return }
    syncEdges(c)
    if highlighted != c.highlighted { highlighted = c.highlighted }
    table.enumerateVisibleViews(with: { ($0 as? MessageRowView)?.refreshState() })
    if let r = c.scrollRequest, r.token != handledRequest { handledRequest = r.token; pending = r }
    performPending()
    scheduleTextCheck()
  }

  private var textCheck: DispatchWorkItem?
  /// The rows on screen checked once updates settle (a streamed reply updates many times a second: one check).
  private func scheduleTextCheck() {
    textCheck?.cancel()
    // A block that returns nothing, spelled out: `self?.check…` as the closure's only expression makes it `Void?`, and
    // Xcode 26's Swift (the hosted runners) then cannot choose between DispatchWorkItem's two initialisers.
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.checkVisibleText(reason: "update")
      }
    }
    textCheck = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
  }

  private func model(_ e: TimelineEntry, _ c: ChatListConfig) -> RowModel {
    let m = RowModel(message: e.message, chat: c.chat, store: store, isLastReply: e.id == c.lastReply)
    m.background = e.background
    wire(m)
    return m
  }

  private func wire(_ m: RowModel) {
    m.actions = actions
    m.environment = environment
    m.report = { [weak self, weak m] edge, h in
      guard let self, let m, let it = self.items.first(where: { $0.model === m }) else { return }
      self.partReported(it, edge, h)
    }
    m.fold = { [weak self, weak m] card in
      guard let self, let m, let it = self.items.first(where: { $0.model === m }) else { CardFolds.shared.toggle(card); return }
      self.toggleFold(it, card)
    }
  }

  /// The entries as they are now: rows kept, new ones made (their text laid out off the main thread when there are
  /// many), gone ones removed, changed ones laid out again; the place he reads at stays where it is.
  private func syncEntries(_ c: ChatListConfig) {
    let oldIds = items.map(\.entry.id)
    let newIds = c.entries.map(\.id)
    if oldIds == newIds {
      for (i, e) in c.entries.enumerated() { refresh(items[i], e, c) }
      return
    }
    var byId: [Int64: MessageItem] = [:]
    for it in items { byId[it.entry.id] = it }
    var fresh: [MessageItem] = []
    let next = c.entries.map { e -> MessageItem in
      if let it = byId[e.id] { return it }
      let it = MessageItem(entry: e, model: model(e, c))
      it.list = self
      fresh.append(it)
      return it
    }
    let width = table.frame.width
    if fresh.count > 4, width > 0 {
      busy = true
      let jobs = fresh.map { textJob($0, width: width) }
      let images = Unchecked(ChatImages.shared.images)
      let started = CACurrentMediaTime()
      let state = Unchecked((fresh, next, c))
      DispatchQueue.global(qos: .userInitiated).async {
        let todo = jobs.enumerated().compactMap { i, j in j.map { (i, $0) } }
        let made = TextLayout.make(todo.map { $0.1 }, images: images.value)
        let result = Unchecked(Array(zip(todo.map { $0.0 }, made)))
        DispatchQueue.main.async {
          MainActor.assumeIsolated {
            let (fresh, next, c) = state.value
            for (i, layout) in result.value { fresh[i].text = layout; fresh[i].layouts += 1 }
            ChatListController.batchTime += CACurrentMediaTime() - started
            self.busy = false
            self.commit(next, c)
            if let latest = self.config { self.apply(latest) }
          }
        }
      }
      return
    }
    commit(next, c)
  }

  /// Puts [next] in the table: removals and insertions in one update, kept in place (or at the end when following).
  private func commit(_ next: [MessageItem], _ c: ChatListConfig) {
    let anchor = captureAnchor()
    let oldIds = items.map(\.entry.id)
    let newIds = next.map(\.entry.id)
    let width = table.frame.width
    let diff = newIds.difference(from: oldIds)
    let newIndex = Dictionary(next.enumerated().map { ($1.entry.id, $0) }, uniquingKeysWith: { a, _ in a })
    table.beginTableUpdates()
    for change in diff.reversed() {
      if case .remove(let offset, _, _) = change { table.remove(at: offset + 1) }
    }
    for change in diff {
      if case .insert(let offset, let id, _) = change, let i = newIndex[id] {
        let it = next[i]
        layout(it, width: width)
        it.premeasuredWidth = width
        _ = table.insert(item: it, at: offset + 1)
      }
    }
    table.endTableUpdates()
    items = next
    reindex()
    for (i, e) in c.entries.enumerated() where i < items.count { refresh(items[i], e, c) }
    restore(anchor)
  }

  private func reindex() {
    for (i, it) in table.allItems.enumerated() { it._index = i }
  }

  /// An entry that may have changed: its parts and flags at once, its text when it is laid out (off the main thread).
  private func refresh(_ it: MessageItem, _ e: TimelineEntry, _ c: ChatListConfig) {
    let last = e.id == c.lastReply
    guard it.entry != e || it.model.isLastReply != last || it.model.chat.displayTitle != c.chat.displayTitle else {
      wire(it.model)
      return
    }
    it.entry = e
    it.model.message = e.message
    it.model.background = e.background
    it.model.isLastReply = last
    it.model.chat = c.chat
    wire(it.model)
    let width = table.frame.width
    guard width > 0 else { return }
    if let job = textJob(it, width: width), it.text?.fits(job.0, width: job.1) != true {
      buildText(it)
    } else {
      relayout(it)
    }
  }

  /// Lays out [it]'s text off the main thread, one at a time per row (a streamed reply asks on every word: the newest
  /// words are laid out after the layout in flight).
  private func buildText(_ it: MessageItem) {
    if it.building { it.rebuild = true; return }
    let width = table.frame.width
    guard let job = textJob(it, width: width) else { relayout(it); return }
    it.building = true
    let images = Unchecked(ChatImages.shared.images)
    let target = Unchecked(it)
    DispatchQueue.global(qos: .userInitiated).async {
      let layout = Unchecked(TextLayout.make(job.0, width: job.1, images: images.value))
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          let it = target.value
          it.building = false
          it.text = layout.value
          it.layouts += 1
          self.relayout(it)
          if it.rebuild { it.rebuild = false; self.buildText(it) }
        }
      }
    }
  }

  /// [it]'s geometry again, at the current width; the table told of a new height, the place kept.
  private func relayout(_ it: MessageItem) {
    let before = it.geometry.height
    layout(it, width: table.frame.width)
    let index = it.index
    guard index > 0, index < table.count, table.item(at: index) === it else { return }
    if before != it.geometry.height {
      let anchor = captureAnchor()
      table.noteHeightOfRow(index, false)
      restore(anchor)
    } else if let v = table.viewNecessary(at: index) {
      v.set(item: it, animated: false)
    }
  }

  // MARK: layout

  /// What [it]'s text is laid out from, and at which width (nil: no text).
  private func textJob(_ it: MessageItem, width: CGFloat) -> (TextSpec, CGFloat)? {
    let spec = TextSpec(message: it.message, scale: scale, loaded: ChatImages.shared.loadedIds)
    guard !spec.isEmpty, spec.fromBot || !spec.text.isEmpty else { return nil }
    if !spec.images.isEmpty, spec.loaded.count < spec.images.count { ChatImages.shared.load(spec.images, backend: store.backend) }
    let metrics = ListMetrics(rowWidth: width, selecting: selecting)
    // His text in his one bubble with files: as wide as the bubble (MessageBubble; feature: chat.attach).
    if MessageBubble.applies(it.message) { return (spec, min(metrics.textWidth(fromBot: false), MessageBubble.width - 2 * ListMetrics.bubblePadX)) }
    return (spec, metrics.textWidth(fromBot: spec.fromBot))
  }

  /// Where everything of [it] goes at [width]; its text laid out here only when no layout fits (a resize, before the
  /// one made off the main thread arrives).
  func layout(_ it: MessageItem, width: CGFloat) {
    guard width > 0 else { return }
    let m = ListMetrics(rowWidth: width, selecting: selecting)
    var g = RowGeometry()
    var y = ListMetrics.gapAbove
    if it.entry.day != nil {
      let h = 4 + ListMetrics.captionLine
      g.day = NSRect(x: m.contentX, y: y + 4, width: m.contentWidth, height: ListMetrics.captionLine)
      y += h + ListMetrics.entrySpacing
    }
    if it.entry.unread {
      g.unread = NSRect(x: m.contentX, y: y, width: m.contentWidth, height: ListMetrics.captionLine)
      y += ListMetrics.captionLine + ListMetrics.entrySpacing
    }
    let zoneTop = y
    var any = false
    func add(_ h: CGFloat) -> NSRect? {
      guard h > 0 else { return nil }
      if any { y += ListMetrics.partSpacing }
      any = true
      defer { y += h }
      return NSRect(x: m.zoneX, y: y, width: m.zoneWidth, height: h)
    }
    let topH = it.reported[.top] ?? PartsMeasure.shared.height(it.model, .top, width: m.zoneWidth)
    g.top = add(topH)
    if let job = textJob(it, width: width) {
      if it.text?.fits(job.0, width: job.1) != true {
        if it.text != nil, !isNearView(it) {
          // Out of view (the table re-measures every row when a resize ends): the old layout's height for now, the
          // new one made off the main thread.
          buildText(it)
        } else {
          it.text = TextLayout.make(job.0, width: job.1, images: ChatImages.shared.images)
          it.layouts += 1
          ChatListController.syncLayouts += 1
        }
      }
      if let t = it.text {
        if MessageBubble.applies(it.message), let top = g.top {
          // One bubble: his pictures and files (the top part's end, bubbleMedia) and the text right under them.
          let r = NSRect(x: m.zoneX, y: top.maxY + 2, width: m.zoneWidth, height: t.size.height)
          g.text = NSRect(x: r.maxX - MessageBubble.width + ListMetrics.bubblePadX, y: r.minY, width: t.size.width, height: t.size.height)
          y = r.maxY + ListMetrics.bubblePadY
        } else if it.message.fromBot {
          g.text = add(t.size.height).map { NSRect(x: $0.minX, y: $0.minY, width: t.size.width, height: t.size.height) }
        } else if let r = add(t.size.height + 2 * ListMetrics.bubblePadY) {
          let bw = t.size.width + 2 * ListMetrics.bubblePadX
          let b = NSRect(x: r.maxX - bw, y: r.minY, width: bw, height: r.height)
          g.bubble = b
          g.text = NSRect(x: b.minX + ListMetrics.bubblePadX, y: b.minY + ListMetrics.bubblePadY, width: t.size.width, height: t.size.height)
        }
      }
    } else {
      it.text = nil
    }
    if MessageBubble.applies(it.message), let top = g.top {
      // The bubble around the files and the text: one message, one bubble (feature: chat.attach).
      let mediaTop = top.maxY - MessageBubble.mediaHeight(it.message)
      g.bubble = NSRect(x: m.zoneX + m.zoneWidth - MessageBubble.width, y: mediaTop, width: MessageBubble.width, height: max(top.maxY, y) - mediaTop)
    }
    let bottomH = it.reported[.bottom] ?? PartsMeasure.shared.height(it.model, .bottom, width: m.zoneWidth)
    g.bottom = add(bottomH)
    g.zone = NSRect(x: m.zoneX, y: zoneTop, width: m.zoneWidth, height: max(0, y - zoneTop))
    if selecting {
      // Level with his bubble (the zone also holds the line under it, which put the mark 9 points low: Looks run
      // 43967703110, 24-select); a reply's mark in the middle of all of it.
      let middle = g.bubble?.midY ?? g.zone.midY
      g.mark = NSRect(x: m.contentX, y: (middle - ListMetrics.markWidth / 2).rounded(), width: ListMetrics.markWidth, height: ListMetrics.markWidth)
    }
    g.height = ceil(y + ListMetrics.gapBelow)
    it.geometry = g
  }

  /// In view or about to be (a row not in the table yet counts as in view).
  private func isNearView(_ it: MessageItem) -> Bool {
    let index = it.index
    guard index >= 0, index < table.count, table.item(at: index) === it else { return true }
    let visible = table.visibleRows()
    guard visible.location != NSNotFound else { return true }
    return index >= visible.location - 3 && index <= visible.location + visible.length + 3
  }

  /// A SwiftUI part laid out at another height than measured (a card answered, a header on two lines).
  private func partReported(_ it: MessageItem, _ edge: RowEdge, _ h: CGFloat) {
    let frame = edge == .top ? it.geometry.top : it.geometry.bottom
    guard let frame, abs(frame.height - ceil(h)) > 0.5 else { return }
    PartsMeasure.shared.correct(it.model, edge, width: frame.width, height: h)
    it.reported[edge] = ceil(h)
    relayout(it)
    it.reported[edge] = nil
  }

  /// A card's list unfolded or folded ("Show all 24", "Show less"; feature: chat.cards), the card kept where he is
  /// looking, as the phone keeps it (its anchoredTop). Unfolding keeps the card's top where it was: the new
  /// rows come in below the last one he saw, even at the end of the chat (following the end would push the card up and
  /// away). Folding keeps the row's bottom, so "Show less" stays under the pointer and the rows above it go.
  func toggleFold(_ it: MessageItem, _ card: Card) {
    let index = it.index
    let inTable = index > 0 && index < table.count && table.item(at: index) === it
    let before = inTable ? table.view.rect(ofRow: index) : .zero
    let clipY = table.clipView.bounds.minY
    let unfolding = CardFolds.shared.toggle(card)
    guard inTable else { return }
    layout(it, width: table.frame.width)
    following = false
    table.noteHeightOfRow(index, false)
    // The rows' new height now, not at the next tile: measured before it, the end looked reached and the list, still
    // following, then snapped the card up by all it unfolded.
    table.view.tile()
    let after = table.view.rect(ofRow: index)
    set(unfolding ? after.minY - (before.minY - clipY) : after.maxY - (before.maxY - clipY))
    let b = table.clipView.bounds
    following = table.view.frame.height + table.contentInsets.bottom - b.maxY <= 2
    if let v = table.viewNecessary(at: index) { v.set(item: it, animated: false) }
  }

  func bottomChanged() {
    let anchor = captureAnchor()
    table.noteHeightOfRow(table.count - 1, false)
    restore(anchor)
  }

  private func syncEdges(_ c: ChatListConfig) {
    let state: TopItem.State = !c.hasOlder ? .none : c.loadingOlder ? .loading : .button
    if state != topItem.state {
      topItem.state = state
      let anchor = captureAnchor()
      table.noteHeightOfRow(0, false)
      table.reloadData(row: 0)
      restore(anchor)
    }
    let shown = c.thinking.flatMap { $0.active && $0.phase != "answering" ? $0 : nil }
    if shown?.steps != bottomItem.activity?.steps || (shown == nil) != (bottomItem.activity == nil) || c.background != bottomItem.background {
      let width = ListMetrics(rowWidth: table.frame.width, selecting: false).contentWidth
      bottomItem.activity = shown
      bottomItem.background = c.background
      bottomItem.store = store
      if bottomItem.hasCards {
        let measured = PartsMeasure.shared.thinking(shown, background: c.background, width: width)
        bottomItem.thinkingHeight = BottomItem.cardsHeight(measured: measured, reported: bottomItem.reportedHeight)
      } else {
        bottomItem.reportedHeight = nil
      }
      let anchor = captureAnchor()
      table.noteHeightOfRow(table.count - 1, false)
      restore(anchor)
    }
  }

  /// Every row laid out again (Select mode, a new text size, a new width): the rows in view at once, the others off
  /// the main thread.
  private func relayoutAll() {
    let width = table.frame.width
    guard width > 0, !items.isEmpty else { return }
    widthLaidOut = width
    let visible = table.visibleRows()
    let near = visible.location == NSNotFound ? 0..<0 : max(1, visible.location - 2)..<min(table.count - 1, visible.location + visible.length + 2)
    let anchor = captureAnchor()
    table.beginTableUpdates()
    for i in near { if let it = table.item(at: i) as? MessageItem { layout(it, width: width); table.reloadData(row: i) } }
    table.endTableUpdates()
    table.reloadHeight()
    restore(anchor)
    let rest = items.filter { $0.index < near.lowerBound || $0.index >= near.upperBound }
    let jobs = rest.map { textJob($0, width: width) }
    guard !rest.isEmpty else { return }
    busy = true
    let images = Unchecked(ChatImages.shared.images)
    let pending = Unchecked(rest)
    DispatchQueue.global(qos: .userInitiated).async {
      let todo = jobs.enumerated().compactMap { i, j in j.map { (i, $0) } }
      let made = Unchecked(Array(zip(todo.map { $0.0 }, TextLayout.make(todo.map { $0.1 }, images: images.value))))
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          let rest = pending.value
          self.busy = false
          for (i, layout) in made.value { rest[i].text = layout; rest[i].layouts += 1 }
          let anchor = self.captureAnchor()
          for it in rest where it.index > 0 { self.layout(it, width: self.table.frame.width) }
          self.table.reloadHeight()
          self.restore(anchor)
          // Rows that scrolled into view while these were laid out still show the old layouts.
          self.checkVisibleText(reason: nil)
          if let latest = self.config { self.apply(latest) }
        }
      }
    }
  }

  /// The container has a new size: rows in view were laid out by the table; the others follow once the size settles.
  func containerLaidOut() {
    if following { snapToEnd() }
    let width = table.frame.width
    guard width > 0, abs(width - widthLaidOut) > 0.5, !items.isEmpty else {
      if widthLaidOut == 0 { widthLaidOut = width }
      return
    }
    relayoutWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      MainActor.assumeIsolated {
        guard let self, !self.table.inLiveResize, !self.busy else { return }
        self.relayoutAll()
      }
    }
    relayoutWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }

  private func imageLoaded(_ fileId: String) {
    for it in items where it.message.fromBot && it.message.attachments.contains(where: { $0.fileId == fileId }) { buildText(it) }
  }

  // MARK: text size

  func pinch(_ event: NSEvent) {
    let base = config?.scale ?? 1
    switch event.phase {
    case .began, .changed:
      let current = pinchScale ?? base
      pinchScale = CGFloat(TextSize.clamp(Double(current * (1 + event.magnification))))
    case .ended, .cancelled:
      let final = (TextSize.clamp(Double(pinchScale ?? base)) * 20).rounded() / 20
      pinchScale = nil
      UserDefaults.standard.set(final, forKey: TextSize.key)
      if var c = config { c.scale = CGFloat(final); config = c }
    default: return
    }
    if !busy, let c = config { apply(c) }
  }

  // MARK: scrolling

  private struct Anchor {
    let id: AnyHashable
    let offset: CGFloat
  }

  private var visibleTop: CGFloat { table.clipView.bounds.minY + table.contentInsets.top }

  /// The row at the top of the view and how far it is from it (nil when following the end).
  private func captureAnchor() -> Anchor? {
    guard !following else { return nil }
    let y = visibleTop
    let row = table.view.row(at: NSPoint(x: 1, y: max(0, y)))
    guard row >= 0, row < table.count else { return nil }
    let item = table.item(at: row)
    return Anchor(id: item.stableId, offset: table.view.rect(ofRow: row).minY - table.clipView.bounds.minY)
  }

  private func restore(_ anchor: Anchor?) {
    guard let anchor else { if following { snapToEnd() }; return }
    guard let item = table.item(stableId: anchor.id), item.index >= 0 else { return }
    let y = table.view.rect(ofRow: item.index).minY - anchor.offset
    set(y)
  }

  private var maxY: CGFloat {
    max(-table.contentInsets.top, table.view.frame.height + table.contentInsets.bottom - table.clipView.bounds.height)
  }

  private func set(_ y: CGFloat) {
    let y = min(max(-table.contentInsets.top, y), maxY).rounded()
    guard abs(table.clipView.bounds.minY - y) > 0.25 else { return }
    programmatic += 1
    table.clipView.updateBounds(to: NSPoint(x: 0, y: y))
    table.reflectScrolledClipView(table.clipView)
    programmatic -= 1
  }

  private var lastHeight: CGFloat = 0
  private var snapping = false

  /// The rows together have a new height.
  private func heightChanged() {
    let h = table.view.frame.height
    guard abs(h - lastHeight) > 0.5 else { return }
    lastHeight = h
    guard following, !snapping, pending == nil else { return }
    snapping = true
    defer { snapping = false }
    snapToEnd()
  }

  /// The list's view has a new size (the window made shorter, the chat given its final height a moment after its
  /// rows): a list at its end stays at its end.
  private func viewResized() {
    clipSize = table.clipView.bounds.size
    guard following, !snapping, pending == nil else { return }
    snapping = true
    defer { snapping = false }
    snapToEnd()
  }

  /// At the end, unless he is scrolling himself.
  private func snapToEnd() {
    guard !table.liveScrolling, !table.clipView.isAnimateScrolling else { return }
    table.view.tile()
    set(maxY)
  }

  private var clipSize: CGSize = .zero
  /// The capture runs' log: the last scroll that was not his while the list followed its end, and who made it.
  private var foreignScroll = ""
  private var wheelMonitor: Any?
  private var lastWheel: CFTimeInterval = 0

  /// The list moved because he moved it: a trackpad's or a scroller's live scroll, a wheel (its animated steps land
  /// after its event), a key, a click or a drag (a selection carried past the edge). Anything else that scrolls it is
  /// AppKit bringing a view into sight (the window made key again after a sheet, a part of a row taking the focus).
  private var scrollIsHis: Bool {
    if table.liveScrolling || CACurrentMediaTime() - lastWheel < 0.5 { return true }
    switch NSApp.currentEvent?.type {
    case .scrollWheel?, .keyDown?, .leftMouseDown?, .leftMouseDragged?, .leftMouseUp?, .rightMouseDown?, .otherMouseDown?,
         .otherMouseDragged?, .swipe?, .gesture?, .beginGesture?, .endGesture?, .magnify?, .smartMagnify?, .pressure?, .periodic?:
      return true
    default:
      return false
    }
  }

  private func scrolled() {
    // A new size of the view is not him scrolling: a list at its end stays at its end (the window made shorter, or the
    // chat given its final height a moment after its rows). Read as scrolling away, it left the last lines under the
    // composer: 30 points of the last reply at 1728, 300 of a chat under the review bar (Looks run 43961059552,
    // 14-answers and 15-suggestions).
    let size = table.clipView.bounds.size
    let resized = clipSize != .zero && (abs(size.height - clipSize.height) > 0.5 || abs(size.width - clipSize.width) > 0.5)
    clipSize = size
    if resized, following, programmatic == 0 { snapToEnd() }
    let b = table.clipView.bounds
    let distance = table.view.frame.height + table.contentInsets.bottom - b.maxY
    if programmatic == 0, !resized, !table.clipView.isAnimateScrolling {
      if following, distance > 2, !scrollIsHis {
        // Following, and the list moved without him: AppKit brought a view into sight (Looks run 43967703110: the
        // window made key again after the forward sheet scrolled a long reply to its first picture, 276 points above
        // the end, and the chat stopped following). He did not scroll away: back to the end.
        if LaunchOptions.current.screenshotDir != nil {
          let stack = Thread.callStackSymbols.dropFirst(5).prefix(28).map { $0.split(separator: " ", omittingEmptySubsequences: true).dropFirst(3).joined(separator: " ").prefix(70) }
          foreignScroll = "fromEnd=\(Int(distance)) event=\(NSApp.currentEvent.map { "\($0.type.rawValue)" } ?? "-") by: \(stack.joined(separator: " < "))"
        }
        snapToEnd()
        return
      }
      following = distance <= 2
    }
    let e = ScrollEdges(top: b.minY + table.contentInsets.top < 120, bottom: distance <= 60)
    if e != edges {
      edges = e
      actions.edges(e)
    }
  }

  /// The scroll ChatView asked for (a message, or the end), once its row is there.
  private func performPending() {
    guard let r = pending, !busy else { return }
    guard let id = r.message else {
      pending = nil
      following = true
      scrollTo(maxY, animated: r.animated, toEnd: true)
      return
    }
    guard let item = table.item(stableId: AnyHashable(id)), item.index > 0 else { return }
    pending = nil
    following = false
    let rect = table.view.rect(ofRow: item.index)
    let visible = table.clipView.bounds.height - table.contentInsets.bottom - table.contentInsets.top
    let y: CGFloat
    switch r.anchor {
    case .top: y = rect.minY - table.contentInsets.top
    case .bottom: y = rect.maxY - visible - table.contentInsets.top
    default: y = rect.midY - visible / 2 - table.contentInsets.top
    }
    scrollTo(y, animated: r.animated)
  }

  /// [toEnd]: the end is what was asked for, wherever it is once the scroll gets there. His own message scrolls to the
  /// end smoothly, and the bot's activity card and the first words of its reply arrive while that scroll is on its way:
  /// stopping where the end was left the reply growing under the composer, no longer followed.
  private func scrollTo(_ y: CGFloat, animated: Bool, toEnd: Bool = false) {
    let y = min(max(-table.contentInsets.top, y), maxY).rounded()
    if animated {
      table.clipView.scroll(to: NSPoint(x: 0, y: y), animated: true) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          if toEnd, self.following { self.snapToEnd() }
          self.scrolled()
        }
      }
    } else {
      set(y)
      scrolled()
    }
  }

  /// For the capture runs' log: where the list stands (is it at its end, does the last row hold what it draws).
  var looksState: String {
    let b = table.clipView.bounds
    let distance = table.view.frame.height + table.contentInsets.bottom - b.maxY
    var last = ""
    if let it = items.last, let v = table.viewNecessary(at: it.index) as? MessageRowView {
      last = " lastRow=\(Int(it.geometry.height)) bottom=\(it.geometry.bottom.map { "\(Int($0.height))" } ?? "-") fits=\(v.bottomFittingHeight.map { "\(Int($0))" } ?? "-") text=\(it.geometry.text.map { "\(Int($0.height))" } ?? "-")"
    }
    return "list chat=\(config?.chat.id ?? 0) following=\(following) fromEnd=\(Int(distance)) doc=\(Int(table.view.frame.height)) clip=\(Int(b.minY))+\(Int(b.height)) inset=\(Int(table.contentInsets.bottom)) width=\(Int(table.frame.width)) pending=\(pending != nil) busy=\(busy)\(last)\(foreignScroll.isEmpty ? "" : " KEPT-AT-END-AFTER \(foreignScroll)")"
  }

  /// The benchmark's own scrolling: to [y], as a wheel would move it (not following the end).
  func benchScroll(to y: CGFloat) {
    following = false
    let y = min(max(-table.contentInsets.top, y), maxY)
    table.clipView.updateBounds(to: NSPoint(x: 0, y: y))
    table.reflectScrolledClipView(table.clipView)
  }
  var benchRange: ClosedRange<CGFloat> { -table.contentInsets.top...maxY }
  var rowCount: Int { items.count }
  /// No batch of layouts in flight.
  var isIdle: Bool { !busy }
  nonisolated(unsafe) static var batchTime: CFTimeInterval = 0
  nonisolated(unsafe) static var syncLayouts = 0

  // MARK: text drawn

  /// Every row on screen draws its text: one that does not is placed again. With a [reason], what was found is
  /// reported (TextDiagnostics); without one (a relayout just finished: old layouts are expected), only repaired.
  /// Returns how many rows were repaired.
  @discardableResult
  func checkVisibleText(reason: String?) -> Int {
    guard container.window != nil else { return 0 }
    var visible = 0
    var problems: [String: Int] = [:]
    var rows: [[String: Any]] = []
    table.enumerateVisibleViews(with: { v in
      guard let r = v as? MessageRowView else { return }
      visible += 1
      guard let problem = r.textProblem() else { return }
      problems[problem, default: 0] += 1
      if let it = r.item as? MessageItem {
        rows.append(["id": it.message.id, "problem": problem, "fromBot": it.message.fromBot, "inWindow": r.window != nil])
      }
      r.repairText()
    })
    let repaired = problems.values.reduce(0, +)
    if let reason, repaired > 0 {
      TextDiagnostics.shared.report(reason: "check after: \(reason)", window: container.window, chatId: config.map { "\($0.chat.id)" },
                                    visible: visible, problems: problems, rows: rows)
    }
    return repaired
  }

  // MARK: text and menus

  func textActions(for m: Message) -> TextActions {
    let chatId = config?.chat.id ?? m.chatId
    let actions = self.actions
    return TextActions(
      comment: { q in actions.comment(TextComment(chatId: chatId, messageId: m.id, quote: q, text: "", messageDate: m.date, fromBot: m.fromBot)) },
      quote: { q in actions.quote(m, q) })
  }

  func textView(_ textView: NSTextView, doubleClickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
    guard let a = cell.attachment as? FittedImageAttachment,
          let it = items.first(where: { $0.text?.container === textView.textContainer }) else { return }
    actions.openImage(it.message, a.fileId)
  }

  func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
    textView.setSelectedRange(NSRange(location: charIndex, length: 1))
  }

  /// [messageId]'s row scrolled into view, a little below the top (the captures; feature: chats.new_thread).
  func reveal(messageId: Int64) {
    guard let it = items.first(where: { $0.message.id == messageId }) else { return }
    benchScroll(to: table.view.rect(ofRow: it.index).minY - table.contentInsets.top - 60)
  }

  /// [messageId]'s menu as a right-click on its row opens it, and the row (the captures; feature: chats.new_thread).
  func captureMenu(messageId: Int64) -> (NSMenu, NSView)? {
    guard let it = items.first(where: { $0.message.id == messageId }), let row = table.viewNecessary(at: it.index) else { return nil }
    let menu = NSMenu()
    for i in menuItems(for: it) { menu.addItem(i) }
    return (menu, row)
  }

  /// The message's menu, as MessageRow's context menu had it.
  func menuItems(for it: MessageItem) -> [NSMenuItem] {
    let m = it.message
    let a = actions
    var out: [NSMenuItem] = []
    func item(_ title: String, _ run: @escaping () -> Void) { out.append(ClosureMenuItem(title, run)) }
    item(String(localized: "Copy")) { Pasteboard.copy(Markdown.words(m.text)) }
    item(String(localized: "Reply")) { a.reply(m) }
    if m.fromBot, m.id > 0, !m.text.isEmpty {
      let idle = ReadAloud.shared.phase(of: m) == .idle
      let backend = store.backend
      item(idle ? String(localized: "Read Aloud") : String(localized: "Stop Reading")) { if idle { ReadAloud.shared.start(m, backend: backend) } else { ReadAloud.shared.stop() } }
    }
    if m.id > 0 {
      item(String(localized: "Forward…")) { NotificationCenter.default.post(name: .suslikForward, object: m) }
      let store = self.store
      // feature: chats.new_thread
      // This message and what follows it, in a new chat that opens once the server has made it (offline: says so; a
      // second click while it runs does nothing).
      item(NewThreadMenu.title) { ChatListController.continueInNewChat(m, store: store) }
      out.append(.separator())
      item(m.favourite ? String(localized: "Remove from Favourites") : String(localized: "Add to Favourites")) { Task { await store.setFavourite(m, !m.favourite) } }
      if m.fromBot, store.finishedRun(chatId: m.chatId, messageId: m.id) != nil {
        item(String(localized: "Show Steps")) { [weak it] in it?.model.stepsOpen = true }
      }
      // feature: chat.export
      // This message alone, as Markdown or as a picture of it, through a save panel (Android's and the iPhone's Export).
      if !m.text.isEmpty { out.append(MessageExportMac.menuItem(m, chat: config?.chat.displayTitle)) }
      if !environment.messageActions.isEmpty {
        out.append(.separator())
        for x in environment.messageActions { item(x.title) { x.run(m) } }
      }
      out.append(.separator())
      item(String(localized: "Select Messages")) { a.select(m) }
      item(String(localized: "Delete…")) { a.delete(m) }
    }
    return out
  }
}

extension ChatListController {
  // feature: chats.new_thread
  /// Continue in New Chat from [m]; the new chat opens when the server has made it.
  static func continueInNewChat(_ m: Message, store: Store) {
    Task {
      if let id = await store.startNewThread(from: m) { NotificationCenter.default.post(name: .suslikShow, object: "open:\(id)") }
    }
  }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
  private let run: () -> Void
  init(_ title: String, _ run: @escaping () -> Void) {
    self.run = run
    super.init(title: title, action: #selector(fire), keyEquivalent: "")
    target = self
  }
  required init(coder: NSCoder) { fatalError() }
  @objc private func fire() { run() }
}
