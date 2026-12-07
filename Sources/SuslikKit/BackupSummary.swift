import Foundation

// feature: settings.backups
// (Its own file, not the extension model's: these are the Backups page's kinds, not ones ExtensionSheet draws.)
public extension Extensions {
  /// The Backups page's summary (docs/API.md `BackupSummary`): #74's backup proof (`problem`, `verified`, `vaultKey`)
  /// and the page's own fields. An older server sends fewer: `problem` missing reads `unknown` (never fine), and
  /// without the page's fields (`hasPage` false) nothing is offered, the page shows status only. feature: settings.backups
  public struct BackupSummary: Hashable, Sendable {
    /// What the page says first; nil: none. A value this app does not know reads `unknown`.
    public enum Problem: String, Sendable, CaseIterable {
      case notSetUp = "not_set_up", failed, restoreFailed = "restore_failed", notVerified = "not_verified", outOfDate = "out_of_date", unknown
    }
    /// How the last backup ended: `partial` backed up without a fresh snapshot of the memory (it was busy).
    public enum LastResult: String, Sendable, CaseIterable { case ok, partial, failed }
    /// The newest snapshot a restore test proved.
    public struct Verified: Hashable, Sendable {
      public var at: TimeInterval
      /// The snapshot's own time, as the server writes it (ISO 8601); nil when it has none.
      public var snapshotAt: String?
      public init(at: TimeInterval, snapshotAt: String?) { self.at = at; self.snapshotAt = snapshotAt }
    }
    /// The key that opens the saved logins: kept here for the page that shows it later (the vault key).
    public struct VaultKey: Hashable, Sendable {
      public enum State: String, Sendable { case ok, lost, unknown }
      public var state: State
      public var lostAt: TimeInterval?
      public var inBackup: Bool?
      public var exported: Bool
      public init(state: State, lostAt: TimeInterval? = nil, inBackup: Bool? = nil, exported: Bool = false) {
        self.state = state; self.lostAt = lostAt; self.inBackup = inBackup; self.exported = exported
      }
    }
    /// The last restore test; `at` nil: it failed with no time recorded.
    public struct Restore: Hashable, Sendable {
      public var at: TimeInterval?
      public var ok: Bool
      public init(at: TimeInterval?, ok: Bool) { self.at = at; self.ok = ok }
    }
    /// The second copy's state: fixed states only, never the copying tool's own text.
    public enum MirrorState: String, Sendable, CaseIterable { case ok, new, refused, unchecked }
    public struct Mirror: Hashable, Sendable {
      /// nil: not checked yet (or a state this app does not know).
      public var state: MirrorState?
      public var lastOk: TimeInterval?
      public var lastFailed: Bool
      public init(state: MirrorState?, lastOk: TimeInterval? = nil, lastFailed: Bool = false) { self.state = state; self.lastOk = lastOk; self.lastFailed = lastFailed }
    }
    public enum KeyProblem: String, Sendable, CaseIterable { case noKey = "no_key", unreadable, notText = "not_text" }
    /// Where the backups go (`destination`): S3-compatible storage, a folder on the server's own disk, or a place made by
    /// hand on the server's command line.
    public enum Destination: Hashable, Sendable {
      public enum Provider: String, Sendable, CaseIterable { case hetzner, digitalocean, aws, other }
      /// [host] a bare host name, [bucket] a bucket's name, both as the server sends them.
      case s3(provider: Provider, host: String, bucket: String)
      case disk
      /// [label] what the server can tell of the place (e.g. "Dropbox"), trimmed; nil when it sends none or only blanks.
      case remote(label: String?)
      /// A Hetzner Storage Box the setup page made by itself; [host] its bare host name.
      case storageBox(host: String)

      /// `destination`'s value; nil for null and for a kind this app does not know.
      init?(_ d: J) {
        switch d["kind"].string {
        case "s3": self = .s3(provider: Provider(rawValue: d["provider"].string) ?? .other, host: d["host"].string, bucket: d["bucket"].string)
        case "disk": self = .disk
        case "remote":
          let label = d["label"].string.trimmingCharacters(in: .whitespacesAndNewlines)
          self = .remote(label: label.isEmpty ? nil : label)
        case "storagebox": self = .storageBox(host: d["host"].string)
        default: return nil
        }
      }
    }

    /// Always false from the server now (older apps read it); `keyConfirmed` is the one that counts.
    public var keyExported: Bool
    public var offServer: Bool
    public var last: Extension.AtOk?
    /// `last.result`; nil from a server that does not send it (then `last.ok` says worked or failed).
    public var lastResult: LastResult?
    public var verified: Verified?
    public var problem: Problem?
    public var vaultKey: VaultKey?
    /// Whether the server sends the page's fields below (an older server does not: status only).
    public var hasPage: Bool
    /// nil: no restore test recorded (not "none run").
    public var restore: Restore?
    /// nil: no second copy is set up.
    public var mirror: Mirror?
    /// Set while a backup or its restore test runs; `since` nil when the start is not known.
    public var running: Running?
    public var canBackUpNow: Bool
    /// No manual start before this (one an hour).
    public var backUpNowAfter: TimeInterval?
    public var canConfirmKey: Bool
    public var keyProblem: KeyProblem?
    public var keyConfirmed: Bool
    public var keyConfirmedAt: TimeInterval?
    /// Whether the server says where backups go (an older one does not, nor does a kind this app does not know: then
    /// neither the place nor its change is shown).
    public var sendsDestination: Bool
    /// nil while `sendsDestination`: no place is set, backups are off.
    public var destination: Destination?
    /// The server takes the signed change `backup.destination`.
    public var canChangeDestination: Bool
    /// The copies of the backup, his own add-ons (BackupCopies.swift); nil from an older server (no Copies section).
    public var copies: [BackupCopy]?
    /// "Add a copy" is offered (fewer than four), with these places.
    public var canAddCopy: Bool
    public var copyKinds: [CopyKind]

