import Foundation
import SwiftUI
import Testing
import UIKit
import SuslikKit
import SuslikUI
@testable import Suslik

/// Following a call on another device from the iPhone's Live screen, and starting Live from the system.
@MainActor @Suite(.serialized) struct LiveFollowPhoneTests {
  private func demoStore() -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    return m.store!
  }

  private func wait(_ done: () -> Bool) async {
    for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(50)) }
  }

  // feature: live.companion
  /// The Mac's call (the demo's) followed here: its answer is on screen, with Try Again while the call goes on, on the
  /// smallest and the largest iPhone.
  @Test func followingShowsTheCallAndItsAnswers() async throws {
    DemoLive.following = "call"
    defer { DemoLive.following = nil }
    let f = LiveFollower()
    f.follow(transport: DemoLiveTransport())
    defer { f.leave() }
    await wait { f.state.phase == .live }
    #expect(f.state.phase == .live)
    #expect(f.state.lines.count == 4)
    for (name, size) in LiveRoomPhoneTests.sizes {
      let seen = LiveRoomPhoneTests.Seen()
      let window = UIWindow(frame: CGRect(origin: .zero, size: size))
      let probe = LiveAnswerProbe(frame: { id, r in seen.frames[id] = r }, retry: { id, can in seen.retry[id] = can })
      window.rootViewController = UIHostingController(rootView: NavigationStack { LiveFollowView(follower: f) { _ in } }
        .environment(\.liveAnswerProbe, probe))
      window.makeKeyAndVisible()
      await LiveRoomPhoneTests.settle(window)
      #expect(LiveRoomPhoneTests.inView(seen.frames["q-demo-follow"], size), "\(name): the answer is on screen")
      #expect(seen.retry["q-demo-follow"] == true, "\(name): Try Again while the call goes on")
      window.isHidden = true
    }
  }

  /// A meeting started on this iPhone stops following: its own meeting is not shown twice.
  @Test func listeningHereStopsFollowing() async {
    let live = PhoneLive()
    LiveFollower.shared.follow(transport: DemoLiveTransport())
    #expect(LiveFollower.shared.following)
    live.start(store: demoStore(), speed: 40)
    #expect(!LiveFollower.shared.following)
    await wait { live.listening }
    live.stop()
    await wait { !live.active }
    live.reset()
  }

  // feature: live.control
  /// Start Live from Shortcuts, Siri, Spotlight or the Action Button: the Live screen takes the request and listens.
  @Test func startLiveFromTheSystemListens() async {
    let live = PhoneLive()
    live.requestStart()
    #expect(live.startRequested)
    let window = UIWindow(frame: CGRect(origin: .zero, size: CGSize(width: 393, height: 852)))
    window.rootViewController = UIHostingController(rootView: LiveRoomScreen(live: live, store: demoStore()))
    window.makeKeyAndVisible()
    await LiveRoomPhoneTests.settle(window)
    #expect(!live.startRequested)
    #expect(live.active)
    await wait { live.listening }
    live.stop()
    await wait { !live.active }
    live.reset()
    window.isHidden = true
  }
}
