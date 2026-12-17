import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: live.panel
/// The live assistant's panel window: floats above every app and Space, takes typing without bringing Suslik
/// forward, and is left out of screen capture and screen sharing (`sharingType = .none`), so the people on the call
/// never see it, even when he shares his whole screen.
///
/// On purpose, and kept (owner): macOS has one switch for both, so the panel is also missing from his own
/// screenshots (⌘⇧3/⌘⇧4). Keeping it out of the call's screen share matters more; LivePanelTests pins it.
final class LivePanelWindow: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) {
    orderOut(nil)
    LiveController.shared.clearFinished()
    LiveFollower.shared.leave()
  }

  static func make(size: CGSize) -> LivePanelWindow {
    let p = LivePanelWindow(contentRect: NSRect(origin: .zero, size: size),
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

@MainActor
final class LivePanel {
  static let shared = LivePanel()
  private(set) var window: LivePanelWindow?
  static let size = FloatingCard.window(CGSize(width: LivePanelView.width, height: LivePanelView.listeningHeight))

  /// The panel's top and right edges: it keeps its place when its size follows what it shows (short before and after
  /// a call, the pill when minimised).
  private var top: CGFloat?
  private var right: CGFloat?

  func show(focusAsk: Bool = false) {
    // The shortcut and Quick Ask's Show want the panel with its ask field, not the pill.
    LiveController.shared.minimised = false
    if window == nil {
      let w = LivePanelWindow.make(size: Self.size)
      // The window takes the view's size: tall while listening, just the text before and after.
      w.contentView = NSHostingView(rootView: LivePanelView(live: LiveController.shared, close: { [weak w] in w?.orderOut(nil); LiveFollower.shared.leave() })
        .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil))
      // The card 12 points from the screen's top right corner (its window reaches past it by the shadow's space).
      if let screen = NSScreen.main?.visibleFrame {
        top = screen.maxY - 12 + FloatingCard.space.top
        right = screen.maxX - 12 + FloatingCard.space.trailing
        w.setFrameOrigin(CGPoint(x: right! - w.frame.width, y: top! - w.frame.height))
      }
      NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated {
          guard let w = self.window, let top = self.top else { return }
          let x = self.right.map { $0 - w.frame.width } ?? w.frame.minX
          var o = CGPoint(x: x, y: top - w.frame.height)
          // Restored from a pill dragged near an edge: the whole panel stays on the screen.
          if let visible = (w.screen ?? NSScreen.main)?.visibleFrame { o = Self.inside(CGRect(origin: o, size: w.frame.size), visible) }
          if abs(w.frame.minY - o.y) > 0.5 || abs(w.frame.minX - o.x) > 0.5 { w.setFrameOrigin(o) }
        }
      }
      NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: w, queue: .main) { _ in
        MainActor.assumeIsolated { self.top = self.window?.frame.maxY; self.right = self.window?.frame.maxX }
      }
      window = w
    }
    window?.orderFrontRegardless()
    follow()
    if focusAsk {
      window?.makeKey()
      // After SwiftUI has put the view up (on the first show it subscribes only now).
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { NotificationCenter.default.post(name: .suslikLiveFocusAsk, object: nil) }
    }
  }

  /// Where a window of a floating card goes so that its card (the window less its shadow's space) is all on the
  /// screen: moved in from the edge it crosses, else left where it is.
  static func inside(_ window: CGRect, _ visible: CGRect) -> CGPoint {
    let s = FloatingCard.space
    let card = CGRect(x: window.minX + s.leading, y: window.minY + s.bottom,
                      width: window.width - s.leading - s.trailing, height: window.height - s.top - s.bottom)
    func shift(_ lo: CGFloat, _ hi: CGFloat, _ min: CGFloat, _ max: CGFloat) -> CGFloat {
      lo < min ? min - lo : hi > max ? max - hi : 0
    }
    return CGPoint(x: window.minX + shift(card.minX, card.maxX, visible.minX, visible.maxX),
                   y: window.minY + shift(card.minY, card.maxY, visible.minY, visible.maxY))
  }

  /// ⌥⇧Space: hides the panel while it is in front; else opens it (a new call after a finished one).
  func toggle() {
    let live = LiveController.shared
    if let w = window, w.isVisible, w.isKeyWindow, !live.finished { w.orderOut(nil); LiveFollower.shared.leave() } else { live.open(store: AppModel.shared?.store, focusAsk: true) }
  }

  // feature: live.companion
  /// While the panel is up and this Mac has no call of its own, it follows the owner's other devices: a meeting in
  /// the room on his iPhone (or a call on another Mac) shows here, and he can ask from here. Hiding the panel stops it.
  private func follow() {
    guard !LiveController.shared.active, let store = AppModel.shared?.store, store.session.server != "demo" else { return }
    LiveFollower.shared.follow(transport: GatewayLiveTransport(server: store.session.server, token: store.session.token))
  }
}

