import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

/// The live assistant's panel: always on top, typing without taking the call app's place.
/// feature: live.panel
@MainActor @Suite struct LivePanelTests {
  @Test func thePanelFloatsEverywhereAndAllowsScreenshots() {
    _ = NSApplication.shared
    let w = LivePanelWindow.make(size: LivePanel.size)
    #expect(w.sharingType != .none)
    #expect(w.level == .floating)
    #expect(w.collectionBehavior.contains(.canJoinAllSpaces))
    #expect(w.collectionBehavior.contains(.fullScreenAuxiliary))
    #expect(w.styleMask.contains(.nonactivatingPanel))
    #expect(!w.hidesOnDeactivate)
    #expect(w.canBecomeKey && !w.canBecomeMain)
  }

  @Test func theShownPanelAndRecorderAllowScreenshots() throws {
    _ = NSApplication.shared
    LivePanel.shared.show()
    defer { LivePanel.shared.window?.orderOut(nil) }
    let panel = try #require(LivePanel.shared.window)
    #expect(panel.sharingType != .none)
    #expect(RecorderBannerWindow.make(size: CGSize(width: 350, height: 80)).sharingType != .none)
  }

  /// No other code makes the live panel's window: every one comes from LivePanelWindow.make.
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

/// What the panel says about short calls: if very few words are written down, they may not be saved. Read from the
/// source and the string catalog; the pictures (LivePanelSnapshotTests) show whether it fits.
/// feature: live.panel
@Suite struct LivePanelShortCallTests {
  static let warning = "If very few words are written down, they may not be saved."
  static let start = "Listens to your call (your microphone and the call app's sound), transcribes it on this Mac and answers your questions about it here. Suslik keeps no sound. When you stop, it tries to make a meeting if enough was written down. If very few words are written down, they may not be saved."
  static let stopHelp = "Stop listening. Suslik tries to make a meeting if enough was written down."
  static let ending = "Finishing the call…"
  static let offline = "Waiting for the server. Suslik will try to send the transcript when it's back."
  static let discarded = "Too few words were written down to make a meeting."
  /// Promises the panel made before.
  static let old = [
    "Only the transcript is kept, never the sound; it becomes a meeting when you stop.",
    "Stop listening and save the call as a meeting",
    "Saving the call…",
    "Waiting for the server. The transcript is kept on this Mac and saved when it is back.",
    "Too little was said to keep, or you chose not to keep it.",
  ]
  static let warningLine = """
            consent
            // An icon like the lines around it (the notice's info icon), so its text starts where theirs does.
            Label("\(warning)", systemImage: "info.circle")
              .font(.caption).foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
    """

  /// Each text in its own place, and the states, the Stop action and the titles as they were.
  static let places: [(name: String, code: String)] = [
    ("start", "Text(\"\(start)\")\n        .font(.callout).fixedSize(horizontal: false, vertical: true)"),
    ("the warning right under the consent line", warningLine),
    ("listening and ending share that view", "case .listening, .ending: listening\n"),
    ("Stop's tooltip", "var help: LocalizedStringKey = \"\(stopHelp)\""),
    ("Stop's action", "StopButton { live.stop() }"),
    ("Stop's label", "Label(\"Stop\", systemImage: \"stop.fill\")"),
    ("ending title", "case .ending: String(localized: \"\(ending)\")"),
    ("ending offline", "} else if live.phase == .ending, live.reconnecting {\n        Text(\"\(offline)\")"),
    ("discarded", "} else if state == \"discarded\" {\n        Text(\"\(discarded)\")"),
    ("discarded title", "case \"discarded\": String(localized: \"Not kept\")"),
  ]

  static func problems(_ source: String) -> [String] {
    var out = places.filter { !source.contains($0.code) }.map { "missing: \($0.name)" }
    out += old.filter { source.contains($0) }.map { "back: \($0)" }
    // The line is in the shared view, not only somewhere in the file.
    let view = source.components(separatedBy: "private var listening: some View {").dropFirst().first?
      .components(separatedBy: "private func hint(").first ?? ""
    if !view.contains(warningLine) { out.append("the warning is not in the listening view") }
    return out
  }

  static func panel() throws -> String {
    try String(contentsOf: PluralGuardTests.root.appendingPathComponent("Sources/Suslik/Live/LivePanel.swift"), encoding: .utf8)
  }

