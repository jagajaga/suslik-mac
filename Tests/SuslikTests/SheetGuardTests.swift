import Foundation
import Testing

/// The iPhone's half-height sheets look the same everywhere: one component, `halfSheet` (Platform.swift), with a solid
/// background. This fails when a screen makes its own half-height sheet or gives a sheet a background of its own: the
/// system's glass let the page through, a blue button under it a blue smear behind the title. feature: asks.decide
@Suite struct SheetGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// The lines of [files] (name, text) that make a half-height sheet, or a sheet's background, outside the component.
  static func own(_ files: [(String, String)]) -> [String] {
    files.flatMap { name, text in
      text.components(separatedBy: "\n").enumerated().compactMap { i, l -> String? in
        let code = l.components(separatedBy: "//")[0]
        guard code.contains("presentationDetents(") || code.contains("presentationBackground(") else { return nil }
        // a sheet that is always whole has the system's solid background
        if code.contains("presentationDetents([.large])"), !code.contains("presentationBackground(") { return nil }
        return "\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))"
      }
    }
  }

  static func files() throws -> [(String, String)] {
    try ["Sources/Suslik", "Sources/SuslikUI", "iOS"].flatMap { dir in
      let all = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
      return try all.filter { $0.pathExtension == "swift" }.map { ($0.path.replacingOccurrences(of: root.path + "/", with: ""), try String(contentsOf: $0, encoding: .utf8)) }
    }
  }

  /// The top-level views of [text] by name, each with its source.
  static func structs(_ text: String) -> [(String, String)] {
    let parts = text.components(separatedBy: "\nstruct ").dropFirst()
    return parts.map { p in (String(p.prefix { $0.isLetter || $0.isNumber }), p) }
  }

  /// Every sheet of circles, asks and the set-up is the standard sheet (SecretsSheet) at the standard height, so the solid
  /// background reaches each one: the Held and "Send the parts I can answer" sheets showed the page's blue through their
  /// glass, as "Recover with code" did.
  @Test func everyCirclesSheetIsTheStandardOne() throws {
    var sheets: [String] = []
    for name in ["AsksViews", "CirclesViews", "GenesisViews", "AnswerNeedsViews", "ContoursViews", "ContourScreens"] {
      let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/\(name).swift"), encoding: .utf8)
      for (view, body) in Self.structs(text) where body.contains("SecretsSheet(") {
        sheets.append(view)
        #expect(body.contains(".sheetWidth(") || body.contains(".halfSheet("), "\(name).\(view) is a sheet of its own height and background")
      }
    }
    for must in ["ProposalSheet", "EditAnswerSheet", "SendReadySheet", "RecoverSheet", "RotateRecoverySheet", "AddDeviceSheet", "AnswerNeedSheet", "InviteNewSheet"] {
      #expect(sheets.contains(must), "\(must) is one of them")
    }
    let height = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/Platform.swift"), encoding: .utf8)
    #expect(height.contains("content.halfSheet(whole: whole)"), "the standard height is a half sheet")
  }

  /// A sheet is titled for what it does, never with the section's name alone: the recovery code's steps were titled
  /// "Circles".
  @Test func noSheetIsTitledWithItsSection() throws {
    for name in ["GenesisViews", "AnswerNeedsViews", "CirclesViews", "AsksViews"] {
      let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/\(name).swift"), encoding: .utf8)
      for line in text.components(separatedBy: "\n") where line.contains("SecretsSheet(title:") {
        #expect(!line.contains("\"title.state\"") && !line.contains("\"title.circles\"") && !line.contains("\"title.asks\""), "\(name): \(line)")
      }
    }
    let genesis = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/GenesisViews.swift"), encoding: .utf8)
    #expect(genesis.contains("case .recovery, .typeBack, .typeWritten: model.word(\"recoveryCode\")"))
  }

  /// The cloud beside a line means the server can't be reached, and only that: "This ask changed. Decide again." had it.
  @Test func onlyAnOfflineLineHasTheCloud() throws {
    for name in ["AsksViews", "CirclesViews"] {
      let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/\(name).swift"), encoding: .utf8)
      for line in text.components(separatedBy: "\n") where line.contains("ContourNotice(notice: .init(text: n.text") {
        #expect(line.contains("icon: n.offline ? \"icloud.slash\" : \"info.circle\""), "\(name): \(line)")
      }
    }
  }

  /// What scrolls under a sheet's title stops at a hard edge, on the sheet's own background: under the soft one the label
  /// "Черновик, для справки" showed through the title "Написать самому".
  @Test func aSheetsTitleHasAHardEdge() throws {
    let text = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/SecretsPieces.swift"), encoding: .utf8)
    let from = try #require(text.range(of: "private func stack(actionAtBottom: Bool)"))
    let stack = text[from.upperBound...].prefix(4000)
    #expect(stack.contains(".scrollEdgeEffectStyle(.hard, for: .top)"))
  }

  @Test func halfHeightSheetsAreOneComponent() throws {
    let files = try Self.files()
    #expect(files.count > 100 && files.contains { $0.0 == "iOS/App/GraphsScreen.swift" })
    let own = Self.own(files)
    #expect(own.count == 1 && own[0].hasPrefix("Sources/SuslikUI/Platform.swift:"), "Use halfSheet() for a half-height sheet:\n\(own.joined(separator: "\n"))")
    #expect(own.first?.contains("presentationBackground(Color.textPage)") == true, "the one component's background is solid")
    #expect(files.filter { $0.1.contains(".halfSheet(") }.count >= 8, "the sheets use it")
    // and it sees one made anew
    #expect(Self.own([("A.swift", "    .presentationDetents([.medium, .large])")]).count == 1 && Self.own([("A.swift", "  .presentationBackground(.thinMaterial)")]).count == 1)
    #expect(Self.own([("A.swift", "  .presentationDetents([.fraction(0.4)])")]).count == 1 && Self.own([("A.swift", "  .presentationDetents([.large])")]).isEmpty)
  }
}
