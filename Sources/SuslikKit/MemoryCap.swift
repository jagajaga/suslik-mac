import Foundation
import Observation

// feature: memory.page
/// The memory import's cap as the owner sets it from the app (GET/PUT /api/v1/memory-import/cap, docs/API.md "The cap"):
/// on a subscription a share of the weekly limit, on an API key whole dollars a day or a month. A server that cannot
/// write it answers 501 and the app shows the cap read-only.
public struct MemoryCap: Equatable, Sendable {
  public enum Mode: String, Sendable { case subscription, apiKey = "api-key" }

  public var mode: Mode
  public var cap: MemoryImport.Amount
  /// owner | setup | default
  public var source: String
  /// Subscription: the setup's choices (0.1, 0.2, 0.35, 0.5).
  public var shares: [Double]
  /// API key: day, month.
  public var periods: [MemoryImport.Period]
  /// The bounds: a share 0.01…0.99, dollars 1…999999.
  public var min: Double
  public var max: Double
  /// The time left at `estimateCap` (nil until known: a subscription's first hour).
  public var seconds: Double?
  public var usd: Double?
  /// The cap the estimate was counted at (the cap itself when the server leaves it out).
  public var estimateCap: MemoryImport.Amount?
  public var episodesLeft: Int?

  public init(mode: Mode, cap: MemoryImport.Amount, source: String = "setup", shares: [Double] = [0.1, 0.2, 0.35, 0.5],
              periods: [MemoryImport.Period] = [.day, .month], min: Double? = nil, max: Double? = nil, seconds: Double? = nil,
              usd: Double? = nil, estimateCap: MemoryImport.Amount? = nil, episodesLeft: Int? = nil) {
    self.mode = mode; self.cap = cap; self.source = source; self.shares = shares; self.periods = periods
    self.min = min ?? (mode == .subscription ? 0.01 : 1); self.max = max ?? (mode == .subscription ? 0.99 : 999_999)
    self.seconds = seconds; self.usd = usd; self.estimateCap = estimateCap; self.episodesLeft = episodesLeft
  }

  /// Read leniently: a missing choice list is the setup's; an unknown mode or a cap that does not fit it is an error.
  public static func parse(_ d: Data) throws -> MemoryCap {
    let j = try J.parse(d)
    let bad = GatewayError(status: 500, message: "The server's answer could not be read")
    guard let mode = j["mode"].str.flatMap(Mode.init(rawValue:)), let cap = MemoryImport.amount(j["cap"]) else { throw bad }
    if case .share = cap, mode != .subscription { throw bad }
    if case .usd = cap, mode != .apiKey { throw bad }
    let c = j["choices"], e = j["estimate"]
    let shares = c["shares"].array.compactMap(\.double).filter { $0 > 0 && $0 < 1 }
    let periods = c["periods"].array.compactMap { $0.str.flatMap(MemoryImport.Period.init(rawValue:)) }
    return MemoryCap(mode: mode, cap: cap, source: j["source"].str ?? "setup",
                     shares: shares.isEmpty ? [0.1, 0.2, 0.35, 0.5] : shares, periods: periods.isEmpty ? [.day, .month] : periods,
                     min: c["min"].double, max: c["max"].double,
                     seconds: e["seconds"].double.flatMap { $0 >= 0 ? $0 : nil }, usd: e["usd"].double.flatMap { $0 >= 0 ? $0 : nil },
                     estimateCap: MemoryImport.amount(e["cap"]), episodesLeft: j["episodesLeft"].int)
  }

  /// How fast a cap imports, to compare two: the share, or the dollars a day (a month's over 30).
  public static func rate(_ a: MemoryImport.Amount) -> Double {
    switch a {
    case .share(let s): s
    case .usd(let v, .day): v
    case .usd(let v, .month): v / 30
    }
  }

  /// The time left at [new]: the estimate × old rate / new rate (docs/API.md "The cap"); nil while there is none.
  public func seconds(at new: MemoryImport.Amount) -> Double? {
    guard let seconds else { return nil }
    let old = Self.rate(estimateCap ?? cap), rate = Self.rate(new)
    guard old > 0, rate > 0 else { return nil }
    return seconds * old / rate
  }

