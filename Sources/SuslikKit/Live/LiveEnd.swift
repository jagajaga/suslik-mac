import Foundation

// feature: live.meeting
/// One question asked during a live call or meeting and its answer as it streams in: the Mac's panel and the iPhone's
/// room show the same card for it (SuslikUI's LiveAnswerCard).
public struct LiveAnswer: Identifiable, Equatable, Sendable {
  public var id: String
  public var question: String
  /// Said, not typed (the Mac's dictation).
  public var voice: Bool
  public var text: String
  /// thinking | delta | done | error (the card is up before the question goes out)
  public var state: String
  public var quotes: [LiveQuote]
  public var error: String?
  public var askedAt: Double
  /// A quick action's card (feature: live.quick); nil for a typed or spoken question.
  public var action: LiveQuickAction?
  /// When the gateway last said anything about it (or it was asked): the card gives up waiting some time after that.
  public var heardAt: Date

  public init(id: String, question: String, voice: Bool = false, text: String = "", state: String = "thinking",
              quotes: [LiveQuote] = [], error: String? = nil, askedAt: Double, action: LiveQuickAction? = nil, heardAt: Date = Date()) {
    self.id = id; self.question = question; self.voice = voice; self.text = text; self.state = state; self.quotes = quotes
    self.error = error; self.askedAt = askedAt; self.action = action; self.heardAt = heardAt
  }

  public var waiting: Bool { state != "done" && state != "error" }
}

/// How Stop finishes a live call on both apps: the gateway's word on the saved meeting, or after `patience` a clear end
/// ("Still saving") while the gateway goes on saving and what it has not got stays in the journal for LiveRecovery.
public enum LiveEnd {
  /// How long Stop waits for the gateway's word before the call ends as "Still saving".
  @MainActor public static var patience: Double = 150

  /// What a question still waiting says once the call is torn down (never "Thinking…" for ever).
  public static var unanswered: String { String(localized: "The call ended before the answer came.") }

  public enum Outcome<T: Sendable>: Sendable { case done(T), failed(any Error), late }

  /// `op`'s result, or `.late` after `seconds` (`op` goes on; its result is then dropped).
  public static func first<T: Sendable>(_ seconds: Double, _ op: @escaping @Sendable () async throws -> T) async -> Outcome<T> {
    await withCheckedContinuation { (c: CheckedContinuation<Outcome<T>, Never>) in
      let once = ResumeFirst(c)
      Task { do { once.resume(.done(try await op())) } catch { once.resume(.failed(error)) } }
      Task { try? await Task.sleep(for: .seconds(seconds)); once.resume(.late) }
    }
  }
}

/// Resumes a continuation once, whoever comes first.
private final class ResumeFirst<T: Sendable>: @unchecked Sendable {
  private let lock = NSLock()
  private var c: CheckedContinuation<T, Never>?
  init(_ c: CheckedContinuation<T, Never>) { self.c = c }
  func resume(_ v: T) { lock.withLock { () -> CheckedContinuation<T, Never>? in let x = c; c = nil; return x }?.resume(returning: v) }
}
