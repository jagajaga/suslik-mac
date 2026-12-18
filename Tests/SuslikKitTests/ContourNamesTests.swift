import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: circles.edit
/// The contours' names, signed (docs/API.md "A contour's name"): the first set-up signs the contours and all their names
/// in one save, a later or renamed one is confirmed by itself, and Memory's unsigned name is said nowhere else.
@MainActor @Suite(.serialized) struct ContourNamesTests {
  /// Circles beside Memory ▸ Contours, as the app's Store joins them.
  private func joined(_ server: CirclesServer) async -> (CirclesModel, ContoursModel) {
    let m = await circlesModel(server)
    let c = ContoursModel(backend: server)
    c.signing = m
    m.readContours = { await c.load() }  // kept here: the tests hold only the model
    await m.loadCircles()
    return (m, c)
  }

  private func saves(_ server: CirclesServer) throws -> [Envelope.Signed] { try server.bodies("api/v1/circles/changes").map { try Envelope.Signed(wire: $0) } }

  /// Nothing is signed by opening the page: every contour is named first, with its lock, and one save signs the list
  /// and each name exactly as it was shown.
  @Test func theFirstSetUpSignsEveryNameShownInOneSave() async throws {
    let server = CirclesServer(lang: "en", namesSigned: false)
    let (m, _) = await joined(server)
    #expect(server.writes.isEmpty && m.contoursToSign)
    let waiting = m.namesToConfirm
    #expect(waiting.map(\.name) == ["Health", "Money", "Work", "Home and logistics", "Tastes and plans", "Papers and legal"])
    #expect(waiting.filter(\.locked).map(\.name) == ["Health", "Money", "Papers and legal"])
    #expect(waiting.allSatisfy { $0.signed == nil && m.nameLine($0) == "Not confirmed yet" })
    #expect(m.contourName("ct_wk6t3jcz") == "Unverified")

    #expect(await m.confirmNames(waiting))
    let all = try saves(server)
    let s = try #require(all.first)
    #expect(all.count == 1 && s.leaves.map { $0.leaf["op"]?.string } == Array(repeating: "contour.name", count: 6) + ["contours.set"])
    #expect(s.leaves.last?.leaf["body"]?["contours"]?.array?.filter { $0["never_out"]?.bool == true }.count == 3)
    let rows = try #require(server.body("api/v1/circles/changes")?["content"]?.object)
    let names = try s.leaves.dropLast().map { l in
      let sha = try #require(l.leaf["body"]?["name_sha"]?.string), row = try #require(rows[sha])
      #expect(sha == (try Bytes.dhash(row)) && l.leaf["obj"]?.string == "contour:\(l.leaf["body"]?["contour"]?.string ?? "")")
      return row["text"]?.string
    }
    #expect(names == waiting.map(\.name))
    #expect(m.namesToConfirm.isEmpty && !m.contoursToSign && m.contourName("ct_wk6t3jcz") == "Work")
  }

  /// A rename in Memory waits: the signed name stays on every screen until he confirms the new one.
  @Test func aRenameWaitsForHisSignature() async throws {
    let server = CirclesServer(lang: "en", namesSigned: true)
    let (m, _) = await joined(server)
    #expect(m.namesToConfirm.map(\.id) == ["ct_wk6t3jcz"])
    await server.demo.changeMemory { $0[0].name = "Body and mind" }
    await m.loadCircles()
    let n = try #require(m.namesToConfirm.first { $0.id == "ct_hq4m7xke" })
    #expect(n.name == "Body and mind" && n.signed == "Health" && m.contourName(n.id) == "Health")
    #expect(m.nameLine(n) == "Renamed to “Body and mind” in Memory. Until you confirm it, circles keeps “Health”.")
    #expect(await m.confirmNames([n]))
    let s = try #require(try saves(server).last)
    #expect(s.leaves.map { $0.leaf["op"]?.string } == ["contour.name"])
    #expect(m.contourName(n.id) == "Body and mind" && m.namesToConfirm.map(\.id) == ["ct_wk6t3jcz"])
  }

  /// A name is signed only as its row shows it: one line, nothing hidden, and not one that changed under his finger.
  @Test func onlyTheNameShownIsSigned() async throws {
    let server = CirclesServer(lang: "en", namesSigned: true)
    let (m, _) = await joined(server)
    await server.demo.changeMemory { $0[2].name = "Work\n\u{202E}\u{200B}things"; $0[3].name = "\u{200B}\u{3164}" }
    await m.loadCircles()
    let shown = m.namesToConfirm
    #expect(shown.map(\.id) == ["ct_wk6t3jcz"] && shown.first?.name == "Work things")
    await server.demo.changeMemory { $0[2].name = "Anything else" }
    await m.loadCircles()
    #expect(await m.confirmNames(shown) == false)
    #expect(server.writes.isEmpty)
  }

  /// A contour made in Memory that no signed list has brings the list with its name, the others as he signed them.
  @Test func aNewContourBringsTheListWithIt() async throws {
    let server = CirclesServer(lang: "en", namesSigned: true)
    let (m, _) = await joined(server)
    await server.demo.changeMemory {
      $0[0].neverOut = false
      $0.append(DemoContours.C(id: "ct_gard3n22", name: "Garden", description: "", neverOut: true))
    }
    await m.loadCircles()
    let n = try #require(m.namesToConfirm.first { $0.id == "ct_gard3n22" })
    #expect(m.contoursToSign && n.locked)
    #expect(await m.confirmNames([n]))
    let s = try #require(try saves(server).last)
    #expect(s.leaves.map { $0.leaf["op"]?.string } == ["contour.name", "contours.set"])
    let list = s.leaves.last?.leaf["body"]?["contours"]?.array ?? []
    #expect(list.count == 7 && list.first { $0["id"]?.string == "ct_hq4m7xke" }?["never_out"]?.bool == true)
    #expect(m.contourName("ct_gard3n22") == "Garden")
  }

  /// Signed offline it waits, and is not asked again meanwhile.
  @Test func aNameSignedOfflineIsNotAskedAgain() async throws {
    let server = CirclesServer(lang: "en", namesSigned: true)
    let (m, _) = await joined(server)
    let n = m.namesToConfirm
    server.down()
    #expect(await m.confirmNames(n))
    #expect(m.queue.pending.count == 1 && m.namesToConfirm.isEmpty && m.contourName("ct_wk6t3jcz") == "Unverified")
  }
}
