import Foundation

// feature: chat.sources
/// A web page an answer leans on: a link standing after the end of a sentence, drawn as a chip with the site's icon
/// (the same chip as the app's own sources, SourceChips) instead of a blue word. A link inside a sentence stays a link.
public struct SourcePill: Hashable, Sendable {
  public let url: URL
  /// The site, for its icon ("example.org").
  public let host: String
  /// The link's words as written (what Copy takes).
  public let words: String

  /// The longest text that is still a source's name and not a sentence.
  public static let maxWords = 40
  /// What a chip shows at most.
  public static let maxShown = 30

  /// The chip's text, one word as far as line breaking goes.
  public var shown: String {
    let s = words.count > Self.maxShown ? String(words.prefix(Self.maxShown - 1)).trimmingCharacters(in: .whitespaces) + "…" : words
    return s.replacingOccurrences(of: " ", with: "\u{A0}").replacingOccurrences(of: "-", with: "\u{2011}")
  }
}

public extension Markdown {
  /// The links of [text] that are sources, in order.
  static func pills(_ text: AttributedString) -> [(range: Range<AttributedString.Index>, pill: SourcePill)] {
    // Most text has no link at all.
    guard text.runs.contains(where: { $0.link != nil }) else { return [] }
    var links: [(range: Range<AttributedString.Index>, url: URL)] = []
    for run in text.runs {
      guard let url = run.link else { continue }
      if let last = links.last, last.url == url, last.range.upperBound == run.range.lowerBound {
        links[links.count - 1].range = last.range.lowerBound..<run.range.upperBound
      } else { links.append((run.range, url)) }
    }
    let all = text.characters
    var out: [(range: Range<AttributedString.Index>, pill: SourcePill)] = []
    for (i, l) in links.enumerated() {
      let words = String(all[l.range]).replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
      guard let scheme = l.url.scheme?.lowercased(), scheme == "https" || scheme == "http", let host = l.url.host(percentEncoded: false)?.lowercased(),
            !host.isEmpty, !words.isEmpty, words.count <= SourcePill.maxWords else { continue }
      // Before it: the end of a sentence, or another source.
      let before = String(all[..<l.range.lowerBound].suffix(8))
      let gap = before.reversed().prefix { $0.isWhitespace }.count
      guard gap > 0 || out.last?.range.upperBound == l.range.lowerBound else { continue }
      var at = all.index(l.range.lowerBound, offsetBy: -min(gap, before.count))
      let follows = out.last.map { $0.range.upperBound == at } ?? false
      if !follows {
        // Closing quotes and brackets belong to the sentence.
        while at > all.startIndex, "»”\"')]".contains(all[all.index(before: at)]) { at = all.index(before: at) }
        guard at > all.startIndex, ".!?…".contains(all[all.index(before: at)]) else { continue }
      }
      // After it: nothing, a new sentence, or the next source.
      let after = all[l.range.upperBound...]
      if let next = after.first(where: { !$0.isWhitespace }) {
        let touches = after.first?.isWhitespace == false
        let source = i + 1 < links.count && all[l.range.upperBound..<links[i + 1].range.lowerBound].allSatisfy(\.isWhitespace)
        guard source || (!touches && (next.isUppercase || next.isNumber || "«“\"—–(•".contains(next))) else { continue }
      }
      out.append((l.range, SourcePill(url: l.url, host: host, words: words)))
    }
    return out
  }
}

public extension Backend {
  /// GET /api/v1/site-icon?host=: a site's icon as the server fetched it (PNG); it throws when there is none. The app
  /// never asks the site itself, so reading an answer tells no site about its reader.
  func siteIcon(host: String) async throws -> Data { throw GatewayError(status: 404, message: "No icon") }
}

extension GatewayClient {
  public func siteIcon(host: String) async throws -> Data {
    try await call(try request("api/v1/site-icon", query: [URLQueryItem(name: "host", value: host)]))
  }
}
