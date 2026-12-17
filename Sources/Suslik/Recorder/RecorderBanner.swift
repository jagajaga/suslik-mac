import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: meetings.call_record
/// The call recorder's banner window: floats over every app and Space like the live panel, left out of screen sharing
/// (the people on the call never see it), never takes the focus from the call app. Its own window: the live panel's
/// Esc clears a finished call, which the banner has nothing to do with.
final class RecorderBannerWindow: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  static func make(size: CGSize) -> RecorderBannerWindow {
    let p = RecorderBannerWindow(contentRect: NSRect(origin: .zero, size: size),
                                 styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
    p.isFloatingPanel = true
    p.level = .floating
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.sharingType = .none
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false  // the glass card draws its own
    p.hidesOnDeactivate = false
    p.isMovableByWindowBackground = true
    return p
  }
}

/// Shows the banner while the recorder has something to say (a call recorded or offered, a recording saved), at the
/// screen's top right where the live panel goes; hidden while the live assistant listens in its panel (its header and
/// pill say "Recording" then, and its ⋯ menu stops the recording) and after its ×.
@MainActor
final class RecorderBanner {
  static let shared = RecorderBanner()
  private(set) var window: RecorderBannerWindow?
  private var top: CGFloat?
  private var right: CGFloat?
  /// Where it was before it moved under the live panel (it goes back when the panel goes).
  private var home: (top: CGFloat, right: CGFloat)?
  private var watch: Timer?

  /// The banner's window corner (top, right) under the live panel's window: its card 8 points under the panel's card,
  /// their right edges in line, so it never covers the panel.
  static func corner(under panel: CGRect) -> (top: CGFloat, right: CGFloat) {
    (panel.minY + FloatingCard.space.bottom - 8 + FloatingCard.space.top, panel.maxX)
  }

  /// Where the banner's window goes while the live panel is up (its corner, top and right): under the panel; when it
  /// does not fit there (the panel low on the screen), left of it with their tops in line, else right of it; and on
  /// the screen whatever happens.
  static func spot(panel: CGRect, size: CGSize, visible: CGRect) -> (top: CGFloat, right: CGFloat) {
    func frame(_ c: (top: CGFloat, right: CGFloat)) -> CGRect { CGRect(x: c.right - size.width, y: c.top - size.height, width: size.width, height: size.height) }
    let sp = FloatingCard.space
    let under = corner(under: panel)
    let left = (top: panel.maxY, right: panel.minX + sp.leading - 8 + sp.trailing)
    let right = (top: panel.maxY, right: panel.maxX - sp.trailing + 8 + size.width - sp.leading)
    let c = [under, left, right].first { LivePanel.inside(frame($0), visible) == frame($0).origin } ?? under
    let o = LivePanel.inside(frame(c), visible)
    return (o.y + size.height, o.x + size.width)
  }

  private func place() {
    guard let w = window else { return }
    if let p = LivePanel.shared.window, p.isVisible {
      if home == nil, let t = top, let r = right { home = (t, r) }
      if let visible = (p.screen ?? NSScreen.main)?.visibleFrame {
        move(w, Self.spot(panel: p.frame, size: w.frame.size, visible: visible))
      } else {
        move(w, Self.corner(under: p.frame))
      }
    } else if let h = home {
      home = nil
      move(w, h)
    }
  }

  private func move(_ w: NSWindow, _ c: (top: CGFloat, right: CGFloat)) {
    top = c.top
    right = c.right
    let o = CGPoint(x: c.right - w.frame.width, y: c.top - w.frame.height)
    if abs(w.frame.minX - o.x) > 0.5 || abs(w.frame.minY - o.y) > 0.5 { w.setFrameOrigin(o) }
  }

  /// Whether the banner is up. Live's listening panel says Recording and stops it, so a plain recording needs no
  /// banner then; anything more (Record, a problem, how the save went) is the banner's to say.
  static func wanted(_ rec: CallRecording, liveShown: Bool) -> Bool {
    let plainRecording = rec.phase.isRecording && !rec.othersMissing && !rec.micMissing && !rec.writeFailed
    return switch rec.phase {
    case .recording, .offered, .saving, .saved, .unsaved: !rec.bannerHidden && !(liveShown && plainRecording)
    default: false
    }
  }

