import SwiftUI
import SuslikKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// feature: chat.drawings
/// A drawing whole, to look at closely: pinched and double-tapped larger (it is drawn again at each size, never a blown-up
/// picture), with Copy and Share as a PNG. The iPhone shows it over the full screen, the Mac in a window of its own.
public struct DrawingViewer: View {
  let source: DrawingSource
  @Environment(\.self) private var environment
  @Environment(\.openURL) private var openURL
  @State private var drawing: Drawing?
  @State private var copied = false

  public init(source: DrawingSource) { self.source = source }

  static let margin: CGFloat = 20

  public var body: some View {
    GeometryReader { g in
      let width = min(DrawingCache.maxWidth, max(80, g.size.width - 2 * Self.margin))
      Group {
        if let drawing {
          DrawingZoom(drawing: drawing, palette: palette, open: { openURL($0) })
            .ignoresSafeArea(edges: .bottom)
        } else { Color.clear }
      }
      .task(id: width) {
        let source = source
        drawing = await Task.detached(priority: .userInitiated) { DrawingCache.drawing(source, width: width, fontScale: 1) }.value
      }
    }
    .background(Color.chatPage)
    .accessibilityIdentifier("drawing.viewer")
    .toolbar {
      ToolbarItemGroup {
        if let drawing {
          ShareLink(item: DrawingPicture(drawing: drawing, palette: palette), preview: SharePreview(drawing.title.isEmpty ? String(localized: "Drawing") : drawing.title)) {
            Label("Share", systemImage: "square.and.arrow.up")
          }
          .help("Share the picture")
          Button {
            if let png = drawing.png(palette: palette) { Platform.copyPicture(png); copied = true }
          } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") }
            .help("Copy the picture")
        }
      }
    }
  }

  private var palette: DrawingPalette { .app(environment) }
}

#if os(macOS)
/// The Mac's: a scroll view that magnifies (a trackpad pinch, a smart zoom).
struct DrawingZoom: NSViewRepresentable {
  let drawing: Drawing
  let palette: DrawingPalette
  let open: (URL) -> Void

  func makeNSView(context: Context) -> NSScrollView {
    let s = NSScrollView()
    s.contentView = MiddleClip()
    s.drawsBackground = false
    s.hasVerticalScroller = true
    s.hasHorizontalScroller = true
    s.autohidesScrollers = true
    s.allowsMagnification = true
    s.minMagnification = 1
    s.maxMagnification = 6
    s.documentView = DrawingCanvasView()
    return s
  }

  func updateNSView(_ s: NSScrollView, context: Context) { (s.documentView as? DrawingCanvasView)?.show(drawing, palette, open) }

  /// What is smaller than the window stands in its middle.
  final class MiddleClip: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
      var r = super.constrainBoundsRect(proposed)
      guard let d = documentView?.frame else { return r }
      if r.width > d.width { r.origin.x = (d.width - r.width) / 2 }
      if r.height > d.height { r.origin.y = (d.height - r.height) / 2 }
      return r
    }
  }
}

final class DrawingCanvasView: NSView {
  private var drawing: Drawing?
  private var palette = DrawingPalette.light
  private var open: (URL) -> Void = { _ in }

  override var isFlipped: Bool { true }

  func show(_ d: Drawing, _ p: DrawingPalette, _ open: @escaping (URL) -> Void) {
    drawing = d; palette = p; self.open = open
    setFrameSize(NSSize(width: d.size.width + 2 * DrawingViewer.margin, height: d.size.height + 2 * DrawingViewer.margin))
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(d.spoken)
    needsDisplay = true
  }

  override func draw(_ dirty: NSRect) {
    guard let drawing, let ctx = NSGraphicsContext.current?.cgContext else { return }
    ctx.translateBy(x: DrawingViewer.margin, y: DrawingViewer.margin)
    drawing.draw(in: ctx, palette: palette)
  }

  override func mouseUp(with e: NSEvent) {
    let p = convert(e.locationInWindow, from: nil)
    if let url = drawing?.link(at: CGPoint(x: p.x - DrawingViewer.margin, y: p.y - DrawingViewer.margin), slack: 3) { open(url) }
  }
}
#else
/// The iPhone's: a scroll view that zooms about the fingers, a double tap in and out.
struct DrawingZoom: UIViewRepresentable {
  let drawing: Drawing
  let palette: DrawingPalette
  let open: (URL) -> Void

