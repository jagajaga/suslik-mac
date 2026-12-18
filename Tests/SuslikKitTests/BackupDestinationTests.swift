// SPDX-License-Identifier: GPL-2.0-or-later
import CryptoKit
import Foundation
import Testing
@testable import SuslikKit

/// Where backups go (Settings ▸ Backups), on invented data: the summary's `destination` and `canChangeDestination` read
/// as sent (an older server without them: no row and no button), the page's words for each place, the form's rules
/// (the scheme stripped, the bucket's and the keys' shapes), the signed change `backup.destination` (the secret key
/// beside the payload, never inside it, its SHA-256 inside), and the demo server's answers. feature: settings.backups
@MainActor @Suite struct BackupDestinationTests {
  typealias S = Extensions.BackupSummary

  static func summary(_ extra: [String: Any]) throws -> S {
    var j: [String: Any] = ["keyExported": false, "offServer": true, "last": NSNull(), "verified": NSNull(), "problem": NSNull(),
                            "canBackUpNow": true, "canConfirmKey": true]
    j.merge(extra) { $1 }
    return try #require(S(J(j)))
  }

  static func page(_ extra: [String: Any]) throws -> BackupPage { BackupPage(try summary(extra)) }

  static let hetzner: [String: Any] = ["kind": "s3", "provider": "hetzner", "host": "fsn1.your-objectstorage.com", "bucket": "suslik-backup-k3j9x2m7qa"]

  // MARK: the summary and the page

  @Test func anOlderServerShowsNoPlaceAndNoChange() throws {
    let s = try Self.summary([:])
    #expect(!s.sendsDestination && s.destination == nil && !s.canChangeDestination)
    let p = BackupPage(s)
    #expect(p.destination == nil && p.changeDestination == nil)
    // Nor when only one of the two fields came: the change needs the place.
    #expect(try Self.page(["canChangeDestination": true]).changeDestination == nil)
    // A kind this app does not know reads as not sent: neither a wrong place nor "backups are off".
    let odd = try Self.summary(["destination": ["kind": "tape"], "canChangeDestination": true])
    #expect(!odd.sendsDestination && BackupPage(odd).destination == nil && BackupPage(odd).changeDestination == nil)
  }

  @Test func eachPlaceInWords() throws {
    let s3 = try Self.page(["destination": Self.hetzner, "canChangeDestination": true])
    #expect(s3.destination?.title == "Where backups go")
    #expect(s3.destination?.value == "Hetzner Object Storage, bucket suslik-backup-k3j9x2m7qa" && s3.destination?.detail == "fsn1.your-objectstorage.com")
    #expect(s3.changeDestination == "Change where backups go")
    func place(_ d: [String: Any]) throws -> BackupPage.Line? { try Self.page(["destination": d, "canChangeDestination": true]).destination }
    #expect(try place(["kind": "s3", "provider": "digitalocean", "host": "fra1.digitaloceanspaces.com", "bucket": "b-1"])?.value == "DigitalOcean Spaces, bucket b-1")
    #expect(try place(["kind": "s3", "provider": "aws", "host": "s3.eu-west-1.amazonaws.com", "bucket": "b-1"])?.value == "Amazon S3, bucket b-1")
    // Another storage is named by its host; a provider this app does not know reads as another storage.
    #expect(try place(["kind": "s3", "provider": "other", "host": "s3.example.com", "bucket": "b-1"])?.value == "s3.example.com, bucket b-1")
    #expect(try place(["kind": "s3", "provider": "wasabi", "host": "s3.example.com", "bucket": "b-1"])?.value == "s3.example.com, bucket b-1")
    let disk = try place(["kind": "disk"])
    #expect(disk?.value == "This server's own disk" && disk?.detail == "Protects against mistakes, not against losing the server.")
    #expect(try place(["kind": "remote"])?.value == "A place set up on the server's command line")
    let box = try place(["kind": "storagebox", "host": "u123456.your-storagebox.de"])
    #expect(box?.value == "Hetzner Storage Box" && box?.detail == "u123456.your-storagebox.de")
    #expect(try place(["kind": "storagebox", "host": "u1:pw@u123456.your-storagebox.de"])?.detail == nil, "only a bare host")
    // No place: backups are off, and the button sets them up.
    let none = try Self.page(["destination": NSNull(), "canChangeDestination": true])
    #expect(none.destination?.value == "Nowhere yet: backups are off." && none.destination?.tone == .warn)
    #expect(none.changeDestination == "Set up backups")
    // A server that can't change it shows the place without the button.
    let fixed = try Self.page(["destination": Self.hetzner, "canChangeDestination": false])
    #expect(fixed.destination != nil && fixed.changeDestination == nil)
  }

