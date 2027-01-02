import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.selection.document
/// A whole message as ONE text document (owner: "I can select only one paragraph, I must be able to select
/// anything, also with images"): its pictures, then every Markdown block — headings, paragraphs, lists with hanging
/// indents, quotes, code — in a single AppKit text view, as Mail and Notes draw a message. A selection runs across
/// paragraphs and pictures; Copy keeps the pictures (rich text); the selection menu has Comment… and Reply with Quote.
struct MessageDocument: View {
  let text: String
  /// Pictures shown at the top of the message, inside the same text (other files stay tiles above it).
  var images: [Attachment] = []
  var color: NSColor = .labelColor
  @Environment(\.backend) private var backend
  @State private var loaded: [String: NSImage] = [:]
  @State private var preview: URL?
  @State private var previewItems: [URL] = []
  @State private var previewRequests = QuickLookRequests()
  /// The width offered to the message: whether a table fits as columns or goes stacked.
  @State private var width: CGFloat = 0
  @Environment(\.chatTextScale) private var scale

  var body: some View {
    let doc = MessageDocument.build(text: text, images: images, loaded: loaded, color: color, width: width, scale: scale)
    DocumentText(document: doc, openImage: { id in open(id) })
      .frame(maxWidth: .infinity, alignment: .leading)
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .quickLookPreview($preview, in: previewItems)
      .task(id: images.map(\.fileId).joined(separator: ",")) { await loadImages() }
  }

  private func loadImages() async {
    guard let backend else { return }
    for a in images where loaded[a.fileId] == nil {
      if let url = try? await FileCache.shared.url(fileId: a.fileId, name: a.name, backend: backend), let img = NSImage(contentsOf: url) {
        if let rep = img.representations.first, rep.pixelsWide > 0 {
          let scale = NSScreen.main?.backingScaleFactor ?? 2
          img.size = CGSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
        }
        loaded[a.fileId] = img
      }
    }
  }

  /// Double-click on a picture: Quick Look, with the message's other pictures beside it.
  private func open(_ fileId: String) {
    guard let backend else { return }
    let n = previewRequests.begin()
    Task {
      let picked = await QuickLookPick.load(images, clicked: fileId, backend: backend)
      guard previewRequests.isLatest(n) else { return }
      guard let picked else { NSSound.beep(); return }
      previewItems = picked.items
      preview = picked.shown
    }
  }

  // MARK: building the document

  nonisolated(unsafe) static let body = NSFont.preferredFont(forTextStyle: .body)

  /// [width]: what the message is offered (0 while unknown: tables are then taken to fit); [scale]: View ▸ Bigger/Smaller.
  /// Built documents, so a message scrolling back into view is not parsed and styled again (the scroll was laggy).
  nonisolated(unsafe) private static let built: NSCache<NSString, NSAttributedString> = { let c = NSCache<NSString, NSAttributedString>(); c.countLimit = 600; return c }()

  nonisolated static func build(text: String, images: [Attachment], loaded: [String: NSImage], color: NSColor, width: CGFloat = 0,
                    scale: CGFloat = 1, partial: Bool = false) -> NSAttributedString {
    // Width matters only for tables (columns or stacked): bucketed so a few points of change reuse the same document.
    let key = "\(text.hashValue)|\(text.count)|\(images.map(\.fileId).joined())|\(loaded.keys.sorted().joined())|\(color.hashValue)|\(Int(width / 24))|\(scale)|\(partial)" as NSString
    if let hit = built.object(forKey: key) { return hit }
    let doc = makeDocument(text: text, images: images, loaded: loaded, color: color, width: width, scale: scale, partial: partial)
    built.setObject(doc, forKey: key)
    return doc
  }

