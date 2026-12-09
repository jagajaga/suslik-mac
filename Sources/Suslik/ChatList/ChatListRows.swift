import AppKit
import SwiftUI
import TGUIKit
import SuslikKit

/// Where everything of a message row goes, worked out once per width (the row view only places it).
struct RowGeometry {
  var height: CGFloat = 1
  var day: NSRect?
  var unread: NSRect?
  /// The message itself (what is highlighted, what the checkbox is centred on).
  var zone: NSRect = .zero
  var mark: NSRect?
  var top: NSRect?
  var bubble: NSRect?
  var text: NSRect?
  var bottom: NSRect?
}

/// The list's measures, as the SwiftUI list had them: 860 wide at most, centred, 24 on each side.
struct ListMetrics {
  static let maxWidth: CGFloat = 860
  static let side: CGFloat = 24
  /// Between messages: 8 above each and 6 under it (14, as the SwiftUI list's spacing), so a highlight 6 around the
  /// message fits inside its own row.
  static let gapAbove: CGFloat = 8
  static let gapBelow: CGFloat = 6
  static let partSpacing: CGFloat = 6
  static let entrySpacing: CGFloat = 14
  /// SwiftUI's HStack spacing between a message's column and the Spacer beside it.
  static let stackSpacing: CGFloat = 8
  static let markWidth: CGFloat = 22
  static let markSpacing: CGFloat = 12
  static let bubblePadX: CGFloat = 14
  static let bubblePadY: CGFloat = 9

  let rowWidth: CGFloat
  let selecting: Bool

  var contentWidth: CGFloat { max(120, min(ListMetrics.maxWidth, rowWidth) - 2 * ListMetrics.side) }
  var contentX: CGFloat { max(0, (rowWidth - min(ListMetrics.maxWidth, rowWidth)) / 2) + ListMetrics.side }
  var markOffset: CGFloat { selecting ? ListMetrics.markWidth + ListMetrics.markSpacing : 0 }
  var zoneX: CGFloat { contentX + markOffset }
  var zoneWidth: CGFloat { contentWidth - markOffset }

  /// The width a message's text is laid out at: the bot's column, or the widest the owner's bubble text may be.
  func textWidth(fromBot: Bool) -> CGFloat {
    fromBot ? max(40, zoneWidth - ListMetrics.stackSpacing)
            : max(40, min(620, zoneWidth - 80 - ListMetrics.stackSpacing) - 2 * ListMetrics.bubblePadX)
  }

  nonisolated(unsafe) static let captionFont: NSFont = {
    let c = NSFont.preferredFont(forTextStyle: .caption1)
    return NSFont(descriptor: c.fontDescriptor.withSymbolicTraits(.bold), size: c.pointSize) ?? c
  }()
  static let captionLine: CGFloat = ceil(NSLayoutManager().defaultLineHeight(for: captionFont))
}

// MARK: items

/// One timeline entry: a message with the day line and "New Messages" above it.
final class MessageItem: TableRowItem {
  var entry: TimelineEntry
  let model: RowModel
  weak var list: ChatListController?
  /// The text as last laid out (for the width and text size it was made for).
  var text: TextLayout?
  var geometry = RowGeometry()
  /// Heights the SwiftUI parts reported, when they differ from what was measured.
  var reported: [RowEdge: CGFloat] = [:]
  /// A text layout being made off the main thread, and whether another is wanted after it.
  var building = false
  var rebuild = false
  /// How many times this row's text was laid out (the tests check the cache).
  var layouts = 0

  init(entry: TimelineEntry, model: RowModel) {
    self.entry = entry
    self.model = model
    super.init(NSSize(width: 0, height: 1), stableId: AnyHashable(entry.id))
  }

  var message: Message { entry.message }
  override var height: CGFloat { geometry.height }
  override var backdorColor: NSColor { .clear }
  override var borderColor: NSColor { .clear }
  override func viewClass() -> AnyClass { MessageRowView.self }
  override var accessibilityLabel: String? { message.text }

  override func makeSize(_ width: CGFloat, oldWidth: CGFloat) -> Bool {
    let before = geometry.height
    let me = Unchecked(self)
    MainActor.assumeIsolated { me.value.list?.layout(me.value, width: width) }
    _ = super.makeSize(width, oldWidth: oldWidth)
    return before != geometry.height
  }
}

