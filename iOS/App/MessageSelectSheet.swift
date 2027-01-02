import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: chat.selection.text, chat.selection.document
// iOS only: a message as one document to select in, opened by Select Text in its menu (the Mac's MessageDocument is
// its AppKit text right in the chat): its pictures and every block (headings, lists, quotes, code, tables) in a single
// UIKit text view, so a selection runs across all of them, with the iPhone's handles, a double tap for a word, the
// system's Copy, Share and Select All over the selection, and the same three in the toolbar.
struct MessageTextReader: View {
  let message: Message
  let backend: Backend
  /// Everything selected as it opens (the capture).
  var selectAll = false
  @Environment(\.dismiss) private var dismiss
  @State private var images: [String: UIImage] = [:]
  @State private var document = NSAttributedString()
  @State private var width: CGFloat = 0
  @State private var picked = ""
  @State private var selectAllTick = 0
  @State private var copyTick = 0

  private var parts: [DocumentPart] {
    let text = message.fromBot ? message.text : MentionText.markdown(message.text, mentions: message.mentions)
    return MessageText.parts(text, pictures: message.attachments)
  }

  /// What Share takes: the selection's words, or the whole message's when nothing is selected.
  private var words: String { picked.isEmpty ? MessageText.plain(parts) : picked }

  var body: some View {
    NavigationStack {
      WholeMessageText(document: document, picked: $picked, selectAllTick: selectAllTick, copyTick: copyTick)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
          guard abs(w - width) > 1 else { return }
          width = w
          rebuild()
        }
        .navigationTitle(message.fromBot ? "Суслик" : String(localized: "You"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
          ToolbarItemGroup(placement: .bottomBar) {
            Button { selectAllTick += 1 } label: { Label("Select All", systemImage: "selection.pin.in.out") }
            Spacer()
            Button { copyTick += 1 } label: { Label(picked.isEmpty ? "Copy All" : "Copy", systemImage: "doc.on.doc") }
            ShareLink(item: words) { Label("Share", systemImage: "square.and.arrow.up") }
          }
        }
    }
    .task(id: message.id) {
      rebuild()
      await loadImages()
      rebuild()
      if selectAll {
        try? await Task.sleep(for: .milliseconds(600))
        selectAllTick += 1
      }
    }
  }

  private func rebuild() {
    // Before the sheet has said how wide it is: an iPhone's width, so pictures do not start as thumbnails.
    document = SelectDocument.build(parts, images: images, width: width > 0 ? width : 375)
  }

  /// The message's pictures, each downloaded once (the shared FileCache), with the chat's rounded corners.
  private func loadImages() async {
    for a in message.attachments where a.isImage && !a.missing && images[a.fileId] == nil {
      if let u = try? await FileCache.shared.url(for: a, backend: backend), let img = UIImage(contentsOfFile: u.path) {
        images[a.fileId] = SelectDocument.rounded(img)
      }
    }
  }
}

// iOS only: UIKit's read-only text view under a MessageTextReader (SwiftUI's Text selection says nothing of what is
// selected and cannot run across pictures); the Mac's is its own AppKit text view, MessageTextView.
struct WholeMessageText: UIViewRepresentable {
  let document: NSAttributedString
  @Binding var picked: String
  /// Raised to select everything (Select All in the toolbar).
  let selectAllTick: Int
  /// Raised to copy the selection, or the whole message when nothing is selected (pictures included).
  let copyTick: Int

  func makeCoordinator() -> Coordinator { Coordinator(picked: $picked) }

  func makeUIView(context: Context) -> UITextView {
    let v = UITextView()
    v.isEditable = false
    v.isSelectable = true
    v.backgroundColor = .clear
    v.adjustsFontForContentSizeCategory = true
    v.alwaysBounceVertical = true
    v.textContainerInset = UIEdgeInsets(top: 16, left: SelectDocument.inset, bottom: 24, right: SelectDocument.inset)
    v.textContainer.lineFragmentPadding = 0
    v.attributedText = document
    v.delegate = context.coordinator
    v.accessibilityIdentifier = "message.document"
    context.coordinator.shown = document
    return v
  }

