import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import SuslikKit

// feature: setup.local_mac
// The setup screens are made of these pieces and nothing else draws a box, a notice or a step mark
// (SetupGuardTests): SetupCard holds a screen's content, SetupStepRow is one step, SetupNotice is a note or a warning.

/// Where the pieces are on screen, by name; read only by the snapshot tests.
struct SetupFramesKey: PreferenceKey {
  static let defaultValue: [String: Anchor<CGRect>] = [:]
  static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
    value.merge(nextValue()) { $1 }
  }
}

extension View {
  /// Adds this view's frame to what its pieces report (a plain anchorPreference would replace theirs: a named card
  /// hid the frames of the named pieces inside it).
  func setupFrame(_ name: String) -> some View {
    transformAnchorPreference(key: SetupFramesKey.self, value: .bounds) { $0[name] = $1 }
  }
}

/// The one container of every setup screen.
struct SetupCard<Content: View>: View {
  var title: String?
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let title { Text(title).font(.headline) }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
  }
}

/// A note (info) or a warning, as a tinted band with a mark.
struct SetupNotice: View {
  enum Kind { case info, warning }
  let kind: Kind
  let text: String

  private var tint: Color { kind == .warning ? .orange : .blue }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: kind == .warning ? "exclamationmark.triangle" : "info.circle")
        .foregroundStyle(tint).font(.body.weight(.semibold))
      Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.callout)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(kind == .warning ? 0.16 : 0.10)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(kind == .warning ? 0.55 : 0.25)))
    .setupFrame(kind == .warning ? "notice-warning" : "notice-info")
    .accessibilityElement(children: .combine)
  }
}

/// One step: a mark for its state, its title, and the time it took.
struct SetupStepRow: View {
  let step: SetupStep
  let title: String
  var detail: String?

  var body: some View {
    HStack(spacing: 10) {
      mark.frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).foregroundStyle(step.state == .pending ? Color.secondary : Color.primary)
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      }
      Spacer(minLength: 8)
      if let took { Text(took).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var mark: some View {
    switch step.state {
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).imageScale(.large)
    case .running: ProgressView().controlSize(.small)
    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).imageScale(.large)
    case .pending: Image(systemName: "circle.dashed").foregroundStyle(.secondary).imageScale(.large)
    }
  }

  /// "8 s", "1 min 4 s": only for a step that has finished.
  static func duration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
  }

  private var took: String? {
    guard step.state == .done || step.state == .failed, let a = step.started, let b = step.finished else { return nil }
    return Self.duration(b.timeIntervalSince(a))
  }
}

/// A screen: its content scrolls, its buttons stay at the bottom of the window.
struct SetupScreen<Content: View, Footer: View>: View {
  @ViewBuilder var content: Content
  @ViewBuilder var footer: Footer

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) { content }
          .frame(maxWidth: 620, alignment: .leading)
          .padding(.horizontal, 24).padding(.vertical, 20)
          .frame(maxWidth: .infinity)
      }
      if Footer.self != EmptyView.self {
        Divider()
        HStack(spacing: 12) { footer }
          .padding(.horizontal, 24).padding(.vertical, 14)
          .setupFrame("setup-footer")
          .frame(maxWidth: 620 + 48, alignment: .trailing)
          .frame(maxWidth: .infinity)
      }
    }
  }
}

/// The QR code of a pairing link: it encodes the landing link `<server>/pair?code=…` (contract §5), which opens in any
/// camera app, not only in Suslik. Black modules on white with a 4-module quiet zone, in light and dark alike. Also the
/// owner's authenticator code (`init(text:…)`). An expired code is not drawn, so no camera reads it.
struct PairQR: View {
  let text: String
  var points: CGFloat = 230
  var expired = false
  var frameName = "phone-qr"
  var label: String
  @Environment(\.displayScale) private var scale

  init(link: PairLink, points: CGFloat = 230, expired: Bool = false) {
    text = link.landingURL.absoluteString; self.points = points; self.expired = expired
    label = String(localized: "QR code to sign in on your phone")
  }

  init(text: String, points: CGFloat, frameName: String, label: String) {
    self.text = text; self.points = points; self.frameName = frameName; self.label = label
  }

