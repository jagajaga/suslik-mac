import CryptoKit
import Foundation
import Observation

// feature: settings.backups
/// Settings ▸ Backups ▸ Change where backups go (or Set up backups): the three kinds of storage the form offers, the
/// rules its fields keep before anything is sent (the server checks them again), and the signed change
/// `backup.destination`. The secret key goes beside the signed payload, which holds only its SHA-256, as a connector's
/// pasted token does (`connector.approve`); it is never kept: the field is emptied as it is sent.
public enum BackupStorage: String, CaseIterable, Sendable, Identifiable {
  case hetzner, digitalocean, other

  public var id: String { rawValue }

  /// A location (Hetzner) or a region (DigitalOcean): its code, which is part of the host, and its name.
  public struct Place: Hashable, Sendable, Identifiable {
    public let code: String
    public let name: String
    public var id: String { code }
    /// "Falkenstein (fsn1)".
    public var label: String { "\(name) (\(code))" }
  }

  public var title: String {
    switch self {
    case .hetzner: String(localized: "Hetzner Object Storage")
    case .digitalocean: String(localized: "DigitalOcean Spaces")
    case .other: String(localized: "Another S3-compatible storage")
    }
  }

  /// Where the storage keeps the bucket; empty for another storage (its host is typed).
  public var places: [Place] {
    switch self {
    case .hetzner:
      [Place(code: "fsn1", name: String(localized: "Falkenstein")), Place(code: "nbg1", name: String(localized: "Nuremberg")),
       Place(code: "hel1", name: String(localized: "Helsinki"))]
    case .digitalocean:
      [Place(code: "nyc3", name: String(localized: "New York")), Place(code: "sfo2", name: String(localized: "San Francisco")),
       Place(code: "sfo3", name: String(localized: "San Francisco")), Place(code: "ams3", name: String(localized: "Amsterdam")),
       Place(code: "fra1", name: String(localized: "Frankfurt")), Place(code: "lon1", name: String(localized: "London")),
       Place(code: "tor1", name: String(localized: "Toronto")), Place(code: "sgp1", name: String(localized: "Singapore")),
       Place(code: "blr1", name: String(localized: "Bangalore")), Place(code: "syd1", name: String(localized: "Sydney")),
       Place(code: "atl1", name: String(localized: "Atlanta")), Place(code: "ric1", name: String(localized: "Richmond"))]
    case .other: []
    }
  }

  /// The host of [place]'s storage.
  public func host(_ place: String) -> String? {
    switch self {
    case .hetzner: "\(place).your-objectstorage.com"
    case .digitalocean: "\(place).digitaloceanspaces.com"
    case .other: nil
    }
  }

  /// Where the keys are made, in the storage's own words.
  public var help: String? {
    switch self {
    case .hetzner: String(localized: "In the Hetzner Console open your project, then Security ▸ S3 Credentials ▸ Generate credentials. Copy both keys: Hetzner shows the secret only once.")
    case .digitalocean: String(localized: "In DigitalOcean open Spaces Object Storage ▸ Access Keys ▸ Create Access Key, choose Full Access, and copy both keys.")
    case .other: nil
    }
  }

  /// The page the help starts on.
  public var link: URL? {
    switch self {
    case .hetzner: URL(string: "https://console.hetzner.com/projects")
    case .digitalocean: URL(string: "https://cloud.digitalocean.com/spaces/access_keys")
    case .other: nil
    }
  }

  public var linkTitle: String? {
    switch self {
    case .hetzner: String(localized: "Open the Hetzner Console")
    case .digitalocean: String(localized: "Open DigitalOcean")
    case .other: nil
    }
  }

  /// What it costs.
  public var price: String? {
    switch self {
    case .hetzner: String(localized: "Hetzner bills Object Storage by the hour, at most about €6.50 a month plus VAT, while a bucket exists.")
    case .digitalocean: String(localized: "DigitalOcean charges for Spaces from $5 a month.")
    case .other: nil
    }
  }

