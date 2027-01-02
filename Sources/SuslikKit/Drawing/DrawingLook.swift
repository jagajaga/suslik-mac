import CoreGraphics
import CoreText
import Foundation
import Synchronization

/// What a drawing is made of in these apps: Apple's look. The bot says what is drawn and where; every colour, corner,
/// letter and icon is decided here, and the layout and the painter ask (they hold none of their own:
/// DrawingLookTests). The system's own colours and symbols are read by SuslikUI (DrawingLook+System.swift).
enum DrawingLook {
  // MARK: corners

  /// The corner of the app's own cards (CardView).
  static let cardCorner: CGFloat = 16
  /// The least of a card inside a card.
  static let innerCorner: CGFloat = 8

  /// The card a box stands in: its corner, and how far inside its edge the box is.
  struct Outer { var corner: CGFloat; var pad: CGFloat }

  /// A box's corner from the one asked for (nil: none was).
  static func corner(_ asked: CGFloat?, _ size: CGSize, in outer: Outer?) -> CGFloat {
    let half = max(0, min(size.width, size.height) / 2)
    if let asked {
      // A pill, a circle.
      if asked >= half { return half }
      if asked < 10 || asked > 28 { return asked }
    }
    let card = outer.map { min(cardCorner, max(innerCorner, $0.corner - $0.pad)) } ?? cardCorner
    return min(half, card)
  }

  /// How much larger than its own units a free drawing gets in a wide chat, when it was given no width: its words stay
  /// near the size of the answer's.
  static let enlarged: CGFloat = 1.25

  /// The largest box that, filled and with one icon in it, is an icon's tile.
  static let maxTile: CGFloat = 48
  /// How much of a tile or a round badge its icon takes at the most, when the reader's text is large.
  static let inBadge: CGFloat = 0.62
  /// A tile's corner: an app icon's, unless a circle was asked for.
  static func tileCorner(_ side: CGFloat, asked: CGFloat?) -> CGFloat {
    if let asked, asked >= side / 2 { return side / 2 }
    return side * 0.225
  }

