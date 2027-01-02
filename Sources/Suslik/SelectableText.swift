import AppKit
import Quartz
import SwiftUI
import SuslikKit
import SuslikUI

/// What a text selection in a message can be used for (set by the chat, read by every text block in its messages).
struct TextActions {
  /// "Comment…" on the selected fragment.
  var comment: (_ quote: String) -> Void = { _ in }
  /// "Reply with Quote": the fragment goes into the reply bar.
  var quote: (_ quote: String) -> Void = { _ in }
}

private struct TextActionsKey: EnvironmentKey { nonisolated(unsafe) static let defaultValue: TextActions? = nil }
extension EnvironmentValues {
  var textActions: TextActions? {
    get { self[TextActionsKey.self] }
    set { self[TextActionsKey.self] = newValue }
  }
}

// feature: chat.selection.text
/// Message text drawn by AppKit's text view, as in Mail and Notes: real selection (drag, double-click a word, ⌘A in the
/// block), the system's menu for it (Copy, Look Up, Translate, Share, Services) and Suslik's own Comment… and Reply with
/// Quote (owner: "I don't see all the possibilities when I select the text, so I can comment parts").
struct SelectableText: NSViewRepresentable {
  let text: AttributedString
  var font: NSFont = .preferredFont(forTextStyle: .body)
  var color: NSColor = .labelColor
  /// A list marker ("•", "3.") drawn before the text with a hanging indent, so wrapped lines align under the text.
  var marker: String? = nil
  /// Web links after a sentence are drawn as sources' chips (an answer's text).
  var sources = false
  @Environment(\.textActions) private var actions
  @Environment(\.openURL) private var openURL
  /// View ▸ Bigger / Smaller and pinching in the chat (TextSize.swift).
  @Environment(\.chatTextScale) private var scale

  func makeNSView(context: Context) -> MessageTextView { SelectableText.makeView() }