  /// Only a bare host is shown: an address with a login, a scheme or a path is not.
  @Test func onlyABareHostIsShown() throws {
    for host in ["https://user:pw@fsn1.your-objectstorage.com", "fsn1.your-objectstorage.com/path", "user@s3.example.com"] {
      let l = try #require(try Self.page(["destination": ["kind": "s3", "provider": "other", "host": host, "bucket": "b-1"]]).destination)
      #expect(!(l.value + (l.detail ?? "")).contains("@") && !(l.value + (l.detail ?? "")).contains("/"), "\(host)")
      #expect(l.value == "Another S3-compatible storage, bucket b-1" && l.detail == nil)
    }
  }

  // MARK: the fields' rules

  @Test func theEndpointLosesItsSchemeAndSlash() {
    #expect(BackupStorage.endpoint("s3.example.com") == "s3.example.com")
    #expect(BackupStorage.endpoint("https://s3.example.com") == "s3.example.com")
    #expect(BackupStorage.endpoint("https://s3.example.com/") == "s3.example.com")
    #expect(BackupStorage.endpoint("  HTTPS://S3.Example.com/ ") == "s3.example.com")
    for wrong in ["http://s3.example.com", "s3.example.com:9000", "https://s3.example.com/bucket", "localhost", "ab", "s3 example.com",
                  "https://user:pw@s3.example.com", "", "https://", "s3_example.com"] {
      #expect(BackupStorage.endpoint(wrong) == nil, "\(wrong)")
    }
    #expect(BackupStorage.endpoint(String(repeating: "a", count: 250) + ".com") == nil, "254 characters")
    #expect(BackupStorage.endpoint(String(repeating: "a", count: 249) + ".com") != nil, "253 characters")
    #expect(BackupStorage.hetzner.host("nbg1") == "nbg1.your-objectstorage.com" && BackupStorage.digitalocean.host("ams3") == "ams3.digitaloceanspaces.com")
    #expect(BackupStorage.hetzner.places.map(\.code) == ["fsn1", "nbg1", "hel1"])
    #expect(BackupStorage.digitalocean.places.map(\.code) == ["nyc3", "sfo2", "sfo3", "ams3", "fra1", "lon1", "tor1", "sgp1", "blr1", "syd1", "atl1", "ric1"])
  }

