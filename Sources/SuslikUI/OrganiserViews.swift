import SwiftUI
import SuslikKit

// feature: chats.organiser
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
        SuggestionBanner(icon: p.items.isEmpty ? "folder" : "archivebox", title: p.text, detail: p.items.isEmpty ? p.folders?.detail ?? "" : p.items.prefix(3).map(\.title).joined(separator: ", "),
                         detailLines: p.items.isEmpty ? 2 : 1) {
          Button("Review…", action: review).buttonStyle(.borderedProminent)
        }
      case .note(let n):
        SuggestionBanner(icon: "checkmark.circle", title: n.text, detail: n.detail.isEmpty ? String(localized: "They're in Archive, each with the reason.") : n.detail,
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

/// The organiser's one review sheet (in the shared SecretsSheet), for the first run's preview (Review… on the card) and
/// for Tidy Chats Now (feature: chats.tidy_now, [tidyNow]): looking, then the chats it would archive, each with its
/// reason on one line and Keep (on: it stays in the list, and the organiser leaves it alone from then on); "Archive N"
/// archives the rest and updates as Keep is turned on and off. When the preview would change his folders too, they come
/// first: Tidy Folders, on, and each folder as it would be; the title and the button then say it. A Tidy that finds nothing says so, with OK.
public struct OrganiserReview: View {
  let store: Store
  /// Tidy Chats Now's sheet: its state is the store's `tidyNow`.
  let tidyNow: Bool
  let close: () -> Void
  /// The chats he keeps.
  @State private var kept: Set<Int64> = []
  /// Tidy Folders is on.
  @State private var tidiesFolders = true
  @State private var height: CGFloat = 0

  public init(store: Store, tidyNow: Bool = false, close: @escaping () -> Void) {
    self.store = store; self.tidyNow = tidyNow; self.close = close
  }

  /// Opened with [kept] already on (the snapshot tests: the sheet as after his taps).
  init(store: Store, tidyNow: Bool, kept: Set<Int64>, close: @escaping () -> Void) {
    self.init(store: store, tidyNow: tidyNow, close: close)
    _kept = State(initialValue: kept)
  }

  private var preview: OrganiserPreview? { store.organiser.preview }
  private var items: [OrganiserItem] { preview?.items ?? [] }
  /// The chats "Archive N" archives: those not kept.
  private var archiving: Int { Self.archiving(items, kept: kept) }

  static func archiving(_ items: [OrganiserItem], kept: Set<Int64>) -> Int { items.filter { !kept.contains($0.chatId) }.count }

  /// "Archive 4 chats?": the same N as the Archive button, live with Keep (the server's title says it before any Keep).
  static func title(archiving n: Int) -> String { String(localized: "Archive \(n) chats?") }
  /// The sheet's title for [items] with [kept] on; [folders]: they are tidied too ("Tidy your folders?" when only they are).
  static func heading(_ items: [OrganiserItem], kept: Set<Int64>, folders: Bool = false) -> String {
    let n = archiving(items, kept: kept)
    if n == 0 && (folders || items.isEmpty) { return String(localized: "Tidy your folders?") }
    guard folders else { return title(archiving: n) }
    // The iPhone's bar shares its width with two buttons: the count is in the sheet's first line (an iPhone SE cut
    // "Archive 3 chats and tidy folde…").
    #if os(iOS)
    return String(localized: "Tidy chats and folders?")
    #else
    return String(localized: "Archive \(n) chats and tidy folders?")
    #endif
  }
  /// "Archive 4"; "Archive 4 and Tidy" with the folders, "Tidy Folders" with only them. On the iPhone the buttons share
  /// the bar with the title, which says it all: "Do Both" (the longer words pushed the title off an iPhone SE).
  static func action(archiving n: Int, folders: Bool = false) -> String {
    guard folders else { return String(localized: "Archive \(n)") }
    if n == 0 { return String(localized: "Tidy Folders") }
    #if os(iOS)
    return String(localized: "Do Both")
    #else
    return String(localized: "Archive \(n) and Tidy")
    #endif
  }

  /// "last opened Oct 31" in the device's own way of writing a day, held together: it never breaks across lines
  /// (no-break spaces after "opened" and inside the day); nil when he never opened it.
  static func lastOpened(_ t: TimeInterval, now: Date = Date()) -> String? {
    guard t > 0 else { return nil }
    let day = When.day(of: Date(timeIntervalSince1970: t), now: now)
    // Every space of the whole line (the catalog's own words included) made a no-break one.
    return String(localized: "last opened \(day)").replacingOccurrences(of: " ", with: "\u{00A0}")
  }

  public var body: some View {
    switch tidyNow ? store.tidyNow ?? .looking : .review {
    case .looking:
      SecretsSheet(title: String(localized: "Tidy Chats"), width: 500, closeTitle: String(localized: "Cancel"), close: close) {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Looking for chats to archive…").foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
      }
    case .nothing:
      SecretsSheet(title: String(localized: "Tidy Chats"), width: 500, doneTitle: String(localized: "OK"), close: close) {
        Text("Nothing to tidy; your list is already lean").fixedSize(horizontal: false, vertical: true)
      }
    case .failed(let why):
      SecretsSheet(title: String(localized: "Tidy Chats"), width: 500, doneTitle: String(localized: "OK"), close: close) {
        Text(why).fixedSize(horizontal: false, vertical: true)
      }
    case .review:
      review
    }
  }

  private var review: some View {
    let n = archiving
    let manual = preview?.manual == true
    // A short title that counts what Archive archives, as Keep is turned on and off (the first run's sentence leads
    // its content: the iPhone's bar cut it, "Suslik can ar…").
    let folders = preview?.folders != nil && tidiesFolders
    return SecretsSheet(title: Self.heading(items, kept: kept, folders: folders), width: 500,
                        action: Self.action(archiving: n, folders: folders), canAct: n > 0 || folders, act: approve,
                        closeTitle: manual ? String(localized: "Cancel") : String(localized: "Not Now"), close: notNow) {
      if preview?.folders == nil { intro }
      list
    }
  }

  /// What the chats under it are, and what Keep does; after the folder part when there is one.
  private var intro: some View {
    VStack(alignment: .leading, spacing: 4) {
      if let p = preview, !p.manual, !p.text.isEmpty {
        Text(p.text).font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
      }
      Text("Turn on Keep for a chat you want in the list: Suslik won't archive it again.")
        .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
      if let f = preview?.folders {
        OrganiserFoldersPart(folders: f, on: $tidiesFolders)
        if !items.isEmpty {
          Divider()
          intro
        }
      }
      ForEach(items) { it in
        OrganiserKeepRow(item: it, keep: Binding(get: { kept.contains(it.chatId) }, set: { on in
          if on { kept.insert(it.chatId) } else { kept.remove(it.chatId) }
        }))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
  }

  /// Closes at once: the card says "Archiving N chats…" while the server archives them (a failure shows there).
  private func approve() { Self.archive(store, kept: kept, folders: tidiesFolders, close: close) }

  /// The sheet's Archive: the request goes (the kept chats left out), the sheet closes in the same moment
  /// (OrganiserReviewTests).
  static func archive(_ store: Store, kept: Set<Int64>, folders: Bool = true, close: @escaping () -> Void) {
    store.approveOrganiser(exclude: kept, folders: folders)
    close()
  }

  private func notNow() {
    store.hideOrganiserPreview()
    close()
  }
}

/// A chat the organiser would archive: its title (marked Reference for a chat he looks things up in), the reason on one
/// line, and Keep.
public struct OrganiserKeepRow: View {
  let item: OrganiserItem
  @Binding var keep: Bool

  public init(item: OrganiserItem, keep: Binding<Bool>) { self.item = item; _keep = keep }

  public var body: some View {
    HStack(alignment: .center, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(item.title).lineLimit(1).truncationMode(.tail)
          if item.reference {
            Label("Reference", systemImage: "bookmark")
              .font(.caption).foregroundStyle(.secondary).labelStyle(.titleAndIcon).lineLimit(1).fixedSize()
              .accessibilityIdentifier("reference-mark")
          }
        }
        // The reason and when he last opened it on one line where both fit whole; else the date on a line of its own
        // under the reason (cut with "…" only when it alone is too long): the date is never broken, the reason never
        // squeezed to make room for it (an iPhone SE cut "Answered; nothi…").
        let opened = OrganiserReview.lastOpened(item.lastOpened)
        Group {
          if let opened, !item.reason.isEmpty {
            ViewThatFits(in: .horizontal) {
              Text(verbatim: "\(item.reason) · \(opened)").lineLimit(1).fixedSize()
              VStack(alignment: .leading, spacing: 1) {
                Text(item.reason).lineLimit(1).truncationMode(.tail)
                Text(opened).lineLimit(1).fixedSize()
              }
            }
          } else if let line = opened ?? (item.reason.isEmpty ? nil : item.reason) {
            Text(line).lineLimit(1).truncationMode(.tail)
          }
        }
        .font(.caption).foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Toggle("Keep", isOn: $keep)
        .toggleStyle(.switch)
        #if os(macOS)
        .controlSize(.small)
        #endif
        .fixedSize()
        .accessibilityLabel(String(localized: "Keep \(item.title)"))
    }
    .padding(.vertical, 2)
  }
}

/// The preview's folder part in the review: Tidy Folders with "19 folders become 8", then each folder as it would be
/// with what goes in it (gone while the switch is off), and what happens to the chats.
struct OrganiserFoldersPart: View {
  let folders: OrganiserFolders
  @Binding var on: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Tidy Folders").font(.body.weight(.medium))
          Text(folders.line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Toggle("Tidy Folders", isOn: $on)
          .toggleStyle(.switch)
          .labelsHidden()
          #if os(macOS)
          .controlSize(.small)
          #endif
      }
      if on {
        ForEach(folders.rows) { f in
          VStack(alignment: .leading, spacing: 2) {
            Text(f.name).lineLimit(1).truncationMode(.tail)
            Text(f.line).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
          .accessibilityElement(children: .combine)
        }
        if !folders.detail.isEmpty {
          Text(folders.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .accessibilityIdentifier("organiser-folders")
  }
}

// feature: chats.tidy_now
extension View {
  /// Tidy Chats Now's sheet over this view, open while the store's `tidyNow` is (the Mac's window, the iPhone's chat
  /// list). Cancel puts the Tidy's preview away for now; OK and Archive just close.
  public func tidyNowSheet(_ store: Store) -> some View {
    sheet(isPresented: Binding(get: { store.tidyNow != nil }, set: { if !$0 { store.closeTidyNow() } })) {
      OrganiserReview(store: store, tidyNow: true) { store.closeTidyNow() }
    }
  }
}

/// "Archived N chats" with Undo for ten seconds after a Tidy's Archive, on the window's foot notice (FootNotice).
public struct TidyNowUndoNotice: View {
  let store: Store
  var maxWidth: CGFloat = 420

  public init(store: Store, maxWidth: CGFloat = 420) { self.store = store; self.maxWidth = maxWidth }

  /// "Archived 5 chats", "Archived 5 chats, tidied folders", "Tidied your folders".
  static func words(_ u: TidyNowUndo) -> String {
    guard u.folders else { return String(localized: "Archived \(u.count) chats") }
    return u.count == 0 ? String(localized: "Tidied your folders") : String(localized: "Archived \(u.count) chats, tidied folders")
  }

  public var body: some View {
    if let u = store.tidyNowUndo {
      FootNotice(symbol: "archivebox", tint: .accentColor, text: Self.words(u), lines: 1, maxWidth: maxWidth,
                 button: String(localized: "Undo"), action: { Task { await store.undoTidyNow() } }, close: { store.dismissTidyNowUndo(u.id) })
        .task(id: u.id) {
          try? await Task.sleep(for: TidyNowUndo.lasts)
          if !Task.isCancelled { store.dismissTidyNowUndo(u.id) }
        }
        .accessibilityIdentifier("tidy-undo-notice")
    }
  }
}

// feature: chats.auto_archive_level
/// Settings ▸ Chats ▸ Auto-archive, the same on the Mac and the iPhone: the server's levels, each with its line, the
/// one he chose ticked. Nothing on a server without them.
public struct AutoArchiveLevelSection: View {
  let store: Store

  public init(store: Store) { self.store = store }

  public var body: some View {
    let levels = store.organiser.levels
    if !levels.isEmpty {
      Section {
        Picker("Auto-archive", selection: Binding(get: { store.organiser.level }, set: { l in Task { await store.setOrganiserLevel(l) } })) {
          ForEach(levels) { l in
            VStack(alignment: .leading, spacing: 2) {
              Text(l.title)
              Text(l.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .tag(l.id)
          }
        }
        .pickerStyle(.inline)
        .labelsHidden()
        if let problem = store.organiserLevelProblem {
          Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
      } header: {
        Text("Auto-archive")
      } footer: {
        Text("Suslik archives chats you no longer need, each with the reason; nothing is deleted. A chat comes back by itself when something new arrives in it.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}