  /// A box with the system's continuous corners: the curve sets in before the arc and leaves it gently. Where a side is
  /// too short for that the curve gets shorter, down to a plain half circle in a pill.
  static func box(_ r: CGRect, _ corner: CGFloat) -> CGPath {
    let half = min(r.width, r.height) / 2, q = min(corner, half)
    guard q > 0.01 else { return CGPath(rect: r, transform: nil) }
    let smooth = min(0.6, half / q - 1)
    guard smooth > 0.01 else { return CGPath(roundedRect: r, cornerWidth: q, cornerHeight: q, transform: nil) }
    let turn = smooth * .pi / 4
    let arc = sin(.pi / 4 - turn) * q * 2.squareRoot()
    let c = q * tan(turn / 2) * cos(turn), d = c * tan(turn)
    let reach = (1 + smooth) * q
    let b = (reach - arc - c - d) / 3, a = 2 * b
    let path = CGMutablePath()
    // One corner, its edge running right into it and down out of it; the other three are turns of it.
    let corners: [(CGPoint, CGFloat)] = [(CGPoint(x: r.maxX, y: r.minY), 0), (CGPoint(x: r.maxX, y: r.maxY), .pi / 2),
                                         (CGPoint(x: r.minX, y: r.maxY), .pi), (CGPoint(x: r.minX, y: r.minY), -.pi / 2)]
    for (i, (at, angle)) in corners.enumerated() {
      let t = CGAffineTransform(translationX: at.x, y: at.y).rotated(by: angle)
      func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }
      let start = p(-reach, 0)
      if i == 0 { path.move(to: start, transform: t) } else { path.addLine(to: start, transform: t) }
      path.addCurve(to: p(-reach + a + b + c, d), control1: p(-reach + a, 0), control2: p(-reach + a + b, 0), transform: t)
      path.addArc(center: p(-q, q), radius: q, startAngle: turn - .pi / 2, endAngle: -turn, clockwise: false, transform: t)
      path.addCurve(to: p(0, reach), control1: p(0, reach - a - b), control2: p(0, reach - a), transform: t)
    }
    path.closeSubpath()
    return path
  }

  // MARK: colours

  /// A box's fill: a thin tint of a hue is the hue's soft container, a whole hue under words one they can be read on.
  static func fill(_ c: DrawingColor, holds: Bool) -> DrawingColor {
    guard case .named(let n, let o) = c, n.isHue, o > 0 else { return c }
    if o <= 0.35 { return .soft(n) }
    return holds && o >= 0.95 ? .solid(n) : c
  }

  /// How much of the hue a soft container has.
  static func softness(dark: Bool) -> CGFloat { dark ? 0.21 : 0.14 }

  /// The system's hues as it gives them with increased contrast: for words and signs the plain ones are too faint for.
  /// (AppKit tells them only while the reader has that set, so they are written down here.)
  static func clear(_ hue: DrawingPalette.Role, dark: Bool) -> DrawingPalette.RGBA? {
    (dark ? clearDark : clearLight)[hue].map { .init(hex: $0) }
  }

  private static let clearLight: [DrawingPalette.Role: Int] = [
    .red: 0xe9152d, .orange: 0xc55300, .yellow: 0xa16a00, .green: 0x008932, .teal: 0x008198, .blue: 0x1e6ef4, .violet: 0xb02fc2, .pink: 0xe7124d, .brown: 0x956d51, .grey: 0x6c6c70,
  ]
  private static let clearDark: [DrawingPalette.Role: Int] = [
    .red: 0xff6165, .orange: 0xffa056, .yellow: 0xfedf43, .green: 0x4ad968, .teal: 0x3bdbe0, .blue: 0x5cb8ff, .violet: 0xea8dff, .pink: 0xff8ac4, .brown: 0xdba679, .grey: 0xaeaeb2,
  ]

  /// Behind a piece of code in a sentence.
  static let code = DrawingColor.named(.grey, opacity: 0.18)

  /// What is to be read on a ground, or only seen.
  enum Ink { case words, sign }

  /// The least contrast with what is under it; more where the reader asked the system for it.
  static func contrast(_ ink: Ink, increased: Bool) -> CGFloat {
    switch ink {
    case .words: increased ? 7 : 4.5
    case .sign: increased ? 4.5 : 3
    }
  }

  // MARK: letters

  /// The size of a text written as [size], at the reader's text size ([scale]: of body text). The Mac's text grows in
  /// proportion; the iPhone's as its text styles do: every size by about as much as body text, the largest by less.
  static func size(_ size: CGFloat, _ scale: CGFloat) -> CGFloat {
    #if os(macOS)
    max(11, size * scale)
    #else
    max(11, size + 17 * (scale - 1) * (size > 20 ? max(0.4, 1 - (size - 20) / 50) : 1))
    #endif
  }

  private struct FontKey: Hashable { let size: CGFloat, weight: CGFloat, italic: Bool, mono: Bool }
  private struct Fonts: @unchecked Sendable { var made: [FontKey: CTFont] = [:] }
  private static let fonts = Mutex(Fonts())

  /// SF, as the apps' own text has it, at the weight it has nearest to the one asked for (CSS's: 400 regular, 600
  /// semibold, 700 bold); SF Mono for code.
  static func font(_ look: DrawingText.Look) -> CTFont {
    let key = FontKey(size: look.size, weight: look.weight, italic: look.italic, mono: look.mono)
    return fonts.withLock { f in
      if let hit = f.made[key] { return Unchecked(hit) }
      // The system's weights: -1...1, regular 0.
      let steps: [(CGFloat, CGFloat)] = [(100, -0.8), (200, -0.6), (300, -0.4), (400, 0), (500, 0.23), (600, 0.3), (700, 0.4), (800, 0.56), (900, 0.62)]
      let weight = steps.min { abs($0.0 - look.weight) < abs($1.0 - look.weight) }?.1 ?? 0
      let base: CTFont = look.mono
        ? CTFontCreateWithName(".AppleSystemUIFontMonospaced-Regular" as CFString, look.size, nil)
        : CTFontCreateUIFontForLanguage(.system, look.size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, look.size, nil)
      var traits: [CFString: Any] = [kCTFontWeightTrait: weight]
      if look.italic { traits[kCTFontSlantTrait] = 0.07; traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
      let plain = weight == 0 && !look.italic
      let made = plain ? base : CTFontCreateCopyWithAttributes(base, look.size, nil,
                                                               CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary))
      if f.made.count > 400 { f.made.removeAll() }
      f.made[key] = made
      return Unchecked(made)
    }.value
  }

  // MARK: icons

  /// The system's symbol for an icon of Lucide's, where it has the same thing.
  static func symbol(_ name: String) -> String? { symbols[name.trimmingCharacters(in: .whitespaces).lowercased()] }

  /// Whether a drawing's icons are the system's symbols: when every one of them has one, so that two sets never mix. A
  /// name nobody knows draws nothing and does not count.
  static func usesSymbols(_ root: DrawingNode) -> Bool {
    func all(_ n: DrawingNode) -> Bool {
      n.nodes.allSatisfy { k in
        if k.tag == "icon", let name = k["name"], symbol(name) == nil, DrawingIcons.icon(name) != nil { return false }
        return all(k)
      }
    }
    return all(root)
  }

  /// The font size of a symbol in an icon's box of 1: as large as Lucide's own shapes are in theirs.
  static let symbolSize: CGFloat = 0.76

  /// The line of a Lucide icon (of 24 units) beside text of a weight.
  static func line(_ weight: CGFloat) -> CGFloat { min(2.75, max(1.25, 1.75 + (weight - 400) / 400)) }

  /// Lucide's name=SF Symbols' name (one word where they are the same). Only symbols the oldest supported system has, none
  /// that Apple keeps for its own products, and only where both show the same thing.
  static let symbols: [String: String] = {
    var out: [String: String] = [:]
    for word in table.split(whereSeparator: \.isWhitespace) {
      let pair = word.split(separator: "=")
      out[String(pair[0])] = String(pair[pair.count - 1])
    }
    return out
  }()

  private static let table = """
    activity=waveform.path.ecg alarm-clock=alarm archive=archivebox arrow-down=arrow.down arrow-down-left=arrow.down.left
    arrow-down-right=arrow.down.right arrow-down-up=arrow.up.arrow.down arrow-left=arrow.left arrow-left-right=arrow.left.arrow.right
    arrow-right=arrow.right arrow-right-left=arrow.left.arrow.right arrow-up=arrow.up arrow-up-down=arrow.up.arrow.down arrow-up-left=arrow.up.left
    arrow-up-right=arrow.up.right at-sign=at atom award=medal baby=figure.child backpack badge-check=checkmark.seal ban=nosign bandage banknote
    bar-chart=chart.bar bar-chart-2=chart.bar bar-chart-3=chart.bar battery=battery.100percent battery-charging=battery.100percent.bolt
    battery-full=battery.100percent battery-low=battery.25percent battery-medium=battery.50percent beaker=flask bed=bed.double bed-double=bed.double
    bed-single=bed.double bell bell-off=bell.slash bell-ring=bell.and.waves.left.and.right bike=bicycle bird bold book=book.closed
    book-marked=text.book.closed book-open=book book-open-text=book book-text=text.book.closed bookmark box=shippingbox boxes=shippingbox brain
    brain-circuit=brain briefcase briefcase-business=briefcase briefcase-medical=cross.case brush=paintbrush bug=ladybug building
    building-2=building.2 bus bus-front=bus cable=cable.connector cake=birthday.cake cake-slice=birthday.cake calculator=plus.forwardslash.minus
    calendar calendar-check=calendar.badge.checkmark calendar-clock=calendar.badge.clock calendar-days=calendar calendar-plus=calendar.badge.plus
    camera car=car.side car-front=car carrot cat chart-bar=chart.bar.xaxis chart-bar-big=chart.bar.xaxis chart-column=chart.bar
    chart-column-big=chart.bar chart-column-increasing=chart.bar chart-line=chart.xyaxis.line chart-no-axes-column=chart.bar
    chart-no-axes-column-increasing=cellularbars chart-pie=chart.pie chart-scatter=chart.dots.scatter check=checkmark check-circle=checkmark.circle
    check-circle-2=checkmark.circle chevron-down=chevron.down chevron-left=chevron.left chevron-right=chevron.right chevron-up=chevron.up
    chevrons-down=chevron.down.2 chevrons-left=chevron.left.2 chevrons-right=chevron.right.2 chevrons-up=chevron.up.2
    chevrons-up-down=chevron.up.chevron.down circle circle-alert=exclamationmark.circle circle-arrow-down=arrow.down.circle
    circle-arrow-left=arrow.left.circle circle-arrow-right=arrow.right.circle circle-arrow-up=arrow.up.circle circle-check=checkmark.circle
    circle-check-big=checkmark.circle circle-dashed=circle.dashed circle-divide=divide.circle circle-dollar-sign=dollarsign.circle
    circle-dot=smallcircle.filled.circle circle-ellipsis=ellipsis.circle circle-equal=equal.circle circle-help=questionmark.circle
    circle-minus=minus.circle circle-off=circle.slash circle-pause=pause.circle circle-play=play.circle circle-plus=plus.circle
    circle-question-mark=questionmark.circle circle-slash=circle.slash circle-stop=stop.circle circle-user=person.circle
    circle-user-round=person.circle circle-x=xmark.circle clapperboard=movieclapper clipboard clipboard-list=list.clipboard clock clock-3=clock
    clock-4=clock cloud cloud-drizzle=cloud.drizzle cloud-fog=cloud.fog cloud-hail=cloud.hail cloud-lightning=cloud.bolt cloud-moon=cloud.moon
    cloud-rain=cloud.rain cloud-rain-wind=cloud.heavyrain cloud-snow=cloud.snow cloud-sun=cloud.sun cloud-sun-rain=cloud.sun.rain cloudy=cloud
    code=chevron.left.forwardslash.chevron.right code-xml=chevron.left.forwardslash.chevron.right coffee=cup.and.saucer cog=gearshape
    compass=location.north.circle contact=person.crop.square copy=document.on.document cpu credit-card=creditcard cross crosshair=scope crown
    database=cylinder.split.1x2 delete=delete.left dice-1=die.face.1 dice-2=die.face.2 dice-3=die.face.3 dice-4=die.face.4 dice-5=die.face.5
    dice-6=die.face.6 dices=dice divide dog dollar-sign=dollarsign door-closed=door.left.hand.closed door-open=door.left.hand.open
    download=square.and.arrow.down droplet=drop droplets=drop dumbbell ear earth=globe.europe.africa ellipsis equal eraser euro=eurosign
    expand=arrow.up.left.and.arrow.down.right external-link=arrow.up.forward.square eye eye-off=eye.slash fan file=document
    file-plus=document.badge.plus file-text=text.document files=document.on.document film filter=line.3.horizontal.decrease
    fire-extinguisher=fire.extinguisher fish flag flag-triangle-right=flag flame flashlight=flashlight.on.fill flask-conical=flask flask-round=flask
    flower=camera.macro focus=viewfinder folder folder-open=folder footprints=shoeprints.fill fork-knife=fork.knife fuel=fuelpump
    gamepad=gamecontroller gamepad-2=gamecontroller gauge=gauge.with.dots.needle.50percent gift git-branch=arrow.triangle.branch
    git-fork=arrow.triangle.branch git-merge=arrow.triangle.merge git-pull-request=arrow.triangle.pull glasses=eyeglasses globe globe-2=globe
    graduation-cap=graduationcap grid-2x2=square.grid.2x2 grid-3x3=square.grid.3x3 guitar=guitars hammer hand=hand.raised hard-drive=internaldrive
    hash=number headphones heart heart-pulse=waveform.path.ecg help-circle=questionmark.circle hexagon highlighter history=clock.arrow.circlepath
    home=house hotel=bed.double hourglass house image=photo images=photo.on.rectangle inbox=tray infinity info=info.circle italic key key-round=key
    keyboard lamp=lamp.table lamp-desk=lamp.desk landmark=building.columns languages=character.bubble laptop=laptopcomputer layers=square.3.layers.3d
    layout-dashboard=rectangle.3.group layout-grid=square.grid.2x2 leaf library=books.vertical life-buoy=lifepreserver lightbulb
    lightbulb-off=lightbulb.slash link list=list.bullet list-checks=checklist list-ordered=list.number list-todo=checklist loader=rays
    locate=location.viewfinder lock lock-keyhole=lock lock-open=lock.open log-in=rectangle.portrait.and.arrow.forward
    log-out=rectangle.portrait.and.arrow.right luggage=suitcase.rolling mail=envelope mail-open=envelope.open map map-pin=mappin
    map-pinned=mappin maximize=arrow.up.left.and.arrow.down.right maximize-2=arrow.up.left.and.arrow.down.right medal megaphone
    menu=line.3.horizontal merge=arrow.triangle.merge message-circle=bubble message-circle-question-mark=questionmark.bubble
    message-square=bubble.left message-square-text=text.bubble messages-square=bubble.left.and.bubble.right mic=microphone mic-off=microphone.slash
    milestone=signpost.right minimize=arrow.down.right.and.arrow.up.left minus monitor=display moon moon-star=moon.stars more-horizontal=ellipsis
    mountain=mountain.2 mountain-snow=mountain.2 mouse=computermouse mouse-pointer=cursorarrow move=arrow.up.and.down.and.arrow.left.and.right
    move-down=arrow.down move-left=arrow.left move-right=arrow.right move-up=arrow.up music=music.note music-2=music.note navigation=location.north
    network newspaper notebook=book.closed notebook-pen=square.and.pencil octagon octagon-alert=exclamationmark.octagon octagon-x=xmark.octagon
    package=shippingbox package-check=shippingbox paint-bucket=paintbrush paintbrush palette=paintpalette panel-left=sidebar.left
    panel-right=sidebar.right paperclip parking-circle=parkingsign.circle party-popper=party.popper pause paw-print=pawprint pen=pencil
    pen-line=pencil.line pencil pencil-line=pencil.line pencil-ruler=pencil.and.ruler pentagon percent person-standing=figure.stand phone
    phone-call=phone.connection phone-off=phone.down piano=pianokeys pie-chart=chart.pie pill pin pin-off=pin.slash plane=airplane
    plane-landing=airplane.arrival plane-takeoff=airplane.departure play plug=powerplug plus pound-sterling=sterlingsign power printer
    puzzle=puzzlepiece.extension qr-code=qrcode quote=quote.opening rabbit=hare radio=dot.radiowaves.left.and.right
    radio-tower=antenna.radiowaves.left.and.right rainbow receipt receipt-text=receipt rectangle-horizontal=rectangle
    rectangle-vertical=rectangle.portrait recycle=arrow.3.trianglepath redo=arrow.uturn.forward redo-2=arrow.uturn.forward
    refresh-ccw=arrow.trianglehead.2.counterclockwise refresh-cw=arrow.trianglehead.2.clockwise refrigerator repeat repeat-1=repeat.1
    reply=arrowshape.turn.up.left rotate-ccw=arrow.counterclockwise rotate-cw=arrow.clockwise route=point.topleft.down.to.point.bottomright.curvepath
    rss=dot.radiowaves.up.forward ruler russian-ruble=rublesign sailboat scale=scalemass scan=viewfinder scissors scroll scroll-text=scroll
    search=magnifyingglass send=paperplane server=server.rack settings=gearshape share=square.and.arrow.up
    share-2=point.3.connected.trianglepath.dotted shell=fossil.shell shield shield-alert=exclamationmark.shield shield-check=checkmark.shield
    shield-x=xmark.shield ship=ferry shirt=tshirt shopping-bag=bag shopping-basket=basket shopping-cart=cart shower-head=shower
    shrink=arrow.down.right.and.arrow.up.left shuffle sigma=sum signal=cellularbars signpost=signpost.right.and.left skip-back=backward.end
    skip-forward=forward.end sliders-horizontal=slider.horizontal.3 sliders-vertical=slider.vertical.3 smile=face.smiling snowflake sofa sparkle
    sparkles speaker=hifispeaker square square-check=checkmark.square square-check-big=checkmark.square square-minus=minus.square
    square-pen=square.and.pencil square-plus=plus.square square-stack=square.stack square-x=xmark.square star star-half=star.leadinghalf.filled
    star-off=star.slash stethoscope sticky-note=note.text store=storefront strikethrough sun=sun.max sun-dim=sun.min sun-medium=sun.max sunrise
    sunset syringe table=tablecells tag tags=tag target tent tent-tree=tent.2 terminal=apple.terminal test-tube=testtube.2 test-tubes=testtube.2
    text=text.alignleft thermometer=thermometer.medium thermometer-snowflake=thermometer.snowflake thermometer-sun=thermometer.sun
    thumbs-down=hand.thumbsdown thumbs-up=hand.thumbsup ticket timer toilet tornado train-front=tram train-track=train.side.front.car tram-front=tram
    trash trash-2=trash tree-deciduous=tree tree-pine=tree trees=tree trending-down=chart.line.downtrend.xyaxis trending-up=chart.line.uptrend.xyaxis
    triangle triangle-alert=exclamationmark.triangle trophy truck=truck.box turtle=tortoise tv type=textformat umbrella underline
    undo=arrow.uturn.backward undo-2=arrow.uturn.backward unlock=lock.open upload=square.and.arrow.up user=person
    user-check=person.crop.circle.badge.checkmark user-minus=person.badge.minus user-plus=person.badge.plus user-round=person
    user-x=person.crop.circle.badge.xmark users=person.2 users-round=person.2 utensils=fork.knife utensils-crossed=fork.knife volleyball
    volume=speaker volume-1=speaker.wave.1 volume-2=speaker.wave.2 volume-x=speaker.slash wallet=wallet.bifold wand=wand.and.rays
    wand-sparkles=wand.and.sparkles washing-machine=washer waves=water.waves waypoints=point.3.connected.trianglepath.dotted webcam=web.camera
    weight=scalemass wifi wifi-off=wifi.slash wind wine=wineglass wrench=wrench.adjustable x=xmark x-circle=xmark.circle zap=bolt zap-off=bolt.slash
    zoom-in=plus.magnifyingglass zoom-out=minus.magnifyingglass
    """
}

