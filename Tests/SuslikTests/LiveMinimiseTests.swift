import AppKit
import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: live.panel
/// The live panel's minimise button: the panel folds to its pill in the real window, the card's top right corner stays
/// where it was (the pill is where he last saw the panel), a click brings the same panel back, and the end of the call
/// brings it back by itself.
@MainActor @Suite(.serialized) struct LiveMinimiseTests {
  @Test func minimisingKeepsTheCardsTopRightCornerAndRestores() async throws {
    let live = LiveController.shared
    guard !live.active else { return }  // another suite's call: not this test's to touch
    live.phase = .listening
    live.startedAt = Date().addingTimeInterval(-75)
    defer { live.phase = .idle; live.startedAt = nil; live.minimised = false; LivePanel.shared.window?.orderOut(nil) }
    LivePanel.shared.show()
    try await Task.sleep(for: .milliseconds(600))
    let w = try #require(LivePanel.shared.window)
    // Where he dragged it (also gives the panel its corner on a Mac without a screen, as the tests' may be).
    w.setFrameOrigin(CGPoint(x: 300, y: 120))
    try await Task.sleep(for: .milliseconds(200))
    let panel = w.frame
    #expect(panel.height > 400, "the listening panel: \(panel)")
    let space = FloatingCard.space
    live.minimised = true
    // The window follows its view on the next layout: under a loaded test machine that may take a while.
    try await Self.until { w.frame.height < 60 + space.top + space.bottom }
    let pill = w.frame
    #expect(pill.height < 60 + space.top + space.bottom && pill.width < panel.width, "the pill: \(pill)")
    #expect(abs(pill.maxX - panel.maxX) < 1 && abs(pill.maxY - panel.maxY) < 1, "the top right corner moved: \(panel) → \(pill)")
    live.minimised = false
    try await Self.until { abs(w.frame.height - panel.height) < 1 }
    #expect(abs(w.frame.height - panel.height) < 1 && abs(w.frame.maxX - panel.maxX) < 1 && abs(w.frame.maxY - panel.maxY) < 1)
    // The shortcut (or Quick Ask's Show) while folded: the panel with its ask field, not the pill.
    live.minimised = true
    LivePanel.shared.show(focusAsk: true)
    #expect(!live.minimised)
  }

  /// A pill dragged to the bottom left, restored: the panel grows from its corner, and is moved in so that its card is
  /// all on the screen. A card already on the screen stays where it is.
  @Test func aRestoredPanelStaysOnTheScreen() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let s = FloatingCard.space
    let size = FloatingCard.window(CGSize(width: LivePanelView.width, height: LivePanelView.listeningHeight))
    let grown = CGRect(origin: CGPoint(x: -s.leading + 4 - size.width + 200, y: 40 - size.height), size: size)
    let o = LivePanel.inside(grown, screen)
    let card = CGRect(x: o.x + s.leading, y: o.y + s.bottom, width: LivePanelView.width, height: LivePanelView.listeningHeight)
    #expect(screen.contains(card), "\(card)")
    let fine = CGRect(origin: CGPoint(x: 600, y: 200), size: size)
    #expect(LivePanel.inside(fine, screen) == fine.origin)
    // The recorder's banner goes under the panel, never over it.
    let banner = RecorderBanner.corner(under: fine)
    #expect(banner.right == fine.maxX)
    #expect(banner.top - s.top < fine.minY + s.bottom, "the banner's card starts under the panel's card")
  }

  /// The banner beside the live panel: under it when it fits, else to its left, never off the screen nor over it.
  @Test func theBannerFindsRoomBesideThePanel() {
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 875)
    let s = FloatingCard.space
    let panelSize = FloatingCard.window(CGSize(width: LivePanelView.width, height: LivePanelView.listeningHeight))
    let size = FloatingCard.window(CGSize(width: RecorderBannerView.width, height: 120))
    func card(_ c: (top: CGFloat, right: CGFloat)) -> CGRect {
      CGRect(x: c.right - size.width + s.leading, y: c.top - size.height + s.bottom, width: RecorderBannerView.width, height: 120)
    }
    func panelCard(_ p: CGRect) -> CGRect { CGRect(x: p.minX + s.leading, y: p.minY + s.bottom, width: LivePanelView.width, height: LivePanelView.listeningHeight) }
    for origin in [CGPoint(x: 1000, y: 875 - panelSize.height + s.top - 12), CGPoint(x: 1000, y: -40), CGPoint(x: -20, y: -40)] {
      let panel = CGRect(origin: origin, size: panelSize)
      let c = card(RecorderBanner.spot(panel: panel, size: size, visible: screen))
      #expect(screen.contains(c), "on the screen: \(c) for a panel at \(origin)")
      #expect(!c.intersects(panelCard(panel)), "not over the panel: \(c) for a panel at \(origin)")
    }
  }

  /// Waits up to 5 s for `done` (the window's next layout).
  static func until(_ done: () -> Bool) async throws {
    for _ in 0..<50 where !done() { try await Task.sleep(for: .milliseconds(100)) }
  }

  /// Folded while he dictates a question: the dictation ends (his words stay in the box), as nothing on the pill would
  /// show it.
  @Test func foldingEndsADictatedQuestion() {
    let live = LiveCaptureSample.call()
    live.dictating = true
    live.question = "Who signs"
    live.minimised = true
    #expect(!live.dictating && live.question == "Who signs")
  }

  /// The pill says what the panel would: that the others are not heard, or that the server is out of reach.
  @Test func thePillSaysWhenItDoesNotHearOrHasLostTheServer() {
    let live = LiveCaptureSample.call()
    #expect(live.pillState == .listening)
    live.reconnecting = true
    #expect(live.pillState == .reconnecting)
    live.callSilent = true
    #expect(live.pillState == .notHearing, "the transcript has a hole: said first")
  }

  @Test func theEndOfTheCallBringsThePanelBack() {
    let live = LiveCaptureSample.call()
    live.minimised = true
    live.stop()
    #expect(!live.minimised)
  }
}