  private nonisolated static func makeDocument(text: String, images: [Attachment], loaded: [String: NSImage], color: NSColor, width: CGFloat,
                                   scale: CGFloat, partial: Bool) -> NSAttributedString {
    let body = scale == 1 ? MessageDocument.body : NSFont(descriptor: MessageDocument.body.fontDescriptor, size: MessageDocument.body.pointSize * scale) ?? MessageDocument.body
    let out = NSMutableAttributedString()
    func paragraph(spacing: CGFloat = 8, indent: CGFloat = 0, head: CGFloat? = nil, tab: CGFloat? = nil) -> NSMutableParagraphStyle {
      let p = NSMutableParagraphStyle()
      p.lineSpacing = 2
      p.paragraphSpacing = spacing
      p.firstLineHeadIndent = indent
      p.headIndent = head ?? indent
      if let tab { p.tabStops = [NSTextTab(textAlignment: .left, location: tab)] }
      return p
    }
    func newline() { if out.length > 0 { out.append(NSAttributedString(string: "\n")) } }

    for a in images {
      newline()
      let att = FittedImageAttachment()
      att.fileId = a.fileId
      if let img = loaded[a.fileId] { att.image = MessageDocument.rounded(img) } else { att.placeholderAspect = a.width > 0 && a.height > 0 ? CGFloat(a.width) / CGFloat(a.height) : 4 / 3 }
      let s = NSMutableAttributedString(attachment: att)
      s.addAttribute(.paragraphStyle, value: paragraph(spacing: 6), range: NSRange(location: 0, length: s.length))
      out.append(s)
    }

    for (n, block) in Markdown.blocks(text, streaming: partial).enumerated() {
      newline()
      switch block {
      case .paragraph(let s):
        out.append(SelectableText.attributed(Markdown.inline(s), font: body, color: color, paragraph: paragraph(), sources: true))
      case .heading(let level, let s):
        let h = MarkdownView.heading(level)
        let f = scale == 1 ? h : NSFont(descriptor: h.fontDescriptor, size: h.pointSize * scale) ?? h
        let p = paragraph(spacing: 6)
        // The paragraph before it leaves 8 of it.
        if n > 0 || !images.isEmpty { p.paragraphSpacingBefore = MarkdownHeading.above(level) - 8 }
        out.append(SelectableText.attributed(Markdown.inline(s), font: f, color: color, paragraph: p))
      case .bullet(let items):
        for (i, item) in items.enumerated() {
          if i > 0 { newline() }
          out.append(SelectableText.attributed(Markdown.inline(item), font: body, color: color, marker: "•",
                                                paragraph: paragraph(spacing: i == items.count - 1 ? 8 : 3), sources: true))
        }
      case .numbered(let start, let items):
        let widest = "\(start + items.count - 1)."
        for (i, item) in items.enumerated() {
          if i > 0 { newline() }
          out.append(SelectableText.attributed(Markdown.inline(item), font: body, color: color, marker: "\(start + i).", markerWidthOf: widest,
                                                paragraph: paragraph(spacing: i == items.count - 1 ? 8 : 3), sources: true))
        }
      case .quote(let s):
        let p = paragraph(indent: 14)
        let q = NSMutableAttributedString(attributedString: SelectableText.attributed(Markdown.inline(s), font: body, color: .secondaryLabelColor, paragraph: p, sources: true))
        q.addAttribute(.suslikQuote, value: true, range: NSRange(location: 0, length: q.length))
        out.append(q)
      case .code(let lang, let code):
        let block = NSTextBlock()
        // The whole width: a block with no width of its own is laid out as no block at all (no padding, no background).
        block.setValue(100, type: .percentageValueType, for: .width)
        // A mid grey, a little of it: lighter than a dark page and darker than a light one. The text system draws the
        // block outside the view's appearance, so the label colour was black in dark too, a box darker than the page
        // by two levels: no box at all (Looks run 43967703110, dark).
        block.backgroundColor = NSColor(white: 0.5, alpha: 0.12)
        block.setWidth(10, type: .absoluteValueType, for: .padding)
        block.setWidth(4, type: .absoluteValueType, for: .margin, edge: .minY)
        block.setWidth(8, type: .absoluteValueType, for: .margin, edge: .maxY)
        let p = paragraph(spacing: 0)
        p.textBlocks = [block]
        let mono = NSFont.monospacedSystemFont(ofSize: body.pointSize * 0.92, weight: .regular)
        let s = NSMutableAttributedString(string: code, attributes: [.font: mono, .foregroundColor: color, .paragraphStyle: p])
        s.addAttribute(.suslikCode, value: lang.isEmpty ? "code" : lang, range: NSRange(location: 0, length: s.length))
        out.append(s)
        // Long code wraps here and loses its shape: the whole of it, unwrapped, in a window of its own.
        if DocumentLinks.isLong(code) {
          newline()
          out.append(DocumentLinks.linkLine(String(localized: "Open in Window"), symbol: "macwindow", url: DocumentLinks.code(language: lang, code: code), font: body))
        }
      case .table(let t):
        out.append(DocumentTable.build(t, font: body, color: color, width: width))
      case .rule:
        out.append(NSAttributedString(string: "\u{00A0}", attributes: [.font: body, .paragraphStyle: paragraph(), .suslikRule: true]))
      case .drawing(let d):
        let p = paragraph(spacing: 12)
        p.lineSpacing = 0
        p.paragraphSpacingBefore = n > 0 ? 4 : 0
        out.append(DrawingAttachment.text(d, scale: scale, paragraph: p))
      }
    }
    return out
  }

