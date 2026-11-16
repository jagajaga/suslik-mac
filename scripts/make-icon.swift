// Makes Resources/AppIcon.icns: the Суслик (the official picture: bald head, silver wraparound sunglasses, tracksuit)
// drawn as a macOS icon: one simple illustration on the 1024 grid, an 824-point rounded square with a deep teal
// gradient (the Android icon's #1F4E5F), soft top light, and the standard drop shadow. Run on a Mac:
// `swift scripts/make-icon.swift` (writes out/AppIcon.iconset, then iconutil makes the .icns).
import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor { NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }

/// Draws the icon in 1024-point space (origin bottom-left).
func draw() {
  let box = NSRect(x: 100, y: 100, width: 824, height: 824)
  let plate = NSBezierPath(roundedRect: box, xRadius: 185, yRadius: 185)

  // Drop shadow under the plate.
  NSGraphicsContext.saveGraphicsState()
  let shadow = NSShadow()
  shadow.shadowColor = NSColor.black.withAlphaComponent(0.32)
  shadow.shadowBlurRadius = 28
  shadow.shadowOffset = NSSize(width: 0, height: -12)
  shadow.set()
  rgb(31, 78, 95).setFill()
  plate.fill()
  NSGraphicsContext.restoreGraphicsState()

  NSGraphicsContext.saveGraphicsState()
  plate.addClip()
  // Background: teal, lighter at the top.
  NSGradient(colors: [rgb(64, 140, 158), rgb(31, 78, 95), rgb(16, 46, 58)], atLocations: [0, 0.55, 1], colorSpace: .sRGB)!
    .draw(in: box, angle: -90)

  // Tracksuit: shoulders and the collar, with three white stripes on each shoulder.
  let body = NSBezierPath()
  body.move(to: NSPoint(x: 150, y: 100))
  body.curve(to: NSPoint(x: 330, y: 330), controlPoint1: NSPoint(x: 165, y: 250), controlPoint2: NSPoint(x: 230, y: 320))
  body.line(to: NSPoint(x: 694, y: 330))
  body.curve(to: NSPoint(x: 874, y: 100), controlPoint1: NSPoint(x: 794, y: 320), controlPoint2: NSPoint(x: 859, y: 250))
  body.close()
  NSGradient(colors: [rgb(110, 116, 112), rgb(72, 78, 76)], atLocations: [0, 1], colorSpace: .sRGB)!.draw(in: body, angle: -90)
  for side: CGFloat in [-1, 1] {
    for i in 0..<3 {
      let off = CGFloat(i) * 26
      let stripe = NSBezierPath()
      stripe.move(to: NSPoint(x: 512 + side * (215 + off), y: 318 - off * 0.3))
      stripe.curve(to: NSPoint(x: 512 + side * (345 + off), y: 100),
                   controlPoint1: NSPoint(x: 512 + side * (285 + off), y: 290), controlPoint2: NSPoint(x: 512 + side * (330 + off), y: 200))
      stripe.lineWidth = 13
      stripe.lineCapStyle = .round
      NSColor.white.withAlphaComponent(0.92).setStroke()
      stripe.stroke()
    }
  }
  // Collar.
  let collar = NSBezierPath()
  collar.move(to: NSPoint(x: 392, y: 352))
  collar.curve(to: NSPoint(x: 512, y: 250), controlPoint1: NSPoint(x: 400, y: 300), controlPoint2: NSPoint(x: 450, y: 262))
  collar.curve(to: NSPoint(x: 632, y: 352), controlPoint1: NSPoint(x: 574, y: 262), controlPoint2: NSPoint(x: 624, y: 300))
  collar.line(to: NSPoint(x: 600, y: 380)); collar.line(to: NSPoint(x: 424, y: 380)); collar.close()
  rgb(88, 94, 92).setFill(); collar.fill()
  let zip = NSBezierPath(); zip.move(to: NSPoint(x: 512, y: 250)); zip.line(to: NSPoint(x: 512, y: 100))
  zip.lineWidth = 5; rgb(190, 192, 188).setStroke(); zip.stroke()

  // Neck.
  let neck = NSBezierPath(roundedRect: NSRect(x: 440, y: 330, width: 144, height: 110), xRadius: 40, yRadius: 40)
  NSGradient(colors: [rgb(214, 170, 140), rgb(186, 140, 112)], atLocations: [0, 1], colorSpace: .sRGB)!.draw(in: neck, angle: -90)

  // Head: a smooth bald oval with ears, lit from the upper left.
  let head = NSBezierPath(ovalIn: NSRect(x: 352, y: 400, width: 320, height: 400))
  for x: CGFloat in [338, 642] {
    let ear = NSBezierPath(ovalIn: NSRect(x: x, y: 560, width: 44, height: 84))
    rgb(205, 156, 126).setFill(); ear.fill()
  }
  NSGradient(colors: [rgb(244, 210, 186), rgb(226, 182, 152), rgb(196, 148, 118)], atLocations: [0, 0.5, 1], colorSpace: .sRGB)!
    .draw(in: head, relativeCenterPosition: NSPoint(x: -0.3, y: 0.45))
  // The shine on top of the head.
  let shine = NSBezierPath(ovalIn: NSRect(x: 420, y: 690, width: 120, height: 70))
  NSColor.white.withAlphaComponent(0.35).setFill(); shine.fill()

  // Mouth: a straight, unimpressed line.
  let mouth = NSBezierPath(); mouth.move(to: NSPoint(x: 470, y: 478)); mouth.curve(to: NSPoint(x: 556, y: 480),
    controlPoint1: NSPoint(x: 498, y: 472), controlPoint2: NSPoint(x: 530, y: 474))
  mouth.lineWidth = 9; mouth.lineCapStyle = .round; rgb(140, 92, 76).setStroke(); mouth.stroke()
  // Nose: a soft shadow on one side.
  let nose = NSBezierPath(); nose.move(to: NSPoint(x: 522, y: 572)); nose.curve(to: NSPoint(x: 528, y: 530),
    controlPoint1: NSPoint(x: 532, y: 556), controlPoint2: NSPoint(x: 536, y: 540))
  nose.line(to: NSPoint(x: 506, y: 528))
  nose.lineWidth = 6; nose.lineCapStyle = .round; nose.lineJoinStyle = .round; rgb(180, 128, 102, 0.8).setStroke(); nose.stroke()

  // Wraparound sunglasses: two dark mirrored lenses in a silver frame across the face.
  let frame = NSBezierPath()
  frame.move(to: NSPoint(x: 340, y: 640))
  frame.curve(to: NSPoint(x: 512, y: 648), controlPoint1: NSPoint(x: 400, y: 676), controlPoint2: NSPoint(x: 470, y: 676))
  frame.curve(to: NSPoint(x: 684, y: 640), controlPoint1: NSPoint(x: 554, y: 676), controlPoint2: NSPoint(x: 624, y: 676))
  frame.curve(to: NSPoint(x: 566, y: 572), controlPoint1: NSPoint(x: 676, y: 594), controlPoint2: NSPoint(x: 620, y: 566))
  frame.curve(to: NSPoint(x: 512, y: 604), controlPoint1: NSPoint(x: 540, y: 576), controlPoint2: NSPoint(x: 524, y: 598))
  frame.curve(to: NSPoint(x: 458, y: 572), controlPoint1: NSPoint(x: 500, y: 598), controlPoint2: NSPoint(x: 484, y: 576))
  frame.curve(to: NSPoint(x: 340, y: 640), controlPoint1: NSPoint(x: 404, y: 566), controlPoint2: NSPoint(x: 348, y: 594))
  frame.close()
  NSGradient(colors: [rgb(236, 238, 242), rgb(150, 156, 166)], atLocations: [0, 1], colorSpace: .sRGB)!.draw(in: frame, angle: -90)
  for side: CGFloat in [-1, 1] {
    let lens = NSBezierPath()
    let c = 512 + side * 88
    lens.move(to: NSPoint(x: c - side * 64, y: 640))
    lens.curve(to: NSPoint(x: c + side * 78, y: 634), controlPoint1: NSPoint(x: c - side * 10, y: 662), controlPoint2: NSPoint(x: c + side * 50, y: 660))
    lens.curve(to: NSPoint(x: c - side * 4, y: 586), controlPoint1: NSPoint(x: c + side * 76, y: 604), controlPoint2: NSPoint(x: c + side * 40, y: 582))
    lens.curve(to: NSPoint(x: c - side * 64, y: 640), controlPoint1: NSPoint(x: c - side * 40, y: 590), controlPoint2: NSPoint(x: c - side * 64, y: 614))
    lens.close()
    NSGradient(colors: [rgb(70, 86, 110), rgb(18, 22, 30)], atLocations: [0, 1], colorSpace: .sRGB)!.draw(in: lens, angle: -70)
    // The sky in the lens.
    let glint = NSBezierPath(ovalIn: NSRect(x: c - 30, y: 624, width: 46, height: 14))
    NSColor.white.withAlphaComponent(0.55).setFill(); glint.fill()
  }

  // Soft light across the top of the plate (the macOS 26 glass sheen).
  NSGradient(colors: [NSColor.white.withAlphaComponent(0.16), NSColor.white.withAlphaComponent(0)], atLocations: [0, 1], colorSpace: .sRGB)!
    .draw(in: NSRect(x: 100, y: 600, width: 824, height: 324), angle: -90)
  NSGraphicsContext.restoreGraphicsState()

  // A hairline edge so the shape holds on any background.
  NSColor.white.withAlphaComponent(0.22).setStroke()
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