  func updateUIView(_ v: UITextView, context: Context) {
    let c = context.coordinator
    c.picked = $picked
    if c.shown !== document {
      let kept = v.selectedRange
      v.attributedText = document
      if kept.length > 0, kept.location + kept.length <= document.length { v.selectedRange = kept }
      c.shown = document
    }
    if c.selectAllTick != selectAllTick {
      c.selectAllTick = selectAllTick
      _ = v.becomeFirstResponder()
      v.selectedRange = NSRange(location: 0, length: v.attributedText.length)
    }
    if c.copyTick != copyTick {
      c.copyTick = copyTick
      c.copySelection(v)
    }
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var picked: Binding<String>
    var shown: NSAttributedString?
    var selectAllTick = 0
    var copyTick = 0

    init(picked: Binding<String>) { self.picked = picked }

    func textViewDidChangeSelection(_ v: UITextView) {
      let r = v.selectedRange
      let words = r.length > 0 ? SelectDocument.words(v.attributedText, r) : ""
      // Not while SwiftUI is updating the view (a new document resets the selection).
      Task { @MainActor in self.picked.wrappedValue = words }
    }

    /// The selection on the pasteboard as rich text with its pictures and as plain words; all of it when nothing is
    /// selected.
    func copySelection(_ v: UITextView) {
      let all = NSRange(location: 0, length: v.attributedText.length)
      let r = v.selectedRange.length > 0 ? v.selectedRange : all
      guard r.length > 0 else { return }
      let part = v.attributedText.attributedSubstring(from: r)
      var item: [String: Any] = [UTType.utf8PlainText.identifier: SelectDocument.words(part, NSRange(location: 0, length: part.length))]
      if let rtfd = try? part.data(from: NSRange(location: 0, length: part.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]) {
        item[UTType.flatRTFD.identifier] = rtfd
      }
      UIPasteboard.general.items = [item]
    }
  }
}

/// A message's parts as one attributed text for UIKit's text view (WholeMessageText), styled as the chat draws them.
enum SelectDocument {
  /// On a drawing's place in the text: its words.
  static let drawn = NSAttributedString.Key("suslik.drawn")

