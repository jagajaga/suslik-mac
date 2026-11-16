// Makes Resources/AppIcon.icns from the official Суслик picture (Resources/suslik-avatar.jpg, the Android launcher's
// source), kept as it is (owner: "Icon must be super close to original"): cropped to the face exactly as the phone's
// launcher shows it, in the macOS icon frame only: an 824-point rounded square on the 1024 grid, the standard drop
// shadow, a faint top sheen and a hairline edge. Run on a Mac: `swift scripts/make-icon.swift` (needs iconutil).
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)


/// The phone launcher's crop of the 640x640 picture (glasses at the same place): x 23%, y 5.3% from the top, 58% wide.
let photo: CGImage = {
  let img = NSImage(contentsOf: root.appendingPathComponent("Resources/suslik-avatar.jpg"))!
  let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil)!
  let s = CGFloat(cg.width)
  return cg.cropping(to: CGRect(x: s * 0.23, y: s * 0.053, width: s * 0.58, height: s * 0.58))!
}()

/// Draws the icon in 1024-point space (origin bottom-left).
func draw() {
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
}

func icon(_ px: Int) -> Data {
  let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  let ctx = NSGraphicsContext(bitmapImageRep: rep)!
  NSGraphicsContext.current = ctx
  ctx.cgContext.scaleBy(x: CGFloat(px) / 1024, y: CGFloat(px) / 1024)
  draw()
  NSGraphicsContext.restoreGraphicsState()
  return rep.representation(using: .png, properties: [:])!
}

let set = root.appendingPathComponent("out/AppIcon.iconset")
try? FileManager.default.removeItem(at: set)
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for pt in [16, 32, 128, 256, 512] {
  try! icon(pt).write(to: set.appendingPathComponent("icon_\(pt)x\(pt).png"))
  try! icon(pt * 2).write(to: set.appendingPathComponent("icon_\(pt)x\(pt)@2x.png"))
}
let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", set.path, "-o", root.appendingPathComponent("Resources/AppIcon.icns").path]
try! p.run(); p.waitUntilExit()
print(p.terminationStatus == 0 ? "Resources/AppIcon.icns" : "iconutil failed")
