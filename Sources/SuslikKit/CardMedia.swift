import Foundation

// feature: chat.cards
/// A remote attachment is never an authenticated Suslik download.
public struct CardMedia: Hashable, Codable, Sendable {
  public enum Kind: String, Codable, Sendable { case image, video }
  public let type: Kind
  public let url: URL
  public let preview: URL?
  public let caption: String?

  public static func address(_ raw: String) -> URL? {
    guard raw.utf16.count <= 2000, raw.hasPrefix("https://"), !raw.contains("\\"),
          !raw.contains(where: { $0.isWhitespace }), let url = URL(string: raw),
          url.user == nil, url.password == nil, url.port == nil || url.port == 443,
          let host = url.host(percentEncoded: true)?.lowercased(), host.contains("."),
          !host.hasSuffix("."), host.last?.isLetter == true,
          ![".local", ".internal", ".localhost", ".home.arpa"].contains(where: host.hasSuffix),
          host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ part in
            !part.isEmpty && part.first != "-" && part.last != "-" &&
              part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
          }), let tld = host.split(separator: ".").last, !tld.hasPrefix("0x") else { return nil }
    return url
  }

  init?(image: String) {
    guard let url = Self.address(image) else { return nil }
    self.url = url; type = .image; preview = nil; caption = nil
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    type = try c.decode(Kind.self, forKey: .type)
    guard let url = Self.address(try c.decode(String.self, forKey: .url)) else {
      throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "Invalid media URL")
    }
    self.url = url
    preview = (try? c.decode(String.self, forKey: .preview)).flatMap(Self.address)
    caption = (try? c.decode(String.self, forKey: .caption)).flatMap { $0.utf16.count <= 300 ? $0 : nil }
  }
}

public struct CardGallery: Hashable, Codable, Sendable {
  public let items: [CardMedia]
  private struct Entry: Decodable {
    let item: CardMedia?
    init(from decoder: Decoder) throws { item = try? CardMedia(from: decoder) }
  }
  public init(from decoder: Decoder) throws {
    var c = try decoder.unkeyedContainer()
    var result = [CardMedia]()
    for _ in 0..<20 where !c.isAtEnd {
      if let value = try c.decode(Entry.self).item { result.append(value) }
    }
    items = result
  }
  public func encode(to encoder: Encoder) throws { try items.encode(to: encoder) }
}