/// The top of the list: "Load earlier messages" (or its spinner) when there are, else the list's top padding.
final class TopItem: TableRowItem {
  enum State: Equatable { case none, button, loading }
  var state: State = .none
  weak var list: ChatListController?
  override var height: CGFloat { state == .none ? 16 - ListMetrics.gapAbove : 16 + 22 + ListMetrics.entrySpacing - ListMetrics.gapAbove }
  override var backdorColor: NSColor { .clear }
  override func viewClass() -> AnyClass { TopRowView.self }
}

/// The end of the list: the bot's background tasks at work and its "Thinking…" while it works, and the list's bottom
/// padding.
final class BottomItem: TableRowItem {
  var activity: Activity?
  /// Running background tasks (feature: chat.background_work).
  var background: [BackgroundWork] = []
  weak var store: Store?
  var thinkingHeight: CGFloat = 0
  /// The height the cards last reported on screen (an opened step list is taller than the measured, closed card).
  var reportedHeight: CGFloat?
  var hasCards: Bool { activity != nil || !background.isEmpty }

  /// The cards' height after new steps or cards arrive: the measured (closed) height, but never below what the cards on
  /// screen last reported. Taking the measured one alone shrank an opened step list back to the closed card's height on
  /// every new step, and the list was cut off at its top inside a hard-edged box (owner, "bug").
  static func cardsHeight(measured: CGFloat, reported: CGFloat?) -> CGFloat { max(measured, reported ?? 0) }
  override var height: CGFloat {
    let pad = 16 - ListMetrics.gapBelow
    return !hasCards ? pad : ListMetrics.entrySpacing - ListMetrics.gapBelow + thinkingHeight + 16
  }
  override var backdorColor: NSColor { .clear }
  override func viewClass() -> AnyClass { BottomRowView.self }
}

// MARK: row views

/// A filled shape whose colour follows the appearance and the system accent (the owner's bubble, a highlight, a rule).
final class FillView: NSView {
  var color: NSColor = .controlAccentColor { didSet { needsDisplay = true } }
  var radius: CGFloat = 0 { didSet { layer?.cornerRadius = radius } }
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerCurve = .continuous
  }
  required init?(coder: NSCoder) { fatalError() }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() { layer?.backgroundColor = color.cgColor }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A row view whose content lays out in a top-down coordinate space, outside Telegram's theme.
class ChatRowView: TableRowView {
  /// Everything a row shows lives in here, never directly in the row view. TGUIKit's table has no columns, and AppKit's
  /// default accessibility parent of a row view's direct subview is a cell mock for column 0: asking for it threw
  /// "index 0 beyond bounds for empty array" and crashed the app (2026-11-16: a text view clearing its selection in
  /// 0.1.88; a widget's web view registering with accessibility as it moved into a window in 0.1.92). This container
  /// answers with the row itself, so nothing inside ever asks the table for a cell.
  private var content: RowContentView?

  required init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    // TGUIKit gives rows its own theme's appearance: the chat follows the system's.
    appearance = nil
    let c = RowContentView(frame: bounds)
    c.autoresizingMask = [.width, .height]
    super.addSubview(c)
    content = c
  }
  required init?(coder: NSCoder) { fatalError() }

  override func addSubview(_ view: NSView) {
    if let content, view !== content { content.addSubview(view) } else { super.addSubview(view) }
  }

  override func addSubview(_ view: NSView, positioned place: NSWindow.OrderingMode, relativeTo other: NSView?) {
    if let content, view !== content { content.addSubview(view, positioned: place, relativeTo: other) }
    else { super.addSubview(view, positioned: place, relativeTo: other) }
  }

  /// The content is as large as the row, always. TGUIKit's rows do not resize their subviews (TableRowView sets
  /// autoresizesSubviews to false), so the content kept the size of the first message its row was made for: a row
  /// reused for a longer message, or a window made wider, drew the text past the content's edge, where no press reached
  /// it. The lower part of a long reply (its tables) could not be selected (owner: "I must be able to
  /// select anything").
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if let content, content.frame != bounds { content.frame = bounds }
  }

  /// For tests: the views a row shows.
  var contentSubviews: [NSView] { content?.subviews ?? subviews }
  override var isFlipped: Bool { true }
  override func updateColors() { layer?.backgroundColor = .clear }
}

