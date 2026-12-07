import Foundation
import Observation

// feature: settings.backups
/// Settings ▸ Backups' data: the server's `BackupSummary` (GET /api/v1/connect) and Back up now. What the page says is
/// `page` (BackupPage), worked out from the summary alone.
@MainActor @Observable
public final class BackupsModel {
  public private(set) var summary: Extensions.BackupSummary?
  /// Read once (with or without a summary).
  public private(set) var loaded = false
  /// Why it could not be read (nil while it loads or when it did).
  public private(set) var loadProblem: String?
  /// Back up now's answer, as said after it was pressed (started, or why not); cleared by the next press.
  public private(set) var answer: (text: String, ok: Bool)?
  public private(set) var starting = false
  /// "Add a copy" under way, and why it could not be proposed.
  public private(set) var adding = false
  public private(set) var addProblem: String?
  @ObservationIgnored public let backend: SectionsBackend
  @ObservationIgnored let now: @Sendable () -> Date

  public init(backend: SectionsBackend, now: @escaping @Sendable () -> Date = { Date() }) { self.backend = backend; self.now = now }

  /// The page from what was read: a server that sent no summary reads `unknown`, never fine.
  public var page: BackupPage { BackupPage(summary ?? Extensions.BackupSummary(offServer: false, last: nil), now: now()) }

  public func load() async {
    do {
      summary = try await backend.connections().extensions?.backup
      loadProblem = nil
    } catch {
      loadProblem = PlainReason.of(error)
    }
    loaded = true
  }

  /// "Add a copy" to [kind]: proposed as his own add-on (the `backup-copy` recipe) with the first id none of [taken]
  /// and none of the copies has; the proposal's id, for its approval sheet, or nil (then `addProblem` says why).
  public func addCopy(_ kind: CopyKind, taken: Set<String>) async -> String? {
    guard !adding else { return nil }
    adding = true
    addProblem = nil
    defer { adding = false }
    guard let p = CopyRecipe.proposal(kind, taken: taken.union(summary?.copies?.map(\.id) ?? [])) else {
      addProblem = String(localized: "There are four copies of \(kind.title) already: remove one to add another.")
      return nil
    }
    do { return try await backend.proposeConnector(p.definition) } catch {
      addProblem = ConnectProblem(error).message
      return nil
    }
  }

  /// POST …/backup/now; its answer in words, then the summary again (running, and the next start's time).
  public func backUpNow() async {
    guard !starting else { return }
    starting = true
    answer = nil
    do {
      try await backend.backUpNow()
      answer = (BackUpNowAnswer.started, true)
    } catch {
      answer = (BackUpNowAnswer.refusal(error, after: summary?.backUpNowAfter, now: now()), false)
    }
    starting = false
    await load()
  }
}

/// What one key's sheet is about: generic, so a second key (the vault key) slots in with its own title, its two signed
/// changes and its words.
public struct KeySheetSpec: Equatable, Sendable {
  public var title: String
  /// The signed change that shows the key to this device once, and the one that confirms it with typed groups.
  public var exportOp: String
  public var confirmOp: String
  /// Above the key.
  public var intro: String
  /// What the OS prompt says for each.
  public var exportReason: String
  public var confirmReason: String

  public init(title: String, exportOp: String, confirmOp: String, intro: String, exportReason: String, confirmReason: String) {
    self.title = title; self.exportOp = exportOp; self.confirmOp = confirmOp; self.intro = intro
    self.exportReason = exportReason; self.confirmReason = confirmReason
  }

  public static var backup: KeySheetSpec {
    KeySheetSpec(title: String(localized: "Backup key"), exportOp: "backup.key.export", confirmOp: "backup.key.confirm",
                 intro: String(localized: "This is your backup key. Keep it somewhere safe, off this server: with it, your backups can be restored; without it, they can't."),
                 exportReason: String(localized: "show your backup key"), confirmReason: String(localized: "confirm your backup key"))
  }
}

/// The key sheet's steps: this device signs the export, the key is shown once (in groups, numbered), "I've saved it"
/// hides it and asks for three groups, and the signed confirmation checks them on the server.
///
/// The key is held here only while it is shown: never logged, never saved or restored with the window, dropped when the
/// owner says he saved it, when it is hidden after a screenshot and when the sheet closes. An answer that arrives
/// after that (a late or a second one) is thrown away.
@MainActor @Observable
public final class KeySheetFlow {
  public enum Step: Equatable, Sendable {
    /// Signing and waiting for the key (or its refusal).
    case asking
    /// This device must be set up first (its authenticator code).
    case setUp
    /// The key on screen.
    case showing
    /// The key hidden; these groups to type.
    case confirming
    case confirmed
  }

  public let spec: KeySheetSpec
  public private(set) var step: Step = .asking
  public private(set) var working = false
  /// What went wrong, in words: the export's or the confirmation's refusal.
  public private(set) var problem: String?
  /// The key, while shown. Nothing else holds it.
  public private(set) var key: KeyText?
  /// Hidden on screen while the key is shown: after a screenshot (the iPhone).
  public private(set) var hiddenAfterScreenshot = false
  /// The groups to type back, 1-based.
  public private(set) var asked: [Int] = []
  /// The key went to the clipboard (its line says it is cleared in a minute).
  public var copied = false