  @Test func theBucketRule() {
    for ok in ["", "abc", "suslik-backup-k3j9x2m7qa", "a.b-c", "0ab", String(repeating: "a", count: 63)] { #expect(BackupStorage.isBucket(ok), "\(ok)") }
    for wrong in ["ab", "Abc", "-abc", "abc-", ".abc", "abc.", "a_b", "a b", String(repeating: "a", count: 64)] {
      #expect(!BackupStorage.isBucket(wrong), "\(wrong)")
    }
  }

  @Test func theKeysCharacters() {
    #expect(BackupStorage.isAccessKey("AKIA_x.y:z/+=-") && BackupStorage.isAccessKey("abcd") && !BackupStorage.isAccessKey("abc"))
    #expect(!BackupStorage.isAccessKey("ab cd") && !BackupStorage.isAccessKey("abcd!") && !BackupStorage.isAccessKey("ключ1234"))
    #expect(BackupStorage.isAccessKey(String(repeating: "a", count: 256)) && !BackupStorage.isAccessKey(String(repeating: "a", count: 257)))
    #expect(BackupStorage.isSecretKey("12345678") && !BackupStorage.isSecretKey("1234567") && !BackupStorage.isSecretKey("1234567\""))
    #expect(BackupStorage.isSecretKey(String(repeating: "a", count: 512)) && !BackupStorage.isSecretKey(String(repeating: "a", count: 513)))
  }

  static func flow(_ backend: SectionsBackend, signer: SecretsSigner, code: String? = nil) -> BackupDestinationFlow {
    BackupDestinationFlow(first: false, changes: ConnectorChanges(secrets: SecretsModel(backend: backend, signer: signer, pollEvery: 0.01, pollFor: 5),
                                                                  demoSetUpCode: code))
  }

  @Test func theFormAsksForWhatItsStorageNeeds() {
    let f = Self.flow(DemoBackend(wordDelay: 0), signer: DemoSigner())
    #expect(f.title == "Where backups go" && !f.asksBucket && f.resolvedBucket == "" && f.resolvedEndpoint == "fsn1.your-objectstorage.com")
    #expect(BackupDestinationFlow(first: true, changes: f.changes).title == "Set up backups")
    f.accessKey = " AKIAEXAMPLE "
    f.secret.value = "secret-value-1"
    #expect(f.canSend, "spaces around a pasted key are trimmed")
    f.ownBucket = true
    #expect(f.resolvedBucket == nil && !f.canSend, "a bucket of his own must be named")
    f.bucket = "My_Bucket"
    #expect(f.bucketHint != nil && !f.canSend)
    f.bucket = "my-bucket"
    #expect(f.bucketHint == nil && f.canSend && f.resolvedBucket == "my-bucket")
    f.storage = .digitalocean
    f.spacesPlace = "sgp1"
    #expect(f.resolvedEndpoint == "sgp1.digitaloceanspaces.com")
    f.storage = .other
    #expect(f.asksBucket && f.resolvedEndpoint == nil && !f.canSend && f.endpointHint == nil, "nothing typed: no hint yet")
    f.endpoint = "http://s3.example.com"
    #expect(f.endpointHint != nil && !f.canSend)
    f.endpoint = "https://s3.example.com/"
    #expect(f.resolvedEndpoint == "s3.example.com" && f.canSend)
    f.ownBucket = false
    f.bucket = ""
    #expect(!f.canSend, "another storage always needs its bucket")
    f.bucket = "b-1"
    f.accessKey = "a b"
    #expect(f.accessKeyHint != nil && !f.canSend)
    f.accessKey = "abcd"
    f.secret.value = "short"
    #expect(f.secretHint != nil && !f.canSend)
  }

  // MARK: the signed change

  /// The secret key goes beside the signed payload; the payload holds its SHA-256, and the field is emptied as it is sent.
  @Test func theSecretGoesBesideThePayload() async throws {
    let signer = TestSigner()
    let backend = SecretsModelTests().enrolled(signer)
    backend.answers = [.success(Data(#"{"id":"x","state":"done","ok":true,"message":"Backups now go to s3.example.com, bucket b-1. The first backup there has started."}"#.utf8))]
    let f = Self.flow(backend, signer: signer)
    f.storage = .other
    f.endpoint = "https://s3.example.com/"
    f.bucket = "b-1"
    f.accessKey = "AKIAEXAMPLE"
    let secret = "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY"
    f.secret.value = " \(secret) "
    #expect(await f.send())
    #expect(f.secret.value.isEmpty, "never kept after sending")
    #expect(f.done == "Backups now go to s3.example.com, bucket b-1. The first backup there has started." && f.problem == nil)
    let sent = try #require(backend.sent.first?.payload)
    #expect(!sent.contains(secret) && !sent.contains("wJalrXUtnFEMI"), "the secret is never inside the payload")
    let p = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
    #expect(p["op"] as? String == "backup.destination")
    let args = try #require(p["args"] as? [String: String])
    let hash = SHA256.hash(data: Data(secret.utf8)).map { String(format: "%02x", $0) }.joined()
    #expect(args == ["endpoint": "s3.example.com", "bucket": "b-1", "accessKey": "AKIAEXAMPLE", "secretHash": hash])
    #expect(backend.secrets.last == secret, "the trimmed secret, beside the payload")
    #expect(backend.sent.first?.sig != nil, "signed")
  }

  /// A refusal shows the server's message as it gave it; every field stays but the secret key.
  @Test func aRefusalKeepsTheFieldsButTheSecret() async throws {
    let signer = TestSigner()
    let backend = SecretsModelTests().enrolled(signer)
    backend.answers = [.success(Data(#"{"id":"x","state":"done","ok":false,"code":"no_bucket","message":"The bucket b-1 does not exist."}"#.utf8))]
    let f = Self.flow(backend, signer: signer)
    f.storage = .other
    f.endpoint = "s3.example.com"
    f.bucket = "b-1"
    f.accessKey = "AKIAEXAMPLE"
    f.secret.value = "secret-value-1"
    #expect(!(await f.send()))
    #expect(f.problem == "The bucket b-1 does not exist." && f.done == nil)
    #expect(f.storage == .other && f.endpoint == "s3.example.com" && f.bucket == "b-1" && f.accessKey == "AKIAEXAMPLE" && f.secret.value.isEmpty)
    #expect(!f.canSend, "the secret key is typed again")
  }

  // MARK: the demo

  @Test func theDemoChecksAndAnswers() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoBackups(.working)
    await demo.demoBackupCheck(seconds: 0)
    // the first backup there runs for the whole test: its 6 s of the clock were over before a busy Mac asked again
    await demo.demoBackupRun(seconds: 3600)
    let m = BackupsModel(backend: demo)
    await m.load()
    #expect(m.page.destination?.value == "Hetzner Object Storage, bucket suslik-backup-k3j9x2m7qa" && m.page.changeDestination == "Change where backups go")
    // Refused: the demo's wrong access key.
    let f = Self.flow(demo, signer: DemoSigner(), code: DemoSecrets.code)
    f.accessKey = "wrong"
    f.secret.value = "demo-secret-not-real"
    #expect(!(await f.send()))
    #expect(f.problem == "The storage refused these keys. Check that you copied both keys, and that they may write to the bucket.")
    #expect(f.secret.value.isEmpty && f.accessKey == "wrong")
    // Taken: DigitalOcean in Frankfurt, a bucket Suslik makes, and the first backup there starts.
    f.storage = .digitalocean
    f.spacesPlace = "fra1"
    f.accessKey = "demo-access-key"
    f.secret.value = "demo-secret-not-real"
    #expect(await f.send())
    let done = try #require(f.done)
    #expect(done.range(of: #"^Backups now go to DigitalOcean Spaces, bucket suslik-backup-[a-z0-9]{10}\. The first backup there has started\.$"#,
                       options: .regularExpression) != nil, "\(done)")
    await m.load()
    #expect(m.page.destination?.value.hasPrefix("DigitalOcean Spaces, bucket suslik-backup-") == true)
    #expect(m.page.destination?.detail == "fra1.digitaloceanspaces.com" && m.summary?.running != nil)
    // A backup running now: the server says so.
    f.secret.value = "demo-secret-not-real"
    let again = Self.flow(demo, signer: DemoSigner(), code: DemoSecrets.code)
    again.accessKey = "demo-access-key"
    again.secret.value = "demo-secret-not-real"
    #expect(!(await again.send()) && again.problem == "A backup is running now. Try again when it has finished.")
  }

  /// From no place at all: the page offers Set up backups, and afterwards shows the place and a backup running.
  @Test func theDemoSetsBackupsUp() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoBackups(.notSetUp)
    await demo.demoBackupCheck(seconds: 0)
    await demo.demoBackupRun(seconds: 3600)
    let m = BackupsModel(backend: demo)
    await m.load()
    #expect(m.page.destination?.value == "Nowhere yet: backups are off." && m.page.changeDestination == "Set up backups")
    let f = Self.flow(demo, signer: DemoSigner(), code: DemoSecrets.code)
    f.storage = .other
    f.endpoint = "s3.example.com"
    f.bucket = "my-backups"
    f.accessKey = "demo-access-key"
    f.secret.value = "demo-secret-not-real"
    #expect(await f.send())
    #expect(f.done == "Backups now go to s3.example.com, bucket my-backups. The first backup there has started.")
    await m.load()
    #expect(m.page.destination?.value == "s3.example.com, bucket my-backups" && m.page.changeDestination == "Change where backups go")
    #expect(m.page.banner.kind != .notSetUp && m.summary?.running != nil)
  }

  /// The demo server checks what it is sent as the server does: a shape it refuses, a hash that doesn't match.
  @Test func theDemoRefusesWhatTheServerRefuses() async throws {
    var b = DemoBackups(state: .working)
    let ok: [String: Any] = ["endpoint": "s3.example.com", "bucket": "", "accessKey": "abcd"]
    #expect(b.changeDestination(ok.merging(["endpoint": "https://s3.example.com"]) { $1 }, secret: "12345678", 0).code == "bad_endpoint")
    #expect(b.changeDestination(ok.merging(["bucket": "B"]) { $1 }, secret: "12345678", 0).code == "bad_bucket")
    #expect(b.changeDestination(ok, secret: "1234", 0).code == "bad_keys")
    #expect(b.changeDestination(ok, secret: "12345678", 0).ok)
    // A payload whose hash is not the secret's is refused before it is checked.
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoBackupCheck(seconds: 0)
    let f = Self.flow(demo, signer: DemoSigner(), code: DemoSecrets.code)
    f.accessKey = "demo-access-key"
    f.secret.value = "demo-secret-not-real"
    let s = f.changes.secrets
    await s.load()
    _ = await s.enroll(code: DemoSecrets.code, name: "Mac · demo", reason: "")
    var c = BackupStorage.change(endpoint: "fsn1.your-objectstorage.com", bucket: "", accessKey: "demo-access-key", secret: "demo-secret-not-real")
    c.secret = "another-secret-value"
    #expect(await s.send(c) == .refused)
    #expect(s.status?.message == "The secret does not match the hash that was signed")
  }

  /// While the demo checks (a few seconds), the change reads as waiting; then its answer comes.
  @Test func theDemoCheckTakesItsTime() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoBackups(.working)
    await demo.demoBackupCheck(seconds: 0.3)
    let f = Self.flow(demo, signer: DemoSigner(), code: DemoSecrets.code)
    f.accessKey = "demo-access-key"
    f.secret.value = "demo-secret-not-real"
    let run = Task { await f.send() }
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(f.working && f.done == nil, "still checking")
    #expect(await run.value && f.done?.hasPrefix("Backups now go to Hetzner Object Storage, bucket suslik-backup-") == true)
  }
}
