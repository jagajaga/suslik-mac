import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

// feature: chat.markdown
/// A drawing of an answer (a ```view block) as SwiftUI shows it: the iPhone's replies, the exported picture of a message
/// and the Mac's pages outside its chat (whose AppKit text draws the same Drawing itself, DrawingAttachment). One
/// Canvas, as wide as the text around it and at most DrawingLayout.maxWidth; a tap opens it full screen, its links work,
/// its menu copies, saves and shares it as a picture.
public struct DrawingBlock: View {
  let source: DrawingSource
  @Environment(\.openViewer) private var openViewer
  @Environment(\.openURL) private var openURL
  @Environment(\.drawingScale) private var fixedScale
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.chatTextScale) private var chatScale
  @Environment(\.self) private var environment
  @State private var width: CGFloat = 0
  /// What stands while the next part of the answer is laid out.
  @State private var shown: Drawing?

  public init(source: DrawingSource) { self.source = source }

  private var scale: CGFloat { fixedScale ?? DrawingText.scale(typeSize, chat: chatScale) }

  public var body: some View {
    DrawingFit(source: source, scale: scale, shown: shown) {
      let drawing = drawing
      let palette = DrawingPalette.app(environment)
      Canvas { ctx, size in
        guard let drawing else { return }
        // The one before, for a moment, in a column that just got narrower: whole, not cut at its edge.
        if drawing.size.width > size.width + 0.5 { ctx.scaleBy(x: size.width / drawing.size.width, y: size.width / drawing.size.width) }
        ctx.withCGContext { drawing.draw(in: $0, palette: palette) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    .contentShape(Rectangle())
    .onTapGesture(coordinateSpace: .local) { p in
      if let url = drawing?.link(at: p, slack: 8) { openURL(url) } else if drawing?.isEmpty == false { openViewer?(.drawing(source)) }
    }
    .contextMenu { menu }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(Text(verbatim: drawing?.spoken ?? source.title))
    .accessibilityAddTraits(.isImage)
    .accessibilityActions {
      ForEach(Array((drawing?.links ?? []).enumerated()), id: \.offset) { _, l in
        Button(l.url.host() ?? l.url.absoluteString) { openURL(l.url) }
      }
    }
    .task(id: Want(source: source, width: width, scale: scale)) { await prepare() }
  }

  private struct Want: Hashable { let source: DrawingSource; let width: CGFloat; let scale: CGFloat }

  /// The drawing for this width when it is laid out already, else the one before it.
  private var drawing: Drawing? {
    guard width > 0 else { return shown }
    return DrawingCache.ready(source, width: width, fontScale: scale) ?? shown
  }

  /// Laid out off the main thread; what stood before stays until then.
  private func prepare() async {
    guard width > 0 else { return }
    let source = source, width = width, scale = scale
    let made = await Task.detached(priority: .userInitiated) { DrawingCache.drawing(source, width: width, fontScale: scale) }.value
    if !Task.isCancelled { shown = made }
  }

  @ViewBuilder private var menu: some View {
    if let drawing, !drawing.isEmpty {
      let palette = DrawingPalette.app(environment)
      Button("Copy Picture", systemImage: "doc.on.doc") { if let png = drawing.png(palette: palette) { Platform.copyPicture(png) } }
      ShareLink(item: DrawingPicture(drawing: drawing, palette: palette), preview: SharePreview(drawing.title.isEmpty ? String(localized: "Drawing") : drawing.title)) {
        Label("Save or Share Picture…", systemImage: "square.and.arrow.up")
      }
      if let openViewer { Button("Open Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { openViewer(.drawing(source)) } }
    }
  }
}

/// Gives a drawing its height at the width offered, from the cache when it is there. A finished one seen for the first
/// time is measured here and now (a few milliseconds, once: the chat prepares them before they are scrolled to,
/// DrawingCache.prepare); one being written keeps the height before it until the new one is laid out.
private struct DrawingFit: Layout {
  let source: DrawingSource
  let scale: CGFloat
  let shown: Drawing?

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = min(proposal.width.map { $0.isFinite ? $0 : 360 } ?? 360, DrawingCache.maxWidth)
    guard width > 1 else { return .zero }
    if let d = DrawingCache.ready(source, width: width, fontScale: scale) { return CGSize(width: width, height: d.size.height) }
    if let shown, source.partial || shown.size.width == width { return CGSize(width: width, height: shown.size.height) }
    return CGSize(width: width, height: DrawingCache.drawing(source, width: width, fontScale: scale).size.height)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for v in subviews { v.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
  }
}

/// On a chat's column of messages: the drawings in it are laid out off the main thread as the messages come in, before
/// they are scrolled to, at the column's width and the reader's text size.
public struct PreparesDrawings: ViewModifier {
  let count: Int
  let texts: @MainActor () -> [String]
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.chatTextScale) private var chatScale
  @State private var width: CGFloat = 0

  /// [count]: the messages there are, so new ones are prepared too; [texts]: the finished replies' words.
  public init(count: Int, texts: @escaping @MainActor () -> [String]) { self.count = count; self.texts = texts }

  private struct Want: Hashable { let count: Int; let width: CGFloat; let scale: CGFloat }

  public func body(content: Content) -> some View {
    let scale = DrawingText.scale(typeSize, chat: chatScale)
    content
      .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
      .task(id: Want(count: count, width: width, scale: scale)) {
        guard width > 0 else { return }
        let texts = texts(), width = width
        await Task.detached(priority: .userInitiated) { DrawingCache.prepare(texts, width: width, fontScale: scale) }.value
      }
  }
}

/// A drawing handed on as a PNG, made only when something takes it.
public struct DrawingPicture: Transferable, Sendable {
  let drawing: Drawing
  let palette: DrawingPalette

  public init(drawing: Drawing, palette: DrawingPalette) { self.drawing = drawing; self.palette = palette }

  public static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .png) { p in
      guard let png = p.drawing.png(palette: p.palette) else { throw CocoaError(.fileWriteUnknown) }
      return png
    }
    .suggestedFileName { $0.drawing.fileName }
  }
}

extension EnvironmentValues {
  /// The scale of a drawing's text where it does not follow the chat's (a message drawn as a picture).
  @Entry public var drawingScale: CGFloat? = nil
  /// The page under a drawing when it is not the chat's own (a message drawn as a picture).
  @Entry public var drawingPage: Color? = nil
}

extension DrawingText {
  /// How much larger than written a drawing's text is beside the chat's: as much as the chat's own text is than usual.
  static func scale(_ type: DynamicTypeSize, chat: CGFloat) -> CGFloat {
    #if os(macOS)
    macScale * chat
    #else
    CGFloat((TextSize.typePoints.first { $0.size == type }?.points ?? 17) / 17)
    #endif
  }

  /// The Mac's body text is 13 points, and a drawing's is written for 15: the same size there as the answer around it.
  public static let macScale: CGFloat = 13.0 / 15
}

extension DrawingPalette {
  /// The app's own colours in the look a view has.
  static func app(_ e: EnvironmentValues) -> DrawingPalette {
    let dark = e.colorScheme == .dark
    func rgba(_ c: Color) -> RGBA {
      let r = c.resolve(in: e)
      return RGBA(red: CGFloat(r.red), green: CGFloat(r.green), blue: CGFloat(r.blue), alpha: CGFloat(r.opacity))
    }
    return app(dark: dark, page: rgba(e.drawingPage ?? .chatPage), accent: rgba(.accentColor))
  }

  /// On [page]: cards, surfaces and lines are steps away from it.
  public static func app(dark: Bool, page: RGBA, accent: RGBA) -> DrawingPalette {
    let to: CGFloat = dark ? 1 : 0
    func step(_ by: CGFloat) -> RGBA {
      RGBA(red: page.red + (to - page.red) * by, green: page.green + (to - page.green) * by, blue: page.blue + (to - page.blue) * by)
    }
    return (dark ? DrawingPalette.darkLook : .light)
      .with(page: page, card: step(dark ? 0.105 : 0.04), surface: step(dark ? 0.165 : 0.075), border: step(dark ? 0.26 : 0.175), accent: accent)
  }
}
