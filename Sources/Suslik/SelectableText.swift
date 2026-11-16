import AppKit
import SwiftUI
import SuslikKit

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
/// Quote (owner, 2026-11-16: "I don't see all the possibilities when I select the text, so I can comment parts").
struct SelectableText: NSViewRepresentable {
  let text: AttributedString
  var font: NSFont = .preferredFont(forTextStyle: .body)
  var color: NSColor = .labelColor
  /// A list marker ("•", "3.") drawn before the text with a hanging indent, so wrapped lines align under the text.
  var marker: String? = nil
  @Environment(\.textActions) private var actions
  @Environment(\.openURL) private var openURL
  /// View ▸ Bigger / Smaller and pinching in the chat (TextSize.swift).
  @Environment(\.chatTextScale) private var scale

  func makeNSView(context: Context) -> MessageTextView {
    let v = MessageTextView(frame: .zero)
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
    let s = SelectableText.attributed(text, font: f, color: color, marker: marker)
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
    // at whichever came last (lines past the bubble's edge, a bubble far too tall: owner, 2026-11-16). The view wraps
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
                         paragraph: NSMutableParagraphStyle? = nil) -> NSAttributedString {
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
    for run in text.runs {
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

final class MessageTextView: NSTextView {
  /// Wraps at the width SwiftUI finally gave the view.
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    if let c = textContainer, abs(c.containerSize.width - newSize.width) > 0.5 {
      c.containerSize = NSSize(width: newSize.width, height: TextLayout.unbounded)
    }
  }

  var actions: TextActions?
  var open: ((URL) -> Void)?
  /// The message's own menu (Copy, Reply, Forward…), after the text's items (the chat list's rows).
  var messageMenu: (() -> [NSMenuItem])?
  /// Drops go to the chat around the text (files onto the chat), not into the text.
  var refusesDrops = false

  override func updateDragTypeRegistration() {
    if refusesDrops { unregisterDraggedTypes() } else { super.updateDragTypeRegistration() }
  }

  /// The layout this view shows (the chat list's rows: made off the main thread, adopted as it is).
  /// Held strongly: a text view does not keep its own text system alive.
  private(set) var adopted: TextLayout?

  /// Shows [layout]'s text system: its container becomes this view's (nothing is laid out again), the one shown before
  /// is let go for whichever row shows it next.
  func adopt(_ layout: TextLayout) {
    guard adopted !== layout else { return }
    // Only an actual selection is cleared, and only on screen: clearing posts an accessibility notification that asks
    // the table for this row, and a row being placed while the table has no rows yet crashed the app
    // (NSTableViewCellMockElement: index 0 beyond bounds for empty array, 0.1.88).
    if selectedRange().length > 0, window != nil { setSelectedRange(NSRange(location: 0, length: 0)) }
    if let old = adopted, old.container.textView === self { old.container.textView = nil }
    // Another row's view may still hold it (a row waiting to be reused): this one takes it over.
    if let other = layout.container.textView as? MessageTextView, other !== self { other.adopted = nil }
    layout.container.textView = self
    adopted = layout
    // Editable, selectable, background and link looks belong to the text system: set again for the adopted one.
    isEditable = false
    isSelectable = true
    isRichText = true
    importsGraphics = false
    drawsBackground = false
    linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
    needsDisplay = true
  }

  private var selected: String {
    guard let s = textStorage?.string as NSString?, selectedRange().length > 0 else { return "" }
    return s.substring(with: selectedRange())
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
