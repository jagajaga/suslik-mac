import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// The composer's text field with @-mentions (gateway docs/MENTIONS.md): an NSTextView whose mentions are tokens
// (MentionToken over "@label": tinted, the caret steps over them, one Backspace removes one), and the @ picker above it.

// MARK: looks

enum MentionLook {
  /// A rounded fill behind a token, drawn by MentionLayoutManager (TextKit 1 has only square backgrounds).
  static let fill = NSAttributedString.Key("suslik.mentionFill")

  static var composerFont: NSFont { .systemFont(ofSize: NSFont.systemFontSize) }

  /// The composer's own text: label colour, the system font.
  static var base: [NSAttributedString.Key: Any] { [.font: composerFont, .foregroundColor: NSColor.labelColor] }

  /// A token in the composer: accent text on a light accent pill.
  static var composerToken: [NSAttributedString.Key: Any] {
    [.font: composerFont, .foregroundColor: NSColor.controlAccentColor, fill: NSColor.controlAccentColor.withAlphaComponent(0.14)]
  }

  /// A token in the owner's bubble (white on the accent colour): white, semibold, on a lighter pill.
  static func bubbleToken(_ font: NSFont) -> [NSAttributedString.Key: Any] {
    let bold = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.bold), size: font.pointSize) ?? font
    return [.font: bold, .foregroundColor: NSColor.white, fill: NSColor.white.withAlphaComponent(0.22)]
  }

  /// Where a mention in a sent message goes (a URL). Not `.link`: the bubble's links are underlined (linkTextAttributes
  /// apply to every link), a token is not; MessageTextView opens it on a click.
  static let link = NSAttributedString.Key("suslik.mentionLink")

  /// The owner's message: its mentions drawn as tokens that open what they name (person, meeting at the moment, file,
  /// note, chat, folder, inbox item).
  static func styleBubble(_ s: NSMutableAttributedString, message text: String, mentions: [Mention], font: NSFont) {
    let mentionLinks = MentionText.links(mentions, in: text)
    guard !mentionLinks.isEmpty else { return }
    var found: [(NSRange, URL)] = []
    s.enumerateAttribute(.link, in: NSRange(location: 0, length: s.length)) { v, r, _ in
      guard let v else { return }
      let url = (v as? URL) ?? (v as? String).flatMap(URL.init(string:))
      if let url, mentionLinks.contains(url.absoluteString) { found.append((r, url)) }
    }
    for (r, url) in found {
      s.removeAttribute(.link, range: r)
      s.addAttributes(bubbleToken(font), range: r)
      s.addAttributes([link: url, .cursor: NSCursor.pointingHand], range: r)
    }
  }
}

/// Draws `MentionLook.fill` as rounded pills behind the glyphs (a token broken over two lines gets two), and a source's
/// chip behind its words (SourceLook).
final class MentionLayoutManager: NSLayoutManager {
  override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
    super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    guard let storage = textStorage, let container = textContainers.first else { return }
    let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
    storage.enumerateAttribute(MentionLook.fill, in: chars) { v, r, _ in
      guard let color = v as? NSColor else { return }
      let glyphs = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
      color.setFill()
      enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, _ in
        let box = rect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -3, dy: 0)
        NSBezierPath(roundedRect: box, xRadius: min(6, box.height / 2), yRadius: min(6, box.height / 2)).fill()
      }
    }
    // feature: chat.sources
    storage.enumerateAttribute(SourceLook.key, in: chars) { v, part, _ in
      guard let pill = (v as? SourceLook.Box)?.pill else { return }
      // The whole chip, whatever part of it is being drawn.
      var r = NSRange()
      storage.attribute(SourceLook.key, at: part.location, longestEffectiveRange: &r, in: NSRange(location: 0, length: storage.length))
      let glyphs = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
      guard glyphs.length > 1, let font = storage.attribute(.font, at: r.location + 1, effectiveRange: nil) as? NSFont else { return }
      let line = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
      let baseline = line.minY + location(forGlyphAt: glyphs.location + 1).y + origin.y
      let rect = boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
      let size = font.pointSize
      MainActor.assumeIsolated { SourceLook.draw(pill, in: rect, baseline: baseline, size: size) }
    }
  }
}