  /// A storage's name on the Backups page: another storage is named by its host.
  public static func name(_ p: Extensions.BackupSummary.Destination.Provider, host: String?) -> String {
    switch p {
    case .hetzner: BackupStorage.hetzner.title
    case .digitalocean: BackupStorage.digitalocean.title
    case .aws: String(localized: "Amazon S3")
    case .other: host ?? BackupStorage.other.title
    }
  }

  // MARK: the fields' rules (the server checks them again)

  static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: pattern, options: .regularExpression) != nil }
  static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// A bare host name with a dot.
  public static func isHost(_ s: String) -> Bool { matches(s, "^[a-z0-9.-]{3,253}$") && s.contains(".") }

  /// The host to sign, from what was typed: `host`, `https://host` or `https://host/`; nil for anything else (http,
  /// a port, a path).
  public static func endpoint(_ typed: String) -> String? {
    var s = trimmed(typed).lowercased()
    if s.hasPrefix("https://") { s.removeFirst("https://".count) }
    if s.hasSuffix("/") { s.removeLast() }
    return isHost(s) ? s : nil
  }

  /// A bucket's name: empty (Suslik makes one) or 3 to 63 lowercase letters, digits, dots and hyphens.
  public static func isBucket(_ s: String) -> Bool { s.isEmpty || matches(s, "^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$") }
  public static func isAccessKey(_ s: String) -> Bool { matches(s, "^[A-Za-z0-9_.:/+=-]{4,256}$") }
  public static func isSecretKey(_ s: String) -> Bool { matches(s, "^[A-Za-z0-9_.:/+=-]{8,512}$") }

  /// The signed change: the host, the bucket (empty: Suslik makes one), the access key and the secret key's SHA-256;
  /// the secret key itself goes beside the payload.
  public static func change(endpoint: String, bucket: String, accessKey: String, secret: String) -> SecretChange {
    SecretChange("backup.destination", ["endpoint": endpoint, "bucket": bucket, "accessKey": accessKey, "secretHash": SecretChange.hash(secret)],
                 reason: String(localized: "change where backups go"), secret: secret)
  }
}

/// The form of Change where backups go: the storage chosen, its fields, the signed change and its answer. The secret
/// key lives in `secret` until it is sent (or the form closes), then is emptied: a refusal keeps every field but that.
@MainActor @Observable
public final class BackupDestinationFlow {
  public var storage: BackupStorage = .hetzner
  public var hetznerPlace = "fsn1"
  public var spacesPlace = "nyc3"
  /// Hetzner and DigitalOcean: a bucket of his own instead of one Suslik makes.
  public var ownBucket = false
  /// Another storage's host.
  public var endpoint = ""
  public var bucket = ""
  public var accessKey = ""
  public let secret = SecretEntry()
  /// The answer that the server took it (its own sentence).
  public private(set) var done: String?
  /// Why not, in the server's words (or this app's, when nothing was sent).
  public private(set) var problem: String?
  /// No place yet: the form sets backups up.
  public let first: Bool
  public let changes: ConnectorChanges

  public init(first: Bool, changes: ConnectorChanges) { self.first = first; self.changes = changes }

  public var title: String { first ? String(localized: "Set up backups") : String(localized: "Where backups go") }
  public var working: Bool { changes.working }
  /// This device must be set up for signed changes first (its authenticator code).
  public var settingUp: Bool { changes.step == .setUpMac }
  /// The bucket field is shown: another storage always needs one.
  public var asksBucket: Bool { storage == .other || ownBucket }

  /// The host to sign; nil while the typed one breaks the rule.
  public var resolvedEndpoint: String? {
    switch storage {
    case .hetzner: storage.host(hetznerPlace)
    case .digitalocean: storage.host(spacesPlace)
    case .other: BackupStorage.endpoint(endpoint)
    }
  }

  /// The bucket to sign: empty when Suslik makes one; nil while the typed one breaks the rule (or is missing).
  public var resolvedBucket: String? {
    guard asksBucket else { return "" }
    let b = BackupStorage.trimmed(bucket)
    return b.isEmpty || !BackupStorage.isBucket(b) ? nil : b
  }

