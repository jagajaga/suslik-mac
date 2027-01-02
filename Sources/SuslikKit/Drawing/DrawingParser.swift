import Foundation

/// One element of a drawing's markup: its tag and attributes lower-cased, its children in order.
final class DrawingNode {
  enum Child {
    case node(DrawingNode)
    case text(String)
  }

  let tag: String
  let attributes: [String: String]
  var children: [Child] = []
  /// Its closing tag has arrived (or it needs none).
  var closed: Bool

  init(tag: String, attributes: [String: String] = [:], closed: Bool = false) {
    self.tag = tag; self.attributes = attributes; self.closed = closed
  }

  subscript(_ name: String) -> String? { attributes[name] }

  var nodes: [DrawingNode] { children.compactMap { if case .node(let n) = $0 { n } else { nil } } }

  /// Every word under it, `<br>` as a line of its own.
  var words: String {
    var out = ""
    func add(_ n: DrawingNode) {
      for c in n.children {
        switch c {
        case .text(let s): out += s
        case .node(let k): if k.tag == "br" { out += "\u{2028}" } else { add(k) }
        }
      }
    }
    add(self)
    return out
  }
}

/// Reads a drawing's markup, whatever it is: never fails, never runs out of stack or time. What is not markup is text (a
/// bare `<` or `&`), a tag cut off at the end is left out, an open element ends where the text does.
enum DrawingParser {
  static let maxBytes = 100 * 1024
  static let maxElements = 1500
  static let maxDepth = 24
  /// Open elements followed at once, the ones left out too; past it they are not waited for.
  private static let maxOpen = 256

