import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The demo's "How things work" chat: answers with pictures drawn in them (```view blocks), headings, a rule and web
/// sources, for the screenshots, the scroll benchmark and for trying them by hand.
extension DemoBackend {
  public static let drawingsChatId: Int64 = 112

  public static func drawingsChat(_ t: TimeInterval) -> [Message] {
    func bot(_ id: Int64, _ text: String, _ ago: Double) -> Message {
      Message(id: id, chatId: drawingsChatId, role: "assistant", text: text, date: t - ago)
    }
    func me(_ id: Int64, _ text: String, _ ago: Double) -> Message {
      var m = Message(id: id, chatId: drawingsChatId, role: "user", text: text, date: t - ago, clientId: "demo-\(drawingsChatId)-\(id)")
      m.delivery = "sent"
      return m
    }
    return [
      me(1, "How does quicksort work?", 660_000),
      bot(2, drawingAnswers[0], 659_900),
      me(3, "And how is sourdough made? I have a Saturday.", 655_000),
      bot(4, drawingAnswers[1], 654_900),
      me(5, "Is the boat ready for the weekend?", 650_000),
      bot(6, drawingAnswers[2], 649_900),
    ]
  }

  /// The answers themselves: free drawing, a plan in boxes, and a small board of numbers.
  public static let drawingAnswers: [String] = [
    #"""
    # Quicksort

    Quicksort repeats one move: **pick a pivot, then split the list around it.** Everything smaller goes to its left, everything larger to its right. [Algorithms, a primer](https://algorithms.example/quicksort)

    ```view
    <title>One pass of quicksort</title>
    <svg viewBox="0 0 360 172">
      <text x="310" y="24" text-anchor="middle" font-size="13" fill="violet">pivot</text>
      <g fill="grey/15" stroke="border">
        <rect x="35" y="32" width="32" height="32" rx="6"/><rect x="72" y="32" width="32" height="32" rx="6"/>
        <rect x="109" y="32" width="32" height="32" rx="6"/><rect x="146" y="32" width="32" height="32" rx="6"/>
        <rect x="183" y="32" width="32" height="32" rx="6"/><rect x="220" y="32" width="32" height="32" rx="6"/>
        <rect x="257" y="32" width="32" height="32" rx="6"/>
      </g>
      <rect x="294" y="32" width="32" height="32" rx="6" fill="violet/20" stroke="violet"/>
      <g text-anchor="middle" font-size="14" fill="text">
        <text x="51" y="53">6</text><text x="88" y="53">3</text><text x="125" y="53">8</text><text x="162" y="53">1</text>
        <text x="199" y="53">5</text><text x="236" y="53">2</text><text x="273" y="53">7</text>
        <text x="310" y="53" font-weight="600" fill="violet">4</text>
      </g>
      <path d="M180 72 V98 M174 92 L180 100 L186 92" fill="none" stroke="muted" stroke-width="1.5"/>
      <text x="192" y="90" font-size="13" fill="muted">one pass</text>
      <g fill="blue/15" stroke="blue">
        <rect x="15" y="106" width="32" height="32" rx="6"/><rect x="52" y="106" width="32" height="32" rx="6"/>
        <rect x="89" y="106" width="32" height="32" rx="6"/>
      </g>
      <rect x="145" y="106" width="32" height="32" rx="6" fill="green/20" stroke="green"/>
      <g fill="orange/15" stroke="orange">
        <rect x="201" y="106" width="32" height="32" rx="6"/><rect x="238" y="106" width="32" height="32" rx="6"/>
        <rect x="275" y="106" width="32" height="32" rx="6"/><rect x="312" y="106" width="32" height="32" rx="6"/>
      </g>
      <g text-anchor="middle" font-size="14" fill="text">
        <text x="31" y="127">3</text><text x="68" y="127">1</text><text x="105" y="127">2</text>
        <text x="161" y="127" font-weight="600" fill="green">4</text>
        <text x="217" y="127">5</text><text x="254" y="127">8</text><text x="291" y="127">7</text><text x="328" y="127">6</text>
      </g>
      <g text-anchor="middle" font-size="13">
        <text x="68" y="160" fill="blue">smaller than 4</text><text x="161" y="160" fill="green">in place</text>
        <text x="272" y="160" fill="orange">larger than 4</text>
      </g>
    </svg>
    ```

    ## How fast it is

    It depends on the pivot:

    ```view
    <title>Good pivot and bad pivot</title>
    <grid cols="2" gap="10">
      <col pad="14" r="12" fill="green/10" stroke="green/40" gap="6">
        <text size="13" weight="600" color="green">Pivot near the middle</text>
        <text size="14">Each split halves the problem, so there are about log₂ n levels of passes.</text>
        <text size="13" color="muted">about 20 million comparisons for 1,000,000 items</text>
      </col>
      <col pad="14" r="12" fill="red/10" stroke="red/40" gap="6">
        <text size="13" weight="600" color="red">Pivot always the extreme</text>
        <text size="14">Each split removes only one element, as with a list that is already sorted.</text>
        <text size="13" color="muted">about 500 billion comparisons for 1,000,000 items</text>
      </col>
    </grid>
    ```

    ### In practice

    Libraries pick the pivot at random, or the median of three. [Course notes, week 3](https://course.example/week-3) [A longer comparison of sorting methods](https://sorting.example/compare)
    """#,
    #"""
    ## Sourdough in one day

    Most of the day is waiting. Your own work is about 40 minutes.

    ```view
    <title>Sourdough, hour by hour</title>
    <col gap="0">
      <row gap="12" align="start"><stack w="40" h="58"><svg viewBox="0 0 40 58"><line x1="20" y1="36" x2="20" y2="58" stroke="border" stroke-width="2"/><circle cx="20" cy="18" r="17" fill="orange/20"/></svg><col w="40" h="36" align="center" justify="center"><icon name="wheat" size="18" color="orange"/></col></stack><col grow="1" gap="2"><text weight="600">8:00 Mix</text><text size="14" color="muted">500 g flour, 350 g water, 100 g starter; salt after 30 min</text></col></row>
      <row gap="12" align="start"><stack w="40" h="58"><svg viewBox="0 0 40 58"><line x1="20" y1="0" x2="20" y2="58" stroke="border" stroke-width="2"/><circle cx="20" cy="18" r="18" fill="surface"/><circle cx="20" cy="18" r="17" fill="blue/20"/></svg><col w="40" h="36" align="center" justify="center"><icon name="hand" size="18" color="blue"/></col></stack><col grow="1" gap="2"><text weight="600">9:00 Fold, four times</text><text size="14" color="muted">every 30 min, then leave it until it has grown by half</text></col></row>
      <row gap="12" align="start"><stack w="40" h="58"><svg viewBox="0 0 40 58"><line x1="20" y1="0" x2="20" y2="58" stroke="border" stroke-width="2"/><circle cx="20" cy="18" r="18" fill="surface"/><circle cx="20" cy="18" r="17" fill="violet/20"/></svg><col w="40" h="36" align="center" justify="center"><icon name="refrigerator" size="18" color="violet"/></col></stack><col grow="1" gap="2"><text weight="600">14:00 Shape and chill</text><text size="14" color="muted">2 hours in the fridge make it easy to score</text></col></row>
      <row gap="12" align="start"><stack w="40" h="40"><svg viewBox="0 0 40 40"><line x1="20" y1="0" x2="20" y2="18" stroke="border" stroke-width="2"/><circle cx="20" cy="18" r="18" fill="surface"/><circle cx="20" cy="18" r="17" fill="red/20"/></svg><col w="40" h="36" align="center" justify="center"><icon name="flame" size="18" color="red"/></col></stack><col grow="1" gap="2"><text weight="600">16:30 Bake</text><text size="14" color="muted">20 min under a lid at 250 °C, 25 min without at 220 °C</text></col></row>
    </col>
    ```

    ---

    It is done when it sounds hollow from below. [Bread, slowly](https://bread.example/sourdough)
    """#,
    #"""
    Almost: everything is on board except the **gas**, and Sunday gets windy.

    ```view
    <title>The boat, ready for the weekend</title>
    <row gap="16" align="center" pad="16" r="14" fill="card" stroke="border">
      <stack w="84" h="84">
        <svg viewBox="0 0 84 84">
          <circle cx="42" cy="42" r="36" fill="none" stroke="green/20" stroke-width="8"/>
          <circle cx="42" cy="42" r="36" fill="none" stroke="green" stroke-width="8" stroke-linecap="round" stroke-dasharray="190 227" transform="rotate(-90 42 42)"/>
        </svg>
        <col w="84" h="84" align="center" justify="center"><text size="20" weight="700">84 %</text></col>
      </stack>
      <col grow="1" gap="4"><text size="17" weight="600">Ready, one thing to buy</text><text size="14" color="muted">21 of 25 checks done. The gas bottle is empty; the chandlery is open until 18:00.</text></col>
    </row>
    <grid cols="3" gap="10">
      <col pad="12" r="12" fill="card" stroke="border" gap="4"><row gap="6" align="center"><icon name="fuel" size="16" color="blue"/><text size="13" color="muted">Fuel</text></row><text size="22" weight="700">46 l</text><text size="13" color="muted">of 60 l</text></col>
      <col pad="12" r="12" fill="card" stroke="border" gap="4"><row gap="6" align="center"><icon name="battery-charging" size="16" color="green"/><text size="13" color="muted">Battery</text></row><text size="22" weight="700">12.8 V</text><text size="13" color="muted">charging</text></col>
      <col pad="12" r="12" fill="card" stroke="border" gap="4"><row gap="6" align="center"><icon name="wind" size="16" color="orange"/><text size="13" color="muted">Sunday</text></row><text size="22" weight="700">9 m/s</text><text size="13" color="muted">from the west</text></col>
    </grid>
    ```

    Leave on Saturday morning and be back before noon on Sunday. [Harbour forecast](https://harbour.example/forecast)
    """#,
  ]

  /// The demo's site icons, in place of the server's route: a letter's worth of colour for two sites, none for the rest.
  public func siteIcon(host: String) async throws -> Data {
    let colors: [String: CGColor] = ["algorithms.example": CGColor(srgbRed: 0.45, green: 0.36, blue: 0.85, alpha: 1),
                                     "bread.example": CGColor(srgbRed: 0.82, green: 0.5, blue: 0.2, alpha: 1)]
    guard let color = colors[host] else { throw GatewayError(status: 404, message: "No icon") }
    let side = 64
    guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: side, height: side), cornerWidth: 14, cornerHeight: 14, transform: nil))
    ctx.setFillColor(color); ctx.fillPath()
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 1)); ctx.setLineWidth(8); ctx.setLineCap(.round)
    for (i, w) in [32, 20, 26].enumerated() {
      let y = 46 - i * 14
      ctx.move(to: CGPoint(x: 16, y: y)); ctx.addLine(to: CGPoint(x: 16 + w, y: y))
    }
    ctx.strokePath()
    guard let image = ctx.makeImage() else { return Data() }
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
  }
}