// MARK: the text view

/// The composer's text view: plain text with mention tokens, a placeholder, and the keys the picker needs.
final class ComposerTextView: NSTextView {
  /// Keys while the picker is open, and Return / ↑ / Tab otherwise; true when handled.
  var command: ((Selector) -> Bool)?
  var placeholder = ""
  var focusChanged: ((Bool) -> Void)?
  static let pasteType = NSPasteboard.PasteboardType("me.jagajaga.suslik.mention-text")
  /// Files and pictures pasted here go to the message's attachments (feature chat.paste).
  var attach: (([URL]) -> Void)?
  /// Files, promised files and pictures dropped here go to them too, not into the text as their paths (chat.attach).
  var drop: (([IncomingFile]) -> Void)? { didSet { updateDragTypeRegistration() } }
  /// What is on the clipboard (tests give their own: an ssh session has no pasteboard).
  var clipboard: () -> PasteContent = { PasteContent.read(.general) }

  /// Paste is offered for pictures and files too (a plain-text view only reads text, so Edit ▸ Paste and ⌘V were off
  /// for a screenshot on the clipboard: owner, "I still can't paste images in chat").
  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
    super.readablePasteboardTypes + [.png, .tiff, .fileURL, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")]
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)), attach != nil, clipboard().attaches { return isEditable }
    return super.validateUserInterfaceItem(item)
  }

  override func doCommand(by selector: Selector) {
    if command?(selector) == true { return }
    super.doCommand(by: selector)
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { focusChanged?(true) }
    return ok
  }

  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { focusChanged?(false) }
    return ok
  }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
    let p = NSAttributedString(string: placeholder, attributes: [.font: MentionLook.composerFont, .foregroundColor: NSColor.placeholderTextColor])
    p.draw(at: NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y))
  }

  // Copy and paste inside the app keep the tokens (a pasteboard type of our own beside the plain text).
  override var writablePasteboardTypes: [NSPasteboard.PasteboardType] { [.string, Self.pasteType] }

  override func writeSelection(to pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
    let sel = selectedRange()
    guard let storage = textStorage, sel.length > 0, NSMaxRange(sel) <= storage.length else { return super.writeSelection(to: pboard, type: type) }
    let part = storage.attributedSubstring(from: sel)
    if type == Self.pasteType {
      let (text, mentions) = MentionText.serialize(part)
      guard let data = try? JSONEncoder().encode(Clip(text: text, mentions: mentions)) else { return false }
      return pboard.setData(data, forType: type)
    }
    return pboard.setString(part.string, forType: .string)
  }

  struct Clip: Codable { var text: String; var mentions: [Mention] }

  // feature: chat.attach
  // A file dropped on the field is attached (a plain-text view would type its path); a text drag still goes in as text.
  override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
    drop == nil ? super.acceptableDragTypes : super.acceptableDragTypes + IncomingFile.dragTypes
  }

  private func takesFiles(_ sender: NSDraggingInfo) -> Bool { drop != nil && IncomingFile.canTake(sender.draggingPasteboard) }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    takesFiles(sender) ? .copy : super.draggingEntered(sender)
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    takesFiles(sender) ? .copy : super.draggingUpdated(sender)
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard takesFiles(sender), let drop else { return super.performDragOperation(sender) }
    let items = IncomingFile.read(sender.draggingPasteboard)
    if !items.isEmpty { drop(items) }
    return !items.isEmpty
  }

  override func paste(_ sender: Any?) {
    let pb = NSPasteboard.general
    if let attach, let urls = clipboard().attachments() { attach(urls); return }
    if let data = pb.data(forType: Self.pasteType), let clip = try? JSONDecoder().decode(Clip.self, from: data),
       let storage = textStorage, !clip.mentions.isEmpty {
      let s = MentionText.attributed(clip.text, mentions: clip.mentions, attributes: MentionLook.base)
      let r = selectedRange()
      guard shouldChangeText(in: r, replacementString: s.string) else { return }
      storage.replaceCharacters(in: r, with: s)
      didChangeText()
      setSelectedRange(NSRange(location: r.location + s.length, length: 0))
      return
    }
    pasteAsPlainText(sender)
  }
}