extension Notification.Name {
  static let suslikLiveFocusAsk = Notification.Name("suslik.live.focusAsk")
}

/// What the panel shows: the state line, the consent reminder, the question box, answers (newest first) with the
/// moments they rest on, and the transcript (folds away).
struct LivePanelView: View {
  @Bindable var live: LiveController
  let close: () -> Void
  /// Another device's call, followed while this Mac has none (feature: live.companion).
  @State private var follow = LiveFollower.shared
  @AppStorage("liveTranscriptOpen") private var transcriptOpen = true
  @FocusState private var askFocused: Bool
  static let minWidth: CGFloat = 320
  static let width: CGFloat = 396
  static let listeningHeight: CGFloat = 580

  var body: some View {
    if live.minimised && live.listening {
      LivePill(live: live, recording: CallRecording.shared.recording)
    } else {
      panel
    }
  }

  private var panel: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider().opacity(0.5)
      content
    }
    .frame(minWidth: Self.minWidth, maxWidth: Self.width, alignment: .top)
    // While a call goes on: a fixed height (the transcript scrolls); otherwise as tall as the text.
    .frame(height: tall ? Self.listeningHeight : nil, alignment: .top)
    .fixedSize(horizontal: false, vertical: !tall)
    .floatingCard()
    .onReceive(NotificationCenter.default.publisher(for: .suslikLiveFocusAsk)) { _ in askFocused = true }
  }

  /// A call going on or finishing, and a finished call with questions: its answers stay on the card (2026-12-07: the
  /// answers went when the call ended).
  private var tall: Bool { live.phase == .listening || live.phase == .ending || live.finished && !live.answers.isEmpty || following }

  /// Nothing of its own on this Mac, and a call followed from another device to show (feature: live.companion).
  private var following: Bool { live.phase == .idle && follow.state.showing }

  // MARK: header

  /// Two rows, so nothing is cut at the narrowest width: state and close; then (while listening) the call's line,
  /// the language and Stop.
  private var header: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        StatusDot(phase: live.phase)
        Text(title).font(.headline).lineLimit(1)
        if live.listening, let start = live.startedAt {
          TimelineView(.periodic(from: start, by: 1)) { ctx in
            Text(LiveController.clock(ctx.date.timeIntervalSince(start))).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 8)
        if live.listening {
          // Folds the panel to its pill; the call goes on.
          Button { live.minimised = true } label: {
            Image(systemName: "minus").font(.caption.weight(.semibold)).foregroundStyle(Self.headerIcon)
              .frame(width: 20, height: 20).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("Minimise (it keeps listening)")
          .accessibilityIdentifier("live.minimise")
        }
        // feature: live.session
        Menu {
          // feature: meetings.call_record
          // The recorder's banner hides while the panel listens: its Stop is here.
          if CallRecording.shared.recording {
            Button("Stop Recording the Call") { CallRecording.shared.stop() }
          }
          Button("Send Live Diagnostics") { live.sendDiagnostics() }
        } label: {
          Image(systemName: "ellipsis").font(.caption.weight(.semibold)).foregroundStyle(Self.headerIcon)
            .frame(width: 20, height: 20).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("More")
        // The colour on the symbol itself: on the button, a plain button in the (never key) panel drew it nearly
        // invisible in light mode.
        // A finished call's card goes with it: the next open starts clean.
        Button { close(); live.clearFinished() } label: {
          Image(systemName: "xmark").font(.caption.weight(.semibold)).foregroundStyle(Self.headerIcon)
            .frame(width: 20, height: 20).contentShape(Rectangle())
        }
          .buttonStyle(.plain)
          .help(live.listening ? "Hide the panel (it keeps listening)" : "Close")
      }
      if live.listening {
        HStack(spacing: 8) {
          if live.reconnecting {
            // The gateway is out of reach (a deploy, the network): the transcript goes on and waits on this Mac.
            // The symbol in orange, the words in the text colour: orange words were 1.8–2.5:1 on the light glass.
            Label {
              Text("Reconnecting…")
            } icon: {
              Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color(nsColor: .systemOrange))
            }
            .font(.caption.weight(.semibold)).lineLimit(1).help("The server is out of reach. The transcript goes on and is kept on this Mac until the server has it.")
          } else {
            Text(callLine).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
          }
          Spacer(minLength: 6)
          LanguageSwitch(current: live.language, set: live.setLanguage)
          StopButton { live.stop() }
        }
      } else if live.phase == .ending, live.reconnecting {
        Text("Waiting for the server. Suslik will try to send the transcript when it's back.")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if live.phase == .ending, let step = live.endingStep {
        // What Stop is doing now: never a bare "Finishing the call…".
        Text(step).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      } else if case .preparing(let what) = live.phase {
        Text(what).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
      if let note = live.diagnosticsNote { DiagnosticsConfirmation(note: note) }
    }
    .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 10)
  }

  /// The ⋯ and × symbols: the same secondary label colour in both looks.
  static let headerIcon = Color(nsColor: .secondaryLabelColor)

  /// "Hearing Zoom · Recording · Northwind pilot": what it hears, whether the call recorder records the call too, and
  /// the calendar event.
  private var callLine: String {
    let rec = CallRecording.shared.recording ? String(localized: "Recording") : nil
    if live.room { return [String(localized: "Listening to the room"), rec, live.event?.title].compactMap { $0 }.joined(separator: " · ") }
    return [live.source.map { String(localized: "Hearing \($0)") } ?? String(localized: "Hearing all sound on this Mac"), rec, live.event?.title].compactMap { $0 }.joined(separator: " · ")
  }

  private var title: String {
    switch live.phase {
    case .idle, .failed: String(localized: "Live assistant")
    case .preparing: String(localized: "Starting…")
    case .listening: String(localized: "Listening")
    case .ending: String(localized: "Finishing the call…")
    case .ended(let state, _):
      switch state {
      case "saved": String(localized: "Saved")
      case "discarded": String(localized: "Not kept")
      case "pending": String(localized: "Still saving")
      default: String(localized: "Not saved")
      }
    }
  }

  // MARK: content

  @ViewBuilder private var content: some View {
    switch live.phase {
    case .idle:
      if following {
        LiveFollowView(follower: follow) { meeting in
          close()
          DeepLinks.open(meeting.link)
        }
      } else {
        idle
      }
    case .failed(let message): failed(message); finishedAnswers
    case .preparing: VStack { ProgressView().controlSize(.small) }.frame(maxWidth: .infinity, minHeight: 80)
    case .listening, .ending: listening
    case .ended(let state, let meeting): ended(state, meeting); finishedAnswers
    }
  }

  /// A finished call's questions and their answers, under its card (nothing when he asked none).
  @ViewBuilder private var finishedAnswers: some View {
    if !live.answers.isEmpty {
      Divider().opacity(0.5)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(live.answers) { a in LiveAnswerCard(answer: a, retry: nil).id(a.id) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .accessibilityIdentifier("live.answers.finished")
    }
  }

  private var consentText: LocalizedStringKey {
    live.room ? "Tell the others that you are transcribing this meeting." : "Tell the others that you are transcribing this call."
  }

  private var consent: some View {
    Label(consentText, systemImage: "hand.raised")
      .font(.caption).foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var idle: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Listens to your call (your microphone and the call app's sound), transcribes it on this Mac and answers your questions about it here. Suslik keeps no sound. When you stop, it tries to make a meeting if enough was written down. If very few words are written down, they may not be saved.")
        .font(.callout).fixedSize(horizontal: false, vertical: true)
      consent
      HStack {
        Button { live.start(store: AppModel.shared?.store) } label: { Label("Start Listening", systemImage: "waveform") }
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        Spacer()
      }
      // feature: live.room
      Divider().opacity(0.5)
      Text("A meeting in person, without a call: this Mac listens to the room with its microphone. Everyone is in one transcript.")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack {
        Button { live.start(store: AppModel.shared?.store, room: true) } label: { Label("Listen to the Room", systemImage: "person.3.sequence") }
          .buttonStyle(.bordered)
          .accessibilityIdentifier("live.room.start")
        Spacer()
      }
    }
    .padding(16)
  }

  private func failed(_ message: String) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
      Button("Try Again") { live.start(store: AppModel.shared?.store, room: live.room) }
    }
    .padding(16)
  }

  private func ended(_ state: String, _ meeting: LiveMeetingRef?) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if let meeting, state == "saved" {
        Text(meeting.title ?? String(localized: "Live call")).font(.title3.weight(.semibold))
        Text("The summary, decisions and action items are in Meetings.").font(.callout).foregroundStyle(.secondary)
        HStack(spacing: 8) {
          Button("Open the Meeting") {
            close()
            live.clearFinished()
            DeepLinks.open(meeting.link)
          }.buttonStyle(.borderedProminent)
          newCall(prominent: false)
          Spacer(minLength: 0)
        }
      } else if state == "pending" {
        Text("The server is still making the meeting. It will be in Meetings when it's done, and Suslik keeps the transcript on this Mac until the server has it.").font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        HStack { newCall(prominent: true); Spacer(minLength: 0) }
      } else if state == "discarded" {
        Text("Too few words were written down to make a meeting.").font(.callout).foregroundStyle(.secondary)
        HStack { newCall(prominent: true); Spacer(minLength: 0) }
      } else {
        Text("The meeting could not be saved. The transcript is kept on the server and saved on the next try.").font(.callout).foregroundStyle(.secondary)
        HStack { newCall(prominent: true); Spacer(minLength: 0) }
      }
    }
    .padding(16)
  }

  /// After a call: straight into the next one (the card of this one goes).
  @ViewBuilder private func newCall(prominent: Bool) -> some View {
    let b = Button { live.start(store: AppModel.shared?.store) } label: { Label("New Call", systemImage: "waveform") }
    if prominent { b.buttonStyle(.borderedProminent) } else { b.buttonStyle(.bordered) }
  }

  private var listening: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 8) {
        SoundLevels(live: live).padding(.bottom, 2)
        QuickActions(live: live).padding(.bottom, 4)
        consent
        // An icon like the lines around it (the notice's info icon), so its text starts where theirs does.
        Label("If very few words are written down, they may not be saved.", systemImage: "info.circle")
          .font(.caption).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        if !live.people.isEmpty { PeopleLine(people: live.people) }
        if live.micOff { hint("Microphone is off: only the other side is transcribed.", action: LiveController.openMicrophoneSettings) }
        if live.callSilent { hint("Not hearing the other people. Turn Suslik on in Privacy & Security ▸ Screen & System Audio Recording ▸ System Audio Recording Only.", action: LiveController.openAudioRecordingSettings) }
        if let n = live.notice { Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        AskField(live: live, focused: $askFocused)
      }
      .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 12)
      Divider().opacity(0.5)
      ScrollViewReader { scroll in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(live.answers) { a in LiveAnswerCard(answer: a, retry: live.listening ? { live.retry(a.id) } : nil).id(a.id) }
            TranscriptSection(live: live, open: $transcriptOpen)
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A new card goes at the top of the list: brought into view, also when he had scrolled down the transcript
        // (2026-12-04: the answer came, above where he was looking, and read as no answer at all).
        .onChange(of: live.answerAdded) {
          guard let first = live.answers.first?.id else { return }
          scroll.scrollTo(first, anchor: .top)
        }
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

/// The panel minimised: the dot, "Listening" (or that it does not hear the others, or has lost the server), the call's time and whether the call is recorded too. A click brings the
/// panel back.
struct LivePill: View {
  @Bindable var live: LiveController
  let recording: Bool

  var body: some View {
    Button { live.minimised = false } label: {
      HStack(spacing: 8) {
        switch live.pillState {
        case .listening:
          StatusDot(phase: live.phase, size: 16)
          Text("Listening").font(.callout.weight(.semibold)).lineLimit(1)
        case .notHearing:
          // The panel under it says what to turn on.
          Image(systemName: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Color(nsColor: .systemOrange)).frame(height: 16)
          Text("Not hearing the others").font(.callout.weight(.semibold)).lineLimit(1)
        case .reconnecting:
          Image(systemName: "arrow.triangle.2.circlepath").font(.callout).foregroundStyle(Color(nsColor: .systemOrange)).frame(height: 16)
          Text("Reconnecting…").font(.callout.weight(.semibold)).lineLimit(1)
        }
        if let start = live.startedAt {
          TimelineView(.periodic(from: start, by: 1)) { ctx in
            Text(LiveController.clock(ctx.date.timeIntervalSince(start))).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
        if recording {
          Text(verbatim: "·").font(.callout).foregroundStyle(.secondary)
          Text("Recording").font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .fixedSize()
      .padding(.horizontal, 14).padding(.vertical, 9)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Show the live assistant")
    .accessibilityIdentifier("live.pill")
    .floatingCard()
  }
}

/// After ⋯ ▸ Send Live Diagnostics: a small confirmation of its own (a tinted capsule with its symbol), so it does not
/// read as the call's status line.
private struct DiagnosticsConfirmation: View {
  let note: LiveController.DiagnosticsNote
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      switch note.kind {
      case .sending: ProgressView().controlSize(.mini)
      case .sent: Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(nsColor: .systemGreen))
      case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color(nsColor: .systemOrange))
      }
      Text(note.text).fixedSize(horizontal: false, vertical: true)
    }
    .font(.caption)
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(Capsule().fill(Color.primary.opacity(0.07)))
    .frame(maxWidth: .infinity, alignment: .trailing)
    .transition(.opacity)
  }
}

/// What reaches the transcript now: the other people (the call app's sound) and him (the microphone), each with a
/// live level, so he sees both sides arrive. A flat "Others" while they talk is the sign that the call is not heard.
private struct SoundLevels: View {
  let live: LiveController
  var body: some View {
    HStack(spacing: 14) {
      if live.room {
        // In the room one microphone hears everyone.
        side("Room", level: live.micLevel, off: live.micOff)
          .help(String(localized: "This Mac's microphone"))
      } else {
        side("Others", level: live.callLevel, off: false)
          .help(live.source.map { String(localized: "Hearing \($0)") } ?? String(localized: "Hearing all sound on this Mac"))
        side("You", level: live.micLevel, off: live.micOff)
          .help(live.micOff ? String(localized: "The microphone is off") : String(localized: "Your microphone"))
      }
    }
  }

  private func side(_ label: LocalizedStringKey, level: Float, off: Bool) -> some View {
    HStack(spacing: 6) {
      Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
      if off {
        Text("Off").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
      } else {
        LevelBar(fraction: Self.fraction(level))
      }
    }
    .frame(maxWidth: .infinity)
  }

  /// A peak (0…1) on a −50…0 dB scale, so speech fills most of the bar and silence leaves it empty.
  static func fraction(_ peak: Float) -> CGFloat {
    guard peak > SoundMeter.floor else { return 0 }
    return CGFloat(min(1, max(0, (20 * log10(peak) + 50) / 50)))
  }
}

private struct LevelBar: View {
  let fraction: CGFloat
  var body: some View {
    GeometryReader { g in
      ZStack(alignment: .leading) {
        Capsule().fill(Color.primary.opacity(0.12))
        Capsule().fill(Color(nsColor: .systemGreen)).frame(width: max(fraction > 0 ? 4 : 0, g.size.width * fraction))
      }
    }
    .frame(height: 5)
    .animation(.linear(duration: 0.15), value: fraction)
    .accessibilityValue(Text("\(Int(fraction * 100)) percent"))
  }
}

/// Stop: red whether or not the panel is the key window (a prominent button greys out in an inactive panel, and this
/// one is inactive whenever he is in the call app). The live panel's and the call recorder's banner's.
struct StopButton: View {
  var help: LocalizedStringKey = "Stop listening. Suslik tries to make a meeting if enough was written down."
  let action: () -> Void
  @State private var hover = false
  var body: some View {
    Button(action: action) {
      Label("Stop", systemImage: "stop.fill").font(.callout.weight(.semibold)).labelStyle(.titleAndIcon)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .foregroundStyle(.white)
        .background(Capsule().fill(Color.red.opacity(hover ? 0.85 : 1)))
        .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hover = $0 }
    .help(help)
  }
}

/// A state's coloured dot in its halo: the live panel's, its pill's and the call recorder's banner's.
struct StatusDot: View {
  let color: Color
  let label: Text
  /// The halo's diameter (the dot is about two fifths of it).
  var size: CGFloat = 22

  init(color: Color, label: Text, size: CGFloat = 22) { self.color = color; self.label = label; self.size = size }

  init(phase: LiveController.Phase, size: CGFloat = 22) {
    let color: Color = switch phase {
    case .listening: .red
    case .preparing, .ending: .orange
    case .ended("pending", _): .orange
    case .ended(let s, _): s == "saved" ? .green : .secondary
    default: .secondary
    }
    self.init(color: color, label: phase == .listening ? Text("Listening") : Text("Not listening"), size: size)
  }

  var body: some View {
    ZStack {
      Circle().fill(color.opacity(0.22)).frame(width: size, height: size)
      Circle().fill(color).frame(width: (size * 9 / 22).rounded(), height: (size * 9 / 22).rounded())
    }
    .accessibilityLabel(label)
  }
}

/// EN / RU: the call's language (decided by itself in the first seconds; a click switches).
private struct LanguageSwitch: View {
  let current: String?
  let set: (String) -> Void
  var body: some View {
    HStack(spacing: 0) {
      ForEach(["en", "ru"], id: \.self) { code in
        Button { set(code) } label: {
          Text(code.uppercased()).font(.caption2.weight(.semibold)).frame(width: 24, height: 18)
            .background(RoundedRectangle(cornerRadius: 5).fill(current == code ? Color.accentColor : .clear))
            .foregroundStyle(current == code ? Color.white : .secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.07)))
    .help(current == nil ? "Finding out the call's language…" : "The call's language")
  }
}

private struct PeopleLine: View {
  let people: [LivePerson]
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: "person.2").foregroundStyle(.secondary).font(.caption)
      (Text("With ") + Text(people.map(\.name).joined(separator: ", "))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
    }
    .help(people.compactMap { p in p.brief.map { "\(p.name): \($0)" } }.joined(separator: "\n"))
  }
}

private struct AskField: View {
  @Bindable var live: LiveController
  var focused: FocusState<Bool>.Binding

  var body: some View {
    HStack(alignment: .center, spacing: 8) {
      Image(systemName: "sparkle").foregroundStyle(Color.accentColor)
      // Once Stop is pressed the call takes no more questions (the server is saving it): the box says so instead of
      // taking one that would go nowhere.
      TextField(placeholder, text: $live.question, axis: .vertical)
        .textFieldStyle(.plain).lineLimit(1...4)
        .focused(focused)
        .disabled(!live.listening)
        .onSubmit { live.ask() }
      Button { live.toggleDictation() } label: {
        Image(systemName: live.dictating ? "mic.fill" : "mic").foregroundStyle(live.dictating ? Color.red : .secondary)
      }
      .buttonStyle(.borderless).disabled(live.micOff || !live.listening || live.room)
      .help(live.dictating ? "Stop dictating: your words go back to the transcript" : "Say the question instead of typing it")
      Button { live.ask() } label: { Image(systemName: "arrow.up.circle.fill").font(.title3) }
        .buttonStyle(.borderless)
        .disabled(!live.listening || live.question.trimmingCharacters(in: .whitespaces).isEmpty)
        .help("Ask (Return)")
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(live.dictating ? Color.red.opacity(0.6) : .clear))
  }

  private var placeholder: LocalizedStringKey {
    if !live.listening { return "No more questions" }
    if live.room { return "Ask about the meeting…" }
    return live.dictating ? "Speak your question…" : "Ask about the call…"
  }
}

// feature: live.quick
/// What each quick action looks like: the button (title, a grey detail, a tinted symbol) and the card's question.
extension LiveQuickAction {
  /// The grid's order: as Fireflies' Live Assist, which the owner compared it with.
  static let grid: [LiveQuickAction] = [.questions, .catchup, .summary, .actions]

  var title: String {
    switch self {
    case .questions: String(localized: "Suggest questions")
    case .catchup: String(localized: "Catch up")
    case .summary: String(localized: "Summarize so far")
    case .actions: String(localized: "Action items")
    }
  }

  /// The grey part after the title.
  var detail: String? { self == .catchup ? String(localized: "last 1 min") : nil }

  /// The card's question, in the app's language: also what the gateway gets as the question.
  var question: String {
    switch self {
    case .questions: String(localized: "Suggest questions")
    case .catchup: String(localized: "Catch up (last 1 min)")
    case .summary: String(localized: "Summarize so far")
    case .actions: String(localized: "Action items")
    }
  }

  var help: String {
    switch self {
    case .questions: String(localized: "3–5 sharp questions to ask next, from the call so far and what Suslik knows about the people on it")
    case .catchup: String(localized: "What was said in the last minute, in two or three lines")
    case .summary: String(localized: "A short summary of the call so far and the decisions made")
    case .actions: String(localized: "Who owes what so far")
    }
  }

  // symbol and tint: SuslikUI's (the iPhone's room shows the same).
}

/// The quick actions, two by two at the top of the call: one click asks the predefined question.
struct QuickActions: View {
  @Bindable var live: LiveController
  /// Set by tests only: other titles, a layout probe.
  @Environment(\.liveQuickHooks) private var hooks
  private var probe: (@MainActor @Sendable (LiveQuickAction, QuickProbe) -> Void)? { hooks?.probe }

  var body: some View {
    Grid(horizontalSpacing: 8, verticalSpacing: 8) {
      GridRow { button(LiveQuickAction.grid[0]); button(LiveQuickAction.grid[1]) }
      GridRow { button(LiveQuickAction.grid[2]); button(LiveQuickAction.grid[3]) }
    }
    // As tall as the titles need: the two tiles of a row share the taller one's height.
    .fixedSize(horizontal: false, vertical: true)
    .disabled(!live.listening || live.client == nil)
  }

  private func title(_ a: LiveQuickAction, detail: Bool) -> Text {
    let (t, d) = (a.title, a.detail)
    guard detail, let d else { return Text(verbatim: t) }
    // The glass's own grey (vibrant): AppKit's secondaryLabelColor was 2.6–3.8:1 on it.
    return Text(verbatim: t) + Text(verbatim: " " + d).foregroundStyle(.secondary)
  }

  /// The title as drawn in one of its forms (see `button`), measured for layout tests.
  private func shown(_ a: LiveQuickAction, _ form: Int, detail: Bool, lines: Int) -> some View {
    title(a, detail: detail).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
      .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in probe?(a, .shown(form: form, height: h)) }
      .background {
        if probe != nil {
          title(a, detail: detail).fixedSize(horizontal: false, vertical: true).hidden()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in probe?(a, .full(h)) }
        }
      }
  }

  private func button(_ a: LiveQuickAction) -> some View {
    Button { live.quick(a) } label: {
      HStack(alignment: .firstTextBaseline, spacing: 7) {
        Image(systemName: a.symbol).foregroundStyle(a.tint).frame(width: 16)
        // One line with the grey detail when it fits, else one line without it, else (the panel at its narrowest)
        // two lines: never cut.
        ViewThatFits(in: .horizontal) {
          shown(a, 0, detail: true, lines: 1)
          shown(a, 1, detail: false, lines: 1)
          shown(a, 2, detail: false, lines: 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .buttonStyle(QuickTileStyle())
    .help(a.help)
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in probe?(a, .frame(r)) }
    .accessibilityIdentifier("live.quick.\(a.rawValue)")
  }
}

/// A quick action's tile: the panel's own surface (as the ask box and the answer cards), a hairline edge, darker on
/// hover and press; the same in light and dark because it is drawn in the primary colour's tints.
private struct QuickTileStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View { Tile(configuration: configuration) }

  private struct Tile: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var enabled
    @State private var hover = false
    var body: some View {
      configuration.label
        .font(.callout)
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(configuration.isPressed ? 0.12 : hover && enabled ? 0.08 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .opacity(enabled ? 1 : 0.45)
        .onHover { hover = $0 }
    }
  }
}

/// What a layout test hears about a quick action's button.
enum QuickProbe: Equatable {
  case frame(CGRect)
  /// The title's height as drawn (in its form: 0 one line with the detail, 1 one line without, 2 two lines), and as
  /// tall as it would be with every line it needs (taller: something was cut).
  case shown(form: Int, height: CGFloat), full(CGFloat)
}

/// Test hooks for the quick actions (nil in the app).
final class QuickActionsHooks: Sendable {
  /// Each button's frame and its title's shown and full heights.
  let probe: (@MainActor @Sendable (LiveQuickAction, QuickProbe) -> Void)?
  init(probe: (@MainActor @Sendable (LiveQuickAction, QuickProbe) -> Void)? = nil) {
    self.probe = probe
  }
}

extension EnvironmentValues {
  @Entry var liveQuickHooks: QuickActionsHooks? = nil
}

private struct TranscriptSection: View {
  @Bindable var live: LiveController
  @Binding var open: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button { withAnimation(.snappy) { open.toggle() } } label: {
        HStack(spacing: 4) {
          Image(systemName: "chevron.right").font(.caption2.weight(.bold)).rotationEffect(.degrees(open ? 90 : 0))
          Text("Transcript").font(.caption.weight(.semibold))
          Text("\(live.lines.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
        }
        .foregroundStyle(.secondary).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        if live.lines.isEmpty && live.partial.isEmpty {
          Text("Nothing said yet.").font(.callout).foregroundStyle(.tertiary)
        }
        ForEach(live.lines.suffix(200)) { TranscriptLine(speaker: $0.speaker, t: $0.t0, text: $0.text, partial: false) }
        ForEach([LiveSpeaker.them, .me, .room], id: \.self) { s in
          if let p = live.partial[s], !p.isEmpty { TranscriptLine(speaker: s, t: nil, text: p, partial: true) }
        }
      }
    }
  }
}

private struct TranscriptLine: View {
  let speaker: LiveSpeaker
  let t: Double?
  let text: String
  let partial: Bool

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(t.map(LiveController.clock) ?? "").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 38, alignment: .leading)
      // In the room nobody is told apart: no speaker column.
      if speaker != .room {
        Text(speaker == .me ? "Me" : "Them").font(.caption.weight(.semibold))
          .foregroundStyle(speaker == .me ? Color.accentColor : .orange).frame(width: 40, alignment: .leading)
      }
      Text(text).font(.callout).foregroundStyle(partial ? .secondary : .primary).fixedSize(horizontal: false, vertical: true)
    }
  }
}
