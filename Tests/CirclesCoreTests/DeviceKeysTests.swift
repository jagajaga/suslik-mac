import Foundation
import Testing

@testable import CirclesCore

/// The devices' key-agreement keys and the wrapped audit keys (frontdesk/vectors/devices.json): after each change every
/// device and recovery key holds exactly the audit keys the protocol gives it, and what this app wraps itself goes to
/// exactly the same ones.
@Suite struct DeviceKeysTests {
  static let v = V.load("devices.json")
  static let names = v["names"]!.object!.compactMapValues(\.string)
  static let agree = v["agree_seeds"]!.object!.mapValues { V.hex($0.string!) }
  static let recovery = v["recovery_seeds"]!.object!.mapValues { V.hex($0.string!) }
  static let audit = v["audit_seeds"]!.object!.mapValues { V.hex($0.string!) }
  static let genesis = V.hex(v["genesis_hex"]!.string!)
  static let steps = v["steps"]!.array!

  /// The chain after the first [n] steps, settled at [now].
  static func state(_ n: Int, now: Int64) throws -> Chains.State {
    var st = try Chains.verify(genesis: genesis, records: ["approvers": steps.prefix(n).map { V.hex($0["record_hex"]!.string!) }], pinned: Genesis.fingerprint(genesis))
    Chains.settleRotations(&st, now: now)
    return st
  }
  static func item(_ st: Chains.State, _ i: Int) -> Value {
    ["seq": .int(Int64(i + 1)), "op": steps[i]["op"]!, "wraps": steps[i]["wraps"]!]
  }
  static func reader(_ who: String) -> (DeviceKeys.Reader, Data) {
    agree[who].map { (.device(names[who]!), $0) } ?? (.recovery(pub: try! Seal.publicKey(seed: recovery[who]!)), recovery[who]!)
  }

  @Test func everyoneHoldsExactlyTheirAuditKeys() throws {
    #expect(Self.steps.count >= 12)
    var held: [String: [Data]] = ["phone": [Self.audit["A0"]!], "recovery": [Self.audit["A0"]!]]
    for (i, s) in Self.steps.enumerated() {
      let what = s["what"]!.string!, now = s["ts"]!.int!, st = try Self.state(i + 1, now: now)
      for who in Set(Self.agree.keys).union(Self.recovery.keys) {
        let (reader, seed) = Self.reader(who)
        // who signs a new key keeps its seed itself; here the vector's wraps give it to the phone as well
        let r = DeviceKeys.read([Self.item(st, i)], as: reader, seed: seed, held: held[who] ?? [], state: st)
        #expect(r.bad.isEmpty, "\(what): \(who)")
        if !r.seeds.isEmpty { held[who] = r.seeds }
      }
      for (who, want) in s["held"]!.object! {
        #expect(Set(held[who] ?? []) == Set(want.array!.map { Self.audit[$0.string!]! }), "\(what): \(who)")
      }
      #expect(Set(held.keys) == Set(s["held"]!.object!.keys), "\(what)")
      #expect(DeviceKeys.sha(st.auditPub(now: now)) == s["audit_pub_now"]?.string, "\(what)")
      let day = now + 86_400_000
      #expect(DeviceKeys.sha(try Self.state(i + 1, now: day).auditPub(now: day)) == s["audit_pub_a_day_later"]?.string, "\(what)")
      #expect(DeviceKeys.Wraps(s["wraps"])?.value == s["wraps"], "\(what)")
    }
  }

