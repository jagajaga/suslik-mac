import AppKit
import Observation
import SwiftUI
import SuslikKit
import SuslikUI

// feature: deeplinks
/// What the main window is asked to open from outside it (a link, a notification, an Inbox answer, a search result,
/// Quick Ask, the menu bar, a share): the one owner of which request counts, whose account it is for, and which window
/// opens it. Design reviewed.
///
/// - **Held**: a request is kept until a main window takes it (a window that is only opening does not listen yet), and
///   taken once, by one window: the one the click brought forward, or the first that appears. Nothing waits on a fixed
///   delay. Kept no longer than `heldFor`.
/// - **Account**: a request is for the account it was made in. Signing out, signing in or pairing drops everything
///   before it; restoring the session the app starts with drops nothing (a link may have started the app).
/// - **Late answers**: a click whose target the server tells later (an Inbox notification, the Inbox page's buttons)
///   takes a `Ticket`. Its answer never moves him once it is late: a newer request drops it, and a key press or click
///   of his in a main window since, or (from outside the window) more than `lateAfter`, makes it a notice with Open.
@MainActor @Observable
final class ShowRequests {
  static let shared = ShowRequests(showWindow: { MainWindow.show() })

  // MARK: the owner's open questions, each switchable here

  /// Q1: a late answer shows a notice with Open (true), or moves him whenever he has touched nothing since his click,
  /// however long it took (false).
  static let lateShowsNotice = true
  /// Q2: an answer that comes this long after a click outside the window is late, though he did nothing.
  static let lateAfter: Duration = .milliseconds(1500)
  /// Q2: how long the notice stays at the window's foot.
  static let noticeLasts: Duration = .seconds(30)
  /// A request no window has taken this long after the click is dropped: a window opened later from the Dock opens
  /// as it is.
  static let heldFor: Duration = .seconds(30)

  /// A click whose target is told later: its place in the order, when it was made, his input count then, its account
  /// and the window it brought forward (nil: one was being opened).
  struct Ticket {
    let number: Int
    let at: Duration
    let inputs: Int
    let account: UUID?
    weak var window: NSWindow?
    /// Made in the window (the Inbox page's buttons): judged by his input only, not by `lateAfter` (their answer
    /// waits for the server and the chat list, which alone takes longer).
    let inWindow: Bool
  }

  enum Decision: Equatable { case move, notice, drop }

  struct Request {
    let number: Int
    let target: String
    var share: SharedIn?
    var account: UUID?
    weak var window: NSWindow?
    let at: Duration
  }

  /// "Chat ready · Open": a late answer, offered in the click's window.
  struct Notice: Identifiable, Equatable {
    enum Kind: Equatable {
      /// A `.suslikShow` target.
      case show(String)
      /// A link: in the app ([target], its `.suslikShow` target) or elsewhere (nil: the browser, Settings).
      case link(String, target: String?)
    }
    let id: Int
    let title: String
    let kind: Kind
    let account: UUID?

    /// A link that leaves the app (the browser).
    var leaves: Bool { if case .link(_, nil) = kind { true } else { false } }
    /// Its button: Open Link for one that leaves the app.
    var button: String { leaves ? String(localized: "Open Link") : String(localized: "Open") }
    /// Its words: "<the chat's name> is ready" (the site's, for a link), the name whole while there is room.
    var words: String {
      let chat: Bool
      switch kind {
      case .show(let t), .link(_, let t?): chat = t.hasPrefix("chat:") || t.hasPrefix("open:")
      case .link: chat = false
      }
      if title.isEmpty { return leaves ? String(localized: "Link ready") : chat ? String(localized: "Chat ready") : String(localized: "Ready") }
      return String(localized: "\(title) is ready")
    }
  }

  /// The newest request no window has taken yet.
  private var request: Request?
  /// Its `.suslikShow` target.
  var waiting: String? { request?.target }
  /// Its number: changes with each request, also when the target is the same.
  var waitingNumber: Int? { request?.number }
  /// The notice of each window, by window.
  private(set) var notices: [ObjectIdentifier: Notice] = [:]
  /// The number of the newest request, click or drop.
  @ObservationIgnored private var newest = 0
  /// His key presses and clicks in a main window (`input`).
  @ObservationIgnored private(set) var inputs = 0

