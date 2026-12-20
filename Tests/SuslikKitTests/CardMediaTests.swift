import XCTest
@testable import SuslikKit

// feature: chat.cards
final class CardMediaTests: XCTestCase {
  func testCardAndWidgetShareMedia() throws {
    let image = #"{"type":"image","url":"https://assets.example.org/file.jpg","caption":"First"}"#
    let video = #"{"type":"video","url":"https://assets.example.org/play.mp4","preview":"http://bad.example.org"}"#
    let data = Data(#"{"id":"test","media":[\#(image),null,{},\#(video)]}"#.utf8)
    let card = try JSONDecoder().decode(Card.self, from: data)
    let widget = WidgetInfo(try JSONDecoder().decode(JSONValue.self, from: data))
    XCTAssertEqual(card.media, widget?.media)
    XCTAssertEqual(card.media?.items.map(\.type), [.image, .video])
    XCTAssertEqual(card.media?.items.first?.caption, "First")
    XCTAssertNil(card.media?.items.last?.preview)
    XCTAssertEqual(try JSONDecoder().decode(Card.self, from: JSONEncoder().encode(card)).media, card.media)
    let many = Array(repeating: image, count: 25).joined(separator: ",")
    XCTAssertEqual(try JSONDecoder().decode(CardGallery.self, from: Data("[\(many)]".utf8)).items.count, 20)
  }

  func testPrivateOrCredentialledAddressesAreRejected() {
    for s in ["https://localhost/a", "https://127.0.0.1/a", "https://[::1]/a", "https://a.internal/a",
              "https://127.0xff/a", "https://user:pw@example.org", "https://host.local/a", "https://a.example:8080/a",
              "http://host.example", "file:///tmp/file", "data:image/png", "https://example.org\\x"] {
      XCTAssertNil(CardMedia.address(s), s)
    }
    for bytes: [UInt8] in [[127,0,0,1], [169,254,1,1], [192,168,0,1], [10,0,0,1], [172,16,0,1], [100,64,0,1],
                            Array(repeating: 0, count: 15) + [1], [0xfe,0x80] + Array(repeating: 0, count: 14),
                            Array(repeating: 0, count: 10) + [255,255,127,0,0,1]] {
      XCTAssertFalse(MediaFiles.isPublic(bytes))
    }
    XCTAssertTrue(MediaFiles.isPublic([8,8,8,8]))
    let config = MediaFiles.configuration()
    XCTAssertNil(config.urlCredentialStorage)
    XCTAssertNil(config.httpCookieStorage)
    XCTAssertFalse(config.httpShouldSetCookies)
    XCTAssertNil(MediaFiles.suffix("text/html", kind: .image))
    XCTAssertNil(MediaFiles.suffix("image/svg+xml", kind: .image))
    XCTAssertNil(MediaFiles.suffix("video/mp4", kind: .image))
    XCTAssertEqual(MediaFiles.suffix("video/mp4", kind: .video), "mp4")
  }

  func testResultMergesFieldsAfterExplicitMediaWithoutRepeatingPhotos() throws {
    let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json")
    let bundle = try JSONDecoder().decode(AgentResults.self, from: Data(contentsOf: file))
    let first = try XCTUnwrap(bundle.items?.first)
    let media = first.gallery(bundle.agent)
    XCTAssertEqual(media.map { $0.url.lastPathComponent }, ["1.jpg", "tour.mp4", "2.jpg"])
    XCTAssertEqual(media.first?.preview?.lastPathComponent, "thumb.jpg")
    XCTAssertEqual(bundle.items?.last?.gallery(bundle.agent).count, 1)
  }

  @MainActor func testSelectedFirstAndOnlySuccessfulNeighbours() async throws {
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
    XCTAssertEqual(seen, [[2], [0, 2]])
  }
}
