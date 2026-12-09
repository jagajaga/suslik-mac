import AppKit
import Carbon.HIToolbox
import SwiftUI
import SuslikKit
import SuslikUI

/// Brings the main window forward, opening it again if it was closed. There is one: a link, a notification or a menu
/// item that shows something shows it there, never in a second main window.
@MainActor
enum MainWindow {
  /// The scene's openWindow action, kept by whichever view saw it last.
  static var open: (() -> Void)?

  /// The main windows there are: the scene's ("main-…", SwiftUI's identifier for WindowGroup(id: "main")), and the
  /// screenshot runs' own. Settings, a table's window and the panels are not.
  static var windows: [NSWindow] {
    NSApp.windows.filter { w in
      w === Screenshots.window || (!(w is NSPanel) && (w.identifier?.rawValue.hasPrefix("main") ?? false) && (w.isVisible || w.isMiniaturized))
    }
  }

  static var isOpen: Bool { !windows.isEmpty }

  /// Whether [w] is a main window (the scene's, a test's "main-test", the screenshot runs' own).
  static func isMain(_ w: NSWindow) -> Bool {
    w === Screenshots.window || (!(w is NSPanel) && (w.identifier?.rawValue.hasPrefix("main") ?? false))
  }

  /// The main window he is in: the key one, else the frontmost (NSApp.windows is in no particular order), else a
  /// minimised one.
  static var front: NSWindow? {
    let all = windows.filter { $0 !== Screenshots.window }
    return all.first { $0.isKeyWindow } ?? NSApp.orderedWindows.first { w in all.contains { $0 === w } } ?? all.first ?? Screenshots.window
  }

  /// Brings the main window he is in forward; the one it brought, or nil when it opens one.
  @discardableResult static func show() -> NSWindow? {
    TextDiagnostics.shared.noteAndCheck("main window shown")
    NSApp.activate()
    if let w = front {
      if w.isMiniaturized { w.deminiaturize(nil) }
      w.makeKeyAndOrderFront(nil)
      return w
    }
    open?()
    return nil
  }
}

// feature: quick_ask
/// ⌥Space from anywhere: a system-wide hot key (Carbon's, which needs no Accessibility permission).
@MainActor
/// The global "Ask Суслик" shortcut: ⌥Space by default, changeable and switchable off in Settings ▸ General (owner,
/// 2026-11-16: "make it changeable and disableable"). Stored in UserDefaults; `apply()` re-registers it at once.
final class HotKey {
  static var pressed: (() -> Void)?
  private static var ref: EventHotKeyRef?
  private static var handlerInstalled = false

  static let enabledKey = "quickAskEnabled", codeKey = "quickAskKeyCode", modifiersKey = "quickAskModifiers"

