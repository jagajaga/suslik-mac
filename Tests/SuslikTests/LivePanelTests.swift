import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// The live assistant's panel: never in a screen share, always on top, typing without taking the call app's place.
/// feature: live.panel
@MainActor @Suite struct LivePanelTests {
  @Test func thePanelIsLeftOutOfScreenCaptureAndFloatsEverywhere() {
    _ = NSApplication.shared
    let w = LivePanelWindow.make(size: LivePanel.size)
    #expect(w.sharingType == .none)
    #expect(w.level == .floating)
    #expect(w.collectionBehavior.contains(.canJoinAllSpaces))
    #expect(w.collectionBehavior.contains(.fullScreenAuxiliary))
    #expect(w.styleMask.contains(.nonactivatingPanel))
    #expect(!w.hidesOnDeactivate)
    #expect(w.canBecomeKey && !w.canBecomeMain)
  }

  @Test func theShownPanelIsTheExcludedOne() {
    _ = NSApplication.shared
    LivePanel.shared.show()
    defer { LivePanel.shared.window?.orderOut(nil) }
    #expect(LivePanel.shared.window?.sharingType == NSWindow.SharingType.none)
  }

  /// No other code makes the live panel's window: every one comes from LivePanelWindow.make (sharingType .none).
  @Test func onlyMakeCreatesLivePanelWindows() throws {
    var own: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() {
      let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() where l.contains("LivePanelWindow(") && !l.contains("static func make") && !lines[max(0, i - 1)].contains("static func make") {
        own.append("\(f.lastPathComponent):\(i + 1)")
      }
    }
    #expect(own.isEmpty, "Make the live panel with LivePanelWindow.make:\n\(own.joined(separator: "\n"))")
  }

  @Test func answersHideTheirCitationMarks() {
    #expect(LiveTestSupport.plain("The pilot is $40k [00:05], payment upfront [1:00:30].") == "The pilot is $40k, payment upfront.")
  }

  @Test func clock() {
    #expect(LiveController.clock(5) == "00:05")
    #expect(LiveController.clock(754) == "12:34")
    #expect(LiveController.clock(3725) == "1:02:05")
  }
}

enum LiveTestSupport {
  @MainActor static func plain(_ s: String) -> String { LivePanelView.plainAnswer(s) }

  /// A call well under way, in English, with two answers (one with quotes), a hint, and the transcript open.
  @MainActor static func sample(phase: LiveController.Phase = .listening) -> LiveController {
    let live = LiveController()
    live.phase = phase
    live.startedAt = Date().addingTimeInterval(-754)
    live.language = "en"
    live.source = "Zoom"
    live.event = LiveEventInfo(title: "Northwind pilot")
    live.people = [LivePerson(name: "Ann Lee", brief: "dm ×40"), LivePerson(name: "Bob Stone")]
    live.lines = [
      LiveSegment(seq: 1, speaker: .them, t0: 5, t1: 12, text: "Thanks for joining. The proposal is forty thousand for the pilot, three months."),
      LiveSegment(seq: 2, speaker: .me, t0: 21, t1: 24, text: "What does that include?"),
      LiveSegment(seq: 3, speaker: .them, t0: 30, t1: 38, text: "Setup, training for twenty people and support. Payment upfront."),
      LiveSegment(seq: 4, speaker: .them, t0: 44, t1: 50, text: "We did the same with Globex last year and they renewed."),
    ]
    live.partial = [.me: "So if we start in January"]
    live.answers = [
      LiveAnswer(id: "q2", question: "Did Globex really renew?", voice: true, text: "", state: "thinking", askedAt: 700),
      LiveAnswer(id: "q1", question: "How much is the pilot and when do we pay?", voice: false,
                 text: "$40k for three months [00:05], paid upfront [00:30]. That covers setup, training for 20 people and support.",
                 state: "done", quotes: [LiveQuote(t: 5, speaker: .them, text: "The proposal is forty thousand for the pilot, three months."),
                                         LiveQuote(t: 30, speaker: .them, text: "Setup, training for twenty people and support. Payment upfront.")], askedAt: 52),
    ]
    return live
  }
}

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter LivePanelSnapshot`: the panel at two widths, light and dark, in each state.
@MainActor @Suite struct LivePanelSnapshotTests {
  @Test func livePanelSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let states: [(String, LiveController)] = [
      ("listening", LiveTestSupport.sample()),
      ("idle", { let l = LiveController(); return l }()),
      ("saved", LiveTestSupport.sample(phase: .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Northwind pilot pricing", link: "suslik://meeting/M1")))),
      ("hints", { let l = LiveTestSupport.sample(); l.micOff = true; l.callSilent = true; l.answers = []; return l }()),
    ]
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [344, 420] as [CGFloat] {
        for (state, live) in states {
          let view = LivePanelView(live: live, close: {})
          // Twice: symbols load on the first drawing and are only there on the second.
          _ = await Offscreen.draw(view, size: NSSize(width: width, height: 640), look: look, settle: 0.2)
          let rep = await Offscreen.draw(view, size: NSSize(width: width, height: 640), look: look)
          try Offscreen.write(rep, "\(dir)/live-\(state)-\(Int(width))-\(name).png")
        }
      }
    }
  }

  /// What the panel says is drawn: the consent line and the answer are on it at both widths (not clipped away).
  @Test func theConsentLineAndAnswersAreDrawn() async throws {
    for width in [344, 420] as [CGFloat] {
      let rep = try #require(await Offscreen.draw(LivePanelView(live: LiveTestSupport.sample(), close: {}), size: NSSize(width: width, height: 640)))
      // The header and consent band (below the top margin), and the answers area below the ask box.
      #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 70, width: width - 60, height: 20)) > 0.01, "consent line at \(width)")
      #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 200, width: width - 60, height: 200)) > 0.02, "answers at \(width)")
    }
  }
}
