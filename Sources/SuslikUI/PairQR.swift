import CoreImage.CIFilterBuiltins
import SwiftUI
import SuslikKit

/// Where the pieces are on screen, by name; read only by the snapshot tests.
public struct SetupFramesKey: PreferenceKey {
  public static let defaultValue: [String: Anchor<CGRect>] = [:]
  public static func reduce(value: inout [String: Anchor<CGRect>], nextValue: () -> [String: Anchor<CGRect>]) {
    value.merge(nextValue()) { $1 }
  }
}

/// The QR code of a pairing link: it encodes the landing link `<server>/pair?code=…` (contract §5), which opens in any
/// camera app, not only in Suslik. Black modules on white with a 4-module quiet zone, in light and dark alike. Also the
/// owner's authenticator code (`init(text:…)`). An expired code is not drawn, so no camera reads it.
public struct PairQR: View {
  public let text: String
  public var points: CGFloat = 230
  public var expired = false
  public var frameName = "phone-qr"
  public var label: String
  @Environment(\.displayScale) private var scale

  public init(link: PairLink, points: CGFloat = 230, expired: Bool = false) {
    text = link.landingURL.absoluteString; self.points = points; self.expired = expired
    label = String(localized: "QR code to sign in on your phone")
  }

  public init(text: String, points: CGFloat, frameName: String, label: String) {
    self.text = text; self.points = points; self.frameName = frameName; self.label = label
  }

  // feature: connect.telegram
  /// A code made elsewhere, as its modules (Telegram's login code, from the server: no quiet zone), drawn the same way.
  public var matrix: [[Bool]]?

  public init(matrix: [[Bool]], points: CGFloat, frameName: String, label: String) {
    text = ""; self.matrix = matrix; self.points = points; self.frameName = frameName; self.label = label
  }

  /// [modules] ([row][column], true = dark) as a crisp code at least [points] wide, as `image(_:points:scale:)`.
  public static func image(matrix modules: [[Bool]], points: CGFloat, scale: CGFloat = 2) -> PlatformImage {
    let scale = max(1, scale.rounded())
    guard let (cg, _) = pixels(matrix: modules, points: points, scale: scale) else { return PlatformImage.blank(points) }
    return PlatformImage.of(cg, scale: scale)
  }

  /// [modules] with 4 modules of white round them, each module a whole number of pixels: black on white.
  public static func pixels(matrix modules: [[Bool]], points: CGFloat, scale: CGFloat) -> (CGImage, modules: Int)? {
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
  public static func image(_ s: String, points: CGFloat, scale: CGFloat = 2) -> PlatformImage {
    let scale = max(1, scale.rounded())
    guard let (cg, _) = pixels(s, points: points, scale: scale) else { return PlatformImage.blank(points) }
    return PlatformImage.of(cg, scale: scale)
  }

  /// The code's bitmap and its side in modules (quiet zone included): `width` is a whole multiple of `modules`.
  public static func pixels(_ s: String, points: CGFloat, scale: CGFloat) -> (CGImage, modules: Int)? {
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

  public static let corner: CGFloat = 8

  public var body: some View {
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
        Image(platformImage: image).interpolation(.none).resizable()
          .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
          .overlay(RoundedRectangle(cornerRadius: Self.corner, style: .continuous).strokeBorder(Color.separatorLine))
          .accessibilityLabel(Text(label))
      }
    }
    .frame(width: image.size.width, height: image.size.height)
    .setupFrame(frameName)
  }
}

extension View {
  /// Adds this view's frame to what its pieces report (a plain anchorPreference would replace theirs: a named card
  /// hid the frames of the named pieces inside it).
  public func setupFrame(_ name: String) -> some View {
    transformAnchorPreference(key: SetupFramesKey.self, value: .bounds) { $0[name] = $1 }
  }
}