  @ObservationIgnored public let secrets: SecretsModel
  /// The demo sets itself up with its own code.
  @ObservationIgnored let demoSetUpCode: String?
  /// Bumped when the key is dropped or the sheet closes: an answer to an older ask is thrown away.
  @ObservationIgnored private var generation = 0
  /// How many groups the key had (kept once the key is dropped, to ask for some of them).
  @ObservationIgnored private var groupCount = 0
  /// Chooses the groups to ask for, given how many there are (tests choose their own).
  @ObservationIgnored private var pick: (Int) -> [Int]

  public init(spec: KeySheetSpec, secrets: SecretsModel, demoSetUpCode: String? = nil, pick: ((Int) -> [Int])? = nil) {
    self.spec = spec; self.secrets = secrets; self.demoSetUpCode = demoSetUpCode
    self.pick = pick ?? { n in
      var g = SystemRandomNumberGenerator()
      return KeyText.pick(count: n, using: &g)
    }
  }

  /// Signs the export and shows the key it answers, once.
  public func start() async {
    // One ask at a time, and none while a key is shown: a second answer is never asked for.
    guard !working, key == nil else { return }
    generation += 1
    let mine = generation
    problem = nil
    working = true
    defer { if mine == generation { working = false } }
    if secrets.overview == nil { await secrets.load() }
    guard mine == generation else { return }
    if !secrets.enrolled, let code = demoSetUpCode { _ = await secrets.enroll(code: code, name: "Mac · demo", reason: "") }
    guard secrets.enrolled else { step = .setUp; return }
    step = .asking
    let (outcome, text) = await secrets.exportKey(SecretChange(spec.exportOp, [:], reason: spec.exportReason))
    // Closed, or asked again, meanwhile: this answer is not shown.
    guard mine == generation, key == nil else { return }
    switch outcome {
    case .done:
      guard let text, !text.isEmpty else { problem = String(localized: "Your server did not send the key. Try again."); return }
      key = KeyText(text)
      groupCount = key?.groups.count ?? 0
      hiddenAfterScreenshot = false
      copied = false
      step = .showing
    case .cancelled:
      problem = String(localized: "Not shown: it was not confirmed. Try again.")
    case .refused:
      if secrets.wantsEnrollment { secrets.wantsEnrollment = false; step = .setUp; return }
      problem = Self.words(secrets.status)
    }
  }

  /// Sets this device up with his authenticator's code, then asks for the key.
  public func setUp(code: String, name: String) async {
    guard step == .setUp, !working else { return }
    working = true
    let outcome = await secrets.enroll(code: code, name: name, reason: String(localized: "set up this device for changes to your secrets"))
    working = false
    guard outcome == .done, secrets.enrolled else {
      problem = outcome == .cancelled ? String(localized: "Not set up: it was not confirmed. Try again.") : Self.words(secrets.status)
      return
    }
    await start()
  }

  /// "I've saved it": the key is dropped, and the groups to type back are chosen.
  public func saved() {
    guard step == .showing, key != nil || hiddenAfterScreenshot else { return }
    asked = pick(groupCount)
    drop()
    problem = nil
    step = .confirming
  }

  /// A screenshot was taken while the key was on screen: it is dropped, and the sheet says why it went.
  public func screenshotTaken() {
    guard step == .showing, key != nil else { return }
    drop()
    hiddenAfterScreenshot = true
  }

  /// Sends the typed groups beside the signed confirmation. True when the server took them.
  @discardableResult
  public func confirm(_ answers: [Int: String]) async -> Bool {
    guard step == .confirming, !working else { return false }
    let mine = generation
    working = true
    problem = nil
    let typed = KeyText.typed(answers.filter { asked.contains($0.key) })
    let outcome = await secrets.send(SecretChange(spec.confirmOp, [:], reason: spec.confirmReason, secret: typed))
    guard mine == generation else { return false }
    working = false
    switch outcome {
    case .done: step = .confirmed; return true
    case .cancelled: problem = String(localized: "Not confirmed: it was not confirmed on this device. Try again.")
    case .refused: problem = Self.words(secrets.status)
    }
    return false
  }

  /// The sheet went away: the key goes from memory, and nothing still on its way is shown.
  public func close() {
    drop()
    working = false
  }

  private func drop() {
    key = nil
    copied = false
    generation += 1
  }

  /// A refusal: the wrong groups in this app's words, the rest the server's fixed sentences.
  static func words(_ s: SecretsModel.Status?) -> String {
    if s?.code == "wrong_group" { return String(localized: "Those groups don't match the backup key. Check your copy and try again.") }
    let m = s?.message ?? ""
    return m.isEmpty ? String(localized: "Your server did not take it. Try again.") : PlainText.flow(m)
  }
}
