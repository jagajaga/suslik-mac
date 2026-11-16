import Foundation

// feature: chat.background_work
/// Work the bot runs in the background for a chat: a sub-agent it started ("it's running, I'll send the file"), as the
/// gateway reports it (API.md "Background work"). Only items without a parent are shown: their status, step and steps
/// already include their helpers'.
public struct BackgroundWork: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var chatId: Int64
  public var parentId: String?
  public var runId: String?
  public var title: String = ""
  public var model: String?
  /// "Fable 5.2".
  public var modelLabel: String?
  /// The thinking level, "high".
  public var thinking: String?
  /// running | done | failed | cancelled
  public var status: String = "running"
  /// Milliseconds since the epoch.
  public var startedAt: Double = 0
  public var endedAt: Double?
  public var step: BackgroundStep?
  public var stepCount: Int = 0
  public var steps: [BackgroundStep] = []
  public var result: BackgroundResult?
  public var error: String?
  public var canCancel: Bool = false

  public init(id: String, chatId: Int64, title: String, status: String = "running", startedAt: Double, endedAt: Double? = nil,
              modelLabel: String? = nil, thinking: String? = nil, step: BackgroundStep? = nil, stepCount: Int = 0,
              steps: [BackgroundStep] = [], result: BackgroundResult? = nil, error: String? = nil, canCancel: Bool? = nil, parentId: String? = nil) {
    self.id = id; self.chatId = chatId; self.title = title; self.status = status; self.startedAt = startedAt; self.endedAt = endedAt
    self.modelLabel = modelLabel; self.thinking = thinking; self.step = step; self.stepCount = stepCount; self.steps = steps
    self.result = result; self.error = error; self.canCancel = canCancel ?? (status == "running"); self.parentId = parentId
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    parentId = try? c.decodeIfPresent(String.self, forKey: .parentId)
    runId = try? c.decodeIfPresent(String.self, forKey: .runId)
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    model = try? c.decodeIfPresent(String.self, forKey: .model)
    modelLabel = try? c.decodeIfPresent(String.self, forKey: .modelLabel)
    thinking = try? c.decodeIfPresent(String.self, forKey: .thinking)
    status = (try? c.decode(String.self, forKey: .status)) ?? "running"
    startedAt = (try? c.decode(Double.self, forKey: .startedAt)) ?? 0
    endedAt = try? c.decodeIfPresent(Double.self, forKey: .endedAt)
    step = try? c.decodeIfPresent(BackgroundStep.self, forKey: .step)
    stepCount = (try? c.decode(Int.self, forKey: .stepCount)) ?? 0
    steps = (try? c.decode([BackgroundStep].self, forKey: .steps)) ?? []
    result = try? c.decodeIfPresent(BackgroundResult.self, forKey: .result)
    error = try? c.decodeIfPresent(String.self, forKey: .error)
    canCancel = (try? c.decode(Bool.self, forKey: .canCancel)) ?? false
  }

  public var isRunning: Bool { status == "running" }
  /// A task of the chat (shown), not one of its helpers.
  public var isTask: Bool { parentId == nil }

  /// Seconds it has worked: until it ended, or until [now] (ms) while it runs.
  public func elapsed(now: Double = Date().timeIntervalSince1970 * 1000) -> Double {
    max(0, ((isRunning ? now : (endedAt ?? now)) - startedAt) / 1000)
  }

  /// The card's line under the title: what it is doing now ("Reading “2026-04-09 Vexley”").
  public var currentStep: String {
    guard let s = step else { return String(localized: "Starting…") }
    if s.kind == "thinking", let sum = s.summary, !sum.isEmpty { return sum }
    return s.label.isEmpty ? String(localized: "Working…") : s.label
  }

  /// "Fable 5.2 · high".
  public var modelLine: String? {
    let parts = [modelLabel ?? model, thinking].compactMap { $0 }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// The finished line: "Done · 18 min", "Failed: <why>", "Stopped · 3 min".
  public var finishedLine: String {
    let took = BackgroundWork.duration(seconds: elapsed())
    switch status {
    case "done": return String(localized: "Done · \(took)")
    case "failed": return String(localized: "Failed: \(error?.isEmpty == false ? error! : String(localized: "it stopped with an error"))")
    case "cancelled": return String(localized: "Stopped · \(took)")
    default: return String(localized: "Working · \(took)")
    }
  }

  /// Its steps as the activity card lists them (a helper's step says whose it is).
  public var activitySteps: [ActivityStep] {
    steps.map { s in
      let note = s.summary ?? s.helper.map { String(localized: "Helper: \($0)") }
      return ActivityStep(id: s.id, kind: s.kind, label: s.label, summary: note, status: s.status)
    }
  }

  /// "42 s", "6 min", "1 h 5 min" (the finished line, the window's subtitle).
  public static func duration(seconds: Double) -> String {
    let s = max(1, Int(seconds.rounded(.down)))
    if s < 60 { return String(localized: "\(s) s") }
    let m = s / 60
    if m < 60 { return String(localized: "\(m) min") }
    return m % 60 == 0 ? String(localized: "\(m / 60) h") : String(localized: "\(m / 60) h \(m % 60) min")
  }

  /// The card's live clock: "0:42", "6:12", "1:02:05".
  public static func clock(seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded(.down)))
    let (h, m, r) = (s / 3600, s / 60 % 60, s % 60)
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
  }
}

public struct BackgroundStep: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var kind: String = "tool"
  public var label: String = ""
  public var summary: String?
  /// The helper that did it, when not the task itself.
  public var helper: String?
  public var status: String = "running"

  public init(id: String, kind: String, label: String, summary: String? = nil, helper: String? = nil, status: String = "running") {
    self.id = id; self.kind = kind; self.label = label; self.summary = summary; self.helper = helper; self.status = status
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    kind = (try? c.decode(String.self, forKey: .kind)) ?? "tool"
    label = (try? c.decode(String.self, forKey: .label)) ?? ""
    // The current step comes without an id: the same step decodes the same (no new layout for nothing).
    id = (try? c.decode(String.self, forKey: .id)) ?? "\(kind):\(label)"
    summary = try? c.decodeIfPresent(String.self, forKey: .summary)
    helper = try? c.decodeIfPresent(String.self, forKey: .helper)
    status = (try? c.decode(String.self, forKey: .status)) ?? "running"
  }
}

public struct BackgroundResult: Codable, Hashable, Sendable {
  public var summary: String = ""
  public var files: [BackgroundFile] = []
  public init(summary: String, files: [BackgroundFile] = []) { self.summary = summary; self.files = files }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
    files = (try? c.decode([BackgroundFile].self, forKey: .files)) ?? []
  }
}

public struct BackgroundFile: Codable, Hashable, Sendable {
  public var name: String
  public var fileId: String?
  public init(name: String, fileId: String? = nil) { self.name = name; self.fileId = fileId }
}

extension Timeline {
  /// The chat's finished tasks, each under the last message from before it ended (where it finished in the
  /// conversation); one that ended before the first message held is not placed.
  public static func attach(_ work: [BackgroundWork], to entries: [TimelineEntry]) -> [TimelineEntry] {
    let done = work.filter { $0.isTask && !$0.isRunning && $0.endedAt != nil }.sorted { ($0.endedAt ?? 0) < ($1.endedAt ?? 0) }
    guard !done.isEmpty, !entries.isEmpty else { return entries }
    var out = entries
    for w in done {
      let ended = (w.endedAt ?? 0) / 1000
      guard let i = out.lastIndex(where: { $0.message.date > 0 && $0.message.date <= ended }) else { continue }
      out[i].background.append(w)
    }
    return out
  }
}
