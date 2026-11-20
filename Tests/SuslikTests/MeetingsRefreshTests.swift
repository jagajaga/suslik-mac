import Foundation
import Testing
import SuslikKit
@testable import Suslik

/// A meeting imported while the app runs shows up without a relaunch: the list is fetched again once it is
/// older than `meetingsMaxAge`, and always when forced (the Meetings page refreshes itself every minute).
@MainActor @Suite struct MeetingsRefreshTests {
  func sections() -> Sections {
    Sections(store: Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0),
                          outbox: Outbox(url: nil)))
  }

  @Test func staleListIsFetchedAgain() {
    let now = Date()
    #expect(Sections.meetingsNeedLoad(force: false, loadedAt: nil, now: now))
    #expect(!Sections.meetingsNeedLoad(force: false, loadedAt: now.addingTimeInterval(-5), now: now))
    #expect(Sections.meetingsNeedLoad(force: false, loadedAt: now.addingTimeInterval(-Sections.meetingsMaxAge), now: now))
    #expect(Sections.meetingsNeedLoad(force: true, loadedAt: now, now: now))
  }

  @Test func forcedLoadReplacesTheList() async {
    let s = sections()
    await s.loadMeetings()
    #expect(!s.recordings.isEmpty)
    s.recordings = []
    await s.loadMeetings()          // fresh: kept as it is
    #expect(s.recordings.isEmpty)
    await s.loadMeetings(force: true)
    #expect(!s.recordings.isEmpty)  // fetched again: a new meeting would be in it
  }
}