  @Test func eachTextIsInItsPlaceAndTheOldPromisesAreGone() throws {
    let found = Self.problems(try Self.panel())
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  @Test func theTextsAreInTheCatalogAndTheOldOnesAreNot() {
    let catalog = PluralGuardTests.catalog
    for s in [Self.warning, Self.start, Self.stopHelp, Self.ending, Self.offline, Self.discarded] {
      #expect(catalog[s] != nil, "Not in Localizable.xcstrings: \(s)")
    }
    for key in catalog.keys {
      for o in Self.old where key.hasSuffix(o) { Issue.record("Still in Localizable.xcstrings: \(key)") }
    }
  }

  /// Mutants: each must be caught.
  @Test func theCheckCatchesALostWarningAndOldTexts() throws {
    let src = try Self.panel()
    let mutants: [(name: String, from: String, to: String)] = [
      ("no warning while listening", Self.warningLine, "        consent"),
      ("the old title", Self.ending, "Saving the call…"),
      ("the old offline text", Self.offline, "Waiting for the server. The transcript is kept on this Mac and saved when it is back."),
    ]
    for m in mutants {
      let changed = src.replacingOccurrences(of: m.from, with: m.to)
      #expect(changed != src, "\(m.name): nothing to change")
      #expect(!Self.problems(changed).isEmpty, "\(m.name) was not caught")
    }
  }
}

enum LiveTestSupport {
  @MainActor static func plain(_ s: String) -> String { LiveCitations.plain(s) }

  /// A call well under way, in English, with three answers (a quick action's catch-up, one with quotes, one still
  /// thinking), and the transcript open.
  @MainActor static func sample(phase: LiveController.Phase = .listening) -> LiveController {
    let live = LiveController()
    // Connected (the quick actions are enabled): a client that is never used here.
    live.client = LiveClient(transport: IdleLiveTransport())
    live.phase = phase
    live.startedAt = Date().addingTimeInterval(-754)
    live.language = "en"
    live.source = "Zoom"
    // Both sides arriving: the other people loud, his microphone quieter.
    live.callLevel = 0.4
    live.micLevel = 0.03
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
      LiveAnswer(id: "q3", question: LiveQuickAction.catchup.question, voice: false,
                 text: "• They offer the pilot at $40k for three months, paid upfront [00:30].\n• They cite Globex, who renewed last year [00:44].",
                 state: "done", quotes: [LiveQuote(t: 44, speaker: .them, text: "We did the same with Globex last year and they renewed.")], askedAt: 730, action: .catchup),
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
      ("hints", { let l = LiveTestSupport.sample(); l.micOff = true; l.callSilent = true; l.callLevel = 0; l.micLevel = 0; l.answers = []; return l }()),
      // The gateway out of reach mid-call, and after Stop.
      ("reconnecting", { let l = LiveTestSupport.sample(); l.reconnecting = true; return l }()),
      ("waiting", { let l = LiveTestSupport.sample(phase: .ending); l.reconnecting = true; return l }()),
      ("ending", { let l = LiveTestSupport.sample(phase: .ending); l.endingStep = "Saving the meeting on the server…"; return l }()),
      ("pending", LiveTestSupport.sample(phase: .ended(state: "pending", meeting: nil))),
      ("discarded", LiveTestSupport.sample(phase: .ended(state: "discarded", meeting: nil))),
      // After ⋯ ▸ Send Live Diagnostics.
      ("diagnostics", { let l = LiveTestSupport.sample(phase: .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Northwind pilot pricing", link: "suslik://meeting/M1"))); l.diagnosticsNote = .init(kind: .sent, text: "Diagnostics are in the chat “Live diagnostics”: they go to your server with its message, and the chat shows when they have."); return l }()),
    ]
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in Self.widths {
        for (state, live) in states {
          let view = LivePanelView(live: live, close: {})
          // On screen in the panel's own window when there is a screen session (the glass and its text colours as he
          // sees them); offscreen otherwise, where dark text comes out black (look at those only in light).
          var rep = await Offscreen.onScreen(view, size: NSSize(width: width, height: Self.height), look: look)
          if rep == nil {
            // Twice: symbols load on the first drawing and are only there on the second.
            _ = await Offscreen.draw(view, size: NSSize(width: width, height: Self.height), look: look, settle: 0.2)
            rep = await Offscreen.draw(view, size: NSSize(width: width, height: Self.height), look: look)
          }
          try Offscreen.write(rep, "\(dir)/live-\(state)-\(Int(width))-\(name).png")
        }
      }
    }
  }

  static let height: CGFloat = LivePanel.size.height
  /// The panel's window at the card's narrowest and widest (320, 396).
  static let widths = [LivePanelView.minWidth, LivePanelView.width].map { FloatingCard.window(CGSize(width: $0, height: 0)).width }

  /// The most saturated pixel in [rect] (points from the top left): max − min of its channels, 0…1.
  static func colour(_ rep: NSBitmapImageRep, in rect: CGRect) -> Double {
    let k = CGFloat(rep.pixelsWide) / rep.size.width
    var best = 0.0
    for y in Int(rect.minY * k)..<min(rep.pixelsHigh, Int(rect.maxY * k)) {
      for x in Int(rect.minX * k)..<min(rep.pixelsWide, Int(rect.maxX * k)) {
        guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        best = max(best, Double(max(c.redComponent, c.greenComponent, c.blueComponent) - min(c.redComponent, c.greenComponent, c.blueComponent)))
      }
    }
    return best
  }

  /// feature: live.quick
  /// All four quick actions are drawn whole at the panel's narrowest and widest, light and dark:
  /// inside the card, titles not cut, each button with ink, two to a row and aligned.
  @Test func theQuickActionsAreDrawnWhole() async throws {
    for width in Self.widths {
      for look in [NSAppearance.Name.aqua, .darkAqua] {
        let m = QuickMeasure()
        let view = LivePanelView(live: LiveTestSupport.sample(), close: {})
          .environment(\.liveQuickHooks, QuickActionsHooks(probe: { a, p in m.take(a, p) }))
        _ = await Offscreen.draw(view, size: NSSize(width: width, height: Self.height), look: look, settle: 0.2)
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: Self.height), look: look))
        let at = "\(Int(width)) \(look == .aqua ? "light" : "dark")"
        let frames = m.frames, shown = m.shown, full = m.full
        #expect(frames.count == 4, "\(at): \(frames.count) buttons laid out")
        // The card's inside: the window margin plus the content's 16-point inset.
        let inside = CGRect(x: FloatingCard.space.leading + 16, y: 0, width: width - FloatingCard.space.leading - FloatingCard.space.trailing - 32, height: Self.height)
        for a in LiveQuickAction.grid {
          guard let r = frames[a], let s = shown[a], let f = full[a] else { Issue.record("\(at): \(a) not measured"); continue }
          // A tile is one or two lines tall, not stretched to fill the panel.
          #expect(r.width > 100 && r.height >= 28 && r.height <= 56, "\(at): \(a) is \(r)")
          // Its symbol keeps its colour (on the glass SwiftUI's own colours come out grey).
          #expect(Self.colour(rep, in: CGRect(x: r.minX + 6, y: r.minY + 4, width: 24, height: r.height - 8)) > 0.3, "\(at): \(a)'s symbol has no colour")
          #expect(r.minX >= inside.minX - 0.5 && r.maxX <= inside.maxX + 0.5, "\(at): \(a) at \(r) outside \(inside)")
          #expect(s >= f - 0.5, "\(at): \(a)'s title cut: \(s) of its \(f) points")
          #expect(m.forms[a]?.count == 1, "\(at): \(a) drawn in forms \(m.forms[a] ?? [])")
          // At the panel's own width (420) every title is one line, with its detail.
          if width == Self.widths[1] {
            #expect(s < 20, "\(at): \(a)'s title wraps (\(s) points)")
            #expect(m.forms[a] == [0], "\(at): \(a) without its detail")
          }
          #expect(Offscreen.ink(rep, in: r.insetBy(dx: 4, dy: 4)) > 0.02, "\(at): \(a) not drawn")
        }
        // Two by two, aligned: the rows share their tops and heights, the columns their edges.
        if let q = frames[.questions], let c = frames[.catchup], let s = frames[.summary], let ac = frames[.actions] {
          #expect(abs(q.minY - c.minY) < 0.5 && abs(s.minY - ac.minY) < 0.5 && s.minY > q.maxY)
          #expect(abs(q.height - c.height) < 0.5 && abs(s.height - ac.height) < 0.5)
          #expect(abs(q.minX - s.minX) < 0.5 && abs(c.maxX - ac.maxX) < 0.5 && abs(q.width - c.width) < 1)
        }
      }
    }
  }

