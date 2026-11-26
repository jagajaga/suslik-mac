import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

// feature: setup.local_mac

/// Where the named pieces ended up (read from the views' preferences).
@MainActor private final class Frames { var all: [String: CGRect] = [:] }

private struct Probe<V: View>: View {
  let frames: Frames
  let view: V
  var body: some View {
    view.overlayPreferenceValue(SetupFramesKey.self) { anchors in
      GeometryReader { p in
        let _ = { frames.all = anchors.mapValues { p[$0] } }()
        Color.clear
      }
    }
  }
}

/// The setup screens drawn offscreen at the window's narrowest and a wide size, light and dark:
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter setupSnapshots`. Without the variable it still draws each screen once
/// and checks that the warning and the log tail are drawn.
@MainActor @Suite struct SetupSnapshotTests {
  static let started = Date(timeIntervalSince1970: 1_795_000_000)

  static func steps(_ states: [SetupStep.State]) -> [SetupStep] {
    zip(MacSteps.ids, states + Array(repeating: .pending, count: MacSteps.ids.count)).enumerated().map { i, pair in
      SetupStep(id: pair.0, state: pair.1, started: pair.1 == .pending ? nil : started.addingTimeInterval(Double(i) * 20),
                finished: pair.1 == .done || pair.1 == .failed ? started.addingTimeInterval(Double(i) * 20 + Double(7 + i * 11)) : nil)
    }
  }

  static let tail = (1...40).map { "2026-11-24T10:\(String(format: "%02d", $0)):00Z level=info msg=\"pulling layer \($0) of 40: sha256:\(String(repeating: "ab12", count: 6))\"" }.joined(separator: "\n")

  /// An installed Suslik's lifecycle, running or stopped by a failed start.
  static func installed(running: Bool) -> LocalLifecycle {
    let r = LocalLifecycleTests.rig(installed: true, vm: running ? "Running" : "Stopped")
    if !running { r.lifecycle.problem = "The Linux system did not start." }
    Task { await r.lifecycle.refresh() }
    return r.lifecycle
  }

  /// The sign-in card names the provider, never the contract's id.
  @Test func theSignInTitleNamesTheProvider() {
    #expect(SetupProgressView.signInTitle("claude-subscription") == "Sign in to Claude")
    #expect(SetupProgressView.signInTitle("chatgpt-subscription") == "Sign in to ChatGPT")
  }

  /// The failure's log card fits above the footer in a 760-point window, narrow and wide; it scrolls inside.
  @Test func aFailureFitsTheWindow() async throws {
    for width in [720, 1180] as [CGFloat] {
      let frames = Frames()
      let view = SetupProgressView(steps: Self.steps([.done, .done, .failed]),
                                   phase: .failed(SetupFailure(step: "docker", message: "Docker did not start in the Linux system.", logTail: Self.tail)))
      _ = try #require(await Offscreen.draw(Probe(frames: frames, view: view), size: NSSize(width: width, height: 760), settle: 0.4))
      let log = try #require(frames.all["log-tail"])
      let footer = try #require(frames.all["setup-footer"])
      #expect(log.maxY + 16 <= footer.minY, "\(Int(width)): the log card (bottom \(log.maxY + 16)) ends above the footer (\(footer.minY))")
    }
  }

  static func views() -> [(String, AnyView)] {
    var subscription = SetupAnswers(ownerName: "Alex", provider: .claudeSubscription)
    var keys = SetupAnswers(ownerName: "Alex", provider: .anthropicKey, anthropicKey: "sk-ant-demo", monthlyLimitUSD: "50")
    _ = (subscription, keys)
    subscription.monthlyLimitUSD = ""
    keys.openaiKey = ""
    return [
      ("answers-subscription", AnyView(SetupAnswersView(answers: .constant(subscription), onContinue: {}))),
      ("answers-keys", AnyView(SetupAnswersView(answers: .constant(keys), onContinue: {}))),
      ("intro", AnyView(SetupIntroView(onContinue: {}))),
      ("consent", AnyView(SetupConsentView(check: MachineCheck(memoryGB: 16, freeDiskGB: 200, found: ["Docker Desktop"]), onContinue: {}))),
      ("consent-problem", AnyView(SetupConsentView(check: MachineCheck(memoryGB: 4, freeDiskGB: 5), onContinue: {}))),
      ("consent-tight", AnyView(SetupConsentView(check: MachineCheck(memoryGB: 16, freeDiskGB: 12), onContinue: {}))),
      ("installed", AnyView(SetupInstalledView(lifecycle: installed(running: true)))),
      ("installed-stopped", AnyView(SetupInstalledView(lifecycle: installed(running: false)))),
      ("continue", AnyView(SetupContinueView(onContinue: {}))),
      ("progress", AnyView(SetupProgressView(steps: steps([.done, .done, .running]), phase: .running, downloadProgress: 0.4))),
      ("progress-runtime", AnyView(SetupProgressView(steps: steps([.running]), phase: .running, downloadProgress: 0.4))),
      ("progress-code", AnyView(SetupProgressView(
        steps: steps([.done, .done, .done, .done, .done, .done, .running]),
        phase: .browser(URL(string: "https://claude.ai/oauth/authorize?code=true&state=s1")!, .aiSignIn(provider: "claude-subscription", userCode: nil)),
        action: SetupAction.demo(needsCode: true), signInError: "The code was not accepted. Copy it again from the sign-in page and send it."))),
      ("progress-code-user", AnyView(SetupProgressView(
        steps: steps([.done, .done, .done, .done, .done, .done, .running]),
        phase: .browser(URL(string: "https://auth.openai.com/codex/device")!, .aiSignIn(provider: "chatgpt-subscription", userCode: "ABCD-EFGH")), action: nil))),
      ("progress-failed", AnyView(SetupProgressView(
        steps: steps([.done, .done, .failed]),
        phase: .failed(SetupFailure(step: "docker", message: "Docker did not start in the Linux system.", logTail: tail))))),
    ]
  }

  @Test func screensDrawTheirWords() async throws {
    for (name, view) in Self.views() {
      let frames = Frames()
      let rep = try #require(await Offscreen.draw(Probe(frames: frames, view: view), size: NSSize(width: 720, height: 1100), settle: 0.4), "\(name)")
      #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 20, width: 400, height: 40)) > 0.01, "\(name): the title")
      if name == "answers-subscription" {
        let w = try #require(frames.all["notice-warning"], "the warning is laid out")
        #expect(w.width > 300 && w.maxY < 1100, "the warning is inside the window: \(w)")
        #expect(Offscreen.ink(rep, in: w) > 0.02, "the warning is drawn")
      }
      if name == "progress-failed" {
        let t = try #require(frames.all["log-tail"], "the log tail is laid out")
        #expect(Offscreen.ink(rep, in: t) > 0.02, "the log tail is drawn")
        // The buttons stay on screen under it.
        #expect(Offscreen.ink(rep, in: CGRect(x: 0, y: 1040, width: 720, height: 60)) > 0.01, "the footer buttons")
      }
    }
  }

  @Test func setupSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [720, 1180] as [CGFloat] {
        for (name, view) in Self.views() {
          let height: CGFloat = name.hasPrefix("answers") ? 1100 : 760
          try Offscreen.write(await Offscreen.draw(view, size: NSSize(width: width, height: height), look: look, settle: 0.4),
                              "\(dir)/\(name)-\(Int(width))-\(lname).png")
        }
      }
    }
  }
}

extension SetupAction {
  /// An AI sign-in that wants the pasted code.
  static func demo(needsCode: Bool) -> SetupAction {
    try! JSONDecoder().decode(SetupAction.self, from: Data(#"{"kind":"sign-in","provider":"claude","needs_code":\#(needsCode)}"#.utf8))
  }
}