  /// Elements with nothing inside: a forgotten "/" does not put what follows into them.
  private static let empty: Set<String> = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path", "stop", "icon", "br", "img",
                                           "image", "use", "hr"]
  /// Code, not content: skipped whole.
  private static let skipped: Set<String> = ["script", "style"]

  /// The top-level content of [code].
  static func parse(_ code: String) -> DrawingNode {
    let bytes = Array(code.utf8.prefix(maxBytes))
    let root = DrawingNode(tag: "", closed: true)
    // Open elements; nil for one left out (too deep or too many): its closing tag must still find it.
    var open: [(tag: String, node: DrawingNode?)] = [("", root)]
    var depth = 0
    var count = 0
    var text: [UInt8] = []
    let n = bytes.count
    var i = 0

    func flush() {
      guard !text.isEmpty else { return }
      if let top = open.last?.node { top.children.append(.text(decode(String(decoding: text, as: UTF8.self)))) }
      text.removeAll(keepingCapacity: true)
    }
    func at(_ s: StaticString, _ j: Int) -> Bool {
      s.withUTF8Buffer { p in j + p.count <= n && p.indices.allSatisfy { bytes[j + $0] == p[$0] } }
    }
    func find(_ s: StaticString, from: Int, before: Int? = nil) -> Int? {
      var j = from
      let end = (before ?? n) - s.utf8CodeUnitCount
      while j <= end { if at(s, j) { return j }; j += 1 }
      return nil
    }

    while i < n {
      let b = bytes[i]
      guard b == UInt8(ascii: "<"), i + 1 < n else {
        // A "<" that ends what has arrived may be a tag's beginning.
        if b != UInt8(ascii: "<") { text.append(b) }
        i += 1
        continue
      }
      let c = bytes[i + 1]
      if c == UInt8(ascii: "!") || c == UInt8(ascii: "?") {
        flush()
        if at("<!--", i) {
          i = find("-->", from: i + 4).map { $0 + 3 } ?? n
        } else if at("<![CDATA[", i) {
          let end = find("]]>", from: i + 9) ?? n
          if let top = open.last?.node { top.children.append(.text(String(decoding: bytes[(i + 9)..<end], as: UTF8.self))) }
          i = min(n, end + 3)
        } else {
          // A document type with its own declarations ends at the bracket after them.
          let close = find(">", from: i) ?? n
          if let bracket = find("[", from: i, before: close) { i = find("]>", from: bracket).map { $0 + 2 } ?? n } else { i = min(n, close + 1) }
        }
        continue
      }
      if c == UInt8(ascii: "/") {
        guard i + 2 < n else { break }
        guard isLetter(bytes[i + 2]) else { text.append(b); i += 1; continue }
        guard let close = find(">", from: i) else { break }
        let tag = name(bytes, i + 2).0
        flush()
        if let at = open.lastIndex(where: { $0.tag == tag }), at > 0 {
          while open.count > at {
            let e = open.removeLast()
            e.node?.closed = true
            if e.node != nil { depth -= 1 }
          }
        }
        i = close + 1
        continue
      }
      guard isLetter(c) else { text.append(b); i += 1; continue }
      switch tag(bytes, i) {
      case .notATag:
        text.append(b)
        i += 1
      case .cutOff:
        i = n
      case .tag(let tag, let attributes, let closed, let next):
        flush()
        i = next
        if skipped.contains(tag) {
          if !closed {
            // To its own closing tag, or to the end.
            var j = i
            while let e = find("</", from: j) {
              if name(bytes, e + 2).0 == tag { j = e; break }
              j = e + 2
            }
            i = j < n && j + 1 < n && bytes[j] == UInt8(ascii: "<") && bytes[j + 1] == UInt8(ascii: "/") ? (find(">", from: j).map { $0 + 1 } ?? n) : n
          }
          continue
        }
        let single = closed || empty.contains(tag)
        count += 1
        let kept = count <= maxElements && depth < maxDepth && open.last?.node != nil
        let node = kept ? DrawingNode(tag: tag, attributes: attributes, closed: single) : nil
        if let node { open.last?.node?.children.append(.node(node)) }
        if !single, open.count < maxOpen {
          open.append((tag, node))
          if node != nil { depth += 1 }
        }
      }
    }
    flush()
    return root
  }

  private enum Read {
    case notATag
    /// The text ends inside it.
    case cutOff
    case tag(String, [String: String], closed: Bool, next: Int)
  }

  private static func tag(_ b: [UInt8], _ start: Int) -> Read {
    let n = b.count
    let (tag, after) = name(b, start + 1)
    var i = after
    var attributes: [String: String] = [:]
    while true {
      while i < n, isSpace(b[i]) { i += 1 }
      guard i < n else { return .cutOff }
      switch b[i] {
      case UInt8(ascii: ">"): return .tag(tag, attributes, closed: false, next: i + 1)
      case UInt8(ascii: "<"): return .notATag
      case UInt8(ascii: "/"):
        if i + 1 >= n { return .cutOff }
        if b[i + 1] == UInt8(ascii: ">") { return .tag(tag, attributes, closed: true, next: i + 2) }
        i += 1
        continue
      default: break
      }
      let keyStart = i
      while i < n, !isSpace(b[i]), b[i] != UInt8(ascii: "="), b[i] != UInt8(ascii: ">"), b[i] != UInt8(ascii: "/"), b[i] != UInt8(ascii: "<") { i += 1 }
      if i == keyStart { i += 1; continue }
      let key = String(decoding: b[keyStart..<i], as: UTF8.self).lowercased()
      while i < n, isSpace(b[i]) { i += 1 }
      guard i < n else { return .cutOff }
      guard b[i] == UInt8(ascii: "=") else { continue }
      i += 1
      while i < n, isSpace(b[i]) { i += 1 }
      guard i < n else { return .cutOff }
      let valueStart: Int, valueEnd: Int
      if b[i] == UInt8(ascii: "\"") || b[i] == UInt8(ascii: "'") {
        let quote = b[i]
        valueStart = i + 1
        var j = valueStart
        while j < n, b[j] != quote, b[j] != UInt8(ascii: "<") { j += 1 }
        if j < n, b[j] == quote {
          valueEnd = j
          i = j + 1
        } else {
          // The quote was forgotten: the value ends with the tag.
          j = valueStart
          while j < n, b[j] != UInt8(ascii: ">") { j += 1 }
          guard j < n else { return .cutOff }
          valueEnd = j > valueStart && b[j - 1] == UInt8(ascii: "/") ? j - 1 : j
          i = valueEnd
        }
      } else {
        valueStart = i
        while i < n, !isSpace(b[i]), b[i] != UInt8(ascii: ">"), b[i] != UInt8(ascii: "<"),
              !(b[i] == UInt8(ascii: "/") && i + 1 < n && b[i + 1] == UInt8(ascii: ">")) { i += 1 }
        valueEnd = i
      }
      if attributes[key] == nil, attributes.count < 64 { attributes[key] = decode(String(decoding: b[valueStart..<valueEnd], as: UTF8.self)) }
    }
  }

  private static func name(_ b: [UInt8], _ from: Int) -> (String, Int) {
    var i = from
    while i < b.count, isLetter(b[i]) || (b[i] >= 0x30 && b[i] <= 0x39) || b[i] == UInt8(ascii: "-") || b[i] == UInt8(ascii: ":") { i += 1 }
    return (String(decoding: b[min(from, i)..<i], as: UTF8.self).lowercased(), i)
  }

  private static func isLetter(_ b: UInt8) -> Bool { (b | 0x20) >= 0x61 && (b | 0x20) <= 0x7A }
  private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || (b >= 0x09 && b <= 0x0D) }

  /// The five entities of XML, each once; any other "&" is the character itself.
  static func decode(_ s: String) -> String {
    guard s.utf8.contains(UInt8(ascii: "&")) else { return s }
    var out = ""
    var rest = Substring(s)
    while let amp = rest.firstIndex(of: "&") {
      out += rest[..<amp]
      rest = rest[amp...]
      let known: [(String, String)] = [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&apos;", "'")]
      if let (name, c) = known.first(where: { rest.hasPrefix($0.0) }) { out += c; rest = rest.dropFirst(name.count) } else { out += "&"; rest = rest.dropFirst() }
    }
    return out + rest
  }
}

