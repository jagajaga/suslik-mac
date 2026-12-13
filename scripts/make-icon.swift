// Makes Resources/AppIcon.icns from the official Суслик picture (Resources/suslik-avatar.jpg, the Android launcher's
// source), kept as it is (owner: "Icon must be super close to original"): cropped to the face exactly as the phone's
// launcher shows it, in the macOS icon frame only: an 824-point rounded square on the 1024 grid, the standard drop
// shadow, a faint top sheen and a hairline edge. Run on a Mac: `swift scripts/make-icon.swift` (needs iconutil).
//
// `--exp`: Suslik Exp's icons instead (the experimental channel's app, docs/EXPERIMENTAL.md): the same picture with an
// orange "EXP" badge low on the face, as the Android Exp launcher icon has it, so the two apps side by side in the
// Dock, Launchpad or Finder are told apart at a glance: Resources/AppIconExp.icns, and the iPhone's
// iOS/App/Assets.xcassets/AppIconExp.appiconset/AppIcon-1024.png (full bleed and opaque, as scripts/make-ios-icon.sh
// makes Suslik's). The badge grows at the smallest sizes (16 and 32 pixels), where its letters would otherwise be
// a pixel or two tall.
import AppKit

let args = CommandLine.arguments.dropFirst()
let exp = args.contains("--exp")
let root = URL(fileURLWithPath: args.first { !$0.hasPrefix("--") } ?? FileManager.default.currentDirectoryPath)


/// The phone launcher's crop of the 640x640 picture (glasses at the same place): x 23%, y 5.3% from the top, 58% wide.
let photo: CGImage = {
  let img = NSImage(contentsOf: root.appendingPathComponent("Resources/suslik-avatar.jpg"))!
  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
  let s = CGFloat(cg.width)
  return cg.cropping(to: CGRect(x: s * 0.23, y: s * 0.053, width: s * 0.58, height: s * 0.58))!
}()

/// The badge's orange (sRGB), the Android Exp icon's.
let badgeOrange = NSColor(srgbRed: 1, green: 109 / 255, blue: 0, alpha: 1)

/// The "EXP" badge: an orange pill with a white rim and white heavy letters, centred at [center], [width] wide, in the
/// current 1024-point space.
func drawBadge(center: CGPoint, width: CGFloat) {
  let height = width * 0.375
  let pill = NSRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
  let path = NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
  shadow.shadowBlurRadius = height * 0.08
  shadow.shadowOffset = NSSize(width: 0, height: -height * 0.03)
  shadow.set()
  badgeOrange.setFill()
  path.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSColor.white.setStroke()
  path.lineWidth = height * 0.07
  path.stroke()
  let font = NSFont.systemFont(ofSize: height * 0.74, weight: .heavy)
  let text = NSAttributedString(string: "EXP", attributes: [.font: font, .foregroundColor: NSColor.white, .kern: height * 0.02])
  let size = text.size()
  // Centred on the capitals (no descender in EXP), not on the line's box.
  text.draw(at: NSPoint(x: center.x - size.width / 2, y: center.y - font.capHeight / 2 + font.descender))
}

/// How wide the badge is at [px] pixels: 520 of the 1024 grid, wider where the icon is tiny.
func badgeWidth(_ px: Int) -> CGFloat { px <= 16 ? 760 : px <= 32 ? 660 : 520 }

/// Draws the icon in 1024-point space (origin bottom-left).
func draw(_ px: Int = 1024) {
  let box = NSRect(x: 100, y: 100, width: 824, height: 824)
  let plate = NSBezierPath(roundedRect: box, xRadius: 185, yRadius: 185)
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
  shadow.shadowBlurRadius = 28
  shadow.shadowOffset = NSSize(width: 0, height: -12)
  shadow.set()
  NSColor(srgbRed: 31 / 255, green: 78 / 255, blue: 95 / 255, alpha: 1).setFill()
  plate.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGraphicsContext.saveGraphicsState()
  plate.addClip()
  NSGraphicsContext.current?.imageInterpolation = .high
  NSGraphicsContext.current?.cgContext.draw(photo, in: box)
  // A faint sheen across the top, as on Apple's icons; the picture itself is untouched.
  NSGradient(colors: [NSColor.white.withAlphaComponent(0.12), NSColor.white.withAlphaComponent(0)], atLocations: [0, 1], colorSpace: .sRGB)!
    .draw(in: NSRect(x: 100, y: 640, width: 824, height: 284), angle: -90)
  NSGraphicsContext.restoreGraphicsState()
  NSColor.white.withAlphaComponent(0.2).setStroke()
  plate.lineWidth = 2
  plate.stroke()
  if exp {
    let w = badgeWidth(px)
    // Low on the plate, on the chin: the eyes and glasses stay clear. Its bottom stays inside the plate.
    drawBadge(center: CGPoint(x: 512, y: 100 + 40 + w * 0.375 / 2 + (px <= 32 ? 0 : 40)), width: w)
  }
}

/// The iPhone's icon, 1024 pixels, full bleed and opaque: the crop of make-ios-icon.sh and the badge (iOS rounds the
/// corners itself; the badge sits well inside them).
func iosIcon() -> Data {
  // No alpha channel at all (App Store icons must have none): 32 bits a pixel, the fourth skipped.
  let cg = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
  cg.interpolationQuality = .high
  cg.draw(photo, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
  drawBadge(center: CGPoint(x: 512, y: 70 + 600 * 0.375 / 2), width: 600)
  NSGraphicsContext.restoreGraphicsState()
  return NSBitmapImageRep(cgImage: cg.makeImage()!).representation(using: .png, properties: [:])!
}

func icon(_ px: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  let ctx = NSGraphicsContext(bitmapImageRep: rep)!
  NSGraphicsContext.current = ctx
  ctx.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
  draw(px)
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

let name = exp ? "AppIconExp" : "AppIcon"
let set = root.appendingPathComponent("out/\(name).iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
  try! icon(pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
  try! icon(pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/\(name).icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Resources/\(name).icns" : "iconutil failed")
if exp {
  let ios = root.appendingPathComponent("iOS/App/Assets.xcassets/AppIconExp.appiconset/AppIcon-1024.png")
  try! FileManager.default.createDirectory(at: ios.deletingLastPathComponent(), withIntermediateDirectories: true)
  try! iosIcon().write(to: ios)
  print(ios.path.replacingOccurrences(of: root.path + "/", with: ""))
}