  /// The picture with rounded corners, as the chat draws pictures.
  nonisolated static func rounded(_ img: NSImage) -> NSImage {
    let size = img.size
    return NSImage(size: size, flipped: false) { rect in
      NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
      img.draw(in: rect)
      return true
    }
  }
}

extension NSAttributedString.Key {
  static let suslikCode = NSAttributedString.Key("suslikCode")
  static let suslikQuote = NSAttributedString.Key("suslikQuote")
  static let suslikRule = NSAttributedString.Key("suslikRule")
}

// feature: chat.images
/// A picture that fits the text's width (never cropped, never wider than itself or 560 pt, never taller than 640 pt).
final class FittedImageAttachment: NSTextAttachment {
  var fileId = ""
  var placeholderAspect: CGFloat = 4 / 3

  override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: NSRect, glyphPosition position: CGPoint,
                                 characterIndex charIndex: Int) -> NSRect {
    let natural = image?.size ?? CGSize(width: 560, height: 560 / placeholderAspect)
    let aspect = natural.height > 0 ? natural.width / natural.height : placeholderAspect
    var w = min(natural.width, 560, max(40, lineFrag.width - 2))
    var h = w / aspect
    if h > 640 { h = 640; w = h * aspect }
    return NSRect(x: 0, y: 0, width: w, height: h)
  }
}

// feature: chat.long_messages
/// The text view of a MessageDocument (selection menu, links, quote bars, rules, code copy, picture double-click).
struct DocumentText: NSViewRepresentable {
  let document: NSAttributedString
  var openImage: (String) -> Void = { _ in }
  @Environment(\.textActions) private var actions
  @Environment(\.openURL) private var openURL

  func makeNSView(context: Context) -> MessageTextView {
    let v = MessageTextView(frame: .zero)
    SelectableText.configure(v)
    v.delegate = context.coordinator
    return v
  }

  func updateNSView(_ v: MessageTextView, context: Context) {
    // The same cached document object: nothing to compare or lay out again.
    if context.coordinator.shown !== document {
      if v.textStorage?.isEqual(to: document) != true { v.textStorage?.setAttributedString(document) }
      context.coordinator.shown = document
    }
    v.actions = actions
    v.open = { url in openURL(url) }
    context.coordinator.openImage = openImage
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  final class Coordinator: NSObject, NSTextViewDelegate {
    var openImage: (String) -> Void = { _ in }
    weak var shown: NSAttributedString?
    func textView(_ textView: NSTextView, doubleClickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
      if let a = cell.attachment as? FittedImageAttachment { openImage(a.fileId) }
    }
    func textView(_ textView: NSTextView, clickedOn cell: any NSTextAttachmentCellProtocol, in cellFrame: NSRect, at charIndex: Int) {
      textView.setSelectedRange(NSRange(location: charIndex, length: 1))
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView v: MessageTextView, context: Context) -> CGSize? {
    SelectableText.fit(v, proposal: proposal)
  }
}
