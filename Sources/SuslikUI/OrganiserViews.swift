import SwiftUI
import SuslikKit

// feature: chats.folders.suggestions
// The chat organiser, the same on the Mac and the iPhone: the card above All Chats (the first run's preview with
// Review…, then the last run's note with Undo) and the sheet that reviews the preview. What they say is the server's
// (the preview's and the note's sentences, each chat's reason); the words here are the app's own buttons.

/// Above All Chats: "Suslik can archive 54 chats you haven't needed" with Review…, or "Archived Old trip, Tax 2024 + 6"
/// with Undo, on the suggestions' banner.
public struct OrganiserEntry: View {
  public let store: Store
  public let card: OrganiserCard
  public let review: () -> Void
  @State private var problem: String?
  @State private var undoing = false

  public init(store: Store, card: OrganiserCard, review: @escaping () -> Void) { self.store = store; self.card = card; self.review = review }

  public var body: some View {
    Group {
      switch card {
      case .preview(let p):
        SuggestionBanner(icon: "archivebox", title: p.text, detail: p.items.prefix(3).map(\.title).joined(separator: ", "), detailLines: 1) {
          Button("Review…", action: review).buttonStyle(.borderedProminent)
        }
      case .note(let n):
        SuggestionBanner(icon: "checkmark.circle", title: n.text, detail: String(localized: "They're in Archive, each with the reason."),
                         detailLines: 2, busy: undoing) {
          Button("Undo") {
            undoing = true
            Task { problem = await store.undoOrganiser(); undoing = false }
          }
          .buttonStyle(.bordered).disabled(undoing)
          Button("OK") { store.hideOrganiserNote() }.buttonStyle(.bordered)
        }
      case .archiving(let a, let note):
        if a.failed {
          // Stopped half way: what was archived and why (the server's words); the rest are still in the list.
          SuggestionBanner(icon: "exclamationmark.triangle", title: a.text, detail: "", busy: undoing) {
            Button("Try Again") { store.approveOrganiser(exclude: []) }.buttonStyle(.borderedProminent)
            if note != nil {
              Button("Undo") {
                undoing = true
                Task { problem = await store.undoOrganiser(); undoing = false }
              }
              .buttonStyle(.bordered).disabled(undoing)
            }
          }
        } else {
          // Quiet while it runs: the chats leave the list one by one, then the note with Undo takes its place.
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(a.text).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 10).padding(.vertical, 6)
          .accessibilityElement(children: .combine)
        }
      }
    }
    .contrastProbe("organiser entry")
    .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
      Button("OK", role: .cancel) {}
    }
  }
}

/// The preview's chats in the shared sheet (SecretsSheet), each ticked, with its reason and when he last opened it. "Archive N" archives the ticked ones;
/// the unticked stay in the list from then on (Keep visible). "Not Now" closes it and puts the card away for now.
public struct OrganiserReview: View {
  let store: Store
  let close: () -> Void
  /// The chats he unticked.
  @State private var unticked: Set<Int64> = []
  @State private var height: CGFloat = 0

  public init(store: Store, close: @escaping () -> Void) { self.store = store; self.close = close }

  private var items: [OrganiserItem] { store.organiser.preview?.items ?? [] }
  private var ticked: Int { items.filter { !unticked.contains($0.chatId) }.count }

  public var body: some View {
    let n = ticked
    // A short title: the iPhone's bar cut the server's sentence ("Suslik can ar…"); the sentence leads the content.
    SecretsSheet(title: String(localized: "Archive Chats"), width: 500,
                 action: String(localized: "Archive \(n) Chats"), canAct: n > 0, act: approve,
                 closeTitle: String(localized: "Not Now"), close: notNow) {
      VStack(alignment: .leading, spacing: 4) {
        if let text = store.organiser.preview?.text, !text.isEmpty {
          Text(text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
        }
        Text("Untick any chat you want to keep in the list: Suslik won't archive it again.")
          .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      list
    }
  }

  /// The chats: on the Mac a scrolling part as tall as it needs, up to a limit; the iPhone's sheet scrolls by itself.
  @ViewBuilder private var list: some View {
    #if os(macOS)
    let shown = min(max(height, 1), 360)
    ScrollView { rows }
      .frame(height: shown)
      .scrollBounceBehavior(.basedOnSize)
      .overlay(alignment: .bottom) { if height > shown + 1 { Divider() } }
    #else
    rows
    #endif
  }

  private var rows: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(items) { it in
        ChoiceRow(isOn: Binding(get: { !unticked.contains(it.chatId) }, set: { on in
          if on { unticked.remove(it.chatId) } else { unticked.insert(it.chatId) }
        }), title: it.title, detail: it.reason.isEmpty ? nil : it.reason, meta: Self.lastOpened(it.lastOpened))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
  }

  /// "Last opened Nov 3" (the device's own way of writing a day); nothing when he never did.
  static func lastOpened(_ t: TimeInterval) -> String? {
    guard t > 0 else { return nil }
    let day = When.day(of: Date(timeIntervalSince1970: t))
    return String(localized: "Last opened \(day)")
  }

  /// Closes at once: the card says "Archiving N chats…" while the server archives them (a failure shows there).
  private func approve() { Self.archive(store, unticked: unticked, close: close) }

  /// The sheet's Archive: the request goes, the sheet closes in the same moment (OrganiserReviewTests).
  static func archive(_ store: Store, unticked: Set<Int64>, close: @escaping () -> Void) {
    store.approveOrganiser(exclude: unticked)
    close()
  }

  private func notNow() {
    store.hideOrganiserPreview()
    close()
  }
}