// MARK: the field

extension Notification.Name {
  /// Screenshot runs: text for the open chat's composer, typed as from the keyboard ("⏎" presses Return).
  static let suslikDemoType = Notification.Name("suslik.demoType")
}

/// What the composer around the field asks of it: insert a picked mention, type (screenshot runs).
@MainActor final class ComposerControl {
  weak var coordinator: ComposerField.Coordinator?
  func insert(_ item: MentionItem) { coordinator?.insert(item) }
  func type(_ s: String) { coordinator?.type(s) }
}

/// The composer's text field: grows from one line to ten, then scrolls. [text] and [mentions] are what will be sent.
struct ComposerField: NSViewRepresentable {
  @Binding var text: String
  @Binding var mentions: [Mention]
  @Binding var height: CGFloat
  /// Where the "@" being typed is, from the field's leading edge (the picker opens there).
  @Binding var anchor: CGFloat
  var placeholder: String
  var enabled: Bool
  var chatId: Int64?
  let picker: MentionPickerModel
  let control: ComposerControl
  /// Changes when [text] was set from outside (the field then shows it).
  var revision = 0
  var submit: () -> Void
  /// ↑ in the empty field: the last message back (its text and mentions), nil when there is none.
  var upInEmpty: () -> (text: String, mentions: [Mention])?
  var focusChanged: (Bool) -> Void = { _ in }
  var attach: ([URL]) -> Void = { _ in }
  var drop: ([IncomingFile]) -> Void = { _ in }

