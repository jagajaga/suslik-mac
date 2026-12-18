import Foundation
import Testing

@testable import CirclesCore

/// The name an invite link carries (field `n`): every case of fd-gate's shared vectors, cleaned and encoded here as the
/// page and the other app do.
@Suite struct InviteNameTests {
  static let file = V.load("invite_name.json")

  @Test func everyVectorCleansAndEncodesAsTheServerSays() throws {
    let cases = try #require(Self.file["cases"]?.array)
    #expect(cases.count >= 41)
    #expect(Self.file["max_clusters"]?.int == Int64(InviteName.maxClusters) && Self.file["max_bytes"]?.int == Int64(InviteName.maxBytes))
    for c in cases {
      let why = c["why"]?.string ?? "?"
      let input = try #require(c["input"]?.string, "\(why)")
      #expect(InviteName.clean(input) == c["output"]?.string, "\(why)")
      #expect(InviteName.field(input) == c["n"]?.string, "\(why)")
    }
  }

  @Test func theStepsGoInPROTOCOLsOrder() {
    // a dropped control does not shield a space from the trim (drop, then trim)
    #expect(InviteName.clean("\u{202E} Alex \u{200F}") == "Alex")
    // the cut counts clusters, not scalars: a ZWJ family is one
    let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"
    #expect(InviteName.clean(String(repeating: "a", count: 63) + family + "b") == String(repeating: "a", count: 63) + family)
    // the byte cap drops whole clusters from the end
    let capped = InviteName.clean(String(repeating: family, count: 64))
    #expect(capped.map { $0.utf8.count <= 512 && $0.count < 64 && $0.unicodeScalars.count % 5 == 0 } == true)
    #expect(InviteName.clean("\u{FEFF}") == "\u{FEFF}" && InviteName.clean("\u{00A0}\u{3000}") == nil)
  }
}
