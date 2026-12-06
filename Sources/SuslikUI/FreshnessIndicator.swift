import SwiftUI
import SuslikKit

// feature: offline.cache
// The one freshness indicator (SwiftUI only, no AppKit: the iPhone app shares it): one per window, for everything the
// place on screen shows (RootView.freshness(for:): the list and the page beside it), and one in a Settings page that
// keeps its data; a load with nothing kept shows `LoadProblemView`. FreshnessGuardTests fails when a place says these
// things its own way, or is missing from the list.

/// "Updating…", "Offline · updated 5 min ago", "Couldn't update · Retry": a quiet capsule at the foot of the place, over
/// its content (never moving it); nothing while the data is fresh or a refresh takes under a second.
public struct FreshnessIndicator: View {
  /// What is on screen; the indicator says the worst of them (Freshness.indicator(of:)).
  let sources: [Freshness]
  public init(sources: [Freshness]) { self.sources = sources }

  public var body: some View {
    if let i = Freshness.indicator(of: sources) {
      // The age in "updated 5 min ago" moves on by itself.
      TimelineView(.periodic(from: .now, by: 30)) { context in
        HStack(spacing: 6) {
          Image(systemName: Self.symbol(i)).imageScale(.small)
          // On two lines where the column is narrow (Russian at 900 wide), never cut.
          Text(Freshness.text(i, now: context.date)).lineLimit(2).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
          if case .failed = i {
            Text(verbatim: "·")
            Button(Freshness.retryLabel) { Task { await Freshness.retry(sources) } }
              .buttonStyle(.plain)
              .foregroundStyle(Color.accentColor)
              .fontWeight(.medium)
          }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
      }
      .transition(.opacity)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("freshness")
    }
  }

  static func symbol(_ i: Freshness.Indicator) -> String {
    switch i {
    case .updating: "arrow.triangle.2.circlepath"
    case .offline: LoadProblemView.offlineSymbol
    case .failed: "exclamationmark.triangle"
    }
  }
}

/// A place whose load failed with nothing kept on this device: the contract's words ("You're offline. This page
/// hasn't been saved on this device yet." / "The server didn't answer in 15 s.") and Try Again; the server's own
/// refusal under the place's [title].
public struct LoadProblemView: View {
  /// The symbol of "no network" (a page that cannot use this view says it with this one too).
  public static let offlineSymbol = "wifi.slash"
  let freshness: Freshness
  /// The place's heading for a refusal ("Can't load the inbox").
  var title: LocalizedStringKey = "Can't load this page"
  var icon = "exclamationmark.triangle"
  public init(freshness: Freshness, title: LocalizedStringKey = "Can't load this page", icon: String = "exclamationmark.triangle") {
    self.freshness = freshness; self.title = title; self.icon = icon
  }

  public var body: some View {
    if let p = freshness.problem {
      ContentUnavailableView {
        switch p {
        case .offline: Label(Freshness.text(p), systemImage: Self.offlineSymbol)
        case .timedOut: Label(Freshness.text(p), systemImage: "clock.badge.exclamationmark")
        case .server: Label(title, systemImage: icon)
        }
      } description: {
        if case .server = p { Text(Freshness.text(p)) }
      } actions: {
        Button(Freshness.tryAgainLabel) { Task { await freshness.retry() } }
      }
      .accessibilityIdentifier("load-problem")
    }
  }
}

public extension View {
  /// The indicator for [sources] over the view's foot, in the middle (above a bar of [footer] points there); it never
  /// moves the content.
  func freshness(_ sources: [Freshness], footer: CGFloat = 0, alignment: Alignment = .bottom) -> some View {
    overlay(alignment: alignment) {
      FreshnessIndicator(sources: sources)
        .padding(alignment == .top ? .top : .bottom, 12 + footer)
        .padding(.horizontal, 8)
        .animation(.easeInOut(duration: 0.2), value: Freshness.indicator(of: sources))
    }
  }
}

/// The quiet mark of a change made offline that waits for the server (a chat, an Inbox item): a small clock.
public struct PendingMark: View {
  public init() {}
  public var body: some View {
    Image(systemName: "clock")
      .font(.caption2)
      .foregroundStyle(.tertiary)
      .help("Waiting to be sent")
      .accessibilityLabel("Waiting to be sent")
  }
}

/// A change the server refused, said once over the window's foot (it was put back): gone after a few seconds or ✕.
public struct RefusalNotice: View {
  let store: Store
  public init(store: Store) { self.store = store }

  public var body: some View {
    if let words = store.lastError {
      FootNotice(symbol: "exclamationmark.circle", tint: .orange, text: words, lines: 2, close: { store.clearError() })
        .task(id: words) {
          try? await Task.sleep(for: .seconds(8))
          if store.lastError == words { store.clearError() }
        }
        .accessibilityIdentifier("refusal-notice")
    }
  }
}

// feature: offline.cache, deeplinks
/// The one notice at the foot of the main window's page, the same capsule for everything said there: a refused change
/// (RefusalNotice), and a chat that is ready while he is elsewhere ("Chat ready: … · Open"). The window shows one at
/// a time (NoticeSlot); none takes the keyboard's focus from what he is typing.
public struct FootNotice: View {
  let symbol: String
  let tint: Color
  let text: String
  let lines: Int
  let maxWidth: CGFloat
  let button: String?
  let action: () -> Void
  let close: () -> Void

  /// [maxWidth]: the widest it grows (`.infinity`: as wide as the place it is in allows).
  public init(symbol: String, tint: Color, text: String, lines: Int, maxWidth: CGFloat = 420, button: String? = nil,
              action: @escaping () -> Void = {}, close: @escaping () -> Void) {
    self.symbol = symbol; self.tint = tint; self.text = text; self.lines = lines; self.maxWidth = maxWidth
    self.button = button; self.action = action; self.close = close
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: symbol).foregroundStyle(tint)
      Text(text).lineLimit(lines).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
      if let button {
        Button(button, action: action)
          .buttonStyle(.plain).fontWeight(.semibold).foregroundStyle(tint)
          .focusable(false)
      }
      Button(action: close) { Image(systemName: "xmark") }
        .buttonStyle(.plain).foregroundStyle(.secondary).help("Close")
        .focusable(false)
    }
    .font(.callout)
    .padding(.horizontal, 12).padding(.vertical, 7)
    .background(.regularMaterial, in: Capsule())
    .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
    .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    .frame(maxWidth: maxWidth)
  }
}