  // feature: connect.telegram
  /// A code made elsewhere, as its modules (Telegram's login code, from the server: no quiet zone), drawn the same way.
  var matrix: [[Bool]]?

  init(matrix: [[Bool]], points: CGFloat, frameName: String, label: String) {
    text = ""; self.matrix = matrix; self.points = points; self.frameName = frameName; self.label = label
  }

  /// [modules] ([row][column], true = dark) as a crisp code at least [points] wide, as `image(_:points:scale:)`.
  static func image(matrix modules: [[Bool]], points: CGFloat, scale: CGFloat = 2) -> NSImage {
    let scale = max(1, scale.rounded())
    guard let (cg, _) = pixels(matrix: modules, points: points, scale: scale) else { return NSImage(size: NSSize(width: points, height: points)) }
    return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.width) / scale))
  }

  /// [modules] with 4 modules of white round them, each module a whole number of pixels: black on white.
  static func pixels(matrix modules: [[Bool]], points: CGFloat, scale: CGFloat) -> (CGImage, modules: Int)? {
    let n = modules.count
    guard n > 0, modules.allSatisfy({ $0.count == n }) else { return nil }
    let total = n + 8
    let k = max(1, Int((points * max(1, scale.rounded()) / CGFloat(total)).rounded(.up)))
    let px = total * k
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
    ctx.setFillColor(CGColor(gray: 0, alpha: 1))
    for (r, row) in modules.enumerated() {
      for (c, dark) in row.enumerated() where dark {
        // The context's origin is its bottom left: row 0 is the top.
        ctx.fill(CGRect(x: (4 + c) * k, y: (total - 5 - r) * k, width: k, height: k))
      }
    }
    guard let cg = ctx.makeImage() else { return nil }
    return (cg, total)
  }

  /// [s] as a crisp QR code at least [points] wide: error correction M, nearest neighbour, 4 modules of quiet zone,
  /// each module a whole number of pixels at [scale] (the screen's backing scale), so no module is blurred or uneven.
  static func image(_ s: String, points: CGFloat, scale: CGFloat = 2) -> NSImage {
    let scale = max(1, scale.rounded())
    guard let (cg, _) = pixels(s, points: points, scale: scale) else { return NSImage(size: NSSize(width: points, height: points)) }
    return NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.width) / scale))
  }

  /// The code's bitmap and its side in modules (quiet zone included): `width` is a whole multiple of `modules`.
  static func pixels(_ s: String, points: CGFloat, scale: CGFloat) -> (CGImage, modules: Int)? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(s.utf8)
    filter.correctionLevel = "M"
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let out = filter.outputImage, let modules = CIContext(options: [.useSoftwareRenderer: true]).createCGImage(out, from: out.extent) else {
      return nil
    }
    let n = modules.width, total = n + 8
    let k = max(1, Int((points * max(1, scale.rounded()) / CGFloat(total)).rounded(.up)))
    let px = total * k
    guard let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: px, height: px))
    ctx.interpolationQuality = .none
    ctx.draw(modules, in: CGRect(x: 4 * k, y: 4 * k, width: n * k, height: n * k))
    guard let cg = ctx.makeImage() else { return nil }
    return (cg, total)
  }

  static let corner: CGFloat = 8

  var body: some View {
    let image = matrix.map { Self.image(matrix: $0, points: points, scale: scale) } ?? Self.image(text, points: points, scale: scale)
    Group {
      if expired {
        // The old code is not drawn at all (a dimmed one still scans): a faint mark holds its place.
        Image(systemName: "qrcode").resizable().scaledToFit().padding(image.size.width * 0.2)
          .foregroundStyle(.quaternary)
          .accessibilityHidden(true)
      } else {
        // The white tile has a visible edge in light and dark alike: on a light card an edgeless quiet zone vanished
        // and the modules seemed to start ~30 pt right of the words above them. The edge sits inside the quiet zone.
        Image(nsImage: image).interpolation(.none).resizable()
          .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
          .accessibilityLabel(Text(label))
      }
    }
    .frame(width: image.size.width, height: image.size.height)
    .setupFrame(frameName)
  }
}