  /// [range] as plain words: a drawing is its title in brackets, a picture nothing.
  static func words(_ s: NSAttributedString, _ range: NSRange) -> String {
    var out = ""
    s.enumerateAttribute(drawn, in: range) { words, r, _ in
      out += words as? String ?? (s.string as NSString).substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "")
    }
    return out
  }

  /// The text view's side margins.
  static let inset: CGFloat = 16

  static func build(_ parts: [DocumentPart], images: [String: UIImage], width: CGFloat) -> NSAttributedString {
    let body = UIFont.preferredFont(forTextStyle: .body)
    let usable = max(120, width - inset * 2)
    let out = NSMutableAttributedString()
    func newline() { if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: body])) } }

    for part in parts {
      newline()
      switch part {
      case .picture(let a):
        let att = NSTextAttachment()
        if let img = images[a.fileId] {
          att.image = img
          att.bounds = fitted(img.size, width: usable)
        } else {
          let aspect = a.width > 0 && a.height > 0 ? CGFloat(a.width) / CGFloat(a.height) : 4 / 3
          att.image = placeholder
          att.bounds = fitted(CGSize(width: usable, height: usable / aspect), width: usable)
        }
        let s = NSMutableAttributedString(attributedString: NSAttributedString(attachment: att))
        s.addAttribute(.paragraphStyle, value: paragraph(spacing: 6), range: NSRange(location: 0, length: s.length))
        out.append(s)
      case .heading(let level, let s):
        let p = paragraph(spacing: 6)
        if out.length > 0 { p.paragraphSpacingBefore = MarkdownHeading.above(level) - 8 }
        out.append(styled(Markdown.inline(s), font: .systemFont(ofSize: body.pointSize * MarkdownHeading.size(level), weight: .bold), color: .label, style: p))
      case .paragraph(let s):
        out.append(styled(Markdown.inline(s), font: body, color: .label, style: paragraph()))
      case .item(let marker, let widest, let s, let last):
        let indent = max(18, ceil((widest as NSString).size(withAttributes: [.font: body]).width) + 8)
        let p = paragraph(spacing: last ? 8 : 3)
        p.headIndent = indent
        p.tabStops = [NSTextTab(textAlignment: .left, location: indent)]
        let line = NSMutableAttributedString(string: marker + "\t", attributes: [.font: body, .foregroundColor: UIColor.secondaryLabel, .paragraphStyle: p])
        line.append(styled(Markdown.inline(s), font: body, color: .label, style: p))
        out.append(line)
      case .quote(let s):
        let p = paragraph()
        p.firstLineHeadIndent = 14
        p.headIndent = 14
        out.append(styled(Markdown.inline(s), font: body, color: .secondaryLabel, style: p))
      case .code(_, let code):
        let p = paragraph()
        p.lineBreakMode = .byCharWrapping
        let mono = UIFont.monospacedSystemFont(ofSize: body.pointSize * 0.85, weight: .regular)
        out.append(NSAttributedString(string: code, attributes: [.font: mono, .foregroundColor: UIColor.label, .paragraphStyle: p,
                                                                 .backgroundColor: UIColor.secondarySystemBackground]))
      case .table(let t):
        out.append(table(t, font: UIFont.preferredFont(forTextStyle: .subheadline), width: usable))
      case .drawing(let d):
        // feature: chat.markdown
        // The drawing as the chat shows it; its words are what Copy takes as text (Self.words).
        let drawing = DrawingCache.drawing(d, width: usable, fontScale: body.pointSize / 17)
        let dark = UITraitCollection.current.userInterfaceStyle == .dark
        let att = NSTextAttachment()
        if let cg = drawing.image(palette: .app(dark: dark, page: .init(hex: dark ? 0 : 0xffffff), accent: dark ? .init(hex: 0x0a84ff) : .init(hex: 0x007aff)), scale: 3) {
          att.image = UIImage(cgImage: cg, scale: 3, orientation: .up)
        }
        att.bounds = CGRect(origin: .zero, size: drawing.size)
        att.accessibilityLabel = drawing.spoken
        let s = NSMutableAttributedString(attributedString: NSAttributedString(attachment: att))
        s.addAttribute(.paragraphStyle, value: paragraph(spacing: 10), range: NSRange(location: 0, length: s.length))
        s.addAttribute(drawn, value: d.words, range: NSRange(location: 0, length: s.length))
        out.append(s)
      case .rule:
        out.append(NSAttributedString(string: "———", attributes: [.font: body, .foregroundColor: UIColor.separator, .paragraphStyle: paragraph()]))
      }
    }
    return out
  }

  /// A table as columns on tab stops when they fit [width] (right-aligned columns on right tab stops), else each row
  /// stacked ("Header: value"), as the chat draws it.
  static func table(_ t: MarkdownTable, font: UIFont, width: CGFloat) -> NSAttributedString {
    let heavy = bold(font)
    func cell(_ s: String, header: Bool) -> NSAttributedString { styled(Markdown.inline(s), font: header ? heavy : font, color: .label, style: nil) }
    let all = [t.header] + t.rows
    var widths = Array(repeating: CGFloat(0), count: t.columns)
    for (r, row) in all.enumerated() {
      for c in 0..<t.columns { widths[c] = max(widths[c], ceil(cell(c < row.count ? row[c] : "", header: r == 0).size().width)) }
    }
    let gap: CGFloat = 16
    let out = NSMutableAttributedString()
    let p = paragraph(spacing: 4)
    if widths.reduce(0, +) + gap * CGFloat(max(0, t.columns - 1)) <= width {
      var stops: [NSTextTab] = []
      var x: CGFloat = 0
      if t.columns > 1 {
        for c in 1..<t.columns {
          x += widths[c - 1] + gap
          let right = c < t.alignments.count && t.alignments[c] == .right
          stops.append(NSTextTab(textAlignment: right ? .right : .left, location: right ? x + widths[c] : x))
        }
      }
      p.tabStops = stops
      for (r, row) in all.enumerated() {
        if r > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
        for c in 0..<t.columns {
          if c > 0 { out.append(NSAttributedString(string: "\t", attributes: [.font: font])) }
          out.append(cell(c < row.count ? row[c] : "", header: r == 0))
        }
      }
    } else {
      for (r, row) in t.rows.enumerated() {
        if r > 0 { out.append(NSAttributedString(string: "\n", attributes: [.font: font])) }
        out.append(cell(row.first ?? "", header: true))
        for (c, v) in row.enumerated().dropFirst() where !v.isEmpty {
          out.append(NSAttributedString(string: "\n", attributes: [.font: font]))
          out.append(NSAttributedString(string: Markdown.plain(c < t.header.count ? t.header[c] : "") + ": ",
                                        attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel]))
          out.append(cell(v, header: false))
        }
      }
    }
    out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: out.length))
    return out
  }

  /// Inline Markdown (bold, italic, code, struck through, links) as UIKit attributes over [font] and [color].
  static func styled(_ text: AttributedString, font: UIFont, color: UIColor, style: NSParagraphStyle?) -> NSAttributedString {
    let out = NSMutableAttributedString()
    for run in text.runs {
      var f = font
      var attrs: [NSAttributedString.Key: Any] = [.foregroundColor: color]
      if let style { attrs[.paragraphStyle] = style }
      if let intent = run.inlinePresentationIntent {
        var traits: UIFontDescriptor.SymbolicTraits = []
        if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
        if intent.contains(.emphasized) { traits.insert(.traitItalic) }
        if intent.contains(.code) {
          f = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular)
          attrs[.backgroundColor] = UIColor.tertiarySystemFill
        }
        if !traits.isEmpty, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(traits)) {
          f = UIFont(descriptor: d, size: f.pointSize)
        }
        if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
      }
      if let link = run.link { attrs[.link] = link }
      attrs[.font] = f
      out.append(NSAttributedString(string: String(text[run.range].characters), attributes: attrs))
    }
    return out
  }

  static func paragraph(spacing: CGFloat = 8) -> NSMutableParagraphStyle {
    let p = NSMutableParagraphStyle()
    p.lineSpacing = 2
    p.paragraphSpacing = spacing
    return p
  }

  static func bold(_ font: UIFont) -> UIFont {
    guard let d = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold)) else { return font }
    return UIFont(descriptor: d, size: font.pointSize)
  }

  /// A picture as wide as the text at most (never wider than itself), never taller than 640 points.
  static func fitted(_ size: CGSize, width: CGFloat) -> CGRect {
    guard size.width > 0, size.height > 0 else { return CGRect(x: 0, y: 0, width: width, height: width * 3 / 4) }
    var w = min(size.width, width)
    var h = w * size.height / size.width
    if h > 640 {
      h = 640
      w = h * size.width / size.height
    }
    return CGRect(x: 0, y: 0, width: w, height: h)
  }

  /// The picture with rounded corners, as the chat draws pictures.
  static func rounded(_ img: UIImage) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = img.scale
    return UIGraphicsImageRenderer(size: img.size, format: format).image { _ in
      UIBezierPath(roundedRect: CGRect(origin: .zero, size: img.size), cornerRadius: 12 * max(1, img.size.width / 400)).addClip()
      img.draw(in: CGRect(origin: .zero, size: img.size))
    }
  }

  /// A picture still downloading: a soft grey box of its shape.
  static var placeholder: UIImage {
    UIGraphicsImageRenderer(size: CGSize(width: 8, height: 6)).image { ctx in
      UIColor.secondarySystemFill.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: 8, height: 6))
    }
  }
}