final class MessageRowView: ChatRowView {
  private let dayLabel = NSTextField(labelWithString: "")
  private let unread = UnreadLineView()
  private let highlight = FillView()
  private let bubble = FillView()
  private let mark = NSImageView()
  /// The message's text (internal: the tests check what it draws).
  let textView = MessageTextView(frame: .zero)
  private var topHost: NSHostingView<RowPartsView>?
  private var bottomHost: NSHostingView<RowPartsView>?
  private weak var shown: MessageItem?
  private var highlighted = false
  /// Time spent placing items in this kind of row (the benchmark reports it): the main thread's own CPU time, so a
  /// busy Mac that takes the core away meanwhile does not count as the row's cost.
  nonisolated(unsafe) static var setupTime: CFTimeInterval = 0
  nonisolated(unsafe) static var setups = 0
  nonisolated(unsafe) static var slowest: CFTimeInterval = 0

  required init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    dayLabel.font = ListMetrics.captionFont
    dayLabel.textColor = .secondaryLabelColor
    dayLabel.alignment = .center
    highlight.radius = 14
    highlight.alphaValue = 0
    bubble.radius = 18
    SelectableText.configure(textView)
    textView.refusesDrops = true
    textView.unregisterDraggedTypes()
    mark.symbolConfiguration = .init(textStyle: .title3)
    for v in [highlight, dayLabel, unread, mark, bubble, textView] as [NSView] { addSubview(v) }
  }
  required init?(coder: NSCoder) { fatalError() }

  /// This thread's CPU time, in seconds.
  static func threadTime() -> CFTimeInterval { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

  override func set(item: TableRowItem, animated: Bool) {
    let start = MessageRowView.threadTime()
    super.set(item: item, animated: animated)
    guard let it = item as? MessageItem else { return }
    if shown !== it {
      shown?.model.hover = false
      shown = it
      highlighted = false
      highlight.layer?.removeAllAnimations()
    }
    place(it)
    let took = MessageRowView.threadTime() - start
    MessageRowView.setupTime += took
    MessageRowView.setups += 1
    MessageRowView.slowest = max(MessageRowView.slowest, took)
  }

  override func updateLayout(size: NSSize, transition: ContainedViewLayoutTransition) {
    super.updateLayout(size: size, transition: transition)
    if let shown { place(shown) }
  }

  private func place(_ it: MessageItem) {
    let g = it.geometry
    let m = it.message
    if let d = g.day, let label = it.entry.day {
      dayLabel.isHidden = false
      if dayLabel.stringValue != label { dayLabel.stringValue = label }
      dayLabel.frame = d
    } else { dayLabel.isHidden = true }
    if let u = g.unread { unread.isHidden = false; unread.frame = u } else { unread.isHidden = true }

    host(&topHost, it, .top, g.top)
    host(&bottomHost, it, .bottom, g.bottom)

    if let t = g.text, let layout = it.text {
      textView.isHidden = false
      textView.adopt(layout)
      if textView.frame != t { textView.frame = t }
      textView.delegate = it.list
      textView.actions = m.id > 0 ? it.list?.textActions(for: m) : nil
      textView.open = it.list?.openURL
      textView.fileURL = { [weak it] id in await it?.list?.fileURL(id) }
      textView.messageMenu = { [weak it] in it.flatMap { $0.list?.menuItems(for: $0) } ?? [] }
    } else {
      textView.isHidden = true
    }
    if let b = g.bubble { bubble.isHidden = false; bubble.frame = b } else { bubble.isHidden = true }
    if let r = g.mark {
      mark.isHidden = false
      mark.frame = r
    } else { mark.isHidden = true }
    highlight.frame = g.zone.insetBy(dx: -6, dy: -6)
    refreshState()
  }

  /// For the capture runs' log: the height the bottom parts want at the width they have.
  var bottomFittingHeight: CGFloat? { bottomHost.flatMap { $0.isHidden ? nil : $0.fittingSize.height } }
  /// Where the parts under the text are, in the row (the card layout tests).
  var bottomFrameForTesting: NSRect? { bottomHost.flatMap { $0.isHidden ? nil : $0.frame } }
  /// The parts under the text (the card tests press on a card's text and buttons).
  var bottomHostForTesting: NSView? { bottomHost.flatMap { $0.isHidden ? nil : $0 } }

  /// What is wrong with the text this row shows, if anything: the row has text to show and its text view is not
  /// drawing it (the blank chat, 2026-11-16). nil: fine, or nothing to show.
  func textProblem() -> String? {
    guard let it = shown, it.geometry.text != nil, let layout = it.text else { return nil }
    if textView.isHidden { return "hidden" }
    guard let a = textView.adopted else { return "adoptedNil" }
    if a !== layout, !textView.shows(layout) { return "staleLayout" }
    if textView.textContainer !== a.container { return "containerMismatch" }
    if a.container.textView !== textView { return "containerHeldElsewhere" }
    if a.storage.length > 0, textView.layoutManager?.numberOfGlyphs ?? 0 == 0 { return "zeroGlyphs" }
    return nil
  }

  /// The row placed again: its text view adopts the item's layout.
  func repairText() { if let shown { place(shown) } }

  private func host(_ host: inout NSHostingView<RowPartsView>?, _ it: MessageItem, _ edge: RowEdge, _ frame: NSRect?) {
    guard let frame else { host?.isHidden = true; return }
    if let h = host {
      if h.rootView.model !== it.model || h.isHidden { h.rootView = RowPartsView(model: it.model, edge: edge) }
      h.isHidden = false
      if h.frame != frame { h.frame = frame }
    } else {
      let h = NSHostingView(rootView: RowPartsView(model: it.model, edge: edge))
      // Placed by the row, not by Auto Layout: no constraints to solve while scrolling.
      h.sizingOptions = []
      h.frame = frame
      addSubview(h)
      host = h
    }
  }

  /// The checkbox and the highlight (Select mode, a jump to this message): no new layout.
  func refreshState() {
    guard let it = shown, let list = it.list else { return }
    if let picked = list.picked {
      let on = picked.contains(it.message.id)
      mark.image = NSImage(systemSymbolName: on ? "checkmark.circle.fill" : "circle", accessibilityDescription: on ? String(localized: "Selected") : String(localized: "Not selected"))
      mark.contentTintColor = on ? .controlAccentColor : .secondaryLabelColor
    }
    let on = list.highlighted == it.message.id
    if on != highlighted {
      highlighted = on
      highlight.color = NSColor.controlAccentColor.withAlphaComponent(0.12)
      if on {
        highlight.layer?.removeAllAnimations()
        highlight.alphaValue = 1
      } else {
        NSAnimationContext.runAnimationGroup { c in
          c.duration = 0.6
          c.timingFunction = CAMediaTimingFunction(name: .easeOut)
          highlight.animator().alphaValue = 0
        }
      }
    }
  }

  // MARK: pointer

  private var tracking: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(t)
    tracking = t
  }
  override func mouseEntered(with event: NSEvent) { shown?.model.hover = true }
  override func mouseExited(with event: NSEvent) { shown?.model.hover = false }

  /// In Select mode a click anywhere on the row picks it; ⌘-click starts Select mode, as in Messages.
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let hit = super.hitTest(point) else { return nil }
    if shown?.list?.picked != nil { return self }
    if NSApp.currentEvent?.type == .leftMouseDown, NSApp.currentEvent?.modifierFlags.contains(.command) == true { return self }
    return hit
  }

  override func mouseDown(with event: NSEvent) {
    guard let it = shown, let list = it.list else { return super.mouseDown(with: event) }
    if event.modifierFlags.contains(.control) { return rightMouseDown(with: event) }
    if list.picked != nil { list.actions.toggle(it.message); return }
    if event.modifierFlags.contains(.command), it.message.id > 0 { list.actions.select(it.message); return }
    super.mouseDown(with: event)
  }

  /// The message's menu, as a Mac menu (Telegram's own menus are drawn by TGUIKit).
  override func rightMouseDown(with event: NSEvent) {
    guard let it = shown, let items = it.list?.menuItems(for: it), !items.isEmpty else { return }
    let menu = NSMenu()
    for i in items { menu.addItem(i) }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }
  override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// "New Messages" between two accent lines.