  // What is wrong with a field, once something is typed in it.
  public var endpointHint: String? {
    storage == .other && !BackupStorage.trimmed(endpoint).isEmpty && resolvedEndpoint == nil
      ? String(localized: "Type the host name only, such as s3.example.com: no http://, port or path.") : nil
  }
  public var bucketHint: String? {
    asksBucket && !BackupStorage.isBucket(BackupStorage.trimmed(bucket))
      ? String(localized: "3 to 63 lowercase letters, digits, dots and hyphens, starting and ending with a letter or digit.") : nil
  }
  public var accessKeyHint: String? {
    let k = BackupStorage.trimmed(accessKey)
    return !k.isEmpty && !BackupStorage.isAccessKey(k) ? String(localized: "That doesn't look like an access key. Copy it again.") : nil
  }
  public var secretHint: String? {
    let k = BackupStorage.trimmed(secret.value)
    return !k.isEmpty && !BackupStorage.isSecretKey(k) ? String(localized: "That doesn't look like a secret key. Copy it again.") : nil
  }

  public var canSend: Bool {
    !working && done == nil && resolvedEndpoint != nil && resolvedBucket != nil
      && BackupStorage.isAccessKey(BackupStorage.trimmed(accessKey)) && BackupStorage.isSecretKey(BackupStorage.trimmed(secret.value))
  }

  /// Check and save: signed on this device, the secret key beside it, and the field emptied first. True when the
  /// server took it.
  @discardableResult
  public func send() async -> Bool {
    guard canSend, let endpoint = resolvedEndpoint, let bucket = resolvedBucket else { return false }
    let key = BackupStorage.trimmed(secret.value)
    secret.clear()
    problem = nil
    let ok = await changes.send(BackupStorage.change(endpoint: endpoint, bucket: bucket, accessKey: BackupStorage.trimmed(accessKey), secret: key))
    answered(ok)
    return ok
  }

  /// This device set up with his authenticator's code, then the change that waited for it.
  @discardableResult
  public func setUp(code: String, name: String) async -> Bool {
    problem = nil
    let ok = await changes.setUpMac(code: code, name: name)
    answered(ok)
    return ok
  }

  private func answered(_ ok: Bool) {
    if ok {
      let m = changes.secrets.status?.message ?? ""
      // The server's own sentence (where they go now, and its first backup there); this app adds nothing it does not know.
      done = m.isEmpty ? String(localized: "Saved.") : PlainText.flow(m)
    } else if !settingUp || changes.problem != nil {
      problem = Self.words(changes.problem)
    }
  }

  /// A refusal: the server's message as it gave it.
  static func words(_ p: ConnectorChanges.Problem?) -> String {
    switch p {
    case .notConfirmed?: String(localized: "Not changed: it was not confirmed. Try again.")
    case .stale(let m)?, .signAgain(let m)?: m
    case .refused(let m)?: m.isEmpty ? String(localized: "Your server did not take it. Try again.") : PlainText.flow(m)
    case nil: String(localized: "Your server did not take it. Try again.")
    }
  }

  /// The form went away: the secret key, and a change waiting for this device to be set up, are dropped.
  public func close() {
    secret.clear()
    changes.close()
  }

  // MARK: the captures

  /// The pictures of the form (the demo only, invented keys): `hetzner`, `digitalocean` and `other` filled in,
  /// `checking` and `error` filled in to be sent (the demo refuses the access key "wrong").
  public static let pictures = ["hetzner", "digitalocean", "other", "checking", "error"]

  /// Fills the form for the picture [name]; true when the picture is of it sent.
  @discardableResult
  public func fillForPicture(_ name: String) -> Bool {
    storage = name == "digitalocean" ? .digitalocean : name == "other" ? .other : .hetzner
    spacesPlace = "fra1"
    if storage == .other { endpoint = "s3.example.com"; bucket = "suslik-backups" }
    accessKey = name == "error" ? "wrong" : "demo-access-key"
    secret.value = "demo-secret-not-real"
    return name == "checking" || name == "error"
  }
}

extension SecretChange {
  /// What the signed payload holds of a value sent beside it: the lowercase hex SHA-256 of its UTF-8 bytes.
  public static func hash(_ secret: String) -> String { SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined() }
}
