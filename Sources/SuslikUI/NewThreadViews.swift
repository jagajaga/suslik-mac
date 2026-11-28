import SwiftUI
import SuslikKit

// feature: chats.new_thread
// "Continue in New Chat", the same on the Mac and the iPhone: the menu item's words and symbol, and what the chats
// show while and after it runs (its progress in the chat it starts from, the question for each automation that can
// move, a short note for the ones that stay, and what could not be done). The digest and the "→ Continued in" line are
// the server's messages; the words here are the app's own.

/// The captures' and UI checks' way to answer without a pointer: "move", "keep" (the automation asked about), "ok"
/// (the problem shown).
public extension Notification.Name {
  static let suslikNewThreadPress = Notification.Name("suslik.newThreadPress")
}

/// The message menu's item, the same words and symbol in both apps.
public enum NewThreadMenu {
  public static var title: String { String(localized: "Continue in New Chat") }
  public static let symbol = "plus.bubble"
}

/// Over a chat: "Continuing in a new chat…" while the server makes it; in the new chat, the old chat's automations (a
/// question for each that can move, never moved without the click; a note for the ones that stay); and, in the chat
/// it started from, why it could not be done (offline: the app's sentence; else the server's).
public struct NewThreadBars: View {
  let store: Store
  let chat: Chat
  /// A move the server refused, in its words.
  @State private var refused: String?
  /// Automations answered on this screen (the alert goes at the click, before the server has answered).
  @State private var answering: Set<String> = []

  public init(store: Store, chat: Chat) { self.store = store; self.chat = chat }

  private var question: ThreadAutomation? { store.newThreadPlans[chat.id]?.asks.first { !answering.contains($0.id) } }
  private var problem: String? {
    refused ?? (store.newThreadProblem?.chatId == chat.id ? store.newThreadProblem?.text : nil)
  }

  public var body: some View {
    VStack(spacing: 0) {
      if store.newThreadStarting.contains(chat.id) {
        ChatTopBar {
          ProgressView().controlSize(.small)
          Text("Continuing in a new chat…").font(.callout).foregroundStyle(.secondary)
        }
      }
      if question == nil, let note = store.newThreadPlans[chat.id]?.stayNote {
        ChatTopBar {
          Image(systemName: "clock.arrow.circlepath").foregroundStyle(.tint)
          Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
          Spacer(minLength: 8)
          Button { store.forgetNewThreadNote(chatId: chat.id) } label: { Image(systemName: "xmark") }
            .buttonStyle(.borderless)
            .accessibilityLabel("Close")
        }
      }
      // Holds the alerts while no bar shows.
      Color.clear.frame(height: 0)
    }
    .alert(question.map(NewThreadPlan.question) ?? "",
           isPresented: Binding(get: { question != nil && problem == nil }, set: { _ in }), presenting: question) { a in
      Button("Move to New Chat") { move(a) }
      Button("Keep Here", role: .cancel) { keep(a) }
    }
    .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { dismissProblem() } })) {
      Button("OK", role: .cancel) { dismissProblem() }
    }
    .onReceive(NotificationCenter.default.publisher(for: .suslikNewThreadPress)) { n in
      switch n.object as? String {
      case "move": if let a = question, problem == nil { move(a) }
      case "keep": if let a = question, problem == nil { keep(a) }
      case "ok": if problem != nil { dismissProblem() }
      default: break
      }
    }
  }

  private func move(_ a: ThreadAutomation) {
    answering.insert(a.id)
    Task { if let words = await store.moveThreadAutomation(a, chatId: chat.id) { refused = words } }
  }

  private func keep(_ a: ThreadAutomation) {
    answering.insert(a.id)
    store.keepThreadAutomation(a, chatId: chat.id)
  }

  private func dismissProblem() {
    if refused != nil { refused = nil } else { store.clearNewThreadProblem() }
  }
}