    public struct Running: Hashable, Sendable {
      public var since: TimeInterval?
      public init(since: TimeInterval?) { self.since = since }
    }

    public init(keyExported: Bool = false, offServer: Bool, last: Extension.AtOk?, lastResult: LastResult? = nil, verified: Verified? = nil,
                problem: Problem? = .unknown, vaultKey: VaultKey? = nil, hasPage: Bool = false, restore: Restore? = nil, mirror: Mirror? = nil,
                running: Running? = nil, canBackUpNow: Bool = false, backUpNowAfter: TimeInterval? = nil, canConfirmKey: Bool = false,
                keyProblem: KeyProblem? = nil, keyConfirmed: Bool = false, keyConfirmedAt: TimeInterval? = nil,
                sendsDestination: Bool = false, destination: Destination? = nil, canChangeDestination: Bool = false, copies: [BackupCopy]? = nil,
                canAddCopy: Bool = false, copyKinds: [CopyKind] = []) {
      self.keyExported = keyExported; self.offServer = offServer; self.last = last; self.lastResult = lastResult; self.verified = verified
      self.problem = problem; self.vaultKey = vaultKey; self.hasPage = hasPage; self.restore = restore; self.mirror = mirror; self.running = running
      self.canBackUpNow = canBackUpNow; self.backUpNowAfter = backUpNowAfter; self.canConfirmKey = canConfirmKey; self.keyProblem = keyProblem
      self.keyConfirmed = keyConfirmed; self.keyConfirmedAt = keyConfirmedAt
      self.sendsDestination = sendsDestination; self.destination = destination; self.canChangeDestination = sendsDestination && canChangeDestination
      self.copies = copies; self.canAddCopy = canAddCopy; self.copyKinds = copyKinds
    }

    /// GET /api/v1/connect's `backup`; nil when it is not an object.
    internal init?(_ b: J) {
      guard let o = b.v as? [String: Any] else { return nil }
      let l = b["last"]
      // `problem` missing (a server before the backup proof) or not one this app knows: unknown, never fine.
      let problem: Problem? = !o.keys.contains("problem") ? .unknown : b["problem"].exists ? Problem(rawValue: b["problem"].string) ?? .unknown : nil
      let v = b["verified"], k = b["vaultKey"], r = b["restore"], m = b["mirror"], d = b["destination"]
      // Sent as null (no place yet) or as a kind this app knows; a kind it does not know reads as not sent.
      let place = Destination(d)
      let sendsDestination = o.keys.contains("destination") && (!d.exists || place != nil)
      let copies = Self.copies(b)
      self.init(keyExported: b["keyExported"].bool ?? false, offServer: b["offServer"].bool ?? false,
                last: l["at"].double.map { Extension.AtOk(at: $0, ok: l["ok"].bool ?? false) },
                lastResult: l["at"].exists ? LastResult(rawValue: l["result"].string) : nil,
                verified: v["at"].double.map { Verified(at: $0, snapshotAt: v["snapshotAt"].str) },
                problem: problem,
                vaultKey: k.v is [String: Any] ? VaultKey(state: VaultKey.State(rawValue: k["state"].string) ?? .unknown, lostAt: k["lostAt"].double,
                                                         inBackup: k["inBackup"].bool, exported: k["exported"].bool ?? false) : nil,
                hasPage: o.keys.contains("canBackUpNow") || o.keys.contains("canConfirmKey"),
                restore: r.v is [String: Any] ? Restore(at: r["at"].double, ok: r["ok"].bool ?? false) : nil,
                mirror: m.v is [String: Any] ? Mirror(state: MirrorState(rawValue: m["state"].string), lastOk: m["lastOk"].double,
                                                      lastFailed: m["lastFailed"].bool ?? false) : nil,
                running: b["running"].v is [String: Any] ? Running(since: b["running"]["since"].double) : nil,
                canBackUpNow: b["canBackUpNow"].bool ?? false, backUpNowAfter: b["backUpNowAfter"].double,
                canConfirmKey: b["canConfirmKey"].bool ?? false, keyProblem: KeyProblem(rawValue: b["keyProblem"].string),
                keyConfirmed: b["keyConfirmed"].bool ?? false, keyConfirmedAt: b["keyConfirmedAt"].double,
                sendsDestination: sendsDestination, destination: place, canChangeDestination: b["canChangeDestination"].bool ?? false,
                copies: copies.copies, canAddCopy: copies.canAdd, copyKinds: copies.kinds)
    }
  }
}