  /// The account signed in (`Store.instance`).
  @ObservationIgnored private var account: UUID?
  /// Until the app knows whose session it starts with.
  @ObservationIgnored private var starting = true

  /// The main windows' views, each with the window it is in.
  @ObservationIgnored private let views = NSHashTable<WindowPresence>.weakObjects()
  /// Windows closed and not opened again. Kept by window: the views of a closed one may live on, or be built again.
  @ObservationIgnored private let closed = NSHashTable<NSWindow>.weakObjects()
  /// The window the newest request or click brought forward.
  @ObservationIgnored private weak var chosen: NSWindow?
  @ObservationIgnored private var monitor: Any?

  /// Where `.suslikShow` is posted and heard (tests: one of their own).
  @ObservationIgnored let center: NotificationCenter
  /// Brings the main window forward and returns it, or opens it (nil: it is only opening).
  @ObservationIgnored private let showWindow: @MainActor () -> NSWindow?
  /// The time since some fixed moment (tests move it).
  @ObservationIgnored private let now: @MainActor () -> Duration
  /// Told of everything a window takes, and which window (tests count it).
  @ObservationIgnored var onShow: ((_ target: String, _ window: NSWindow?) -> Void)?

  init(center: NotificationCenter = .default, showWindow: @escaping @MainActor () -> NSWindow?,
       now: @escaping @MainActor () -> Duration = { let start = ShowRequests.start; return ContinuousClock.now - start }) {
    self.center = center
    self.showWindow = showWindow
    self.now = now
    // AppKit's, whatever `center` is. Held weakly: they end with this.
    let windows = NotificationCenter.default
    windows.addObserver(self, selector: #selector(windowCloses), name: NSWindow.willCloseNotification, object: nil)
    windows.addObserver(self, selector: #selector(windowIsKey), name: NSWindow.didBecomeKeyNotification, object: nil)
    windows.addObserver(self, selector: #selector(windowIsSeen), name: NSWindow.didChangeOcclusionStateNotification, object: nil)
  }

  private static let start = ContinuousClock.now

  // MARK: requests

  /// Opens [target] in the main window: the one in front, or the one being opened. Refused when [store] (the account
  /// the asking thing belongs to) is not the one signed in.
  func ask(_ target: String, from store: Store? = nil) {
    guard let ticket = click(from: store) else { return }
    place(ticket, target)
  }

  /// Files or text shared in: a new chat with them, in the account signed in now.
  func share(_ s: SharedIn) {
    guard let ticket = click(from: nil) else { return }
    place(ticket, "share-in", share: s)
  }

  /// Only the window, as it is: a click that may open nothing in it (another account's notification).
  func showWindowOnly() { _ = showWindow() }

  /// A click that leads to the main window, which comes forward (or opens), whose target is told later (`answer`).
  /// Nil when [store] is not the account signed in.
  func click(from store: Store?, inWindow: Bool = false) -> Ticket? {
    if let store, store.instance != account { return nil }
    newest += 1
    notices = [:]
    let w = showWindow()
    chosen = w
    if let w { isOpen(w) }
    return Ticket(number: newest, at: now(), inputs: inputs, account: account, window: w, inWindow: inWindow)
  }

  /// What the answer to [t] may do: open (`move`), offer itself (`notice`), or nothing (`drop`: another account, a
  /// newer request, or the window closed).
  func decide(_ t: Ticket) -> Decision {
    guard t.account == account, t.number == newest else { return .drop }
    let touched = inputs != t.inputs
    let slow = !t.inWindow && now() - t.at > Self.lateAfter
    return touched || (Self.lateShowsNotice && slow) ? .notice : .move
  }

  /// The answer to [t]: [target] opens, or is offered by a notice that names [title].
  func answer(_ t: Ticket, _ target: String, title: String) {
    answer(t, title: title, notice: .show(target)) { place(t, target) }
  }

  /// The answer to [t] is a link: in the app ([target]) or elsewhere ([elsewhere]: the browser, Settings).
  func answer(_ t: Ticket, link: String, title: String, target: String?, elsewhere: () -> Void) {
    answer(t, title: title, notice: .link(link, target: target)) {
      if let target { place(t, target) } else { elsewhere() }
    }
  }

  private func answer(_ t: Ticket, title: String, notice kind: Notice.Kind, move: () -> Void) {
    switch decide(t) {
    case .drop: return
    case .move: move()
    case .notice:
      // Only in the click's window; with none there it is dropped (an Inbox item stays in the Inbox).
      guard let w = t.window ?? frontView()?.window, isOpenWindow(w) else { return }
      notices = [ObjectIdentifier(w): Notice(id: t.number, title: title, kind: kind, account: t.account)]
    }
  }

  /// Holds [target] for the window of [t]. Never brings a window forward again: the click did.
  private func place(_ t: Ticket, _ target: String, share: SharedIn? = nil) {
    request = Request(number: t.number, target: target, share: share, account: t.account, window: t.window, at: t.at)
    // A signal only: whichever window may take it does, once (`take`); the others show nothing.
    center.post(name: .suslikShow, object: target, userInfo: [Self.key: t.number])
  }

  private static let key = "request"

  /// Whether a `.suslikShow` says that a request waits, rather than being a plain post in a window.
  static func isRequest(_ n: Notification) -> Bool { n.userInfo?[key] != nil }

  /// Whether a request of [store]'s waits (the window does not pick its first chat meanwhile).
  func waits(for store: Store) -> Bool { request.map { $0.account == store.instance } ?? false }

  /// What waits, for the window [view] is in, which shows it now: only the account's, only in the window the click
  /// chose (or the first that appears), and once.
  func take(for view: WindowPresence, of store: Store) -> Request? {
    guard let r = request else { return nil }
    if now() - r.at > Self.heldFor { request = nil; return nil }
    guard isThere(view), store.instance == account, r.account == account, r.window == nil || r.window === view.window else { return nil }
    request = nil
    onShow?(r.target, view.window)
    return r
  }

  /// Everything asked for before counts no more.
  private func drop() {
    newest += 1
    request = nil
    notices = [:]
  }

  // MARK: notices

  /// The notice of the window [view] is in.
  func notice(in view: WindowPresence) -> Notice? {
    guard view.isThere, let w = view.window else { return nil }
    return notices[ObjectIdentifier(w)]
  }

  func dismiss(_ n: Notice) {
    for (w, shown) in notices where shown == n { notices[w] = nil }
  }

  /// Its Open: asked again, as a new request from [store].
  func open(_ n: Notice, from store: Store) {
    dismiss(n)
    guard n.account == store.instance else { return }
    switch n.kind {
    case .show(let target): ask(target, from: store)
    case .link(_, let target?): ask(target, from: store)
    case .link(let s, nil): if store.instance == account { DeepLinks.open(s, requests: self) }
    }
  }

  // MARK: his input

  /// He pressed a key or clicked in a main window: an answer on its way is late now.
  func input() { inputs += 1 }

  /// Counts his key presses and clicks in the main windows (typing too, whatever has the focus), not in the panels or
  /// Settings. One that names no window counts too: when in doubt, he is not moved.
  func watchInput() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] e in
      if e.window.map(MainWindow.isMain) ?? true { self?.input() }
      return e
    }
  }