  /// What the panel says is drawn: the consent line (under the quick actions) and the answers are on it at both
  /// widths (not clipped away).
  @Test func theConsentLineAndAnswersAreDrawn() async throws {
    for width in Self.widths {
      let m = QuickMeasure()
      let view = LivePanelView(live: LiveTestSupport.sample(), close: {}).environment(\.liveQuickHooks, QuickActionsHooks(probe: { a, p in m.take(a, p) }))
      let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: Self.height)))
      let bottom = m.frames.values.map(\.maxY).max() ?? 0
      #expect(bottom > 60, "quick actions not laid out at \(width)")
      // The consent band just under the quick actions, and the answers area below the ask box.
      let x = FloatingCard.space.leading + 18, w = width - FloatingCard.space.leading - FloatingCard.space.trailing - 36
      #expect(Offscreen.ink(rep, in: CGRect(x: x, y: bottom + 8, width: w, height: 20)) > 0.01, "consent line at \(width)")
      #expect(Offscreen.ink(rep, in: CGRect(x: x, y: bottom + 140, width: w, height: 200)) > 0.02, "answers at \(width)")
    }
  }
}

/// What the quick actions' probe reported (feature: live.quick).
@MainActor final class QuickMeasure {
  var frames: [LiveQuickAction: CGRect] = [:]
  var shown: [LiveQuickAction: CGFloat] = [:]
  /// The forms each title was drawn in (one, if only the shown form reports).
  var forms: [LiveQuickAction: Set<Int>] = [:]
  var full: [LiveQuickAction: CGFloat] = [:]
  func take(_ a: LiveQuickAction, _ p: QuickProbe) {
    switch p {
    case .frame(let r): frames[a] = r
    case .shown(let form, let h): shown[a] = h; forms[a, default: []].insert(form)
    case .full(let w): full[a] = w
    }
  }
}