  /// A text view that draws with the text system its size is measured with (`measure`: TextKit 1), all of its text
  /// laid out whether or not it is in view yet. Born with TextKit 2 (which lays out only what its viewport shows), a
  /// note's whole body was blank above its code block on macOS 26.7, in every look and size (Looks run 43949826956,
  /// 30-note), though the same page drew on macOS 27.
  static func makeView() -> MessageTextView {
    let storage = NSTextStorage()
    let layout = MentionLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 0, height: TextLayout.unbounded))
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    let v = MessageTextView(frame: .zero, textContainer: container)
    v.ownStorage = storage
    SelectableText.configure(v)
    return v
  }

  /// A read-only, selectable, transparent text view that sizes to its text.
  static func configure(_ v: MessageTextView) {
    v.isEditable = false
    v.isSelectable = true
    v.isRichText = true
    v.importsGraphics = false
    v.drawsBackground = false
    v.textContainerInset = .zero
    v.textContainer?.lineFragmentPadding = 0
    v.textContainer?.widthTracksTextView = true
    v.isVerticallyResizable = false
    v.isHorizontallyResizable = false
    v.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
    v.setContentHuggingPriority(.defaultLow, for: .horizontal)
    v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  }

  func updateNSView(_ v: MessageTextView, context: Context) {
    let f = scale == 1 ? font : NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale) ?? font
    let s = SelectableText.attributed(text, font: f, color: color, marker: marker, sources: sources)
    if v.textStorage?.isEqual(to: s) != true { v.textStorage?.setAttributedString(s) }
    v.actions = actions
    v.open = { url in openURL(url) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView v: MessageTextView, context: Context) -> CGSize? {
    SelectableText.fit(v, proposal: proposal)
  }

  /// As wide as the text needs (a short message is a short bubble), never wider than offered; as tall as laid out.
  static func fit(_ v: MessageTextView, proposal: ProposedViewSize) -> CGSize? {
    guard let storage = v.textStorage else { return nil }
    let width = proposal.width.map { $0.isFinite ? $0 : 10_000 } ?? 10_000
    // Measured on a copy: SwiftUI asks at several trial widths, and resizing the visible text for each left it wrapped
    // at whichever came last (lines past the bubble's edge, a bubble far too tall: owner). The view wraps
    // at its real width in MessageTextView.setFrameSize.
    let used = SelectableText.measure(storage, width: width)
    return CGSize(width: min(width, ceil(used.width) + 1), height: ceil(used.height))
  }

  /// The laid-out size of [text] at [width] (cached: scrolling asks again and again for the same sizes).
  nonisolated static func measure(_ text: NSAttributedString, width: CGFloat) -> CGSize {
    // Pictures change the height when they load, not the text: those are measured every time.
    let cacheable = !text.string.contains("\u{FFFC}")
    let key = "\(text.string.hashValue)|\(text.length)|\(Int(width))" as NSString
    if cacheable, let hit = sizes.object(forKey: key) { return hit.sizeValue }
    let storage = NSTextStorage(attributedString: text)
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: width, height: TextLayout.unbounded))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
    let size = layout.usedRect(for: container).size
    if cacheable { sizes.setObject(NSValue(size: size), forKey: key) }
    return size
  }

  nonisolated(unsafe) private static let sizes: NSCache<NSString, NSValue> = { let c = NSCache<NSString, NSValue>(); c.countLimit = 4000; return c }()

  /// SwiftUI's styled text (bold, italic, code, strikethrough, links) as AppKit attributes at [font]; [marker] ("•",
  /// "3.") with a hanging indent as wide as [markerWidthOf] (the widest marker of its list) needs.
  nonisolated static func attributed(_ text: AttributedString, font: NSFont, color: NSColor, marker: String? = nil, markerWidthOf: String? = nil,
                         paragraph: NSMutableParagraphStyle? = nil, sources: Bool = false) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let para = paragraph ?? NSMutableParagraphStyle()
    if paragraph == nil { para.lineSpacing = 2 }
    if let marker {
      let widest = markerWidthOf ?? marker
      let indent = para.firstLineHeadIndent + max(18, ceil((widest as NSString).size(withAttributes: [.font: font]).width) + 8)
      para.headIndent = indent
      para.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
      out.append(NSAttributedString(string: marker + "\t", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: para]))
    }
    let pills = sources ? Markdown.pills(text) : []
    for run in text.runs {
      // feature: chat.sources
      if let p = pills.first(where: { $0.range.contains(run.range.lowerBound) }) {
        if p.range.lowerBound == run.range.lowerBound { out.append(SourceLook.text(p.pill, font: font, paragraph: para)) }
        continue
      }
      var f = font
      var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color, .paragraphStyle: para]
      if let intent = run.inlinePresentationIntent {
        var traits: NSFontDescriptor.SymbolicTraits = []
        if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
        if intent.contains(.emphasized) { traits.insert(.italic) }
        if intent.contains(.code) {
          f = .monospacedSystemFont(ofSize: font.pointSize * 0.94, weight: .regular)
          attrs[.backgroundColor] = NSColor.quaternaryLabelColor.withAlphaComponent(0.25)
        }
        if !traits.isEmpty { f = NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)), size: f.pointSize) ?? f }
        if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      }
      if let c = run.swiftUI.foregroundColor { attrs[.foregroundColor] = NSColor(c) }
      if let link = run.link { attrs[.link] = link }
      attrs[.font] = f
      out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attrs))
    }
    return out
  }
}

extension View {
  /// A card's text in this view drawn by `SelectableText`, as a message's text is (CardText): wherever a
  /// `CardView` shows on the Mac (CardTextSelectionGuardTests).
  func selectableCardText() -> some View {
    environment(\.selectableText) { AnyView(SelectableText(text: $0, color: .secondaryLabelColor)) }
  }
}

final class MessageTextView: NSTextView {
  /// Quick Look belongs to the file that was clicked, never to the message text. NSTextView offers to control the
  /// shared Quick Look panel with the link it has selected; a message's text view sits in the responder chain, so
  /// clicking a PDF under the bot's reply showed the reply's "suslik://meeting/…" link instead of the PDF
  /// (owner).
  override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { false }