  /// Why [a] cannot be sent, if it cannot: the server takes whole percents from 1 to 99 and whole dollars from 1.
  public enum Problem: Equatable, Sendable { case wrongKind, notWhole, tooLow(Double), tooHigh(Double) }

  public func problem(_ a: MemoryImport.Amount) -> Problem? {
    switch (a, mode) {
    case (.share(let s), .subscription):
      let pct = s * 100
      guard abs(pct - pct.rounded()) < 1e-6 else { return .notWhole }
      if s < min - 1e-9 { return .tooLow(min) }
      if s > max + 1e-9 { return .tooHigh(max) }
      return nil
    case (.usd(let v, let p), .apiKey):
      guard periods.contains(p) else { return .wrongKind }
      guard v == v.rounded() else { return .notWhole }
      if v < min { return .tooLow(min) }
      if v > max { return .tooHigh(max) }
      return nil
    default: return .wrongKind
    }
  }

  /// The PUT body for [a].
  public static func body(_ a: MemoryImport.Amount) -> [String: Any] {
    switch a {
    case .share(let s): ["share": (s * 100).rounded() / 100]
    case .usd(let v, let p): ["usd": Int(v), "period": p.rawValue]
    }
  }
}

/// Changing the cap: the value he is picking (shown with its effect on the time left as it changes), then Save, which
/// applies it at once. Its clicks are counted from the one that opened it (MemoryCapTests pins them): Memory ▸ Your
/// Cap…, a choice, Save.
@MainActor @Observable
public final class MemoryCapEditor {
  public enum Field: Equatable, Sendable { case preset(Double), custom }

  public private(set) var cap: MemoryCap
  /// Subscription: a preset share, or his own percent (`percent`).
  public private(set) var field: Field
  /// His own percent, or the dollars, as typed.
  public var text: String
  public private(set) var period: MemoryImport.Period
  public private(set) var clicks = 1
  public private(set) var saving = false
  /// The server's words when Save failed.
  public private(set) var failure: String?
  @ObservationIgnored let save: @Sendable (MemoryImport.Amount) async throws -> MemoryCap

  public init(cap: MemoryCap, save: @escaping @Sendable (MemoryImport.Amount) async throws -> MemoryCap) {
    self.cap = cap; self.save = save
    switch cap.cap {
    case .share(let s):
      field = cap.shares.contains { abs($0 - s) < 1e-9 } ? .preset(s) : .custom
      text = String(Int((s * 100).rounded())); period = .day
    case .usd(let v, let p):
      field = .custom; text = String(Int(v)); period = p
    }
  }

  public func pick(_ share: Double) { clicks += 1; field = .preset(share); failure = nil }
  public func pickCustom() { clicks += 1; field = .custom; failure = nil }
  public func pick(_ p: MemoryImport.Period) { clicks += 1; period = p; failure = nil }

  /// What he has picked, when it reads as a number at all (whether the server takes it: `problem`).
  public var value: MemoryImport.Amount? {
    switch (cap.mode, field) {
    case (.subscription, .preset(let s)): return .share(s)
    case (.subscription, .custom):
      guard let n = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "%", with: "")) else { return nil }
      return .share(n / 100)
    case (.apiKey, _):
      guard let n = Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "$", with: "")) else { return nil }
      return .usd(n, period)
    }
  }

  public var problem: MemoryCap.Problem? { value.map(cap.problem) ?? .notWhole }
  /// Something to save: valid and not the cap already set.
  public var canSave: Bool { problem == nil && value != cap.cap && !saving }
  /// The time left at what he has picked.
  public var seconds: Double? { value.flatMap { problem == nil ? cap.seconds(at: $0) : nil } }

  /// Sends it: true once the server has it (the cap and its estimate are the server's answer).
  @discardableResult
  public func commit() async -> Bool {
    guard canSave, let v = value else { return false }
    clicks += 1
    saving = true
    defer { saving = false }
    do { cap = try await save(v); failure = nil; return true }
    catch { failure = (error as? GatewayError)?.message ?? error.localizedDescription; return false }
  }
}