  /// The shortcut as Carbon wants it: a virtual key code and Carbon modifier flags.
  struct Combo: Equatable {
    var keyCode: UInt32
    var modifiers: UInt32
    static let standard = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))

    /// "⌥ Space", "⌃⌘ K" as macOS writes shortcuts.
    var display: String {
      var s = ""
      if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
      if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
      if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
      if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
      return s + " " + HotKey.keyName(keyCode)
    }

    /// From a key press in the shortcut recorder; nil without a modifier (a bare key would take over typing).
    init?(event: NSEvent) {
      var m: UInt32 = 0
      let f = event.modifierFlags
      if f.contains(.control) { m |= UInt32(controlKey) }
      if f.contains(.option) { m |= UInt32(optionKey) }
      if f.contains(.shift) { m |= UInt32(shiftKey) }
      if f.contains(.command) { m |= UInt32(cmdKey) }
      guard m & UInt32(controlKey | optionKey | cmdKey) != 0 else { return nil }
      self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    init(keyCode: UInt32, modifiers: UInt32) { self.keyCode = keyCode; self.modifiers = modifiers }
  }

  static var enabled: Bool {
    get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: enabledKey); apply() }
  }

  static var combo: Combo {
    get {
      let d = UserDefaults.standard
      guard d.object(forKey: codeKey) != nil else { return .standard }
      return Combo(keyCode: UInt32(d.integer(forKey: codeKey)), modifiers: UInt32(d.integer(forKey: modifiersKey)))
    }
    set {
      UserDefaults.standard.set(Int(newValue.keyCode), forKey: codeKey)
      UserDefaults.standard.set(Int(newValue.modifiers), forKey: modifiersKey)
      apply()
    }
  }

  static func register() { apply() }

  /// (Re)registers the shortcut as set, or none when it is off.
  static func apply() {
    if !handlerInstalled {
      handlerInstalled = true
      var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
      InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
        // Which of our shortcuts: 1 = Ask Суслик, 2 = the live assistant.
        var hk = EventHotKeyID()
        GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                          MemoryLayout<EventHotKeyID>.size, nil, &hk)
        let which = hk.id
        DispatchQueue.main.async { MainActor.assumeIsolated { which == 2 ? HotKey.livePressed?() : HotKey.pressed?() } }
        return noErr
      }, 1, &spec, nil, nil)
    }
    if let r = ref { UnregisterEventHotKey(r); ref = nil }
    if let r = liveRef { UnregisterEventHotKey(r); liveRef = nil }
    if liveEnabled {
      // feature: live.ask
      RegisterEventHotKey(liveCombo.keyCode, liveCombo.modifiers, EventHotKeyID(signature: OSType(0x5355_534C), id: 2), GetApplicationEventTarget(), 0, &liveRef)
    }
    guard enabled else { return }
    let id = EventHotKeyID(signature: OSType(0x5355_534C), id: 1)  // "SUSL"
    let c = combo
    RegisterEventHotKey(c.keyCode, c.modifiers, id, GetApplicationEventTarget(), 0, &ref)
  }

  /// The live assistant's shortcut, ⌥⇧Space: the question box while it listens, the panel with Start otherwise.
  static var livePressed: (() -> Void)?
  private static var liveRef: EventHotKeyRef?
  static let liveEnabledKey = "liveShortcutEnabled"
  static let liveCombo = Combo(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey | shiftKey))
  static var liveEnabled: Bool {
    get { UserDefaults.standard.object(forKey: liveEnabledKey) as? Bool ?? true }
    set { UserDefaults.standard.set(newValue, forKey: liveEnabledKey); apply() }
  }

  /// The key's name as printed on the keyboard (the current layout), or a symbol for special keys.
  nonisolated static func keyName(_ code: UInt32) -> String {
    switch Int(code) {
    case kVK_Space: return "Space"
    case kVK_Return: return "Return"
    case kVK_Tab: return "Tab"
    case kVK_Escape: return "Esc"
    case kVK_Delete: return "Delete"
    case kVK_LeftArrow: return "←"
    case kVK_RightArrow: return "→"
    case kVK_UpArrow: return "↑"
    case kVK_DownArrow: return "↓"
    case kVK_F1...kVK_F20: return "F\(Int(code) - kVK_F1 + 1)"
    default: break
    }
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
          let ptr = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
    let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue() as Data
    var dead: UInt32 = 0
    var chars = [UniChar](repeating: 0, count: 4)
    var length = 0
    let status = data.withUnsafeBytes { raw -> OSStatus in
      guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
      return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                            OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &length, &chars)
    }
    return status == noErr && length > 0 ? String(utf16CodeUnits: chars, count: length).uppercased() : "Key \(code)"
  }
}

/// Settings ▸ General: the shortcut field. Click, press the new combination (with ⌘, ⌥ or ⌃); Esc cancels.
struct ShortcutRecorder: View {
  @State private var combo = HotKey.combo
  @State private var recording = false
  @State private var monitor: Any?

  var body: some View {
    HStack(spacing: 6) {
      Button { recording ? stop() : start() } label: {
        Text(recording ? "Type shortcut…" : combo.display)
          .frame(minWidth: 110)
          .foregroundStyle(recording ? Color.accentColor : .primary)
      }
      .help("Click, then press the new shortcut")
      if combo != .standard {
        Button { combo = .standard; HotKey.combo = .standard } label: { Image(systemName: "arrow.counterclockwise") }
          .buttonStyle(.borderless).help("Back to ⌥ Space")
      }
    }
    .onDisappear { stop() }
  }

  private func start() {
    recording = true
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
      if e.keyCode == UInt16(kVK_Escape) { stop(); return nil }
      if let c = HotKey.Combo(event: e) { combo = c; HotKey.combo = c; stop(); return nil }
      NSSound.beep()  // needs ⌘, ⌥ or ⌃
      return nil
    }
  }

  private func stop() {
    recording = false
    if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
  }
}

/// A panel that takes the keyboard without bringing the whole app forward (Spotlight's kind).
class QuickAskPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

// feature: quick_ask
/// The quick-ask panel: ask from anywhere, watch the answer stream in, open it in the app with ⌘↩.
@MainActor
final class QuickAsk {
  static let shared = QuickAsk()
  /// What Open in Suslik asks the main window for (feature: deeplinks).
  private let requests: ShowRequests
  init(requests: ShowRequests = .shared) { self.requests = requests }
  /// The panel: a 660-point card with the clear space of its shadow (FloatingCard.space).
  static let size = CGSize(width: 660 + FloatingCard.space.leading + FloatingCard.space.trailing, height: 560)
  private(set) var panel: QuickAskPanel?
  private var session = UUID()

  func toggle(store: Store?) {
    if let p = panel, p.isVisible { p.orderOut(nil) } else { show(store: store) }
  }

  /// Another account, or none: the question, its answer and its chat were the last one's.
  func accountChanged() {
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
  }

