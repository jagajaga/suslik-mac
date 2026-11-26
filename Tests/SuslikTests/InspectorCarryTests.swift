import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The inspector beside another chat shows something of that chat, not what the chat before was about.
@Suite struct InspectorCarryTests {
  @Test func anotherChatGetsItsOwnMeetingOrItsFiles() {
    var lab = Chat(id: 1, title: "Chat A"); lab.meetingIds = ["rec_kickoff", "rec_coffee"]
    var call = Chat(id: 2, title: "Call"); call.meetingIds = ["rec_call"]
    let club = Chat(id: 3, title: "Book club")
    #expect(InspectorTarget.meeting("rec_kickoff").carried(to: club) == .files)
    #expect(InspectorTarget.meeting("rec_kickoff").carried(to: call) == .meeting("rec_call"))
    // The same meeting is also the next chat's: it stays.
    #expect(InspectorTarget.meeting("rec_coffee").carried(to: lab) == .meeting("rec_coffee"))
    #expect(InspectorTarget.person("p_marcus").carried(to: club) == .files)
    #expect(InspectorTarget.skill("gmail-bulk-triage", 1).carried(to: lab) == .files)
    #expect(InspectorTarget.files.carried(to: club) == .files)
  }
}

/// A day from the server ("2026-11-06") is shown as a date is written on this Mac, never as the digits it came in.
@Suite struct IsoDayTests {
  @Test func serverDaysAreWrittenAsDates() {
    let year = Calendar.current.component(.year, from: Date())
    let shown = When.isoDay("\(year)-03-06")
    #expect(!shown.contains("-") && shown.contains("6") && !shown.contains("\(year)"))
    #expect(When.isoDay("1999-03-06").contains("1999") && !When.isoDay("1999-03-06").contains("-"))
    // With a time after it, and what is not a day at all.
    #expect(When.isoDay("\(year)-03-06T10:00:00Z") == shown)
    #expect(When.isoDay("last spring") == "last spring")
    #expect(When.isoDay("") == "")
  }
}