  static let maxLines = 10
  /// One line of the field (its height while it holds one line).
  @MainActor static var lineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: MentionLook.composerFont)) }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = ComposerField.makeScroll(context.coordinator, placeholder: placeholder)
    control.coordinator = context.coordinator
    context.coordinator.load(text: text, mentions: mentions)
    let tv = context.coordinator.view
    DispatchQueue.main.async { if enabled, let tv { tv.window?.makeFirstResponder(tv) } }
    return scroll
  }

  /// The scroll view and text view around a coordinator (also what the tests drive).
  @MainActor static func makeScroll(_ coordinator: Coordinator, placeholder: String) -> NSScrollView {
    let storage = NSTextStorage()
    let layout = MentionLayoutManager()
    let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    let tv = ComposerTextView(frame: .zero, textContainer: container)
    tv.isRichText = false
    tv.importsGraphics = false
    tv.allowsUndo = true
    tv.drawsBackground = false
    tv.isVerticallyResizable = true
    tv.minSize = .zero
    tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    tv.isHorizontallyResizable = false
    tv.autoresizingMask = [.width]
    tv.textContainerInset = .zero
    tv.font = MentionLook.composerFont
    tv.typingAttributes = MentionLook.base
    tv.isAutomaticQuoteSubstitutionEnabled = false
    tv.isAutomaticDashSubstitutionEnabled = false
    tv.isContinuousSpellCheckingEnabled = true
    tv.delegate = coordinator
    tv.placeholder = placeholder
    tv.command = { [weak coordinator] sel in coordinator?.command(sel) ?? false }
    tv.setAccessibilityLabel(placeholder)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = false
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    scroll.documentView = tv
    scroll.contentView.postsFrameChangedNotifications = true
    coordinator.view = tv
    NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    let c = context.coordinator
    c.parent = self
    guard let tv = c.view else { return }
    tv.placeholder = placeholder
    tv.isEditable = enabled
    tv.isSelectable = enabled
    tv.focusChanged = focusChanged
    tv.attach = attach
    if tv.drop == nil { tv.drop = { [weak c] in c?.parent.drop($0) } }
    tv.command = { [weak c] sel in c?.command(sel) ?? false }
    // Set from outside (sent, files shared in with text): the field shows it. Only then: in the whole window SwiftUI
    // also updates the field with a text a keystroke old, and loading that undid the keystroke and closed the picker
    // (MentionLayoutTests.thePickerInTheWindow).
    if c.revision != revision {
      c.revision = revision
      if tv.string != text { c.load(text: text, mentions: mentions) }
    }
    if picker.givesUp { c.dismissPicker() }
    tv.needsDisplay = true
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: ComposerField
    weak var view: ComposerTextView?
    /// The outside revision of the text shown.
    var revision = 0
    /// The "@" whose picker he closed (Esc, or nothing found): stays closed until another "@".
    var suppressedAt: Int?
    private var trigger: MentionTrigger.Match?

    init(_ p: ComposerField) { parent = p; revision = p.revision }

    func load(text: String, mentions: [Mention]) {
      guard let tv = view, let storage = tv.textStorage else { return }
      Screenshots.log("mention: load \(text.debugDescription) over \(tv.string.debugDescription)")
      storage.setAttributedString(MentionText.attributed(text, mentions: mentions, attributes: MentionLook.base))
      restyle()
      tv.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
      measure()
      closePicker("load")
    }

    @objc func resized() { measure() }

    /// Tokens tinted, the rest plain; what is typed next is plain text.
    func restyle() {
      guard let tv = view, let s = tv.textStorage else { return }
      let all = NSRange(location: 0, length: s.length)
      s.beginEditing()
      s.removeAttribute(MentionLook.fill, range: all)
      s.addAttributes(MentionLook.base, range: all)
      s.enumerateAttribute(.suslikMention, in: all) { v, r, _ in
        guard let tok = v as? MentionToken else { return }
        if (s.string as NSString).substring(with: r) == tok.token { s.addAttributes(MentionLook.composerToken, range: r) }
        else { s.removeAttribute(.suslikMention, range: r) }  // changed anyway (spelling, undo halfway): plain text now
      }
      s.endEditing()
      tv.typingAttributes = MentionLook.base
    }

    func measure() {
      guard let tv = view, let lm = tv.layoutManager, let c = tv.textContainer else { return }
      lm.ensureLayout(for: c)
      let line = ceil(lm.defaultLineHeight(for: MentionLook.composerFont))
      let used = ceil(lm.usedRect(for: c).height)
      let h = min(max(line, used), line * CGFloat(ComposerField.maxLines))
      tv.enclosingScrollView?.hasVerticalScroller = used > h + 0.5
      if abs(parent.height - h) > 0.5 { let p = parent; DispatchQueue.main.async { p.height = h } }
    }

    private func publish() {
      guard let tv = view, let s = tv.textStorage else { return }
      let (t, ms) = MentionText.serialize(s)
      if parent.text != t { parent.text = t }
      if parent.mentions != ms { parent.mentions = ms }
    }

    // MARK: delegate

    func textDidChange(_ notification: Notification) {
      restyle()
      publish()
      measure()
      evaluate()
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
      guard let rep = replacementString, let s = textView.textStorage else { return true }
      let wide = MentionEdit.expanded(range, tokens: MentionText.tokenRanges(s))
      guard wide != range else { return true }
      // Into a token: the whole token goes (one Backspace, a selection over part of it).
      textView.insertText(rep, replacementRange: wide)
      return false
    }

    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
      guard let s = textView.textStorage, !textView.hasMarkedText() else { return new }
      return MentionEdit.snapped(new, from: old, tokens: MentionText.tokenRanges(s))
    }

    func textViewDidChangeSelection(_ notification: Notification) { evaluate() }

    /// A token is a name, not a word: no spelling mark under it ("Fairweather" was underlined in red: Looks run
    /// 43989177339, 47-mention-tokens).
    func textView(_ textView: NSTextView, shouldSetSpellingState value: Int, range affectedCharRange: NSRange) -> Int {
      guard value != 0, let s = textView.textStorage else { return value }
      return MentionText.tokenRanges(s).contains { NSIntersectionRange($0, affectedCharRange).length > 0 } ? 0 : value
    }

    // MARK: the picker


    /// Opens, updates or closes the picker for the "@" at the caret.
    func evaluate() {
      guard let tv = view, let s = tv.textStorage else { return }
      // Still composing (an input method's marked text): the query is read once it is committed.
      if tv.hasMarkedText() { return }
      let sel = tv.selectedRange()
      guard sel.length == 0, tv.isEditable,
            let m = MentionTrigger.active(in: s.string, caret: sel.location, tokens: MentionText.tokenRanges(s)) else {
        closePicker("no @ at the caret \(sel)"); suppressedAt = nil; return
      }
      if m.at == suppressedAt { closePicker("closed for this @"); return }
      if suppressedAt != nil, suppressedAt != m.at { suppressedAt = nil }
      trigger = m
      parent.picker.chatId = parent.chatId
      parent.picker.update(query: m.query)
      parent.anchor = anchorX(m.at)
    }

    private func anchorX(_ at: Int) -> CGFloat {
      guard let tv = view, let lm = tv.layoutManager, let c = tv.textContainer else { return 0 }
      let g = lm.glyphRange(forCharacterRange: NSRange(location: at, length: 1), actualCharacterRange: nil)
      let r = lm.boundingRect(forGlyphRange: g, in: c)
      return r.minX + tv.textContainerOrigin.x
    }

    func closePicker(_ why: String = "") {
      if parent.picker.isOpen { Screenshots.log("mention: close (\(why))") }
      trigger = nil
      if parent.picker.isOpen { parent.picker.close() }
    }

    func dismissPicker() {
      suppressedAt = trigger?.at
      closePicker("dismissed")
    }

    /// The chosen item in place of "@query", then a space.
    func insert(_ item: MentionItem) {
      guard let tv = view, let s = tv.textStorage, let m = trigger, NSMaxRange(m.range) <= s.length else { return }
      let tok = MentionToken(item)
      let out = NSMutableAttributedString(string: tok.token, attributes: MentionLook.composerToken)
      out.addAttribute(.suslikMention, value: tok, range: NSRange(location: 0, length: out.length))
      let next = NSMaxRange(m.range) < s.length ? (s.string as NSString).character(at: NSMaxRange(m.range)) : 0
      let spaced = next == 0x20 || next == 0x0A
      if !spaced { out.append(NSAttributedString(string: " ", attributes: MentionLook.base)) }
      guard tv.shouldChangeText(in: m.range, replacementString: out.string) else { return }
      s.replaceCharacters(in: m.range, with: out)
      tv.didChangeText()
      tv.setSelectedRange(NSRange(location: m.range.location + out.length + (spaced ? 1 : 0), length: 0))
      closePicker("inserted")
      tv.window?.makeFirstResponder(tv)
    }

    /// Screenshot runs: [s] typed a key at a time, each on a turn of the run loop of its own as from the keyboard.
    /// Only into a field on screen: a closed window's chat view is torn down on a later turn of the run loop (on a busy
    /// Mac, in the next test), and until then it took the typing meant for the chat shown, picked from its own picker
    /// and sent, and its picker reported over the one shown (MentionLayoutTests, aClosedChatViewTakesNoTyping).
    func type(_ s: String) {
      guard let tv = view, tv.window?.isVisible == true else { return }
      tv.window?.makeFirstResponder(tv)
      for (i, ch) in s.enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(i)) { [weak self] in
          guard let self, let tv = self.view, tv.window?.isVisible == true else { return }
          if ch == "⏎" { if !self.command(#selector(NSResponder.insertNewline(_:))) { tv.insertNewline(nil) } }
          else { tv.insertText(String(ch), replacementRange: tv.selectedRange()) }
          Screenshots.log("mention: typed \(ch) text=\(tv.string.debugDescription) picker=\(self.parent.picker.isOpen) query=\(self.parent.picker.query ?? "-") items=\(self.parent.picker.items.count) loading=\(self.parent.picker.loading)")
        }
      }
    }

    func command(_ sel: Selector) -> Bool {
      guard let tv = view else { return false }
      let p = parent.picker
      if p.isOpen {
        switch sel {
        case #selector(NSResponder.moveDown(_:)): p.move(1); return true
        case #selector(NSResponder.moveUp(_:)): p.move(-1); return true
        case #selector(NSResponder.insertTab(_:)): p.cycleType(1); return true
        case #selector(NSResponder.insertBacktab(_:)): p.cycleType(-1); return true
        case #selector(NSResponder.cancelOperation(_:)): dismissPicker(); return true
        case #selector(NSResponder.insertNewline(_:)):
          if let item = p.selectedItem { insert(item); return true }
          if p.loading { return true }  // the answer is on its way: Return waits for it, not sending "@gre"
          dismissPicker()
        default: break
        }
      }
      switch sel {
      case #selector(NSResponder.insertNewline(_:)):
        // feature: chat.newline_key
        // Shift-Return: a new line where the cursor is (as in Slack and Telegram); Return sends, ⌥-Return also breaks.
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { tv.insertNewlineIgnoringFieldEditor(nil); return true }
        parent.submit()
        return true
      case #selector(NSResponder.moveUp(_:)):
        guard tv.string.isEmpty, let last = parent.upInEmpty() else { return false }
        load(text: last.text, mentions: last.mentions)
        publish()
        return true
      case #selector(NSResponder.insertTab(_:)): tv.window?.selectNextKeyView(nil); return true
      case #selector(NSResponder.insertBacktab(_:)): tv.window?.selectPreviousKeyView(nil); return true
      default: return false
      }
    }
  }
}