  func stopWatchingInput() {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = nil
  }

  // MARK: the account

  /// The account signed in now (nil: none). The first time, it is the one the app starts with.
  func account(is store: Store?) {
    let id = store?.instance
    if starting {
      // What was asked for before the app knew its session (a link or a click that started it) is that session's.
      starting = false
      account = id
      request?.account = id
      return
    }
    guard id != account else { return }
    account = id
    drop()
  }

  // MARK: the windows

  /// Whether [view] may show something: its window is there. Minimised counts, closed does not.
  func isThere(_ view: WindowPresence) -> Bool { view.isThere && isOpenWindow(view.window) }

  private func isOpenWindow(_ w: NSWindow?) -> Bool { w.map { !closed.contains($0) } ?? false }

  private func frontView() -> WindowPresence? { views.allObjects.first { isThere($0) } }

  /// [view] moved to [window] (nil: out of one). During a layout pass, when the view's state may not change: after it,
  /// as things are then.
  fileprivate func moved(_ view: WindowPresence, to window: NSWindow?) {
    view.window = window
    views.add(view)
    DispatchQueue.main.async { [weak self, weak view] in if let view { self?.look(at: view) } }
  }

  private func look(at view: WindowPresence) {
    let there = isOpenWindow(view.window)
    if view.isThere != there { view.isThere = there }
  }

