import AppKit
import CoreImage
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

// feature: setup.local_mac
// feature: auth.pair

private struct MemoryVault: SecretVault {
  final class Box: @unchecked Sendable { var items: [String: Data] = [:]; let lock = NSLock() }
  let box = Box()
  func read(_ account: String) -> Data? { box.lock.lock(); defer { box.lock.unlock() }; return box.items[account] }
  func write(_ data: Data, account: String) -> Bool { box.lock.lock(); box.items[account] = data; box.lock.unlock(); return true }
  func delete(_ account: String) { box.lock.lock(); box.items[account] = nil; box.lock.unlock() }
}

private final class Frames: @unchecked Sendable { var all: [String: CGRect] = [:] }

private struct Probe<V: View>: View {
  let frames: Frames
  let view: V
  var body: some View {
    view.overlayPreferenceValue(SetupFramesKey.self) { anchors in
      GeometryReader { p in
        let _ = { frames.all = anchors.mapValues { p[$0] } }()
        Color.clear
      }
    }
  }
}

/// What a camera reads from [image]: every QR code found in it.
@MainActor func qrMessages(_ image: NSImage) -> [String] {
  guard let tiff = image.tiffRepresentation, let ci = CIImage(data: tiff) else { return [] }
  return qrMessages(ci)
}

@MainActor func qrMessages(_ ci: CIImage) -> [String] {
  guard let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return [] }
  return detector.features(in: ci).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
}

/// What a camera reads from [rect] (points, top left) of a drawn screen, with a margin around it.
@MainActor func qrMessages(_ rep: NSBitmapImageRep, in rect: CGRect) -> [String] {
  let k = CGFloat(rep.pixelsWide) / rep.size.width
  let r = rect.insetBy(dx: -12, dy: -12)
  guard let cg = rep.cgImage?.cropping(to: CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k)) else { return [] }
  return qrMessages(CIImage(cgImage: cg))
}

@MainActor @Suite struct SetupDoneTests {
  static let expires = Date(timeIntervalSince1970: 1_795_000_900)
  static let result = SetupResult(serverURL: "https://suslik.tail1.ts.net", pairCode: "K7M2QX9P", pairExpires: expires,
                                  owner: .init(username: "owner", password: "tide-copper-lantern-4821", totpURI: "otpauth://totp/Suslik:owner?secret=JBSWY3DPEHPK3PXP&issuer=Suslik"),
                                  graph: "on")
  static let landing = "https://suslik.tail1.ts.net/pair?code=K7M2QX9P"

  static func setup(kept: Bool = true) -> (LocalSetup, LocalSetupStore) {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("done-\(UUID().uuidString)")
    let store = LocalSetupStore(dir: base, vault: MemoryVault())
    if kept { store.keepResult(result) }
    let runner = ProcessRunner()
    let rt = Runtime(root: base.appendingPathComponent("runtime"), runner: runner, downloader: URLSessionDownloader())
    let vm = LocalVM(runtime: rt, runner: runner)
    return (LocalSetup(runtime: rt, vm: vm, funnel: Funnel(vm: vm), status: { SetupStatusClient(publicName: $0, code: $1) },
                       store: store, demo: false, openURL: { _ in }), store)
  }

  static func state(_ r: SetupResult = result, now: Date = expires.addingTimeInterval(-300), model: AppModel? = nil,
                    mint: (@MainActor () async throws -> PairCode)? = nil) -> (SetupDoneState, LocalSetupStore) {
    let (s, store) = setup()
    let m = model ?? AppModel.forTests(signedInTo: r.serverURL)
    return (SetupDoneState(result: r, model: m, setup: s, now: { now }, mint: mint), store)
  }

  /// Every step the server's setup reports has its own title, the first backup too (never "A setup step").
  @Test func everySetupStepHasItsTitle() {
    let steps = ["runtime", "boot", "docker", "certificate", "fetch", "install", "database", "assistant", "backups", "suslik"]
    #expect(SetupText.title("backups") == "First backup")
    #expect(Set(steps.map(SetupText.title)).count == steps.count && !steps.map(SetupText.title).contains("A setup step"))
  }