  /// Called on each change of the recorder's phase.
  func update(_ rec: CallRecording) {
    rec.refresh()
    let liveShown = LivePanel.shared.window?.isVisible == true && LiveController.shared.listening
    if Self.wanted(rec, liveShown: liveShown) { show(rec); place() } else { window?.orderOut(nil) }
    // While the banner is wanted the live panel may open or close: look again now and then (it is cheap and only runs
    // while a call is going on).
    watch?.invalidate()
    switch rec.phase {
    case .recording, .offered, .saving, .saved, .unsaved:
      watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in MainActor.assumeIsolated { self.update(rec) } }
    default:
      watch = nil
    }
  }

  private func show(_ rec: CallRecording) {
    if window == nil {
      let w = RecorderBannerWindow.make(size: FloatingCard.window(CGSize(width: RecorderBannerView.width, height: 60)))
      let host = NSHostingView(rootView: RecorderBannerView(rec: rec, live: LiveController.shared)
        .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil))
      w.contentView = host
      if let screen = NSScreen.main?.visibleFrame {
        top = screen.maxY - 12 + FloatingCard.space.top
        right = screen.maxX - 12 + FloatingCard.space.trailing
        w.setFrameOrigin(CGPoint(x: right! - w.frame.width, y: top! - w.frame.height))
      }
      // It keeps its top right corner when its height follows what it says.
      NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated {
          guard let w = self.window, let top = self.top, let right = self.right else { return }
          let o = CGPoint(x: right - w.frame.width, y: top - w.frame.height)
          if abs(w.frame.minX - o.x) > 0.5 || abs(w.frame.minY - o.y) > 0.5 { w.setFrameOrigin(o) }
        }
      }
      NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated { self.top = self.window?.frame.maxY; self.right = self.window?.frame.maxX }
      }
      window = w
    }
    if window?.isVisible != true { window?.orderFrontRegardless() }
  }
}

/// "Recording 03:12  [Stop]" over the app's name, Start Live under it, and what it can't hear. While automatic recording is off:
/// "Call in Zoom" with Record and Start Live. After the call: saved, going to Meetings.
struct RecorderBannerView: View {
  @Bindable var rec: CallRecording
  let live: LiveController
  static let width: CGFloat = 360
  /// Its width (the pictures take it narrower too, to see nothing is cut).
  var width: CGFloat = Self.width

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 10) {
        dot
        title
        Spacer(minLength: 8)
        trailing
      }
      if case .recording = rec.phase { below } else if case .offered = rec.phase { below }
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .frame(width: width, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .floatingCard()
  }

  @ViewBuilder private var dot: some View {
    switch rec.phase {
    case .recording: StatusDot(color: .red, label: Text("Recording"))
    case .saved: StatusDot(color: .green, label: Text("Saved"))
    case .saving: StatusDot(color: .orange, label: Text("Saving"))
    default: StatusDot(color: .orange, label: Text("Not recording"))
    }
  }

  @ViewBuilder private var title: some View {
    switch rec.phase {
    case .recording(let app, let since):
      // "Recording" and the time are never cut; a long app name is, on its own line.
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text("Recording").font(.headline)
          TimelineView(.periodic(from: since, by: 1)) { ctx in
            Text(LiveController.clock(ctx.date.timeIntervalSince(since))).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
        .fixedSize()
        Text(verbatim: app).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
      }
      // The room up to Stop is the name's before the spacer's.
      .layoutPriority(1)
    case .offered(let app):
      Text("Call in \(app)").font(.headline).lineLimit(1).truncationMode(.tail)
    case .saving:
      Text("Saving the recording…").font(.headline)
    case .saved:
      VStack(alignment: .leading, spacing: 2) {
        Text("Call saved").font(.headline)
        Text("It goes to Meetings, where it gets a transcript and a summary.").font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    case .unsaved(let app):
      VStack(alignment: .leading, spacing: 2) {
        Text("The call in \(app) could not be saved").font(.headline).fixedSize(horizontal: false, vertical: true)
        Text("Suslik could not write it on this Mac. What it has stays there, and it tries again when it next starts.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    default:
      EmptyView()
    }
  }

  @ViewBuilder private var trailing: some View {
    switch rec.phase {
    case .recording:
      StopButton(help: "Stop recording this call. What was recorded goes to Meetings.") { rec.stop() }
    case .offered:
      Button { rec.recordNow() } label: { Label("Record", systemImage: "record.circle") }
        .buttonStyle(.bordered).help("Record this call from now on")
    default:
      EmptyView()
    }
    Button { rec.hideBanner() } label: {
      Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(LivePanelView.headerIcon)
        .frame(width: 20, height: 20).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(rec.recording ? "Hide (it keeps recording)" : "Close")
  }

  /// Start Live and what the recording is missing.
  private var below: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Button { live.start(store: AppModel.shared?.store) } label: { Label("Start Live", systemImage: "waveform") }
          .buttonStyle(.bordered)
          .help("The live assistant: answers your questions about the call while it goes on")
          .disabled(live.active)
        Text("Answers your questions during the call.").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        Spacer(minLength: 0)
      }
      if rec.recording, rec.othersMissing {
        hint("Recording your microphone only. Turn Suslik on in Privacy & Security ▸ Screen & System Audio Recording ▸ System Audio Recording Only.",
             action: LiveController.openAudioRecordingSettings)
      }
      if rec.recording, rec.writeFailed {
        hint("Can't write the recording on this Mac. The disk may be full.", action: { if let u = URL(string: "x-apple.systempreferences:com.apple.settings.Storage") { Platform.open(u) } })
      }
      if rec.recording, rec.micMissing {
        hint("The microphone is off: only the others are recorded.", action: LiveController.openMicrophoneSettings)
      }
    }
  }

  private func hint(_ text: LocalizedStringKey, action: @escaping () -> Void) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
      Text(text).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 4)
      Button("Open Settings", action: action).buttonStyle(.link)
    }
    .font(.caption)
  }
}