// MARK: the picker

/// Where the composer is in the picker's host, and the "@" in it.
struct MentionSpot: Equatable {
  var composer: CGRect = .zero
  var at: CGFloat = 0
}

/// Draws the @ picker over [content] (the chat), standing on the composer's top edge at the "@".
struct MentionPickerHost: ViewModifier {
  static let space = "mention-picker-host"
  /// Where each picker was last laid out in its host, by picker (tests check it stands over the composer, inside the
  /// host). By picker, not one for the process: every chat view of the process hears the demo's typing, and another
  /// window's picker wrote over the one a test looked at (run 48833976597).
  @MainActor private static let frames = NSMapTable<MentionPickerModel, NSValue>.weakToStrongObjects()
  @MainActor static func frame(of picker: MentionPickerModel) -> CGRect? { frames.object(forKey: picker)?.rectValue }
  let picker: MentionPickerModel
  let spot: MentionSpot
  let control: ComposerControl
  @State private var height: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottomLeading) {
        if picker.isOpen, spot.composer.width > 0 {
          let w = MentionPlacement.width(within: spot.composer.width, preferred: MentionPicker.width)
          let x = spot.composer.minX + MentionPlacement.x(anchor: spot.at - spot.composer.minX, pickerWidth: w, within: spot.composer.width)
          MentionPicker(model: picker, width: w, room: spot.composer.minY - 16, pick: { control.insert($0) })
            .fixedSize(horizontal: false, vertical: true)
            .offset(x: x, y: spot.composer.minY - 8 - height)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
              // Where it is drawn (the offset moves it there; the layout frame stays at the bottom left).
              let f = CGRect(x: x, y: spot.composer.minY - 8 - size.height, width: size.width, height: size.height)
              MentionPickerHost.frames.setObject(NSValue(rect: f), forKey: picker)
              Screenshots.log("mention: picker at \(f) in \(height) high, composer \(spot.composer)")
            }
            .transition(.opacity)
        }
      }
      .coordinateSpace(.named(MentionPickerHost.space))
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
  }
}

extension View {
  func mentionPicker(_ picker: MentionPickerModel, spot: MentionSpot, control: ComposerControl) -> some View {
    modifier(MentionPickerHost(picker: picker, spot: spot, control: control))
  }
}