  /// `ask` (screenshot runs) types and sends a question at once.
  func show(store: Store?, ask: String? = nil) {
    TextDiagnostics.shared.noteAndCheck("quick ask shown")
    guard let store else { MainWindow.show(); return }
    let size = Self.size
    if panel == nil {
      let p = QuickAskPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView], backing: .buffered, defer: false)
      p.isFloatingPanel = true
      p.level = .floating
      p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
      p.isOpaque = false
      p.backgroundColor = .clear
      p.hasShadow = false  // the glass card draws its own; the panel itself is mostly empty, see-through space
      p.hidesOnDeactivate = false
      p.isMovableByWindowBackground = true
      panel = p
    }
    guard let p = panel else { return }
    session = UUID()
    p.contentView = NSHostingView(rootView: QuickAskView(store: store, requests: requests, initial: ask, close: { [weak p] in p?.orderOut(nil) })
      .id(session)
      .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil))
    if let screen = NSScreen.main?.visibleFrame {
      p.setFrameOrigin(CGPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - screen.height * 0.12))
    }
    p.makeKeyAndOrderFront(nil)
  }
}

struct QuickAskView: View {
  let store: Store
  var requests: ShowRequests = .shared
  let initial: String?
  let close: () -> Void
  @State private var text = ""
  @State private var chatId: Int64?
  @State private var sending = false
  @FocusState private var focused: Bool

  private var answer: Message? {
    guard let chatId else { return nil }
    let t = store.timeline(chatId)
    guard let lastMine = t.lastIndex(where: { !$0.fromBot }) else { return nil }
    return t[lastMine...].last(where: \.fromBot)
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          Image(systemName: "sparkle").font(.title2).foregroundStyle(Color.accentColor)
          TextField(chatId == nil ? "Ask Суслик…" : "Ask a follow-up…", text: $text, axis: .vertical)
            .font(.title3)
            .textFieldStyle(.plain)
            .lineLimit(1...6)
            .focused($focused)
            .onSubmit(ask)
          if sending { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        if let chatId {
          Divider()
          ScrollView {
            VStack(alignment: .leading, spacing: 10) {
              if let a = store.activities[chatId], a.active, a.phase != "answering" { ThinkingView(activity: a) }
              if let m = answer {
                MarkdownView(text: m.text).textSelection(.enabled)
                if m.streaming { StreamingCaret() }
                if let card = m.card, !m.streaming { CardView(card: card, chatId: chatId, store: store).selectableCardText() }
              }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 380)
          .fixedSize(horizontal: false, vertical: true)
          Divider()
          HStack {
            Text(store.chat(chatId)?.displayTitle ?? String(localized: "New chat")).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("New Question") { self.chatId = nil; text = ""; focused = true }.keyboardShortcut("n")
            Button("Open in Suslik") { open() }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
          }
          .font(.callout)
          .padding(.horizontal, 16).padding(.vertical, 10)
        }
      }
      .floatingCard()
      Spacer(minLength: 0)
    }
    .frame(width: QuickAsk.size.width, height: QuickAsk.size.height, alignment: .top)
    .onExitCommand(perform: close)
    .onAppear {
      focused = true
      if let initial { text = initial; ask() }
    }
  }

  private func ask() {
    let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, !sending else { return }
    text = ""
    if let chatId { store.send(chatId: chatId, text: q); return }
    sending = true
    Task {
      defer { sending = false }
      guard let c = await store.newChat() else { text = q; return }
      chatId = c.id
      store.send(chatId: c.id, text: q)
    }
  }

  private func open() {
    guard let chatId else { return }
    close()
    // This panel may have outlived its account: then it opens nothing.
    requests.ask("chat:\(chatId)", from: store)
  }
}

// feature: menu_bar
/// The menu bar window: unread chats first, then recent ones; Ask (⌥Space), Open Suslik, Quit.
struct MenuBarContent: View {
  let model: AppModel
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Суслик").font(.headline)
        Spacer()
        if let s = model.store {
          Circle().fill(!s.live ? Color.gray : s.botConnected ? Color.accentColor : .orange).frame(width: 8, height: 8)
          Text(!s.live ? "Connecting" : s.botConnected ? "Online" : "Bot offline").font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
      if let store = model.store {
        Button { QuickAsk.shared.show(store: store) } label: {
          HStack {
            Image(systemName: "sparkle").foregroundStyle(Color.accentColor)
            Text("Ask…")
            Spacer()
            Text("⌥Space").foregroundStyle(.secondary)
          }
          .padding(.horizontal, 10).padding(.vertical, 8)
          .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        LiveMenuRow(store: store).padding(.horizontal, 10).padding(.top, 6)
        let list = Array((store.unreadChats + store.chats.filter { $0.unreadCount == 0 && !$0.markedUnread }).prefix(6))
        if !list.isEmpty {
          Text(store.unreadChats.isEmpty ? "Recent" : "Unread and recent").font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
          ForEach(list) { c in
            MenuChatRow(chat: c, typing: store.typing.contains(c.id)) { show("chat:\(c.id)") }
          }
        }
      } else {
        Button("Sign In…") { show(nil) }.padding(.horizontal, 14)
      }
      Divider().padding(.vertical, 6)
      HStack {
        Button("Open Suslik") { show(nil) }
        Spacer()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
      }
      .buttonStyle(.borderless)
      .padding(.horizontal, 14).padding(.bottom, 10)
    }
    .frame(width: 340)
    .onAppear { MainWindow.open = { openWindow(id: "main") } }
  }