/// The colours a drawing's names stand for in one look of the app, and the system's symbols.
public struct DrawingPalette: Hashable, Sendable {
  public struct RGBA: Hashable, Sendable {
    public var red, green, blue, alpha: CGFloat
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
      self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    public init(hex: Int, alpha: CGFloat = 1) {
      self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    /// What is seen of it on [ground].
    public func over(_ ground: RGBA) -> RGBA { alpha >= 1 ? self : RGBA(red: red, green: green, blue: blue).mixed(ground, 1 - alpha) }

    func mixed(_ o: RGBA, _ by: CGFloat) -> RGBA {
      RGBA(red: red + (o.red - red) * by, green: green + (o.green - green) * by, blue: blue + (o.blue - blue) * by)
    }

    var luminance: CGFloat {
      func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
      return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG's contrast, 1 to 21.
    func contrast(_ o: RGBA) -> CGFloat {
      let a = luminance, b = o.luminance
      return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
  }

  /// A colour the system fills: a drawing's word for it.
  public enum Role: String, CaseIterable, Sendable {
    case text, muted, border, surface, card, bg, accent
    case red, orange, yellow, green, teal, blue, violet, pink, brown, grey
  }

  /// Draws one of the system's symbols: its name, the side of its picture and its font's size in pixels, its weight
  /// (400 regular). White on black, in the middle; nil when the system has none of the name.
  public struct Symbols: Hashable, Sendable {
    public typealias Make = @Sendable (_ name: String, _ side: Int, _ size: CGFloat, _ weight: CGFloat) -> CGImage?
    let make: Make
    public init(_ make: @escaping Make) { self.make = make }
    public static func == (a: Symbols, b: Symbols) -> Bool { true }
    public func hash(into h: inout Hasher) {}
  }

  public let dark: Bool
  /// The reader asked the system for more contrast.
  public let increased: Bool
  private let colors: [Role: RGBA]
  let symbols: Symbols?

  /// [colors] as the look has them. What lets the page through (a fill, a
  /// line) is settled here: a shape over a line hides it.
  public init(dark: Bool, increased: Bool = false, colors: [Role: RGBA], symbols: Symbols? = nil) {
    self.dark = dark; self.increased = increased; self.symbols = symbols
    var c = colors
    let page = (c[.bg] ?? RGBA(hex: dark ? 0 : 0xffffff)).over(RGBA(hex: dark ? 0 : 0xffffff))
    c[.bg] = page
    c[.card] = c[.card]?.over(page)
    // On a card a surface is still seen.
    c[.surface] = c[.surface]?.over(c[.card] ?? page)
    for r in [Role.muted, .text] { c[r] = c[r]?.over(page) }
    if let line = c[.border], let card = c[.card] {
      // A line is seen on a card as well.
      let plain = line.over(page)
      c[.border] = plain.contrast(card) < 1.2 ? line.over(card) : plain
    }
    self.colors = c
  }

  /// The system's colours as Apple gives them, for a picture made without the app.
  public static let light = DrawingPalette(dark: false, colors: [
    .text: RGBA(hex: 0), .muted: RGBA(hex: 0x3c3c43, alpha: 0.6), .border: RGBA(hex: 0x3c3c43, alpha: 0.29), .surface: RGBA(hex: 0x767680, alpha: 0.12),
    .card: RGBA(hex: 0xf2f2f7), .bg: RGBA(hex: 0xffffff), .accent: RGBA(hex: 0x0088ff), .red: RGBA(hex: 0xff383c), .orange: RGBA(hex: 0xff8d28),
    .yellow: RGBA(hex: 0xffcc00), .green: RGBA(hex: 0x34c759), .teal: RGBA(hex: 0x00c3d0), .blue: RGBA(hex: 0x0088ff), .violet: RGBA(hex: 0xcb30e0),
    .pink: RGBA(hex: 0xff2d55), .brown: RGBA(hex: 0xac7f5e), .grey: RGBA(hex: 0x8e8e93),
  ])
  public static let darkLook = DrawingPalette(dark: true, colors: [
    .text: RGBA(hex: 0xffffff), .muted: RGBA(hex: 0xebebf5, alpha: 0.6), .border: RGBA(hex: 0x545458, alpha: 0.6), .surface: RGBA(hex: 0x767680, alpha: 0.24),
    .card: RGBA(hex: 0x1c1c1e), .bg: RGBA(hex: 0), .accent: RGBA(hex: 0x0091ff), .red: RGBA(hex: 0xff4245), .orange: RGBA(hex: 0xff9230),
    .yellow: RGBA(hex: 0xffd600), .green: RGBA(hex: 0x30d158), .teal: RGBA(hex: 0x00d2e0), .blue: RGBA(hex: 0x0091ff), .violet: RGBA(hex: 0xdb34f2),
    .pink: RGBA(hex: 0xff375f), .brown: RGBA(hex: 0xb78a66), .grey: RGBA(hex: 0x8e8e93),
  ])

  public var page: RGBA { colors[.bg] ?? RGBA(hex: dark ? 0 : 0xffffff) }

  /// A colour as it is painted.
  func rgba(_ c: DrawingColor) -> RGBA {
    switch c {
    case .named(let n, let o):
      var v = colors[n] ?? RGBA(hex: 0x808080)
      // A thin tint in a free drawing ("blue/10") is nearly lost on a black page.
      v.alpha *= o < 0.35 && n.isHue && dark && page.luminance < 0.01 ? o * 1.4 : o
      return v
    case .soft(let n):
      var v = colors[n] ?? RGBA(hex: 0x808080)
      v.alpha = DrawingLook.softness(dark: dark)
      return v
    case .solid(let n):
      // Words in the page's colour stand on it. Yellow in the light stays yellow, and its words turn dark (ink).
      let v = colors[n] ?? RGBA(hex: 0x808080)
      return v.luminance > 0.5 && !dark ? v : readable(n, v, on: page, DrawingLook.contrast(.words, increased: increased))
    case .fixed(let r, let g, let b, let o): return RGBA(red: r, green: g, blue: b, alpha: o)
    }
  }

  func cgColor(_ c: DrawingColor) -> CGColor { rgba(c).cgColor }

  /// A colour for words or a sign on [ground]: itself where it is clear enough there, else the system's clearer shade of
  /// it, and darker (in the dark lighter) still as far as it takes. A colour given in numbers stays as it was written.
  func ink(_ c: DrawingColor, on ground: RGBA, _ ink: DrawingLook.Ink) -> RGBA {
    let v = rgba(c)
    guard case .named(let n, _) = c, v.alpha > 0 else { return v }
    return readable(n, v, on: ground, DrawingLook.contrast(ink, increased: increased))
  }

  private func readable(_ n: Role, _ v: RGBA, on ground: RGBA, _ least: CGFloat) -> RGBA {
    var seen = v.over(ground)
    if seen.contrast(ground) >= least { return v }
    if v.alpha >= 1, let better = DrawingLook.clear(n == .accent && colors[.accent] == colors[.blue] ? .blue : n, dark: dark) {
      if better.contrast(ground) >= least { return better }
      if better.contrast(ground) > seen.contrast(ground) { seen = better }
    }
    let end = ground.luminance > 0.179 ? RGBA(hex: 0) : RGBA(hex: 0xffffff)
    // The page's colour on a light hue: no grey between, the other end.
    if n == .bg { return end }
    var low: CGFloat = 0, high: CGFloat = 1
    for _ in 0..<10 {
      let m = (low + high) / 2
      if seen.mixed(end, m).contrast(ground) >= least { high = m } else { low = m }
    }
    return seen.mixed(end, high)
  }
}

extension DrawingPalette.Role {
  /// One of the colours proper, not the page's and its text's.
  var isHue: Bool {
    switch self {
    case .text, .muted, .border, .surface, .card, .bg: false
    default: true
    }
  }
}
