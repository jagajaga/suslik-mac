// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// The key sheet's steps (KeySheetFlow): the signed export shows the key to this device once, "I've saved it" drops it
/// and asks for three groups, the signed confirmation sends them beside the payload; a late or second answer is thrown
/// away, and nothing but the flow holds the key while it is shown. The key here is the demo's invented one.
/// feature: settings.backups
@MainActor @Suite struct KeySheetFlowTests {
  static func flow(_ state: DemoBackupState = .keyNotConfirmed, pick: [Int] = [2, 5, 8]) async -> (KeySheetFlow, DemoBackend) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoBackups(state)
    let secrets = SecretsModel(backend: demo, signer: DemoSigner(), pollEvery: 0.01, pollFor: 5)
    return (KeySheetFlow(spec: .backup, secrets: secrets, demoSetUpCode: DemoSecrets.code, pick: { _ in pick }), demo)
  }

  @Test func showsTheKeyOnceThenConfirmsIt() async throws {
    let (f, demo) = await Self.flow()
    await f.start()
    #expect(f.step == .showing && f.problem == nil)
    let groups = try #require(f.key?.groups)
    #expect(groups.count == 8 && groups.allSatisfy { $0.count == 8 } && groups.joined() == DemoBackups.key)
    // The key is the flow's alone: not in the secrets model (its status, its overview).
    #expect(!SecretsModelTests.strings(in: f.secrets).contains { $0.contains(groups[1]) })
    f.saved()
    #expect(f.step == .confirming && f.key == nil && f.asked == [2, 5, 8])
    #expect(await f.confirm([2: groups[1], 5: groups[4], 8: groups[7]]))
    #expect(f.step == .confirmed)
    let m = BackupsModel(backend: demo)
    await m.load()
    #expect(m.summary?.keyConfirmed == true && m.page.key?.status.hasPrefix("Confirmed on ") == true)
  }

  @Test func wrongGroupsAreRefusedInPlainWords() async throws {
    let (f, _) = await Self.flow()
    await f.start()
    f.saved()
    #expect(!(await f.confirm([2: "aaaaaaaa", 5: "bbbbbbbb", 8: "cccccccc"])))
    #expect(f.step == .confirming && f.problem == "Those groups don't match the backup key. Check your copy and try again.")
  }

  /// The groups go beside the signed payload as JSON text, never inside it.
  @Test func theTypedGroupsGoBesideThePayload() async throws {
    let signer = TestSigner()
    let backend = SecretsModelTests().enrolled(signer)
    let secrets = SecretsModel(backend: backend, signer: signer, pollEvery: 0.01, pollFor: 5)
    backend.answers = [.success(Data(#"{"id":"x","state":"done","ok":true,"message":"This is your backup key.","key":"Demo4Kq7NotRealXv9Lp2Tsw"}"#.utf8))]
    let f = KeySheetFlow(spec: .backup, secrets: secrets, pick: { _ in [1, 2, 3] })
    await f.start()
    #expect(f.key?.groups == ["Demo4Kq7", "NotRealX", "v9Lp2Tsw"])
    f.saved()
    #expect(await f.confirm([1: "Demo4Kq7", 2: "NotRealX", 3: "v9Lp2Tsw"]))
    let export = try #require(backend.sent.first?.payload), confirm = try #require(backend.sent.last?.payload)
    #expect(export.contains(#""op":"backup.key.export""#) && export.contains(#""args":{}"#))
    #expect(confirm.contains(#""op":"backup.key.confirm""#) && confirm.contains(#""args":{}"#) && !confirm.contains("Demo4Kq7"))
    #expect(backend.secrets.last == #"{"1":"Demo4Kq7","2":"NotRealX","3":"v9Lp2Tsw"}"#)
  }

  /// Closed while the server was still answering: the key that comes after is never shown.
  @Test func aLateAnswerIsThrownAway() async throws {
    let signer = TestSigner()
    let backend = SecretsModelTests().enrolled(signer)
    let secrets = SecretsModel(backend: backend, signer: signer, pollEvery: 0.05, pollFor: 5)
    backend.answers = [.success(Data(#"{"id":"x","state":"waiting"}"#.utf8))]
    backend.states = [Data(#"{"id":"x","state":"waiting"}"#.utf8), Data(#"{"id":"x","state":"done","ok":true,"message":"m","key":"Demo4Kq7NotRealX"}"#.utf8)]
    let f = KeySheetFlow(spec: .backup, secrets: secrets)
    let run = Task { await f.start() }
    try await Task.sleep(nanoseconds: 20_000_000)
    f.close()
    await run.value
    #expect(f.key == nil && f.step != .showing)
  }

  /// A second answer (a poll after the key was shown) is not shown either: the key shown is the first, and dropping it
  /// keeps it dropped.
  @Test func aSecondAnswerIsThrownAway() async throws {
    let (f, _) = await Self.flow()
    await f.start()
    #expect(f.step == .showing)
    await f.start()   // a second ask while one is shown changes nothing
    #expect(f.step == .showing && f.key != nil)
    f.saved()
    #expect(f.key == nil)
  }

  @Test func aScreenshotHidesTheKey() async throws {
    let (f, _) = await Self.flow()
    await f.start()
    f.screenshotTaken()
    #expect(f.key == nil && f.hiddenAfterScreenshot && f.step == .showing)
    f.saved()
    #expect(f.step == .confirming && f.asked == [2, 5, 8])
  }

  @Test func refusalsUseFixedSentences() async throws {
    let (f, _) = await Self.flow(.keyUnreadable)
    await f.start()
    #expect(f.key == nil && f.problem == "The backup key can't be read on the server just now.")
  }

  @Test func closingDropsTheKey() async throws {
    let (f, _) = await Self.flow()
    await f.start()
    #expect(f.key != nil)
    f.copied = true
    f.close()
    #expect(f.key == nil && !f.copied)
  }
}