final class UnreadLineView: NSView {
  /// (Internal: the tests check that the words fit and the lines are as far from them on both sides.)
  let label = NSTextField(labelWithString: String(localized: "New Messages"))
  let left = FillView(), right = FillView()
  override init(frame: NSRect) {
    super.init(frame: frame)
    label.font = ListMetrics.captionFont
    label.alignment = .center
    label.textColor = .controlAccentColor
    left.color = NSColor.controlAccentColor.withAlphaComponent(0.45)
    right.color = NSColor.controlAccentColor.withAlphaComponent(0.45)
    for v in [left, label, right] { addSubview(v) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override var isFlipped: Bool { true }
  override func layout() {
    super.layout()
    // As wide as the cell needs for these words in this font, asked now (the size the label reported for itself was
    // of its first font: the bold caption's last letter was cut), at whole points; the lines 10 from the letters,
    // which the cell draws centred in the label.
    let cell = label.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: bounds.height)).width ?? label.intrinsicContentSize.width
    let w = min(bounds.width, ceil(cell) + 2)
    let x = ((bounds.width - w) / 2).rounded()
    label.frame = NSRect(x: x, y: 0, width: w, height: bounds.height)
    let ink = ceil((label.stringValue as NSString).size(withAttributes: [.font: label.font ?? ListMetrics.captionFont]).width)
    let textMinX = (x + (w - ink) / 2).rounded(), textMaxX = textMinX + ink
    left.frame = NSRect(x: 0, y: floor(bounds.midY), width: max(0, textMinX - 10), height: 1)
    right.frame = NSRect(x: textMaxX + 10, y: floor(bounds.midY), width: max(0, bounds.width - textMaxX - 10), height: 1)
  }
}