  private func show(_ target: String?) {
    MainWindow.open = { openWindow(id: "main") }
    if let target { model.requests.ask(target, from: model.store) } else { MainWindow.show() }
  }
}

struct MenuChatRow: View {
  let chat: Chat
  let typing: Bool
  let action: () -> Void
  @State private var hover = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 10) {
        AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 28)
        VStack(alignment: .leading, spacing: 1) {
          Text(chat.displayTitle).font(.callout.weight(.medium)).lineLimit(1)
          Text(typing ? "typing…" : chat.lastMessage.map { Markdown.preview($0.text, limit: 60) } ?? "")
            .font(.caption).foregroundStyle(typing ? Color.accentColor : .secondary).lineLimit(1)
        }
        Spacer(minLength: 6)
        if chat.unreadCount > 0 {
          Text("\(chat.unreadCount)").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.accentColor))
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 5)
      .background(RoundedRectangle(cornerRadius: 8).fill(hover ? Color.primary.opacity(0.08) : .clear))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 4)
    .onHover { hover = $0 }
  }
}

/// How much of the window's background lies over the floating panels' glass (floatingCard).
let floatingVeil = 0.6

/// The floating panels' glass card and the clear space its window keeps around it (feature: live.panel).
enum FloatingCard {
  static let corner: CGFloat = 26
  /// A shadow whose tail ends inside `space`: at radius 24 it still darkened a white page by 2 levels 42 points out
  /// (18: 1), a faint straight edge where the window ended (measured in the live panel's captures, Screenshots.logEdge).
  static let shadowRadius: CGFloat = 16
  static let shadowY: CGFloat = 8
  /// The clear space between the card and its window's edges: the card's shadow fades out inside it. With less (the
  /// live panel had 12 points) the window cut the shadow off in a straight line, a grey frame around the rounded card
  /// on a light page behind it (owner: "frame around"). The shadow falls 8 points down, so more below.
  static let space = EdgeInsets(top: 30, leading: 42, bottom: 56, trailing: 42)
  /// The window around a card of this size.
  static func window(_ card: CGSize) -> CGSize {
    CGSize(width: card.width + space.leading + space.trailing, height: card.height + space.top + space.bottom)
  }
}

extension View {
  /// The glass card of the app's floating panels (Ask Суслик, the ⌘K search, the live assistant): one look for all.
  /// A veil of the window's own background over the glass, so whatever is behind it (a white page under a dark panel,
  /// a black call window under a light one) cannot turn it a mid grey where its grey text is hard to read (2.9:1).
  /// With the clear space its shadow needs (FloatingCard.space): the card is the panel's only surface, nothing of the
  /// window shows around it.
  func floatingCard() -> some View {
    background(Color(nsColor: .windowBackgroundColor).opacity(floatingVeil), in: .rect(cornerRadius: FloatingCard.corner))
      .glassEffect(.regular, in: .rect(cornerRadius: FloatingCard.corner))
      .overlay(RoundedRectangle(cornerRadius: FloatingCard.corner).strokeBorder(Color.primary.opacity(0.08)))
      .shadow(color: .black.opacity(0.2), radius: FloatingCard.shadowRadius, y: FloatingCard.shadowY)
      .padding(FloatingCard.space)
  }
}


// feature: live.panel
/// The menu bar's live row: Start the live assistant, or (while it listens) the time, Show and Stop.
struct LiveMenuRow: View {
  let store: Store
  @State private var live = LiveController.shared

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: live.listening ? "waveform.circle.fill" : "waveform").foregroundStyle(live.listening ? Color.red : Color.accentColor)
      if live.listening {
        Text("Listening").fontWeight(.medium)
        Spacer()
        Button("Show") { live.open(store: store, focusAsk: true) }.buttonStyle(.borderless)
        Button("Stop") { live.stop() }.buttonStyle(.borderless).foregroundStyle(.red)
      } else {
        Button { live.open(store: store) } label: {
          HStack { Text("Live Assistant…"); Spacer(); Text("⌥⇧Space").foregroundStyle(.secondary) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
  }
}
