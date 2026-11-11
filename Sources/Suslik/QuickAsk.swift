import AppKit
import Carbon.HIToolbox
import SwiftUI
import SuslikKit

/// Brings the main window forward, opening it again if it was closed.
@MainActor
enum MainWindow {
  /// The scene's openWindow action, kept by whichever view saw it last.
  static var open: (() -> Void)?

  static func show() {
    NSApp.activate()
    if let w = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain && $0.isVisible && $0 !== Screenshots.window }) {
      w.makeKeyAndOrderFront(nil)
    } else if let w = Screenshots.window {
      w.makeKeyAndOrderFront(nil)
    } else {
      open?()
    }
  }
}

/// ⌥Space from anywhere: a system-wide hot key (Carbon's, which needs no Accessibility permission).
@MainActor
final class HotKey {
  static var pressed: (() -> Void)?
  private static var ref: EventHotKeyRef?

  static func register() {
    guard ref == nil else { return }
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
      DispatchQueue.main.async { MainActor.assumeIsolated { HotKey.pressed?() } }
      return noErr
    }, 1, &spec, nil, nil)
    let id = EventHotKeyID(signature: OSType(0x5355_534C), id: 1)  // "SUSL"
    RegisterEventHotKey(UInt32(kVK_Space), UInt32(optionKey), id, GetApplicationEventTarget(), 0, &ref)
  }
}

/// A panel that takes the keyboard without bringing the whole app forward (Spotlight's kind).
final class QuickAskPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

/// The quick-ask panel: ask from anywhere, watch the answer stream in, open it in the app with ⌘↩.
@MainActor
final class QuickAsk {
  static let shared = QuickAsk()
  private(set) var panel: QuickAskPanel?
  private var session = UUID()

  func toggle(store: Store?) {
    if let p = panel, p.isVisible { p.orderOut(nil) } else { show(store: store) }
  }

  /// `ask` (screenshot runs) types and sends a question at once.
  func show(store: Store?, ask: String? = nil) {
    guard let store else { MainWindow.show(); return }
    let size = CGSize(width: 700, height: 560)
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
    p.contentView = NSHostingView(rootView: QuickAskView(store: store, initial: ask, close: { [weak p] in p?.orderOut(nil) })
      .id(session)
      .tint(.suslikGreen)
      .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : LaunchOptions.current.appearance == "light" ? .light : nil))
    if let screen = NSScreen.main?.visibleFrame {
      p.setFrameOrigin(CGPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - screen.height * 0.12))
    }
    p.makeKeyAndOrderFront(nil)
  }
}

struct QuickAskView: View {
  let store: Store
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
          Image(systemName: "sparkle").font(.title2).foregroundStyle(Color.suslikGreen)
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
                if let card = m.card, !m.streaming { CardView(card: card, chatId: chatId, store: store) }
              }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(maxHeight: 380)
          .fixedSize(horizontal: false, vertical: true)
          Divider()
          HStack {
            Text(store.chat(chatId)?.displayTitle ?? "New chat").foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            Button("New Question") { self.chatId = nil; text = ""; focused = true }.keyboardShortcut("n")
            Button("Open in Suslik") { open() }.keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent)
          }
          .font(.callout)
          .padding(.horizontal, 16).padding(.vertical, 10)
        }
      }
      .glassEffect(.regular, in: .rect(cornerRadius: 26))
      .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Color.primary.opacity(0.08)))
      .shadow(color: .black.opacity(0.18), radius: 24, y: 10)
      .padding(20)
      Spacer(minLength: 0)
    }
    .frame(width: 700, height: 560, alignment: .top)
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
    MainWindow.show()
    NotificationCenter.default.post(name: .suslikShow, object: "chat:\(chatId)")
  }
}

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
          Circle().fill(!s.live ? Color.gray : s.botConnected ? Color.suslikGreen : .orange).frame(width: 8, height: 8)
          Text(!s.live ? "Connecting" : s.botConnected ? "Online" : "Bot offline").font(.caption).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
      if let store = model.store {
        Button { QuickAsk.shared.show(store: store) } label: {
          HStack {
            Image(systemName: "sparkle").foregroundStyle(Color.suslikGreen)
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
    MainWindow.show()
    if let target { NotificationCenter.default.post(name: .suslikShow, object: target) }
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
            .font(.caption).foregroundStyle(typing ? Color.suslikGreen : .secondary).lineLimit(1)
        }
        Spacer(minLength: 6)
        if chat.unreadCount > 0 {
          Text("\(chat.unreadCount)").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Color.suslikGreen))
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