  /// The same changes made by this app: for the same devices and recovery keys, each wrap with the same seeds in the
  /// same order, and a record the chain takes.
  @Test func thisAppWrapsForTheSameOnes() throws {
    let agreePubs = Dictionary(uniqueKeysWithValues: Self.agree.values.map { s in (DeviceKeys.sha(try! Seal.publicKey(seed: s))!, try! Seal.publicKey(seed: s)) })
    var before: [String: [String]] = ["phone": ["A0"], "recovery": ["A0"]]
    for (i, s) in Self.steps.enumerated() {
      let what = s["what"]!.string!, op = s["op"]!.string!, by = s["by"]!.string!, now = s["ts"]!.int!
      let record = try DCBOR.decode(V.hex(s["record_hex"]!.string!)), body = record["leaf"]!["body"]!
      let st = try Self.state(i, now: now)
      let c = try DeviceKeys.make(op: op, body: body.removing("audit_pub").removing("wraps_sha256"), in: st, signer: Self.names[by]!, now: now,
                                  held: before[by]!.reversed().map { Self.audit[$0]! }, agree: { agreePubs[$0] })
      let want = try #require(DeviceKeys.Wraps(s["wraps"]))
      #expect(Set(c.wraps.devices.keys) == Set(want.devices.keys) && Set(c.wraps.recovery.keys) == Set(want.recovery.keys) && c.left.isEmpty, "\(what)")
      #expect((c.newSeed != nil) == (body["audit_pub"] != nil), "\(what)")
      #expect(try c.body["wraps_sha256"]?.string == c.wraps.sha256() && Set(c.body.object!.keys) == Set(body.object!.keys), "\(what)")
      // the same seeds, in the same order, but for the new one, which is this app's own
      func same(_ mine: String, _ theirs: String, _ seed: Data, _ purpose: String) throws -> Bool {
        let a = try DeviceKeys.open(mine, seed: seed, purpose: purpose), b = try DeviceKeys.open(theirs, seed: seed, purpose: purpose)
        return c.newSeed == nil ? a == b : a.count == b.count && a.dropLast() == b.dropLast() && a.last == c.newSeed
      }
      for (key, w) in want.devices {
        let who = Self.names.first { $0.value == key }!.key
        let mine = try #require(c.wraps.devices[key])
        #expect(try same(mine, w, Self.agree[who]!, "device"), "\(what): \(who)")
      }
      for (sha, w) in want.recovery {
        let seed = Self.recovery.values.first { DeviceKeys.sha(try! Seal.publicKey(seed: $0)) == sha }!
        let mine = try #require(c.wraps.recovery[sha])
        #expect(try same(mine, w, seed, "audit"), "\(what)")
      }
      before = s["held"]!.object!.mapValues { $0.array!.map { $0.string! } }
    }
  }

