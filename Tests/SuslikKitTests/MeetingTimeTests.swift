import Foundation
import Testing
@testable import SuslikKit

/// The Meetings list's order and time (two imports dated in one time zone showed on top as "now" on a phone in another,
/// above the newest meeting).
@Suite struct MeetingTimeTests {
  static func row(_ json: String) throws -> Recording { Recording(try J.parse(Data(json.utf8))) }

  @Test func startWithItsOffsetIsOneInstantInAnyZone() throws {
    let saoPaulo = TimeZone(identifier: "America/Sao_Paulo")!
    let kolkata = MeetingDetail.time("2031-03-14T21:05:00+05:30", zone: saoPaulo)
    let brazil = MeetingDetail.time("2031-03-14T12:35:00-03:00", zone: TimeZone(identifier: "Asia/Tokyo")!)
    #expect(kolkata == Date(timeIntervalSince1970: 1_931_268_900) && kolkata == brazil)
    let r = try Self.row(#"{"id":"a","meeting_start":"2031-03-14T21:05:00+05:30","received_at":1931271591.75}"#)
    #expect(r.start == kolkata)
  }

  @Test func receivedAtIsSecondsAndOnlyAStandIn() throws {
    let r = try Self.row(#"{"id":"q","status":"processing","meeting_start":null,"received_at":1931275941.5}"#)
    #expect(r.start == nil && r.received == Date(timeIntervalSince1970: 1_931_275_941.5))
    #expect(r.listTime?.date == r.received && r.listTime?.dateOnly == true)
    let dated = try Self.row(#"{"id":"d","meeting_start":"2031-03-14T13:41:55-03:00","received_at":1931275941}"#)
    #expect(dated.listTime?.date == dated.start && dated.listTime?.dateOnly == false)
    #expect(try Self.row(#"{"id":"n"}"#).listTime == nil)
    #expect(try Self.row(#"{"id":"z","received_at":0}"#).received == nil)
  }

  @Test func newestStartFirstUndatedByArrivalNeitherLast() {
    let now = Date(timeIntervalSince1970: 1_931_275_680)
    func r(_ id: String, start: Double?, received: Double?) -> Recording {
      Recording(id: id, title: id, start: start.map { now.addingTimeInterval(-$0 * 60) }, duration: 60,
                received: received.map { now.addingTimeInterval(-$0 * 60) })
    }
    let rows = [r("retro", start: 245, received: 200), r("planning", start: 178, received: 125), r("none-1", start: nil, received: nil),
                r("queued", start: nil, received: 90), r("standup", start: 57, received: 4), r("review", start: 113, received: 70),
                r("none-2", start: nil, received: nil)]
    #expect(Recording.newestFirst(rows).map(\.id) == ["standup", "queued", "review", "planning", "retro", "none-1", "none-2"])
  }
}
