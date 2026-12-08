import SwiftUI
import SuslikKit

// feature: live.session
/// A question asked during a live call or meeting and its answer under it: the Mac's live panel and the iPhone's room
/// show this one card, during the call, while it finishes and on the finished call's card.
public struct LiveAnswerCard: View {
  let answer: LiveAnswer
  /// Its own rounded background (the Mac's panel); the iPhone's list row is the card's frame there.
  let boxed: Bool
  /// Try Again, while the call goes on (nil after it: there is nothing left to ask).
  let retry: (() -> Void)?
  @Environment(\.liveAnswerProbe) private var probe

  public init(answer: LiveAnswer, boxed: Bool = true, retry: (() -> Void)?) {
    self.answer = answer; self.boxed = boxed; self.retry = retry
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: answer.action?.symbol ?? (answer.voice ? "mic" : "questionmark.bubble")).font(.caption)
          .foregroundStyle(answer.action?.tint ?? .secondary)
        Text(answer.question).font(.callout.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        Text(Self.clock(answer.askedAt)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
      }
      switch answer.state {
      case "thinking": HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Thinking…").font(.callout).foregroundStyle(.secondary) }
      case "error":
        // The reason, and the way to ask again: an error is never the end of a question.
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          // The sign on the reason's first line (a Label centres it on a reason of three lines).
          HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.systemOrange)
            Text(answer.error ?? String(localized: "No answer")).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
          }
          .font(.callout)
          Spacer(minLength: 4)
          if let retry {
            Button("Try Again", action: retry).linkLike().font(.callout).accessibilityIdentifier("live.answer.retry")
          }
        }
      default:
        Text(LiveCitations.plain(answer.text)).font(.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        ForEach(Array(answer.quotes.enumerated()), id: \.offset) { _, q in LiveQuoteRow(quote: q) }
      }
    }
    .padding(boxed ? 12 : 0)
    .padding(.vertical, boxed ? 0 : 4)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(boxed ? 0.05 : 0)))
    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { r in probe?.frame(answer.id, r) }
    // Gone from the screen: the probe forgets where it was.
    .onDisappear { probe?.frame(answer.id, .null) }
    .onChange(of: retry != nil, initial: true) { _, can in probe?.retry?(answer.id, can) }
  }

  /// "12:34" (or "1:02:05") from seconds.
  public static func clock(_ s: Double) -> String {
    let t = max(0, Int(s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%02d:%02d", t / 60, t % 60)
  }
}

/// A moment of the transcript an answer rests on: its time, who said it (on a call: Me or Them) and the words.
private struct LiveQuoteRow: View {
  let quote: LiveQuote
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(LiveAnswerCard.clock(quote.t)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      if quote.speaker != .room {
        Text(quote.speaker == .me ? "Me" : "Them").font(.caption.weight(.semibold))
          .foregroundStyle(quote.speaker == .me ? Color.accentColor : .orange)
      }
      Text("“\(quote.text)”").font(.caption).foregroundStyle(.secondary).lineLimit(3)
    }
    .padding(.leading, 8)
    .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 2) }
  }
}

private extension View {
  /// A tinted word, as a link: the Mac's link style, the iPhone's borderless button.
  @ViewBuilder func linkLike() -> some View {
    #if os(macOS)
    buttonStyle(.link)
    #else
    buttonStyle(.borderless)
    #endif
  }
}

// feature: live.quick
extension LiveQuickAction {
  public var symbol: String {
    switch self {
    case .questions: "bubble.left"
    case .catchup: "clock"
    case .summary: "text.alignleft"
    case .actions: "checkmark.square"
    }
  }

  public var tint: Color {
    switch self {
    case .questions: Color.systemOrange
    case .catchup: Color.systemPink
    case .summary: Color.systemIndigo
    case .actions: Color.systemTeal
    }
  }
}

/// Test hook: each answer card's frame in the window as laid out (`.null` once it is gone), and whether it offers Try Again (nil in the apps).
public final class LiveAnswerProbe: Sendable {
  public let frame: @MainActor @Sendable (String, CGRect) -> Void
  public let retry: (@MainActor @Sendable (String, Bool) -> Void)?
  public init(frame: @escaping @MainActor @Sendable (String, CGRect) -> Void, retry: (@MainActor @Sendable (String, Bool) -> Void)? = nil) {
    self.frame = frame; self.retry = retry
  }
}

extension EnvironmentValues {
  @Entry public var liveAnswerProbe: LiveAnswerProbe? = nil
}