final class TopRowView: ChatRowView {
  private let button = NSButton(title: String(localized: "Load earlier messages"), target: nil, action: nil)
  private let spinner = NSProgressIndicator()
  private weak var top: TopItem?

  required init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    button.isBordered = false
    button.contentTintColor = .controlAccentColor
    button.target = self
    button.action = #selector(load)
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    addSubview(button)
    addSubview(spinner)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func set(item: TableRowItem, animated: Bool) {
    super.set(item: item, animated: animated)
    top = item as? TopItem
    let state = top?.state ?? .none
    button.isHidden = state != .button
    if state == .loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    button.sizeToFit()
    button.frame.origin = NSPoint(x: ((bounds.width - button.frame.width) / 2).rounded(), y: 16 + (22 - button.frame.height) / 2)
    spinner.sizeToFit()
    spinner.frame.origin = NSPoint(x: ((bounds.width - spinner.frame.width) / 2).rounded(), y: 16 + (22 - spinner.frame.height) / 2)
  }

  @objc private func load() { top?.list?.actions.loadOlder() }
}

final class BottomRowView: ChatRowView {
  private var host: NSHostingView<ThinkingPart>?
  weak var list: ChatListController?
  private weak var shown: BottomItem?

  /// Where the activity card goes: the message column of the row as wide as it is now. Asked again on every layout:
  /// the row is set before it has its final width, and the card stayed at the narrow row's left edge, outside the
  /// column (owner, "bug of elements").
  private func cardFrame(_ b: BottomItem) -> NSRect {
    let m = ListMetrics(rowWidth: bounds.width, selecting: false)
    return NSRect(x: m.contentX, y: ListMetrics.entrySpacing - ListMetrics.gapBelow, width: m.contentWidth, height: b.thinkingHeight)
  }

  override func layout() {
    super.layout()
    placeCard()
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    placeCard()
  }

  private func placeCard() {
    guard let shown, let host, !host.isHidden else { return }
    let f = cardFrame(shown)
    if host.frame != f { host.frame = f }
  }

  /// For tests: where the activity card is.
  var cardFrameForTesting: NSRect? { host.flatMap { $0.isHidden ? nil : $0.frame } }

  override func set(item: TableRowItem, animated: Bool) {
    super.set(item: item, animated: animated)
    guard let b = item as? BottomItem else { return }
    shown = b
    needsLayout = true
    if b.hasCards {
      let frame = cardFrame(b)
      let part = ThinkingPart(activity: b.activity, background: b.background, store: b.store) { [weak b] h in
        guard let b else { return }
        b.reportedHeight = ceil(h)
        guard abs(h - b.thinkingHeight) > 0.5 else { return }
        b.thinkingHeight = ceil(h)
        (b.table?.superview as? ChatListContainer)?.controller?.bottomChanged()
      }
      if let host {
        host.rootView = part
        host.isHidden = false
        host.frame = frame
      } else {
        let h = NSHostingView(rootView: part)
        h.sizingOptions = []
        h.frame = frame
        addSubview(h)
        host = h
      }
    } else {
      host?.isHidden = true
    }
  }
}

/// A chat row's content (see ChatRowView): flipped like the row, and its accessibility parent is the row, never a cell
/// of the column-less table.
final class RowContentView: NSView {
  override var isFlipped: Bool { true }
  override func accessibilityParent() -> Any? { superview }
  override func isAccessibilityElement() -> Bool { false }
}
