import Foundation
import Testing
@testable import SuslikKit

// feature: chat.cards
@Suite struct CardMediaTests {
  @Test func cardAndWidgetShareMedia() throws {
    let image = #"{"type":"image","url":"https://assets.example.org/file.jpg","caption":"First"}"#
    let video = #"{"type":"video","url":"https://assets.example.org/play.mp4","preview":"http://bad.example.org"}"#
    let data = Data(#"{"id":"test","media":[\#(image),null,{},\#(video)]}"#.utf8)
    let card = try JSONDecoder().decode(Card.self, from: data)
    let widget = WidgetInfo(try JSONDecoder().decode(JSONValue.self, from: data))
    #expect(card.media == widget?.media)
    #expect(card.media?.items.map(\.type) == [.image, .video])
    #expect(card.media?.items.first?.caption == "First")
    #expect(card.media?.items.last?.preview == nil)
    #expect(try JSONDecoder().decode(Card.self, from: JSONEncoder().encode(card)).media == card.media)
    let many = Array(repeating: image, count: 25).joined(separator: ",")
    #expect(try JSONDecoder().decode(CardGallery.self, from: Data("[\(many)]".utf8)).items.count == 20)
  }

  @Test func privateOrCredentialledAddressesAreRejected() {
    for s in ["https://localhost/a", "https://127.0.0.1/a", "https://[::1]/a", "https://a.internal/a",
              "https://127.0xff/a", "https://user:pw@example.org", "https://host.local/a", "https://a.example:8080/a",
              "http://host.example", "file:///tmp/file", "data:image/png", "https://example.org\\x"] {
      #expect(CardMedia.address(s) == nil, "\(s)")
    }
    for bytes: [UInt8] in [[127,0,0,1], [169,254,1,1], [192,168,0,1], [10,0,0,1], [172,16,0,1], [100,64,0,1],
                            Array(repeating: 0, count: 15) + [1], [0xfe,0x80] + Array(repeating: 0, count: 14),
                            Array(repeating: 0, count: 10) + [255,255,127,0,0,1]] {
      #expect(!MediaFiles.isPublic(bytes))
    }
    #expect(MediaFiles.isPublic([8,8,8,8]))
    let config = MediaFiles.configuration()
    #expect(config.urlCredentialStorage == nil)
    #expect(config.httpCookieStorage == nil)
    #expect(!config.httpShouldSetCookies)
    #expect(MediaFiles.suffix("text/html", kind: .image) == nil)
    #expect(MediaFiles.suffix("image/svg+xml", kind: .image) == nil)
    #expect(MediaFiles.suffix("video/mp4", kind: .image) == nil)
    #expect(MediaFiles.suffix("video/mp4", kind: .video) == "mp4")
  }

  @Test func resultMergesFieldsAfterExplicitMediaWithoutRepeatingPhotos() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json")
    let bundle = try JSONDecoder().decode(AgentResults.self, from: Data(contentsOf: file))
    let first = try #require(bundle.items?.first)
    let media = first.gallery(bundle.agent)
    #expect(media.map { $0.url.lastPathComponent } == ["1.jpg", "tour.mp4", "2.jpg"])
    #expect(media.first?.preview?.lastPathComponent == "thumb.jpg")
    #expect(bundle.items?.last?.gallery(bundle.agent).count == 1)
  }

  @MainActor @Test func selectedFirstAndOnlySuccessfulNeighbours() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let items = (0..<3).compactMap { CardMedia(image: "https://example.org/\($0)") }
    var seen = [[Int]]()
    await MediaFiles.load(items, selected: 2, fetch: { item, _ in
      if item.url.lastPathComponent == "1" { throw URLError(.badServerResponse) }
      let file = dir.appendingPathComponent(item.url.lastPathComponent)
      try Data([0]).write(to: file)
      return file
    }, show: { seen.append($0.map(\.id)) })
    #expect(seen == [[2], [0, 2]])
  }
}