  /// A key nobody holds any more leaves that device out of a revocation or a revocation's cancel and never stops it; a
  /// device is never added without its key.
  @Test func aMissingKeyLeavesItsDeviceOut() throws {
    let i = 2, s = Self.steps[i], now = s["ts"]!.int!, st = try Self.state(i, now: now)
    let mac = Self.names["mac"]!, phone = Self.names["phone"]!, sha = try #require(st.approvers[mac]?.agreeSHA)
    func pub(_ who: String) throws -> String { try Seal.publicKey(seed: Self.agree[who]!) }
    let phonePub = try pub("phone"), tabletPub = try pub("tablet")
    let c = try DeviceKeys.make(op: "approver.revoke", body: ["key": .text(Self.names["tablet"]!)], in: st, signer: phone, now: now, held: [Self.audit["A0"]!],
                                agree: { $0 == sha ? nil : $0 == DeviceKeys.sha(phonePub) ? phonePub : tabletPub })
    #expect(c.left == [mac] && Set(c.wraps.devices.keys) == [phone] && c.wraps.recovery.count == 1)
    // a key that is not the one the chain names is none
    let other = try DeviceKeys.make(op: "approver.revoke", body: ["key": .text(Self.names["tablet"]!)], in: st, signer: phone, now: now, held: [Self.audit["A0"]!],
                                    agree: { _ in phonePub })
    #expect(other.left == [mac] && Set(other.wraps.devices.keys) == [phone])
    #expect(throws: (any Error).self) {
      _ = try DeviceKeys.make(op: "approver.add", body: ["key": "k", "agree_sha256": .text(sha)], in: st, signer: phone, now: now, held: [Self.audit["A0"]!], agree: { _ in nil })
    }
    // a revocation's cancel whose target's key is lost on both sides is still signed, without the target's wrap: the
    // owner can cancel, and is told the device reads nothing new until it is added again
    let c8 = Self.steps[8], t8 = c8["ts"]!.int!, st8 = try Self.state(8, now: t8)
    let phoneHeld = Self.steps[7]["held"]!["phone"]!.array!.map { Self.audit[$0.string!]! }
    let cancel = try DeviceKeys.make(op: "recovery.cancel", body: ["seq": 8], in: st8, signer: phone, now: t8, held: phoneHeld, agree: { _ in nil })
    #expect(st8.cancelsRevocation(["seq": 8]) && cancel.left == [mac] && cancel.wraps.devices.isEmpty && cancel.wraps.recovery.isEmpty && cancel.newSeed == nil)
  }

  /// Wraps the record does not name, a missing file, a wrap that does not open, or a seed that is not the record's new
  /// key: named as bad, and the seeds held stay as they were.
  @Test func wrapsThatDoNotCheckAreRefused() throws {
    let i = 2, s = Self.steps[i], st = try Self.state(i + 1, now: s["ts"]!.int!), mac = Self.names["mac"]!, seed = Self.agree["mac"]!, held = [Self.audit["A0"]!]
    func read(_ item: Value, seed: Data = seed) -> (seeds: [Data], bad: [Int64]) { DeviceKeys.read([item], as: .device(mac), seed: seed, held: held, state: st) }
    let good = Self.item(st, i)
    #expect(read(good).seeds == [Self.audit["A0"]!, Self.audit["A1"]!])
    let others = try #require(DeviceKeys.Wraps(s["wraps"]))
    let swapped = DeviceKeys.Wraps(devices: [mac: try DeviceKeys.wrap([Self.audit["A3"]!], to: Seal.publicKey(seed: seed), purpose: "device")], recovery: others.recovery)
    let rewrapped = DeviceKeys.Wraps(devices: [mac: try DeviceKeys.wrap([Self.audit["A1"]!], to: Seal.publicKey(seed: seed), purpose: "device")], recovery: others.recovery)
    for (why, bad) in [("another wrap", good.setting("wraps", swapped.value)), ("re-wrapped same seed", good.setting("wraps", rewrapped.value)),
                       ("no file", good.setting("wraps", .null)), ("no such record", good.setting("seq", 99))] {
      let r = read(bad)
      #expect(r.seeds == held && r.bad == [bad["seq"]!.int!], "\(why)")
    }
    // matching wraps_sha256, but the opened seed is not the record's audit_pub
    var matchedSt = st
    let rec = try #require(matchedSt.records["approvers"]?[i])
    let body = rec.body.setting("wraps_sha256", .text(try swapped.sha256()))
    matchedSt.records["approvers"]?[i] = Chains.Record(chain: rec.chain, seq: rec.seq, hash: rec.hash, prev: rec.prev, env: rec.env,
                                                       leaf: rec.leaf.setting("body", body), index: rec.index, path: rec.path, sig: rec.sig)
    let wrongKey = DeviceKeys.read([good.setting("wraps", swapped.value)], as: .device(mac), seed: seed, held: held, state: matchedSt)
    #expect(wrongKey.seeds == held && wrongKey.bad == [Int64(i + 1)], "wraps matched hash, but seed is not audit_pub")
    let r = read(good, seed: Data(repeating: 1, count: 32))
    #expect(r.seeds == held && r.bad == [Int64(i + 1)])
  }

  /// A device suspended by a pending recovery-key revocation is not wrapped for while it waits.
  @Test func aSuspendedDeviceIsNotWrappedFor() throws {
    let now = Self.steps[7]["ts"]!.int!, st = try Self.state(8, now: now)
    let mac = Self.names["mac"]!, phone = Self.names["phone"]!, found = Self.names["found"]!
    #expect(st.suspended(mac) && !st.removed(mac, by: now))
    #expect(st.wrapDevices(op: "approver.revoke", body: ["key": .text(found)], signer: phone, now: now) == [phone])
  }
}
