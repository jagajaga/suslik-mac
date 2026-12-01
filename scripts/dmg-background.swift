// SPDX-License-Identifier: GPL-2.0-or-later
// The disk image window's background (scripts/make-dmg.sh): a light, dithered top-to-bottom wash, an arrow from the app
// to the Applications shortcut and one line saying what to do.
//
//   swift scripts/dmg-background.swift OUT_DIR WIDTH HEIGHT APP_X APPS_X ICON_Y
//
// Writes OUT_DIR/background.png (WIDTH x HEIGHT) and OUT_DIR/background@2x.png (twice that), all sizes in the window's
// points, icon centres measured from the top left as Finder's icon positions are. The wash is computed per pixel with
// triangular noise of one level before rounding, so the few 8-bit levels it falls through show no bands.
import AppKit
import CoreGraphics
import CoreText

let a = CommandLine.arguments
guard a.count == 7, let w = Int(a[2]), let h = Int(a[3]), let appX = Double(a[4]), let appsX = Double(a[5]),
      let iconY = Double(a[6]) else {
  FileHandle.standardError.write("usage: dmg-background.swift OUT_DIR WIDTH HEIGHT APP_X APPS_X ICON_Y\n".data(using: .utf8)!)
  exit(2)
}
let out = URL(fileURLWithPath: a[1])

/// A small seeded generator: the picture is the same on every build.
struct Rand {
  var s: UInt64 = 0x9E37_79B9_7F4A_7C15
  mutating func next() -> Double {
    s ^= s << 13; s ^= s >> 7; s ^= s << 17
    return Double(s >> 11) / Double(1 << 53)
  }
}

func srgb(_ hex: UInt32) -> (Double, Double, Double) {
  (Double((hex >> 16) & 0xFF), Double((hex >> 8) & 0xFF), Double(hex & 0xFF))
}

func render(scale: Int) -> Data {
  let pw = w * scale, ph = h * scale
  let space = CGColorSpace(name: CGColorSpace.sRGB)!
  let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  // The wash: #FCFCFD at the top to #EEF0F4 at the bottom, dithered.
  let top = srgb(0xFCFCFD), bottom = srgb(0xEEF0F4)
  let buf = ctx.data!.bindMemory(to: UInt8.self, capacity: pw * ph * 4)
  var r = Rand()
  for y in 0..<ph {
    // Row 0 of the buffer is the top of the picture.
    let t = Double(y) / Double(max(ph - 1, 1))
    let base = (top.0 + (bottom.0 - top.0) * t, top.1 + (bottom.1 - top.1) * t, top.2 + (bottom.2 - top.2) * t)
    for x in 0..<pw {
      let n = r.next() + r.next() - 1  // triangular, -1...1
      let i = (y * pw + x) * 4
      buf[i] = UInt8(max(0, min(255, (base.0 + n).rounded())))
      buf[i + 1] = UInt8(max(0, min(255, (base.1 + n).rounded())))
      buf[i + 2] = UInt8(max(0, min(255, (base.2 + n).rounded())))
      buf[i + 3] = 255
    }
  }
  // Drawing in points from the top left.
  ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
  ctx.translateBy(x: 0, y: CGFloat(h))
  ctx.scaleBy(x: 1, y: -1)

  // The arrow: from just right of the app's icon to just left of the Applications icon, a short, quiet stroke.
  let gap = 92.0, head = 14.0
  let x0 = appX + gap, x1 = appsX - gap
  ctx.setStrokeColor(CGColor(srgbRed: 0.68, green: 0.70, blue: 0.75, alpha: 1))
  ctx.setLineWidth(4)
  ctx.setLineCap(.round)
  ctx.setLineJoin(.round)
  ctx.move(to: CGPoint(x: x0, y: iconY))
  ctx.addLine(to: CGPoint(x: x1 - 2, y: iconY))
  ctx.strokePath()
  ctx.move(to: CGPoint(x: x1 - head, y: iconY - head))
  ctx.addLine(to: CGPoint(x: x1, y: iconY))
  ctx.addLine(to: CGPoint(x: x1 - head, y: iconY + head))
  ctx.strokePath()

  // The line under the icons and their names.
  let text = "Drag Suslik to Applications to install it"
  let font = NSFont.systemFont(ofSize: 15, weight: .regular)
  let attrs: [NSAttributedString.Key: Any] = [
    .font: font, .foregroundColor: NSColor(srgbRed: 0.40, green: 0.42, blue: 0.47, alpha: 1),
  ]
  let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
  let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
  let baseline = iconY + 64 + 30 + 44   // the icon's lower half, its name, then air
  ctx.saveGState()
  ctx.textMatrix = .identity
  ctx.translateBy(x: (Double(w) - bounds.width) / 2 - bounds.minX, y: baseline)
  ctx.scaleBy(x: 1, y: -1)
  ctx.textPosition = .zero
  CTLineDraw(line, ctx)
  ctx.restoreGState()

  let image = ctx.makeImage()!
  let rep = NSBitmapImageRep(cgImage: image)
  rep.size = NSSize(width: w, height: h)  // 72 dpi at 1x, 144 at 2x: both are WIDTH x HEIGHT points
  return rep.representation(using: .png, properties: [:])!
}

try render(scale: 1).write(to: out.appendingPathComponent("background.png"))
try render(scale: 2).write(to: out.appendingPathComponent("background@2x.png"))