  func makeUIView(context: Context) -> DrawingScroll { DrawingScroll() }
  func updateUIView(_ v: DrawingScroll, context: Context) { v.show(drawing, palette, open) }
}

final class DrawingScroll: UIScrollView, UIScrollViewDelegate {
  private let canvas = DrawingCanvasView()
  private var open: (URL) -> Void = { _ in }

  init() {
    super.init(frame: .zero)
    delegate = self
    minimumZoomScale = 1
    maximumZoomScale = 6
    showsHorizontalScrollIndicator = false
    backgroundColor = .clear
    addSubview(canvas)
    let twice = UITapGestureRecognizer(target: self, action: #selector(doubleTap))
    twice.numberOfTapsRequired = 2
    addGestureRecognizer(twice)
    let once = UITapGestureRecognizer(target: self, action: #selector(tap))
    once.require(toFail: twice)
    addGestureRecognizer(once)
  }

  required init?(coder: NSCoder) { nil }

  func show(_ d: Drawing, _ p: DrawingPalette, _ open: @escaping (URL) -> Void) {
    self.open = open
    guard canvas.drawing !== d || canvas.palette != p else { return }
    if canvas.drawing !== d { zoomScale = 1 }
    canvas.show(d, p)
    contentSize = canvas.bounds.size
    setNeedsLayout()
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { canvas }
  func scrollViewDidZoom(_ scrollView: UIScrollView) { middle() }
  func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) { canvas.sharpen(scale) }

  override func layoutSubviews() {
    super.layoutSubviews()
    middle()
  }

  /// What is smaller than the screen stands in its middle.
  private func middle() {
    let room = bounds.inset(by: adjustedContentInset).size
    let f = canvas.frame.size
    canvas.center = CGPoint(x: max(f.width, room.width) / 2, y: max(f.height, room.height) / 2)
  }

  @objc private func doubleTap(_ g: UITapGestureRecognizer) {
    if zoomScale > 1.01 { setZoomScale(1, animated: true); return }
    let p = g.location(in: canvas), k: CGFloat = 2.5
    zoom(to: CGRect(x: p.x - bounds.width / k / 2, y: p.y - bounds.height / k / 2, width: bounds.width / k, height: bounds.height / k), animated: true)
  }

  @objc private func tap(_ g: UITapGestureRecognizer) {
    let p = g.location(in: canvas)
    if let url = canvas.drawing?.link(at: CGPoint(x: p.x - DrawingViewer.margin, y: p.y - DrawingViewer.margin), slack: 8) { open(url) }
  }
}

final class DrawingCanvasView: UIView {
  private(set) var drawing: Drawing?
  private(set) var palette = DrawingPalette.light

  init() {
    super.init(frame: .zero)
    isOpaque = false
    backgroundColor = .clear
    contentMode = .redraw
    isAccessibilityElement = true
    accessibilityTraits = .image
  }

  required init?(coder: NSCoder) { nil }

  func show(_ d: Drawing, _ p: DrawingPalette) {
    drawing = d; palette = p
    accessibilityLabel = d.spoken
    let size = CGSize(width: d.size.width + 2 * DrawingViewer.margin, height: d.size.height + 2 * DrawingViewer.margin)
    bounds = CGRect(origin: .zero, size: size)
    sharpen(1)
    setNeedsDisplay()
  }

  /// Drawn again at the size it is looked at, as far as the memory for its pixels goes.
  func sharpen(_ zoom: CGFloat) {
    let screen = max(1, traitCollection.displayScale)
    let most = sqrt(24_000_000 / max(1, bounds.width * bounds.height))
    contentScaleFactor = max(1, min(screen * max(1, zoom), most))
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let drawing, let ctx = UIGraphicsGetCurrentContext() else { return }
    ctx.translateBy(x: DrawingViewer.margin, y: DrawingViewer.margin)
    drawing.draw(in: ctx, palette: palette)
  }
}
#endif