/// Numbers as the markup writes them: finite, within what a drawing can need; anything else is no number.
enum DrawingNumber {
  static let limit: Double = 100_000

  static func clamp(_ d: Double) -> CGFloat? { d.isFinite ? CGFloat(min(limit, max(-limit, d))) : nil }

  /// "12", "12.5px", "-3": the number a value starts with, and what is written after it.
  static func read(_ s: String) -> (CGFloat, Substring)? {
    var scan = NumberScanner(s)
    guard let d = scan.number(), let v = clamp(d) else { return nil }
    return (v, Substring(decoding: scan.rest, as: UTF8.self))
  }

  static func value(_ s: String?) -> CGFloat? { s.flatMap { read($0)?.0 } }

  /// Every number of a list ("4 5", "0,0 10,10").
  static func list(_ s: String?, max: Int = .max) -> [CGFloat] {
    guard let s else { return [] }
    var scan = NumberScanner(s)
    var out: [CGFloat] = []
    while out.count < max, let d = scan.number() { out.append(clamp(d) ?? 0) }
    return out
  }
}

/// Reads numbers one after another, as SVG writes them ("1-2.5.5e1" is 1, -2.5, 5).
struct NumberScanner {
  private let b: [UInt8]
  private(set) var i = 0

  init(_ s: String) { b = Array(s.utf8) }

  var atEnd: Bool { i >= b.count }
  var rest: ArraySlice<UInt8> { b[i...] }

  mutating func skipSeparators() {
    while i < b.count, b[i] == 0x20 || (b[i] >= 0x09 && b[i] <= 0x0D) || b[i] == UInt8(ascii: ",") { i += 1 }
  }

  /// The letter here, taken; nil when something else is.
  mutating func letter() -> UInt8? {
    skipSeparators()
    guard i < b.count, (b[i] | 0x20) >= 0x61, (b[i] | 0x20) <= 0x7A else { return nil }
    defer { i += 1 }
    return b[i]
  }

  /// A "0" or "1" that may touch what follows it (an arc's flags).
  mutating func flag() -> Bool? {
    skipSeparators()
    guard i < b.count, b[i] == 0x30 || b[i] == 0x31 else { return nil }
    defer { i += 1 }
    return b[i] == 0x31
  }

  mutating func number() -> Double? {
    skipSeparators()
    var j = i
    var negative = false
    if j < b.count, b[j] == UInt8(ascii: "-") || b[j] == UInt8(ascii: "+") { negative = b[j] == UInt8(ascii: "-"); j += 1 }
    var value = 0.0
    var digits = 0
    while j < b.count, b[j] >= 0x30, b[j] <= 0x39 { value = value * 10 + Double(b[j] - 0x30); j += 1; digits += 1 }
    if j < b.count, b[j] == UInt8(ascii: ".") {
      var k = j + 1
      var unit = 0.1
      var fraction = 0
      while k < b.count, b[k] >= 0x30, b[k] <= 0x39 { value += Double(b[k] - 0x30) * unit; unit /= 10; k += 1; fraction += 1 }
      if digits + fraction > 0 { j = k; digits += fraction }
    }
    guard digits > 0 else { return nil }
    if j + 1 < b.count, b[j] | 0x20 == 0x65 {
      var k = j + 1
      var down = false
      if b[k] == UInt8(ascii: "-") || b[k] == UInt8(ascii: "+") { down = b[k] == UInt8(ascii: "-"); k += 1 }
      let from = k
      var e = 0
      while k < b.count, b[k] >= 0x30, b[k] <= 0x39 { e = min(400, e * 10 + Int(b[k] - 0x30)); k += 1 }
      // "2em" is a 2 and its unit.
      if k > from { value *= pow(10, Double(down ? -e : e)); j = k }
    }
    i = j
    return negative ? -value : value
  }
}