  @Test func theQRSaysExactlyTheLandingLink() throws {
    let link = try #require(PairLink(server: "https://suslik.tail1.ts.net", code: "K7M2QX9P"))
    let image = PairQR.image(link.landingURL.absoluteString, points: 230)
    #expect(qrMessages(image) == [Self.landing])
    #expect(image.size.width >= 200)
    // the owner's authenticator code reads back too
    #expect(qrMessages(PairQR.image(Self.result.owner.totpURI, points: 180)) == [Self.result.owner.totpURI])
    // Whole pixels per module at the backing scale, and never smaller than asked.
    for scale in [1, 2, 3] as [CGFloat] {
      for points in [180, 230] as [CGFloat] {
        let img = PairQR.image(link.landingURL.absoluteString, points: points, scale: scale)
        let (cg, modules) = try #require(PairQR.pixels(link.landingURL.absoluteString, points: points, scale: scale))
        #expect(img.size.width >= points, "\(points) pt at \(scale)x is \(img.size.width)")
        #expect(CGFloat(cg.width) == img.size.width * scale)
        #expect(cg.width % modules == 0, "\(cg.width) px is not a whole number of \(modules) modules")
      }
    }
  }

  @Test func theOwnerSignInIsHiddenOnceSaved() async throws {
    let (st, store) = Self.state()
    #expect(store.result() != nil)
    let before = Frames()
    _ = try #require(await Offscreen.draw(Probe(frames: before, view: SetupDoneView(result: Self.result, model: st.model, setup: st.setup, state: st)),
                                          size: NSSize(width: 720, height: 1400), settle: 0.3))
    #expect(before.all["owner-signin"] != nil)
    st.confirmSaved()
    #expect(store.result() == nil, "confirmSaved forgets the kept copy")
    let after = Frames()
    _ = try #require(await Offscreen.draw(Probe(frames: after, view: SetupDoneView(result: Self.result, model: st.model, setup: st.setup, state: st)),
                                          size: NSSize(width: 720, height: 1400), settle: 0.3))
    #expect(after.all["owner-signin"] == nil)
    #expect(after.all["phone-qr"] != nil, "the phone's code stays")
    // The window opened again in the same session (a new view and state): still folded away, no second sign-in.
    let reopened = SetupDoneState(result: Self.result, model: st.model, setup: st.setup)
    #expect(reopened.saved)
    let again = Frames()
    _ = try #require(await Offscreen.draw(Probe(frames: again, view: SetupDoneView(result: Self.result, model: st.model, setup: st.setup, state: reopened)),
                                          size: NSSize(width: 720, height: 1400), settle: 0.3))
    #expect(again.all["owner-signin"] == nil)
  }

  @Test func reopeningTheWindowDoesNotSignInAgain() async {
    let called = CallCounter()
    let m = AppModel.forTests(pairer: { link, _ in called.bump(); return Session(server: link.server, token: "t", ownerName: "A", botName: "B") })
    let (st, _) = Self.state(model: m)
    await st.signInSelf()
    #expect(called.count == 1)
    m.signOut()
    await until("signed out") { m.store == nil }
    #expect(m.store == nil)
    // The owner signed out on purpose; a new window of the same session leaves that alone.
    await SetupDoneState(result: Self.result, model: m, setup: st.setup).signInSelf()
    #expect(called.count == 1)
  }

  /// Signed in to another server, the done screen does not leave it by itself: it names it, and signs in on the button.
  @Test func signedInElsewhereAsksBeforeLeaving() async throws {
    let called = CallCounter()
    let m = AppModel.forTests(signedInTo: "https://old.example.com")
    m.pairer = { link, _ in called.bump(); return Session(server: link.server, token: "t", ownerName: "A", botName: "B") }
    let (st, _) = Self.state(model: m)
    await st.signInSelf()
    #expect(called.count == 0)
    #expect(m.store?.session.server == "https://old.example.com")
    #expect(st.leaving == "https://old.example.com")
    let f = Frames()
    _ = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: Self.result, model: m, setup: st.setup, state: st)),
                                          size: NSSize(width: 720, height: 1600), settle: 0.3))
    #expect(f.all["leave-server"] != nil)
    #expect(PairWords.leaving(try #require(st.leaving)) == "You will be signed out of old.example.com.")
    // Not signed in here: no code is minted with the other server's session.
    await st.newCode()
    #expect(st.mintError == SetupDoneState.signedInElsewhere("suslik.tail1.ts.net"))
    await st.signInSelf(confirmed: true)
    #expect(called.count == 1)
    #expect(m.store?.session.server == "https://suslik.tail1.ts.net")
    #expect(st.leaving == nil)
  }

  @Test func thePasswordIsCopiedConcealed() {
    let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    let secret = SetupDoneView.pasteboardItems("tide-copper-lantern-4821", secret: true)
    #expect(secret.map(\.0) == [.string, concealed])
    #expect(secret.first?.1 == "tide-copper-lantern-4821")
    #expect(SetupDoneView.pasteboardItems("owner", secret: false).map(\.0) == [.string])
  }

  /// An expired code cannot be scanned and cannot be opened until a new one arrives.
  @Test func anExpiredCodeIsNotOffered() async throws {
    let (live, _) = Self.state()
    let (gone, _) = Self.state(now: Self.expires.addingTimeInterval(1), mint: { PairCode(code: "A2B3C4D5", expires: Self.expires.addingTimeInterval(900)) })
    func draw(_ s: SetupDoneState) async throws -> (NSBitmapImageRep, [String: CGRect]) {
      let f = Frames()
      let rep = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: Self.result, model: s.model, setup: s.setup, state: s)),
                                                  size: NSSize(width: 720, height: 1400), settle: 0.3))
      return (rep, f.all)
    }
    let (liveRep, liveFrames) = try await draw(live)
    #expect(qrMessages(liveRep, in: try #require(liveFrames["phone-qr"])) == [Self.landing])
    #expect(liveFrames["open-in-suslik"] != nil)
    let (goneRep, goneFrames) = try await draw(gone)
    #expect(qrMessages(goneRep, in: try #require(goneFrames["phone-qr"])).isEmpty, "an expired code is not readable")
    #expect(goneFrames["open-in-suslik"] == nil)
    // The two buttons are the same size.
    let open = try #require(liveFrames["open-in-suslik"]), new = try #require(goneFrames["new-code"])
    #expect(abs(open.width - new.width) < 1 && abs(open.height - new.height) < 1, "\(open) vs \(new)")
  }

  @Test func anExpiredCodeOffersANewOne() async throws {
    let minted = CallCounter()
    let fresh = PairCode(code: "A2B3C4D5", expires: Self.expires.addingTimeInterval(900))
    let (live, _) = Self.state(mint: { minted.bump(); return fresh })
    let (gone, _) = Self.state(now: Self.expires.addingTimeInterval(1), mint: { minted.bump(); return fresh })
    func frames(_ s: SetupDoneState) async throws -> [String: CGRect] {
      let f = Frames()
      _ = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: Self.result, model: s.model, setup: s.setup, state: s)),
                                            size: NSSize(width: 720, height: 1400), settle: 0.3))
      return f.all
    }
    #expect(try await frames(live)["new-code"] == nil)
    #expect(try await frames(gone)["new-code"] != nil)
    #expect(minted.count == 0)
    await gone.newCode()
    #expect(minted.count == 1)
    #expect(gone.code == "A2B3C4D5"); #expect(gone.expires == fresh.expires)
    #expect(gone.link?.landingURL.absoluteString == "https://suslik.tail1.ts.net/pair?code=A2B3C4D5")
  }

  @Test func aRefusedNewCodeSaysSo() async {
    let (st, _) = Self.state(mint: { throw GatewayError(status: 401, message: "Not signed in") })
    #expect(st.signedInHere)
    await st.newCode()
    #expect(st.mintError == "Not signed in"); #expect(st.code == "K7M2QX9P")
  }

  /// Signed in to another server, a new code needs this one's session: the words say so, not "not signed in yet".
  @Test func aNewCodeWhileSignedInElsewhereSaysWhere() async {
    let minted = CallCounter()
    let elsewhere = AppModel.forTests(signedInTo: "https://old.example.com")
    let (st, _) = Self.state(model: elsewhere, mint: { minted.bump(); return PairCode(code: "A2B3C4D5", expires: Self.expires) })
    await st.newCode()
    #expect(minted.count == 0)
    #expect(st.mintError == SetupDoneState.signedInElsewhere("suslik.tail1.ts.net"))
    #expect(st.mintError?.contains("another server") == true)
    let (out, _) = Self.state(model: AppModel.forTests(pairer: { _, _ in throw PairError.invalid }))
    await out.newCode()
    #expect(out.mintError == SetupDoneState.notSignedIn)
  }

  @Test func graphOffIsSaid() async throws {
    var off = Self.result; off.graph = "off"
    for (r, expected) in [(off, true), (Self.result, false)] {
      let (st, _) = Self.state(r)
      let f = Frames()
      _ = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: r, model: st.model, setup: st.setup, state: st)),
                                            size: NSSize(width: 720, height: 1400), settle: 0.3))
      #expect((f.all["graph-off"] != nil) == expected)
    }
  }

  @Test func thisMacSignsItselfInOnce() async {
    let called = CallCounter()
    let seen = CallCounter()
    let m = AppModel.forTests(pairer: { link, _ in
      called.bump()
      if link.code == "K7M2QX9P" { seen.bump() }
      return Session(server: link.server, token: "t", ownerName: "A", botName: "B")
    })
    let (st, _) = Self.state(model: m)
    await st.signInSelf()
    await st.signInSelf()
    #expect(called.count == 1); #expect(seen.count == 1, "with the result's own code")
    #expect(m.store?.session.server == "https://suslik.tail1.ts.net")
    #expect(m.pendingPair == nil, "no confirmation was asked for")
    // Any other route still asks first.
    let other = AppModel.forTests(pairer: { _, _ in called.bump(); throw PairError.invalid })
    other.receive(PairLink(server: "https://suslik.tail1.ts.net", code: "K7M2QX9P")!)
    #expect(other.pendingPair != nil); #expect(called.count == 1)
  }

  @Test func aSignedInMacIsLeftAlone() async {
    let called = CallCounter()
    let m = AppModel.forTests(signedInTo: "https://suslik.tail1.ts.net")
    m.pairer = { _, _ in called.bump(); throw PairError.invalid }
    let (st, _) = Self.state(model: m)
    await st.signInSelf()
    #expect(called.count == 0)
  }

  @Test func aFailedSignInIsSaid() async {
    let m = AppModel.forTests(pairer: { _, _ in throw PairError.invalid })
    let (st, _) = Self.state(model: m)
    await st.signInSelf()
    #expect(st.signInError != nil); #expect(m.store == nil)
  }

  static func views(_ r: SetupResult, now: Date) -> [(String, SetupDoneState)] {
    var off = r; off.graph = "off"
    return [("done", Self.state(r, now: now).0), ("done-graph-off", Self.state(off, now: now).0),
            ("done-expired", Self.state(r, now: r.pairExpires.addingTimeInterval(60)).0),
            ("done-leaving", Self.state(r, now: now, model: AppModel.forTests(signedInTo: "https://old.example.com")).0)]
  }

  @Test func doneSnapshots() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [720, 1180] as [CGFloat] {
        for (name, st) in Self.views(Self.result, now: Self.expires.addingTimeInterval(-300)) {
          if dir == nil && (name != "done" || lname == "dark" || width == 1180) { continue }
          let f = Frames()
          let size = NSSize(width: width, height: 1500)
          let rep = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: st.result, model: st.model, setup: st.setup, state: st)),
                                                      size: size, look: look, settle: 0.4))
          let qr = try #require(f.all["phone-qr"], "\(name) \(lname) \(width)")
          #expect(qr.maxY < size.height)
          if name != "done-expired" { #expect(Offscreen.ink(rep, in: qr) > 0.05, "the QR is drawn") }
          if width == 720 { #expect(qr.width >= 200, "the QR is at least 200 pt wide: \(qr)") }
          if let totp = f.all["totp-qr"] { #expect(totp.width >= 180, "the authenticator QR is at least 180 pt wide: \(totp)") }
          if let dir { try Offscreen.write(rep, "\(dir)/\(name)-\(Int(width))-\(lname).png") }
        }
      }
    }
  }

  /// The owner card has no empty band: the checkbox ends the column beside the authenticator code (it sat under the
  /// code, ~70 pt below the details), and the card ends just under the taller of the two. Narrow and wide, light and dark.
  @Test func theOwnerCardHasNoEmptyBand() async throws {
    for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [720, 1180] as [CGFloat] {
        let (st, _) = Self.state()
        let f = Frames()
        _ = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: Self.result, model: st.model, setup: st.setup, state: st)),
                                              size: NSSize(width: width, height: 1500), look: look, settle: 0.3))
        let card = try #require(f.all["owner-signin"]), qr = try #require(f.all["totp-qr"]), saved = try #require(f.all["saved-toggle"])
        let at = "\(lname) \(Int(width))"
        #expect(saved.maxX < qr.minX, "\(at): the checkbox is beside the code: \(saved) vs \(qr)")
        #expect(saved.maxY <= qr.maxY + 1, "\(at): the checkbox is not under the code: \(saved) vs \(qr)")
        #expect(card.maxY - max(qr.maxY, saved.maxY) <= 20, "\(at): the card (bottom \(card.maxY)) ends under its content (\(max(qr.maxY, saved.maxY)))")
      }
    }
  }

  /// A QR code's white tile has a visible edge on a light card too, so the code reads as one square that lines up with
  /// the words above it, as it does on a dark card (an edgeless quiet zone made the modules look ~30 pt indented).
  @Test func theQRTileShowsItsEdgeInLightMode() async throws {
    for width in [720, 1180] as [CGFloat] {
      let (st, _) = Self.state()
      let f = Frames()
      let rep = try #require(await Offscreen.draw(Probe(frames: f, view: SetupDoneView(result: Self.result, model: st.model, setup: st.setup, state: st)),
                                                  size: NSSize(width: width, height: 1500), look: .aqua, settle: 0.3))
      let k = CGFloat(rep.pixelsWide) / rep.size.width
      for name in ["phone-qr", "totp-qr"] {
        let qr = try #require(f.all[name])
        func gray(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
          guard let c = rep.colorAt(x: Int(x * k), y: Int(y * k))?.usingColorSpace(.sRGB) else { return -1 }
          return (c.redComponent + c.greenComponent + c.blueComponent) / 3
        }
        let edge = gray(qr.minX + 0.5, qr.midY), outside = gray(qr.minX - 4, qr.midY), inside = gray(qr.minX + 4, qr.midY)
        #expect(outside - edge > 0.05 && inside - edge > 0.05, "\(name) \(Int(width)): the tile's left edge is drawn (edge \(edge), card \(outside), quiet zone \(inside))")
      }
      #expect(qrMessages(rep, in: try #require(f.all["phone-qr"])) == [Self.landing], "the code still scans")
    }
  }

  /// Settings ▸ Devices ▸ Connect a Device.
  @Test func connectSheetSnapshots() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let code = PairCode(code: "K7M2QX9P", expires: Self.expires)
    for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      let f = Frames()
      let rep = try #require(await Offscreen.draw(Probe(frames: f, view: ConnectDeviceSheet(server: "https://suslik.tail1.ts.net", mint: { code })),
                                                  size: NSSize(width: 520, height: 640), look: look, settle: 0.5))
      let qr = try #require(f.all["phone-qr"])
      #expect(Offscreen.ink(rep, in: qr) > 0.05)
      if let dir { try Offscreen.write(rep, "\(dir)/connect-\(lname).png") }
    }
  }
}