  private func lookAtViews(in w: NSWindow) {
    for v in views.allObjects where v.window === w { look(at: v) }
  }

  private func isOpen(_ w: NSWindow) {
    guard closed.contains(w) else { return }
    closed.remove(w)
    lookAtViews(in: w)
  }

  @objc private func windowCloses(_ n: Notification) {
    guard let w = n.object as? NSWindow else { return }
    let main = views.allObjects.contains { $0.window === w }
    closed.add(w)
    notices[ObjectIdentifier(w)] = nil
    lookAtViews(in: w)
    // The window the click chose, or the last one: what was asked for before opens nowhere.
    let last = main && !views.allObjects.contains { isOpenWindow($0.window) }
    if w === chosen || last {
      chosen = nil
      drop()
    }
  }

  @objc private func windowIsKey(_ n: Notification) { if let w = n.object as? NSWindow { isOpen(w) } }

  /// Opened again behind another window, it does not become key.
  @objc private func windowIsSeen(_ n: Notification) {
    if let w = n.object as? NSWindow, w.isVisible { isOpen(w) }
  }
}

/// Whether the window a main view is in is there, for that view: not before the view is in one, and not once it closed.
/// ShowRequests keeps it.
@MainActor @Observable
final class WindowPresence {
  fileprivate(set) var isThere = false
  @ObservationIgnored fileprivate(set) weak var window: NSWindow?
}

/// Tells [requests] which window the view it is behind is in.
struct WindowPresenceReader: NSViewRepresentable {
  let presence: WindowPresence
  let requests: ShowRequests

  func makeNSView(context: Context) -> Probe {
    let v = Probe()
    v.moved = { [weak presence, weak requests] w in if let presence { requests?.moved(presence, to: w) } }
    return v
  }

  func updateNSView(_ v: Probe, context: Context) {}

  final class Probe: NSView {
    var moved: ((NSWindow?) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      moved?(window)
    }
  }
}

/// The one notice at the foot of the main window's page: the window's late answer ("Chat ready · Open"), else the
/// account's refused change. Never two at once.
struct NoticeSlot: View {
  let store: Store
  let requests: ShowRequests
  let presence: WindowPresence

  var body: some View {
    // feature: chats.tidy_now
    // "Archived N chats" with Undo, the newest thing he did, before anything else.
    if store.tidyNowUndo != nil {
      TidyNowUndoNotice(store: store, maxWidth: ChatView.composerWidth)
    } else if let n = requests.notice(in: presence), n.account == store.instance {
      // As wide as the message field below it at most: the name wraps to a second line before it is cut.
      FootNotice(symbol: n.leaves ? "link" : "bubble.left", tint: .accentColor, text: n.words, lines: 2, maxWidth: ChatView.composerWidth,
                 button: n.button, action: { requests.open(n, from: store) }, close: { requests.dismiss(n) })
        .task(id: n.id) {
          try? await Task.sleep(for: ShowRequests.noticeLasts)
          if !Task.isCancelled { requests.dismiss(n) }
        }
        .accessibilityIdentifier("open-notice")
    } else {
      RefusalNotice(store: store)
    }
  }
}