  /// A click on a mention in his own message opens what it names (MentionLook.link).
  override func mouseDown(with event: NSEvent) {
    // feature: chat.markdown
    // A drawing: a click on a link in it opens the link, a double click the drawing itself (as a picture's does).
    if let (source, drawing, p) = drawing(at: convert(event.locationInWindow, from: nil)) {
      if event.clickCount == 1, let url = drawing.link(at: p, slack: 2) {
        if let open { open(url) } else { Platform.open(url) }
        return
      }
      if event.clickCount == 2, !drawing.isEmpty { DrawingWindow.open(source); return }
    }
    if event.clickCount == 1, let url = mentionLink(at: convert(event.locationInWindow, from: nil)) {
      if let open { open(url) } else { Platform.open(url) }
      return
    }
    super.mouseDown(with: event)
  }

  /// The drawing under a point of this view, and the point in it.
  func drawing(at p: NSPoint) -> (source: DrawingSource, drawing: Drawing, point: CGPoint)? {
    guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
    let pt = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
    let g = lm.glyphIndex(for: pt, in: tc)
    guard let a = ts.attribute(.attachment, at: lm.characterIndexForGlyph(at: g), effectiveRange: nil) as? DrawingAttachment else { return nil }
    let box = lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc)
    let size = lm.attachmentSize(forGlyphAt: g)
    guard size.width > 0, box.contains(pt) else { return nil }
    let d = a.drawing(width: size.width)
    return (a.source, d, CGPoint(x: pt.x - box.minX, y: pt.y - box.minY))
  }

  /// A site's icon arrived: the chips waiting for it are drawn again.
  @objc private func siteIconArrived(_ n: Notification) {
    guard let storage = textStorage, let host = n.object as? String else { return }
    storage.enumerateAttribute(SourceLook.key, in: NSRange(location: 0, length: storage.length)) { v, _, stop in
      if (v as? SourceLook.Box)?.pill.host == host { needsDisplay = true; stop.pointee = true }
    }
  }

  /// The mention under a point of this view, if any.
  func mentionLink(at p: NSPoint) -> URL? {
    guard let lm = layoutManager, let tc = textContainer, let ts = textStorage, ts.length > 0 else { return nil }
    let pt = NSPoint(x: p.x - textContainerOrigin.x, y: p.y - textContainerOrigin.y)
    let g = lm.glyphIndex(for: pt, in: tc)
    guard lm.boundingRect(forGlyphRange: NSRange(location: g, length: 1), in: tc).contains(pt) else { return nil }
    return ts.attribute(MentionLook.link, at: lm.characterIndexForGlyph(at: g), effectiveRange: nil) as? URL
  }

  /// Wraps at the width SwiftUI finally gave the view.
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if let c = textContainer, abs(c.containerSize.width - newSize.width) > 0.5 {
      c.containerSize = NSSize(width: newSize.width, height: TextLayout.unbounded)
    }
  }

  /// The text system made for this view (SelectableText.makeView): the storage owns the rest, and a text view made
  /// around a container does not keep it alive.
  var ownStorage: NSTextStorage?
  var actions: TextActions?
  var open: ((URL) -> Void)?
  /// The message's own menu (Copy, Reply, Forward…), after the text's items (the chat list's rows).
  var messageMenu: (() -> [NSMenuItem])?
  /// The file behind an inline picture (its file id), downloaded: for Show in Finder and Save As… on a right-click.
  var fileURL: ((String) async -> URL?)?
  private var imageAtClick: String?
  /// Drops go to the chat around the text (files onto the chat), not into the text.
  var refusesDrops = false

  override func updateDragTypeRegistration() {
    if refusesDrops { unregisterDraggedTypes() } else { super.updateDragTypeRegistration() }
  }

  /// The layout this view shows (the chat list's rows: made off the main thread, adopted as it is).
  /// Held strongly: a text view does not keep its own text system alive.
  private(set) var adopted: TextLayout?
  /// The layout [adopted] was copied from, when another row on screen already showed it (see adopt).
  private(set) weak var adoptedSource: TextLayout?
  /// Inside adopt: AppKit taking the container away is then expected.
  private var swapping = false

  /// Whether this view is drawing [layout] right now (its container, the container pointing back at it).
  func shows(_ layout: TextLayout) -> Bool {
    guard let a = adopted, a === layout || adoptedSource === layout else { return false }
    return holdsAdopted
  }

  /// The adopted layout's container is this view's, and it knows it.
  var holdsAdopted: Bool {
    guard let a = adopted else { return false }
    return super.textContainer === a.container && a.container.textView === self
  }

  /// Shows [layout]'s text system: its container becomes this view's (nothing is laid out again), the one shown before
  /// is let go for whichever row shows it next.
  ///
  /// The blank chat (owner, "still bug!!!"): a text view is born with a text system of its own (TextKit 2).
  /// When its container was swapped for the layout's, that original container was released through the autorelease
  /// pool, and `-[NSTextContainer dealloc]` then cleared the *text view's* container, which by then was the adopted
  /// one. The view drew nothing; every later adopt of the same layout returned early ("already adopted"), so it stayed
  /// blank until the row was reused. Now the original container is detached before the swap, the container is never
  /// taken away from an adopted view outside adopt (textContainer below), and "already adopted" checks what the view
  /// really holds.
  func adopt(_ layout: TextLayout) {
    if shows(layout) { return }
    swapping = true
    defer { swapping = false }
    clearSelection()
    // Our own text system (TextKit 2, made with the view) or an older layout: let go of it so that, when it goes away,
    // it has no text view to clear.
    if let current = super.textContainer, current !== layout.container, current.textView === self { current.textView = nil }
    if let old = adopted, old.container.textView === self { old.container.textView = nil }
    var shown = layout
    adoptedSource = nil
    if let other = layout.container.textView as? MessageTextView, other !== self {
      if other.isOnScreen {
        // Another row on screen shows this layout: taking its container would leave that row blank. Ours is a copy.
        TextDiagnostics.shared.note("copy layout: another visible text view holds it")
        shown = layout.copy()
        adoptedSource = layout
      } else {
        // A row waiting to be reused: this one takes it over.
        other.adopted = nil
        other.adoptedSource = nil
      }
    }
    adopted = shown
    shown.container.textView = self
    if super.textContainer !== shown.container { super.textContainer = shown.container }
    // Editable, selectable, background and link looks belong to the text system: set again for the adopted one.
    isEditable = false
    isSelectable = true
    isRichText = true
    importsGraphics = false
    drawsBackground = false
    linkTextAttributes = MessageTextView.linkLook(onBubble: !shown.spec.fromBot)
    needsDisplay = true
  }

  /// How a link is drawn: in the accent colour in a reply; white and underlined in his own bubble, which is the accent
  /// colour itself (a link he sent was blue on blue: two blank lines in the bubble, Looks run 43953860867,
  /// 44-long-message).
  static func linkLook(onBubble: Bool) -> [NSAttributedString.Key: Any] {
    onBubble ? [.foregroundColor: NSColor.white, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
             : [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
  }

  /// A selection made in the text shown before: cleared now on screen, or once back in a window. Only an actual
  /// selection, and only on screen: clearing posts an accessibility notification that asks the table for this row, and
  /// a row being placed while the table has no rows yet crashed the app (NSTableViewCellMockElement: index 0 beyond
  /// bounds for empty array, 0.1.88).
  private func clearSelection() {
    guard selectedRange().length > 0 else { selectionIsStale = false; return }
    if window != nil {
      selectionIsStale = false
      setSelectedRange(NSRange(location: 0, length: 0))
    } else {
      selectionIsStale = true
    }
  }
  private var selectionIsStale = false

  /// In a window and not hidden: what the user sees.
  var isOnScreen: Bool { window != nil && !isHiddenOrHasHiddenAncestor }

  /// AppKit takes a text view's container away when that container goes away or another view takes it: for an adopted
  /// layout outside adopt, refused (the container is alive: [adopted] holds it).
  override var textContainer: NSTextContainer? {
    get { super.textContainer }
    set {
      if newValue == nil, !swapping, let a = adopted, super.textContainer === a.container {
        TextDiagnostics.shared.refused()
        return
      }
      super.textContainer = newValue
    }
  }

  /// A last check before drawing: an adopted layout this view no longer holds is taken back (and reported).
  override func viewWillDraw() {
    if adopted != nil, !holdsAdopted { repair("viewWillDraw") }
    super.viewWillDraw()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    NotificationCenter.default.removeObserver(self, name: SiteIcons.arrived, object: nil)
    guard window != nil else { return }
    NotificationCenter.default.addObserver(self, selector: #selector(siteIconArrived), name: SiteIcons.arrived, object: nil)
    if adopted != nil, !holdsAdopted { repair("viewDidMoveToWindow") }
    if selectionIsStale { clearSelection() }
  }

  private func repair(_ when: String) {
    guard let a = adopted else { return }
    TextDiagnostics.shared.lost(self, when: when)
    swapping = true
    defer { swapping = false }
    if let other = a.container.textView, other !== self { (other as? MessageTextView)?.adopted = nil }
    a.container.textView = self
    if super.textContainer !== a.container { super.textContainer = a.container }
    needsDisplay = true
  }

  /// For tests: what AppKit's container teardown does.
  func dropContainerForTesting() { super.textContainer = nil }

  /// What is selected, as plain text (Copy, Comment…, Reply with Quote).
  var selected: String {
    selectedRanges.map { plainText($0.rangeValue) }.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// [range] of the text as plain text. A table's cells are paragraphs of their own: the cells of a row are joined by
  /// tabs and the rows by line breaks, as Numbers and a spreadsheet take them, and a selection ending with a cell does
  /// not end with its break.
  func plainText(_ range: NSRange) -> String {
    guard let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return "" }
    let s = storage.string as NSString
    let end = NSMaxRange(range)
    var out = ""
    var i = range.location
    while i < end {
      let paragraph = s.paragraphRange(for: NSRange(location: i, length: 0))
      let stop = min(NSMaxRange(paragraph), end)
      var piece = MessageTextView.words(storage, NSRange(location: i, length: stop - i))
      if stop == NSMaxRange(paragraph), piece.hasSuffix("\n"), let cell = MessageTextView.cell(storage, at: paragraph.location) {
        piece.removeLast()
        if stop < end {
          let next = MessageTextView.cell(storage, at: stop)
          piece += next?.table === cell.table && next?.startingRow == cell.startingRow ? "\t" : "\n"
        }
      }
      out += piece
      i = stop
    }
    return out
  }

  /// The characters of [range] as words: a drawing is its title in brackets, a source's chip the link's own words.
  private static func words(_ storage: NSTextStorage, _ range: NSRange) -> String {
    let s = storage.string as NSString
    var out = ""
    storage.enumerateAttributes(in: range) { a, r, _ in
      if let d = a[.attachment] as? DrawingAttachment { out += d.source.words; return }
      if let b = a[SourceLook.key] as? SourceLook.Box {
        // The whole chip at its first part inside the selection.
        let before = r.location > range.location ? storage.attribute(SourceLook.key, at: r.location - 1, effectiveRange: nil) as? SourceLook.Box : nil
        if before !== b { out += b.pill.words }
        return
      }
      out += s.substring(with: r)
    }
    return out
  }

  /// The table cell the paragraph at [i] is, if it is one.
  private static func cell(_ storage: NSTextStorage, at i: Int) -> NSTextTableBlock? {
    guard i < storage.length else { return nil }
    return (storage.attribute(.paragraphStyle, at: i, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock
  }

  /// Copy (and Services, Share, a drag of the selection) take the selection's plain text as [selected] reads it; rich
  /// text keeps the table as a table.
  override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    guard type == .string, selectedRange().length > 0 else { return super.writeSelection(to: pboard, type: type) }
    return pboard.setString(selected, forType: .string)
  }

  @objc private func showImageInFinder() {
    guard let id = imageAtClick, let fileURL else { return }
    Task { @MainActor in if let u = await fileURL(id) { FileActions.showInFinder([u]) } else { NSSound.beep() } }
  }

  @objc private func saveImageAs() {
    guard let id = imageAtClick, let fileURL else { return }
    Task { @MainActor in if let u = await fileURL(id) { FileActions.saveAs([u]) } else { NSSound.beep() } }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    // Only reading actions: a message is not edited here.
    for item in menu.items where [#selector(cut(_:)), #selector(paste(_:)), #selector(delete(_:))].contains(item.action) { menu.removeItem(item) }
    // Right-click in a code block: copy the whole block.
    codeAtClick = nil
    if let storage = textStorage, storage.length > 0 {
      let i = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
      var range = NSRange()
      if i < storage.length, storage.attribute(.suslikCode, at: i, effectiveRange: &range) != nil {
        codeAtClick = (storage.string as NSString).substring(with: range)
        let item = NSMenuItem(title: "Copy Code", action: #selector(copyCode), keyEquivalent: "")
        item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        item.target = self
        menu.insertItem(item, at: 0)
        let window = NSMenuItem(title: "Open in Window", action: #selector(openCodeWindow), keyEquivalent: "")
        window.image = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        window.target = self
        codeLanguage = storage.attribute(.suslikCode, at: i, effectiveRange: nil) as? String ?? ""
        menu.insertItem(window, at: 1)
        menu.insertItem(.separator(), at: 2)
      }
      // Right-click on a picture: show it in the Finder (saved to Downloads) or save it where he says.
      imageAtClick = nil
      if i < storage.length, fileURL != nil, let a = storage.attribute(.attachment, at: i, effectiveRange: nil) as? FittedImageAttachment, !a.fileId.isEmpty {
        imageAtClick = a.fileId
        let show = NSMenuItem(title: String(localized: "Show in Finder"), action: #selector(showImageInFinder), keyEquivalent: "")
        show.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        show.target = self
        let save = NSMenuItem(title: String(localized: "Save As…"), action: #selector(saveImageAs), keyEquivalent: "")
        save.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
        save.target = self
        menu.insertItem(show, at: 0)
        menu.insertItem(save, at: 1)
        menu.insertItem(.separator(), at: 2)
      }
      // Right-click on a drawing: as a picture on the pasteboard or in a file, or looked at closely.
      drawingAtClick = nil
      if let (source, drawing, _) = drawing(at: convert(event.locationInWindow, from: nil)), !drawing.isEmpty {
        drawingAtClick = (source, drawing)
        let items = [(String(localized: "Copy Picture"), "doc.on.doc", #selector(copyDrawing)),
                     (String(localized: "Save Picture As…"), "square.and.arrow.down", #selector(saveDrawing)),
                     (String(localized: "Open in Window"), "macwindow", #selector(openDrawing))]
        for (n, i) in items.enumerated() {
          let item = NSMenuItem(title: i.0, action: i.2, keyEquivalent: "")
          item.image = NSImage(systemSymbolName: i.1, accessibilityDescription: nil)
          item.target = self
          menu.insertItem(item, at: n)
        }
        menu.insertItem(.separator(), at: items.count)
      }
      // Right-click in a table: copy it as Markdown, or open it whole.
      tableAtClick = nil
      if i < storage.length, let key = storage.attribute(.suslikTable, at: i, effectiveRange: nil) as? String, let t = DocumentLinks.tables[key] {
        tableAtClick = t
        let copy = NSMenuItem(title: "Copy Table as Markdown", action: #selector(copyTable), keyEquivalent: "")
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        copy.target = self
        let open = NSMenuItem(title: "Open Table", action: #selector(openTable), keyEquivalent: "")
        open.image = NSImage(systemSymbolName: "tablecells", accessibilityDescription: nil)
        open.target = self
        menu.insertItem(copy, at: 0)
        menu.insertItem(open, at: 1)
        menu.insertItem(.separator(), at: 2)
      }
    }
    if let messageMenu {
      let items = messageMenu()
      if !items.isEmpty {
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        for item in items { menu.addItem(item) }
      }
    }
    if !selected.isEmpty, actions != nil {
      let comment = NSMenuItem(title: String(localized: "Comment…"), action: #selector(commentOnSelection), keyEquivalent: "")
      comment.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
      comment.target = self
      let quote = NSMenuItem(title: String(localized: "Reply with Quote"), action: #selector(replyWithQuote), keyEquivalent: "")
      quote.image = NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil)
      quote.target = self
      menu.insertItem(comment, at: 0)
      menu.insertItem(quote, at: 1)
      menu.insertItem(.separator(), at: 2)
    }
    return menu
  }

  /// Quote bars and dividers of a MessageDocument, drawn behind its text.
  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    guard let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
    let all = NSRange(location: 0, length: storage.length)
    storage.enumerateAttribute(.suslikQuote, in: all) { value, range, _ in
      guard value != nil else { return }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      let r = layout.boundingRect(forGlyphRange: glyphs, in: container)
      NSColor.controlAccentColor.withAlphaComponent(0.6).setFill()
      NSBezierPath(roundedRect: NSRect(x: 0, y: r.minY + 2, width: 3, height: max(0, r.height - 4)), xRadius: 1.5, yRadius: 1.5).fill()
    }
    storage.enumerateAttribute(.suslikRule, in: all) { value, range, _ in
      guard value != nil else { return }
      let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
      let r = layout.boundingRect(forGlyphRange: glyphs, in: container)
      NSColor.separatorColor.setFill()
      NSRect(x: 0, y: r.midY, width: container.size.width, height: 1).fill()
    }
  }

  /// The code block under the pointer, for "Copy Code".
  private var codeAtClick: String?

  @objc private func copyCode() {
    guard let code = codeAtClick else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(code, forType: .string)
  }

  /// The drawing under the pointer, for its menu.
  private var drawingAtClick: (source: DrawingSource, drawing: Drawing)?
  @objc private func copyDrawing() {
    if let png = drawingAtClick?.drawing.png(palette: .app(effectiveAppearance)) { Platform.copyPicture(png) }
  }
  @objc private func saveDrawing() {
    guard let d = drawingAtClick?.drawing, let png = d.png(palette: .app(effectiveAppearance)),
          let file = MessageExport.write(png, named: d.fileName) else { NSSound.beep(); return }
    FileActions.saveAs([file])
  }
  @objc private func openDrawing() { if let d = drawingAtClick { DrawingWindow.open(d.source) } }

  private var codeLanguage = ""
  private var tableAtClick: MarkdownTable?
  @objc private func openCodeWindow() { if let c = codeAtClick { CodeWindow.open(language: codeLanguage == "code" ? "" : codeLanguage, code: c) } }
  @objc private func copyTable() { if let t = tableAtClick { Pasteboard.copy(t.markdown) } }
  @objc private func openTable() { if let t = tableAtClick { TableWindow.open(t) } }

  @objc private func commentOnSelection() { actions?.comment(selected) }
  @objc private func replyWithQuote() { actions?.quote(selected) }

  override func clicked(onLink link: Any, at charIndex: Int) {
    // Open Table and Open in Window: the message's own links, not the web's.
    if let url = link as? URL, DocumentLinks.open(url) { return }
    if let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)), let open { open(url) } else { super.clicked(onLink: link, at: charIndex) }
  }

  // The chat scrolls, not the text: wheel events go to the enclosing scroll view.
  override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
