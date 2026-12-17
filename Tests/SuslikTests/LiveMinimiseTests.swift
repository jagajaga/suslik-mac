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
    live.minimised = true
    try await Task.sleep(for: .milliseconds(600))
    let pill = w.frame
    let space = FloatingCard.space
    #expect(pill.height < 60 + space.top + space.bottom && pill.width < panel.width, "the pill: \(pill)")
    #expect(abs(pill.maxX - panel.maxX) < 1 && abs(pill.maxY - panel.maxY) < 1, "the top right corner moved: \(panel) → \(pill)")
    live.minimised = false
    try await Task.sleep(for: .milliseconds(600))
    #expect(abs(w.frame.height - panel.height) < 1 && abs(w.frame.maxX - panel.maxX) < 1 && abs(w.frame.maxY - panel.maxY) < 1)
  }

  @Test func theEndOfTheCallBringsThePanelBack() {
    let live = LiveCaptureSample.call()
    live.minimised = true
    live.stop()
    #expect(!live.minimised)
  }
}
