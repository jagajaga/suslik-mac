import AppKit
import SwiftUI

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

  func makeNSView(context: Context) -> MessageTextView {
    let v = MessageTextView(frame: .zero)
    v.isEditable = false
    v.isSelectable = true
    v.drawsBackground = false
    v.textContainerInset = .zero
    v.textContainer?.lineFragmentPadding = 0
    v.textContainer?.widthTracksTextView = true
    v.isVerticallyResizable = false
    v.isHorizontallyResizable = false
    v.linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
    v.setContentHuggingPriority(.defaultLow, for: .horizontal)
    v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return v
  }

  func updateNSView(_ v: MessageTextView, context: Context) {
    let s = SelectableText.attributed(text, font: font, color: color, marker: marker)
    if v.textStorage?.isEqual(to: s) != true { v.textStorage?.setAttributedString(s) }
    v.actions = actions
    v.open = { url in openURL(url) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView v: MessageTextView, context: Context) -> CGSize? {
    let width = proposal.width.map { $0.isFinite ? $0 : 10_000 } ?? 10_000
    guard let container = v.textContainer, let layout = v.layoutManager else { return nil }
    container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    // As wide as the text needs (a short message is a short bubble), never wider than offered.
    return CGSize(width: min(width, ceil(used.width) + 1), height: ceil(used.height))
  }

  /// SwiftUI's styled text (bold, italic, code, strikethrough, links) as AppKit attributes at [font].
  static func attributed(_ text: AttributedString, font: NSFont, color: NSColor, marker: String? = nil) -> NSAttributedString {
    let out = NSMutableAttributedString()
    let para = NSMutableParagraphStyle()
    para.lineSpacing = 2
    if let marker {
      let indent = max(18, ceil((marker as NSString).size(withAttributes: [.font: font]).width) + 8)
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
      if let link = run.link { attrs[.link] = link }
      attrs[.font] = f
      out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attrs))
    }
    return out
  }
}

final class MessageTextView: NSTextView {
  var actions: TextActions?
  var open: ((URL) -> Void)?

  private var selected: String {
    guard let s = textStorage?.string as NSString?, selectedRange().length > 0 else { return "" }
    return s.substring(with: selectedRange())
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    // Only reading actions: a message is not edited here.
    for item in menu.items where [#selector(cut(_:)), #selector(paste(_:)), #selector(delete(_:))].contains(item.action) { menu.removeItem(item) }
    if !selected.isEmpty, actions != nil {
      let comment = NSMenuItem(title: "Comment…", action: #selector(commentOnSelection), keyEquivalent: "")
      comment.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: nil)
      comment.target = self
      let quote = NSMenuItem(title: "Reply with Quote", action: #selector(replyWithQuote), keyEquivalent: "")
      quote.image = NSImage(systemSymbolName: "arrowshape.turn.up.left", accessibilityDescription: nil)
      quote.target = self
      menu.insertItem(comment, at: 0)
      menu.insertItem(quote, at: 1)
      menu.insertItem(.separator(), at: 2)
    }
    return menu
  }

  @objc private func commentOnSelection() { actions?.comment(selected) }
  @objc private func replyWithQuote() { actions?.quote(selected) }

  override func clicked(onLink link: Any, at charIndex: Int) {
    if let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)), let open { open(url) } else { super.clicked(onLink: link, at: charIndex) }
  }

  // The chat scrolls, not the text: wheel events go to the enclosing scroll view.
  override func scrollWheel(with event: NSEvent) { nextResponder?.scrollWheel(with: event) }
}
