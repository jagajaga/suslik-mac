// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

/// G8 (the extension standard's spec, §10; D20, D22): the connection screens are per kind, never per service. Over the
/// screens of Connections, Memory and Backups (`Connections*`, `Memory*`, `Backups*` in the Mac app, SuslikUI and the
/// iPhone app) and the kit's connection files (`Connect*`, `Extension*`, `Memory*`, `Backups*`, HistoryImport,
/// GoogleSetup):
///   (a) no string literal is an id of the bundled catalogue (catalog.json, read at test time: its extensions,
///       accounts and destinations; the six legacy connections are not in it until they are migrated), over these
///       files and every file of SuslikUI and the Secrets files too (never the demo's); the kit's and the Mac app's
///       Secrets files, which still carry the legacy Slack workspace card, only shrink-only against the merge base;
///   (b) shrink-only against the merge base: no `*Sheet: View` type, in any Swift file of the apps and the kit, that
///       the base did not have, ExtensionSheet aside (a new screen is a new kind in the schema, drawn by
///       ExtensionSheet, not a sheet of its own). One exception, read from the code and not from a list of names: a
///       new sheet whose body is drawn by the standard dialog, SecretsSheet, as its root (only `let`s before it, only
///       modifiers after it, a platform's own between `#if` and `#endif`). Circles' and Connected Susliks' dialogs
///       are not Connections extensions and have no kind in the schema to be drawn by ExtensionSheet; the one
///       standard dialog is what keeps each of them from being a one-off. A new sheet drawn any other way is reported
///       as before;
///   (c) ExtensionSheet's switches are over the extension model's enums (declared in Extensions.swift and
///       ConnectExtensions.swift): every label an enum case, never a string, a `where` or a binding of everything;
///       one of them is over every sign-in kind enums.json lists. The wire enums (SignIn.Kind, Facet, …) say exactly
///       what enums.json lists; the others (the states and sections built on them) are shrink-only against the base.
/// No word list: the ids come from the catalogue, the sheets from the base. Each rule is shown to fail on a copy of
/// these sources with one violation planted. Replaces ConnectionsGuardTests' fixed list of sheet names.
/// feature: connect.extensions
@Suite struct ExtensionStandardGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  // MARK: What is scanned

  /// [path], relative to the package: one of the files the rules read.
  static func inScope(_ path: String) -> Bool {
    guard path.hasSuffix(".swift") else { return false }
    let name = (path as NSString).lastPathComponent
    let screens = ["Connections", "Memory", "Backups"]
    if path.hasPrefix("Sources/SuslikKit/") {
      return (screens + ["Connect", "Extension"]).contains { name.hasPrefix($0) } || ["HistoryImport.swift", "GoogleSetup.swift"].contains(name)
    }
    if path.hasPrefix("Sources/SuslikUI/") || path.hasPrefix("Sources/Suslik/") || path.hasPrefix("iOS/") {
      return screens.contains { name.hasPrefix($0) }
    }
    return false
  }

  /// [path] is read by rule (a): the files above, every file of SuslikUI (the screens both apps share: Memory's and
  /// data health's words and icons among them) and the Secrets files of the kit and the apps; never the demo's.
  static func inLiteralScope(_ path: String) -> Bool {
    guard path.hasSuffix(".swift") else { return false }
    let name = (path as NSString).lastPathComponent
    if name.hasPrefix("Demo") { return false }
    return inScope(path) || path.hasPrefix("Sources/SuslikUI/") || (name.hasPrefix("Secrets")
      && ["Sources/SuslikKit/", "Sources/Suslik/", "iOS/"].contains(where: path.hasPrefix))
  }

  /// The Secrets files of the kit and the Mac app: they still carry the legacy Slack workspace card, whose wire field
  /// is the server's ("slack" in GET /secrets) until Slack's migration makes its workspaces accounts of the extension.
  /// Their catalogue-id literals may only shrink against the merge base (D22); everywhere else there are none.
  static func isLegacySecrets(_ path: String) -> Bool {
    let name = (path as NSString).lastPathComponent
    // Secrets' pane and pages moved into SuslikUI for the iPhone (#60) and stay legacy there; its shared pieces do not.
    return name.hasPrefix("Secrets") && (!path.hasPrefix("Sources/SuslikUI/") || Self.movedSecrets.contains(name))
  }

  /// The Secrets files that were the Mac app's before both apps shared them.
  static let movedSecrets: Set<String> = ["SecretsSettings.swift", "SecretsPages.swift"]

  /// The scanned files under [root] (the package, or a copy of it): path → text.
  static func sources(at root: URL, scope: (String) -> Bool = inScope) -> [String: String] {
    var out: [String: String] = [:]
    for top in ["Sources", "iOS"] {
      let dir = root.appendingPathComponent(top)
      for sub in FileManager.default.subpaths(atPath: dir.path) ?? [] where scope("\(top)/\(sub)") {
        if let text = try? String(contentsOf: dir.appendingPathComponent(sub), encoding: .utf8) { out["\(top)/\(sub)"] = text }
      }
    }
    return out
  }

  // MARK: A small Swift lexer

  /// A file read as Swift: every string literal's constant parts (a literal inside an interpolation counts; a
  /// multi-line literal's lines count one by one), and its shape: the code with comments removed and every string
  /// literal reduced to `""` (lines kept), which the declaration and switch scans read.
  struct Lexed { var shape: [Character]; var literals: [(line: Int, text: String)] }

  /// [keep]: a plain one-line literal (a name, a wire value) keeps its text in the shape, for reading raw values.
  static func lex(_ text: String, keep: Bool = false) -> Lexed {
    var l = Lexer(Array(text))
    l.keep = keep
    l.code(nested: false)
    return Lexed(shape: l.shape, literals: l.literals)
  }

  struct Lexer {
    let s: [Character]
    var i = 0, line = 1, emit = true, keep = false
    var shape: [Character] = [], literals: [(line: Int, text: String)] = []
    init(_ s: [Character]) { self.s = s }
    /// What a kept literal the lexer cannot read becomes.
    static let unreadable: Character = "\u{1}"

    func at(_ k: Int) -> Character? { k < s.count ? s[k] : nil }
    func starts(_ p: String, _ k: Int) -> Bool {
      var k = k
      for c in p { guard at(k) == c else { return false }; k += 1 }
      return true
    }
    mutating func put(_ c: Character) { if emit { shape.append(c) } }

    /// Code, up to the end, or (nested: an interpolation) up to its closing parenthesis.
    mutating func code(nested: Bool) {
      var depth = 0
      while i < s.count {
        let c = s[i]
        if starts("//", i) { while i < s.count, s[i] != "\n" { i += 1 }; continue }
        if starts("/*", i) { comment(); continue }
        if c == "#" || c == "\"" {
          var k = i
          while at(k) == "#" { k += 1 }
          if at(k) == "\"" { let h = k - i; i = k; string(hashes: h); continue }
        }
        if nested {
          if c == "(" { depth += 1 } else if c == ")" { if depth == 0 { i += 1; return }; depth -= 1 }
        }
        if c == "\n" { line += 1 }
        put(c)
        i += 1
      }
    }

    /// A block comment, nested ones included.
    mutating func comment() {
      var depth = 0
      while i < s.count {
        if starts("/*", i) { depth += 1; i += 2; continue }
        if starts("*/", i) { depth -= 1; i += 2; if depth == 0 { put(" "); return }; continue }
        if s[i] == "\n" { line += 1; put("\n") }
        i += 1
      }
    }

    /// A string literal at its opening quote, [h] `#`s already passed (a raw string's).
    mutating func string(hashes h: Int) {
      let first = line, outer = emit
      let multi = starts("\"\"\"", i)
      let quote = multi ? "\"\"\"" : "\"", pounds = String(repeating: "#", count: h), close = quote + pounds
      i += quote.count
      var parts: [String] = [], part = ""
      while i < s.count {
        if starts(close, i) { i += close.count; break }
        let c = s[i]
        if c == "\\", starts(pounds, i + 1) {
          let k = i + 1 + h
          if at(k) == "(" {
            parts.append(part); part = ""; i = k + 1
            emit = false; code(nested: true); emit = outer
            continue
          }
          if let e = at(k) { part.append("\\"); part.append(e); if e == "\n" { line += 1 }; i = k + 1; continue }
        }
        if c == "\n" { line += 1; if !multi { break } }
        part.append(c)
        i += 1
      }
      parts.append(part)
      for p in parts {
        let pieces = multi ? p.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) } : [p]
        for piece in pieces where !piece.isEmpty { literals.append((first, piece)) }
      }
      put("\"")
      // Anything else (an interpolation, a multi-line or unusual literal) is marked unreadable, never read as "".
      if keep {
        if !multi, parts.count == 1, parts[0].allSatisfy({ $0.isLetter || $0.isNumber || "_-.".contains($0) }) {
          for c in parts[0] { put(c) }
        } else {
          put(Self.unreadable)
        }
      }
      put("\"")
      for _ in first..<line { put("\n") }
    }
  }

  static func isIdent(_ c: Character) -> Bool { c == "_" || c.isLetter || c.isNumber }

  /// [w] as a whole word at [k] of [a]: not part of a longer name, a member (`.switch`) or a backticked name.
  static func word(_ a: [Character], _ k: Int, _ w: String) -> Bool {
    let n = w.count
    guard k + n <= a.count, a[k] == w.first else { return false }
    for (d, c) in w.enumerated() where a[k + d] != c { return false }
    if k > 0, isIdent(a[k - 1]) || [".", "`", "#", "$", "@"].contains(a[k - 1]) { return false }
    if k + n < a.count, isIdent(a[k + n]) || a[k + n] == "`" { return false }
    return true
  }

  /// The index of the bracket closing the one at [open] (any of `({[`, counted together).
  static func closing(_ a: [Character], _ open: Int) -> Int {
    var depth = 0
    for k in open..<a.count {
      if "({[".contains(a[k]) { depth += 1 } else if ")}]".contains(a[k]) { depth -= 1; if depth == 0 { return k } }
    }
    return a.count
  }

  static func lineOf(_ a: [Character], _ k: Int) -> Int { 1 + a[..<min(k, a.count)].filter { $0 == "\n" }.count }

  /// [k] begins a statement: only blanks back to a newline, the opening brace or a semicolon (so `if case`,
  /// `guard case` are not switch labels).
  static func atStatement(_ a: [Character], _ k: Int) -> Bool {
    var j = k - 1
    while j >= 0, a[j] == " " || a[j] == "\t" { j -= 1 }
    return j < 0 || "\n{;".contains(a[j])
  }

  /// The comma-separated parts of [s] at bracket depth 0.
  static func topLevelSplit(_ s: String, on sep: Character) -> [String] {
    var out: [String] = [], cur = "", depth = 0
    for c in s {
      if "({[".contains(c) { depth += 1 } else if ")}]".contains(c) { depth -= 1 }
      if c == sep, depth == 0 { out.append(cur); cur = "" } else { cur.append(c) }
    }
    out.append(cur)
    return out
  }

  // MARK: (a) No catalogue id as a string literal

  /// The bundled catalogue's ids: its extensions', accounts' and destinations'.
  static func catalogueIds() throws -> Set<String> {
    guard let data = ConnectResources.data("catalog.json"),
          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Unreadable("the bundled catalog.json") }
    var ids = Set<String>()
    for key in ["extensions", "accounts", "destinations"] {
      for e in json[key] as? [[String: Any]] ?? [] { if let id = e["id"] as? String { ids.insert(id) } }
    }
    return ids
  }

  struct Unreadable: Error, CustomStringConvertible { let what: String; init(_ what: String) { self.what = what }; var description: String { "cannot read \(what)" } }

  static func catalogueLiterals(_ files: [String: String], ids: Set<String>) -> [String] {
    files.sorted { $0.key < $1.key }.flatMap { path, text in
      lex(text).literals.filter { ids.contains($0.text) }.map { "\(path):\($0.line): \"\($0.text)\" is a catalogue id" }
    }
  }

  @Test func noLiteralIsACatalogueId() throws {
    let ids = try Self.catalogueIds()
    #expect(!ids.isEmpty, "the bundled catalogue lists no extension")
    let files = Self.sources(at: Self.root, scope: Self.inLiteralScope).filter { !Self.isLegacySecrets($0.key) }
    // The scope is there: the screens, the one sheet, the kit's model (a rename that empties it must not pass).
    for must in ["Sources/SuslikUI/ConnectionsExtension.swift", "Sources/SuslikUI/MemoryParts.swift", "Sources/SuslikKit/Extensions.swift",
                 "Sources/SuslikKit/ConnectExtensions.swift", "Sources/SuslikKit/Connections.swift", "Sources/SuslikUI/HealthWords.swift",
                 "Sources/SuslikUI/SecretsPieces.swift"] {
      #expect(files[must] != nil, "\(must) is scanned")
    }
    let found = Self.catalogueLiterals(files, ids: ids)
    #expect(found.isEmpty, """
      A screen or the kit names a service: draw it from its description (its kind, icon, words), never by its id.
      \(found.joined(separator: "\n"))
      """)
  }

  // MARK: (b) No sheet of its own beyond the merge base's (shrink-only)

  /// Every `*Sheet` type conforming to View (declared or extended so) in [files]: name → where.
  static func sheets(_ files: [String: String]) -> [String: String] {
    var out: [String: String] = [:]
    for (path, text) in files {
      guard text.contains("Sheet") else { continue }
      let a = lex(text).shape
      var k = 0
      while k < a.count {
        defer { k += 1 }
        guard let kw = ["struct", "class", "enum", "extension"].first(where: { word(a, k, $0) }) else { continue }
        var j = k + kw.count
        while j < a.count, a[j].isWhitespace { j += 1 }
        let start = j
        while j < a.count, isIdent(a[j]) { j += 1 }
        let name = String(a[start..<j])
        guard name.hasSuffix("Sheet"), let brace = a[j...].firstIndex(of: "{") else { continue }
        let header = String(a[j..<brace]).replacingOccurrences(of: #"<[^>]*>"#, with: "", options: .regularExpression)
        guard let colon = header.firstIndex(of: ":") else { continue }
        let conforms = header[header.index(after: colon)...].components(separatedBy: " where ").first ?? ""
        if conforms.split(separator: ",").contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines) == "View" }) {
          out[name] = out[name] ?? "\(path):\(lineOf(a, k))"
        }
      }
    }
    return out
  }

  /// [path] is read by rule (b): every Swift file of the apps and their kit, wherever it is and whatever its name.
  static func inSheetScope(_ path: String) -> Bool { path.hasSuffix(".swift") && (path.hasPrefix("Sources/") || path.hasPrefix("iOS/")) }

  /// The `*Sheet` types in [files] whose body is drawn by the standard dialog: `var body: some View {` whose
  /// statements are only `let`/`var`s, then `SecretsSheet(…)`, then only modifiers (lines starting with `.`, and the
  /// `#if`/`#endif` around a platform's own).
  static func drawnBySecretsSheet(_ files: [String: String]) -> Set<String> {
    var out: Set<String> = []
    for (_, text) in files where text.contains("SecretsSheet(") {
      let a = lex(text).shape
      var k = 0
      while k < a.count {
        defer { k += 1 }
        guard word(a, k, "struct") else { continue }
        var j = k + "struct".count
        while j < a.count, a[j].isWhitespace { j += 1 }
        let start = j
        while j < a.count, isIdent(a[j]) { j += 1 }
        let name = String(a[start..<j])
        guard name.hasSuffix("Sheet"), let brace = a[j...].firstIndex(of: "{") else { continue }
        let end = closing(a, brace)
        if bodyIsSecretsSheet(a, from: brace + 1, to: end) { out.insert(name) }
      }
    }
    return out
  }

  /// Whether the type's members between [from] and [to] hold a `body` drawn by SecretsSheet at its root.
  static func bodyIsSecretsSheet(_ a: [Character], from: Int, to: Int) -> Bool {
    var k = from
    while k < to {
      // only the type's own members: a nested type's or closure's are skipped whole
      if "({[".contains(a[k]) { k = closing(a, k) + 1; continue }
      guard word(a, k, "var") else { k += 1; continue }
      var j = k + 3
      while j < to, a[j].isWhitespace { j += 1 }
      guard word(a, j, "body") else { k += 1; continue }
      guard let open = a[j..<to].firstIndex(of: "{") else { return false }
      let close = closing(a, open)
      // its top-level statements, a line each (a bracket's inside stays with the line it opened on)
      var lines: [String] = [], line = "", m = open + 1
      while m < close {
        if "({[".contains(a[m]) { let c = closing(a, m); line += String(a[m...c]); m = c + 1; continue }
        if a[m] == "\n" || a[m] == ";" { lines.append(line); line = "" } else { line.append(a[m]) }
        m += 1
      }
      lines.append(line)
      let statements = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        .drop { $0.hasPrefix("let ") || $0.hasPrefix("var ") }
      guard let root = statements.first, root.hasPrefix("SecretsSheet(") else { return false }
      // after it, modifiers only (a platform's own between `#if` and `#endif`)
      return statements.dropFirst().allSatisfy { $0.hasPrefix(".") || ["#if ", "#elseif ", "#else", "#endif"].contains(where: $0.hasPrefix) }
    }
    return false
  }

  static func newSheets(now: [String: String], base: [String: String]) -> [String] {
    let had = Set(sheets(base).keys).union(["ExtensionSheet"]).union(drawnBySecretsSheet(now))
    return sheets(now).filter { !had.contains($0.key) }.sorted { $0.key < $1.key }.map {
      "\($0.value): \($0.key) is a sheet of its own the merge base did not have (shrink-only): draw it as a kind in ExtensionSheet"
    }
  }

  /// RUN with the base resolved; FAIL without one where it was expected (a pull request's run, or SHRINK_BASE naming a
  /// commit); otherwise SKIP (a copy without history, run by hand).
  enum Verdict: Equatable { case run, fail, skip }

  /// SHRINK_BASE as a commit to compare with: nil for unset, empty or all zeros (a new branch's "before" on push).
  static func shrinkBase(_ env: [String: String]) -> String? {
    let v = (env["SHRINK_BASE"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    return v.isEmpty || v.allSatisfy { $0 == "0" } ? nil : v
  }

  static func verdict(shrinkBase: String?, event: String?, resolved: Bool) -> Verdict {
    if resolved { return .run }
    return shrinkBase != nil || event == "pull_request" ? .fail : .skip
  }

  static func git(_ args: [String]) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["git", "-C", root.path] + args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
  }

  /// The commit to compare with (SHRINK_BASE, else `git merge-base origin/main HEAD`), or why there is none.
  static let base: (sha: String?, why: String, verdict: Verdict) = {
    let env = ProcessInfo.processInfo.environment
    let given = shrinkBase(env), event = env["GITHUB_EVENT_NAME"]
    func answer(_ sha: String?, _ why: String) -> (String?, String, Verdict) {
      let v = verdict(shrinkBase: given, event: event, resolved: sha != nil)
      if v != .run { print("ExtensionStandardGuardTests: \(v == .skip ? "skipped: " : "")no merge base: \(why)") }
      return (sha, why, v)
    }
    // This package's own checkout (not a copy without .git inside some other repository).
    guard let top = git(["rev-parse", "--show-toplevel"])?.trimmingCharacters(in: .whitespacesAndNewlines),
          URL(fileURLWithPath: top).resolvingSymlinksInPath().path == root.resolvingSymlinksInPath().path else {
      return answer(nil, "\(root.path) is not a git checkout (a copy without its history)")
    }
    if let given {
      guard let sha = git(["rev-parse", "--verify", "--quiet", "\(given)^{commit}"]) else {
        return answer(nil, "SHRINK_BASE \(given) is not a commit here (a shallow checkout?)")
      }
      return answer(sha.trimmingCharacters(in: .whitespacesAndNewlines), "SHRINK_BASE")
    }
    guard let sha = git(["merge-base", "origin/main", "HEAD"]) else {
      return answer(nil, "no merge base of origin/main and HEAD (no origin/main, or a shallow checkout)")
    }
    return answer(sha.trimmingCharacters(in: .whitespacesAndNewlines), "git merge-base origin/main HEAD")
  }()

  /// The scanned files as they are at [sha]; [containing]: only those whose text has it (`git grep`).
  static func files(at sha: String, scope: (String) -> Bool = inScope, containing: String? = nil) -> [String: String]? {
    let paths: [String]
    if let containing {
      // git grep exits 1 when nothing matches: no file then.
      let found = git(["grep", "-l", "-F", "-e", containing, sha, "--", "Sources", "iOS"]) ?? ""
      paths = found.split(separator: "\n").map { String($0.dropFirst(sha.count + 1)) }
    } else {
      guard let list = git(["ls-tree", "-r", "--name-only", sha]) else { return nil }
      paths = list.split(separator: "\n").map(String.init)
    }
    var out: [String: String] = [:]
    for path in paths where scope(path) {
      guard let text = git(["show", "\(sha):\(path)"]) else { return nil }
      out[path] = text
    }
    return out
  }

  @Test(.enabled(if: ExtensionStandardGuardTests.base.verdict != .skip,
                 Comment(rawValue: "skipped: no merge base: \(ExtensionStandardGuardTests.base.why)")))
  func noSheetOfItsOwnBeyondTheMergeBase() throws {
    guard let sha = Self.base.sha else {
      Issue.record("""
        No merge base where one was expected (a pull request's run, or SHRINK_BASE set): \(Self.base.why). The shrink-only \
        rule needs the history: check out with fetch-depth: 0 and set SHRINK_BASE to the pull request's base.
        """)
      return
    }
    let then = try #require(Self.files(at: sha, scope: Self.inSheetScope, containing: "Sheet"), "the apps' files at \(sha)")
    #expect(!Self.sheets(then).isEmpty, "the base \(sha) has sheets (its files were read)")
    let found = Self.newSheets(now: Self.sources(at: Self.root, scope: Self.inSheetScope), base: then)
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  /// "path: id" → how many literals in [files] (the legacy Secrets files) equal a catalogue id.
  static func idLiteralCounts(_ files: [String: String], ids: Set<String>) -> [String: Int] {
    var out: [String: Int] = [:]
    for (path, text) in files { for l in lex(text).literals where ids.contains(l.text) { out["\(path): \"\(l.text)\"", default: 0] += 1 } }
    return out
  }

  static func grownIdLiterals(now: [String: String], base: [String: String], ids: Set<String>) -> [String] {
    let then = idLiteralCounts(base, ids: ids)
    return idLiteralCounts(now, ids: ids).filter { $0.value > then[$0.key, default: 0] }.sorted { $0.key < $1.key }.map {
      "\($0.key): \($0.value) catalogue-id literals, \(then[$0.key, default: 0]) at the merge base (shrink-only): draw it from its description"
    }
  }

  @Test(.enabled(if: ExtensionStandardGuardTests.base.verdict != .skip,
                 Comment(rawValue: "skipped: no merge base: \(ExtensionStandardGuardTests.base.why)")))
  func theSecretsFilesCatalogueIdsOnlyShrink() throws {
    guard let sha = Self.base.sha else {
      Issue.record("No merge base where one was expected (a pull request's run, or SHRINK_BASE set): \(Self.base.why).")
      return
    }
    let scope = { (p: String) in Self.inLiteralScope(p) && Self.isLegacySecrets(p) }
    let then = try #require(Self.files(at: sha, scope: scope), "the Secrets files at \(sha)")
    let found = Self.grownIdLiterals(now: Self.sources(at: Self.root, scope: scope), base: then, ids: try Self.catalogueIds())
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  /// The decision is what keeps a pull request from passing with the rule skipped.
  @Test func theShrinkOnlyRuleFailsWhereItMustNotSkip() {
    #expect(Self.shrinkBase([:]) == nil && Self.shrinkBase(["SHRINK_BASE": ""]) == nil)
    #expect(Self.shrinkBase(["SHRINK_BASE": "0000000000000000000000000000000000000000"]) == nil)
    #expect(Self.shrinkBase(["SHRINK_BASE": " 1a2b3c\n"]) == "1a2b3c")
    for given in [nil, "1a2b3c"] as [String?] {
      for event in [nil, "push", "pull_request", "schedule", "workflow_dispatch"] as [String?] {
        #expect(Self.verdict(shrinkBase: given, event: event, resolved: true) == .run)
        let expected: Verdict = given != nil || event == "pull_request" ? .fail : .skip
        #expect(Self.verdict(shrinkBase: given, event: event, resolved: false) == expected, "\(given ?? "-") \(event ?? "-")")
      }
    }
  }

  // MARK: (c) ExtensionSheet switches over the extension model's enums

  /// An enum declared in the kit's extension model: its qualified name (SignIn.Kind), whether it is one of the schema's
  /// wire enums (WireKind), its cases (name, raw value) and, for a wire one, its enums.json key.
  struct EnumDecl: Equatable {
    var name: String, wire: Bool, cases: [Case], key: String?
    struct Case: Equatable { var name: String, raw: String }
  }

  /// The model's files: the only places an enum ExtensionSheet switches over may be declared.
  static let modelFiles = ["Sources/SuslikKit/Extensions.swift", "Sources/SuslikKit/ConnectExtensions.swift"]

  /// Every enum declared in [text], named through the types and extensions around it.
  static func enumDecls(_ text: String) -> [EnumDecl] {
    let a = lex(text, keep: true).shape
    var out: [EnumDecl] = [], scopes: [(name: String, end: Int)] = []
    for k in a.indices {
      while let last = scopes.last, last.end <= k { scopes.removeLast() }
      guard let kw = ["struct", "class", "enum", "extension", "actor", "protocol"].first(where: { word(a, k, $0) }) else { continue }
      var j = k + kw.count
      while j < a.count, a[j].isWhitespace { j += 1 }
      let start = j
      while j < a.count, isIdent(a[j]) || a[j] == "." { j += 1 }
      let name = String(a[start..<j])
      guard !name.isEmpty, let open = a[j...].firstIndex(of: "{"), !a[j..<open].contains(";"), !a[j..<open].contains("}") else { continue }
      let end = closing(a, open), qualified = scopes.last.map { "\($0.name).\(name)" } ?? name
      scopes.append((qualified, end))
      guard kw == "enum" else { continue }
      let header = String(a[j..<open])
      var decl = EnumDecl(name: qualified, wire: header.range(of: #"\bWireKind\b"#, options: .regularExpression) != nil, cases: [], key: nil)
      var p = open + 1, depth = 0
      while p < end {
        if "({[".contains(a[p]) { depth += 1 } else if ")}]".contains(a[p]) { depth -= 1 }
        if depth == 0, word(a, p, "case"), atStatement(a, p) {
          var stop = p + 4
          while stop < end, a[stop] != "\n", a[stop] != ";", a[stop] != "}" { stop += 1 }
          for item in topLevelSplit(String(a[(p + 4)..<stop]), on: ",") {
            let t = item.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "`", with: "")
            let n = String(t.prefix(while: isIdent))
            guard !n.isEmpty else { continue }
            let raw = t.range(of: #"=\s*"([^"]*)""#, options: .regularExpression).map { String(t[$0].drop { $0 != "\"" }.dropFirst().dropLast()) }
            decl.cases.append(.init(name: n, raw: raw ?? n))
          }
          p = stop
          continue
        }
        p += 1
      }
      let body = String(a[open..<end])
      if let r = body.range(of: #"enumsKey\s*=\s*"[^"]*""#, options: .regularExpression) {
        decl.key = String(body[r].drop { $0 != "\"" }.dropFirst().dropLast())
      }
      out.append(decl)
    }
    return out
  }

  static func modelEnums(_ files: [String: String]) -> [EnumDecl] { modelFiles.flatMap { enumDecls(files[$0] ?? "") } }

  /// The wire enums say exactly what the bundled enums.json lists, in its order (`unknown`, "", aside); SignIn.Kind and
  /// Facet are among them.
  static func wireProblems(_ decls: [EnumDecl], enums: [String: [String]]) -> [String] {
    var problems: [String] = []
    for d in decls where d.wire {
      guard let key = d.key, let listed = enums[key] else {
        problems.append("\(d.name) is a wire enum (WireKind) with no enumsKey that enums.json lists"); continue
      }
      // Only `unknown = ""` is not on the wire; every other raw value is read, and none is empty.
      var raws: [String] = []
      for c in d.cases {
        if c.raw.contains(Lexer.unreadable) {
          problems.append("\(d.name).\(c.name): a raw value this guard cannot read (write it as a plain literal)")
        } else if c.name == "unknown" {
          if !c.raw.isEmpty { problems.append("\(d.name).unknown must be \"\" (it is never on the wire)") }
        } else if c.raw.isEmpty {
          problems.append("\(d.name).\(c.name): an empty raw value (only unknown is \"\")")
        } else {
          raws.append(c.raw)
        }
      }
      if raws != listed { problems.append("\(d.name)'s cases (\(raws.joined(separator: ", "))) are not enums.json's \(key) (\(listed.joined(separator: ", ")))") }
    }
    for must in ["SignIn.Kind", "Facet"] where !decls.contains(where: { $0.name == must && $0.wire }) {
      problems.append("no wire enum \(must) in the model's files")
    }
    return problems
  }

  /// The enums ExtensionSheet may switch over besides the schema's: their cases by qualified name (those with cases).
  static func otherEnums(_ decls: [EnumDecl]) -> [String: Set<String>] {
    Dictionary(decls.filter { !$0.wire && !$0.cases.isEmpty }.map { ($0.name, Set($0.cases.map(\.name))) }, uniquingKeysWith: { $0.union($1) })
  }

  /// The other enums this standard's first change brings, while the merge base (main) does not have them yet. Honoured
  /// only while the base has no Extensions.swift (the model): once the standard is merged it switches itself off and
  /// cannot be reused to let a new enum in. As "plus ExtensionSheet" is for rule (b).
  static let introduced: [String: Set<String>] = [
    "ExtensionLayout.Section": ["header", "signin", "accounts", "stores", "runs", "memory", "backup", "settings", "end"],
    "ExtensionLayout.BlockState": ["ready", "waiting", "notBuilt", "unknownKind"],
    "YourConnectorRow": ["ext", "old"],
    "SignIn.Login.State": ["openURL", "input", "qr", "done", "unknown"],
    "Extension.Source": ["builtin", "custom"],
    "Extension.Setting.Kind": ["text", "digits", "number", "switch", "choice", "accounts", "email", "unknown"],
  ]

  /// Shrink-only: no other enum, and no case of one, beyond the base's (and those introduced above).
  static func grownEnums(now: [String: Set<String>], base: [String: Set<String>], baseHasModel: Bool) -> [String] {
    let introduced = baseHasModel ? [:] : Self.introduced
    return now.sorted { $0.key < $1.key }.compactMap { name, cases in
      guard let had = base[name] ?? introduced[name] else {
        return "\(name) is an enum ExtensionSheet could switch over that the merge base did not have (shrink-only): a new kind is the schema's"
      }
      let more = cases.subtracting(had.union(introduced[name] ?? []))
      return more.isEmpty ? nil : "\(name) gained \(more.sorted().joined(separator: ", ")) beyond the merge base (shrink-only)"
    }
  }

  /// The case names ExtensionSheet may use: the model's enums'.
  static func allowedCases(_ files: [String: String]) -> Set<String> { Set(modelEnums(files).flatMap { $0.cases.map(\.name) }) }

  static func bundledEnums() throws -> [String: [String]] {
    guard let data = ConnectResources.data("enums.json"), let enums = try JSONSerialization.jsonObject(with: data) as? [String: [String]] else {
      throw Unreadable("the bundled enums.json")
    }
    return enums
  }

  @Test func theWireEnumsAreTheSchemas() throws {
    let found = Self.wireProblems(Self.modelEnums(Self.sources(at: Self.root)), enums: try Self.bundledEnums())
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  @Test(.enabled(if: ExtensionStandardGuardTests.base.verdict != .skip,
                 Comment(rawValue: "skipped: no merge base: \(ExtensionStandardGuardTests.base.why)")))
  func theSheetsOtherEnumsOnlyShrink() throws {
    guard let sha = Self.base.sha else {
      Issue.record("No merge base where one was expected (a pull request's run, or SHRINK_BASE set): \(Self.base.why).")
      return
    }
    let then = try #require(Self.files(at: sha, scope: { Self.modelFiles.contains($0) }), "the model's files at \(sha)")
    let found = Self.grownEnums(now: Self.otherEnums(Self.modelEnums(Self.sources(at: Self.root))), base: Self.otherEnums(Self.modelEnums(then)),
                                baseHasModel: then[Self.modelFiles[0]] != nil)
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  /// The Swift case names of the sign-in kinds the bundled enums.json lists (each decoded as SignIn.Kind).
  static func schemaKinds() throws -> Set<String> {
    guard let data = ConnectResources.data("enums.json"),
          let enums = try JSONSerialization.jsonObject(with: data) as? [String: [String]], let kinds = enums[SignIn.Kind.enumsKey] else {
      throw Unreadable("the bundled enums.json's \(SignIn.Kind.enumsKey)")
    }
    return Set(kinds.map { SignIn.Kind(rawValue: $0).map { String(describing: $0) } ?? "<\($0): no case in SignIn.Kind>" })
  }

  static func sheetSwitchProblems(_ files: [String: String], allowed: Set<String>, kinds: Set<String>) -> [String] {
    var problems: [String] = [], labelSets: [Set<String>] = [], sawSheet = false
    for (path, text) in files.sorted(by: { $0.key < $1.key }) {
      let a = lex(text).shape
      // The file declaring ExtensionSheet (its helpers and row with it), and ExtensionSheet's extensions elsewhere.
      var regions: [Range<Int>] = []
      if a.indices.contains(where: { word(a, $0, "struct") && String(a[$0...].prefix(40)).range(of: #"^struct\s+ExtensionSheet\b"#, options: .regularExpression) != nil }) {
        regions = [0..<a.count]
      } else {
        for k in a.indices where word(a, k, "extension")
          && String(a[k...].prefix(40)).range(of: #"^extension\s+ExtensionSheet\b"#, options: .regularExpression) != nil {
          if let open = a[k...].firstIndex(of: "{") { regions.append(open..<closing(a, open)) }
        }
      }
      sawSheet = sawSheet || !regions.isEmpty
      for region in regions {
        for k in region where word(a, k, "switch") {
          // The body: the first brace after the subject at bracket depth 0.
          var j = k + 6, depth = 0
          while j < region.upperBound {
            if a[j] == "{", depth == 0 { break }
            if "([".contains(a[j]) { depth += 1 } else if ")]".contains(a[j]) { depth -= 1 }
            j += 1
          }
          guard j < region.upperBound else { continue }
          let end = closing(a, j)
          var labels = Set<String>(), p = j + 1
          depth = 0
          while p < end {
            if "({[".contains(a[p]) { depth += 1 } else if ")}]".contains(a[p]) { depth -= 1 }
            guard depth == 0, word(a, p, "case"), atStatement(a, p) else { p += 1; continue }
            var q = p + 4, d = 0
            while q < end, !(a[q] == ":" && d == 0) {
              if "([".contains(a[q]) { d += 1 } else if ")]".contains(a[q]) { d -= 1 }
              q += 1
            }
            let label = String(a[(p + 4)..<q]).trimmingCharacters(in: .whitespacesAndNewlines)
            let at = "\(path):\(lineOf(a, p))"
            if label.contains("\"") {
              problems.append("\(at): case \(label): a string case (switch over SignIn.Kind / Facet, not over text)")
            } else if label.range(of: #"\bwhere\b"#, options: .regularExpression) != nil {
              problems.append("\(at): case \(label): a where clause (switch over SignIn.Kind / Facet, not over a condition)")
            } else {
              for item in topLevelSplit(label, on: ",") {
                var t = item.trimmingCharacters(in: .whitespacesAndNewlines)
                for bind in ["let ", "var "] where t.hasPrefix(bind) { t = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces) }
                let name = t.hasPrefix(".") ? String(t.dropFirst().replacingOccurrences(of: "`", with: "").prefix(while: isIdent)) : ""
                let rest = t.hasPrefix(".") ? t.dropFirst(1 + name.count).replacingOccurrences(of: "`", with: "") : t
                if name.isEmpty || !(rest.isEmpty || rest.hasPrefix("(")) || !allowed.contains(name) {
                  problems.append("\(at): case \(t): not a case of the extension model's enums (SignIn.Kind, Facet, …)")
                } else {
                  labels.insert(name)
                }
              }
            }
            p = q
          }
          labelSets.append(labels)
        }
      }
    }
    if !sawSheet { problems.append("no ExtensionSheet in the scanned files") }
    if !labelSets.contains(where: { kinds.isSubset(of: $0) }) {
      problems.append("ExtensionSheet has no switch over every sign-in kind of the schema (enums.json authKind: \(kinds.sorted().joined(separator: ", ")))")
    }
    return problems
  }

  @Test func extensionSheetSwitchesOverTheSchemasEnums() throws {
    let files = Self.sources(at: Self.root)
    let allowed = Self.allowedCases(files)
    // The model's enums were found (SignIn.Kind's and Facet's cases among them).
    #expect(allowed.isSuperset(of: SignIn.Kind.allCases.map { String(describing: $0) } + Facet.allCases.map { String(describing: $0) }))
    let found = Self.sheetSwitchProblems(files, allowed: allowed, kinds: try Self.schemaKinds())
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  // MARK: Mutants: each rule fails on a copy with one violation planted

  static let sheetFile = "Sources/SuslikUI/ConnectionsExtension.swift"

  /// [files] written to a fresh folder and read back through the same scan (removed afterwards).
  static func throughACopy(_ files: [String: String], scope: (String) -> Bool = inScope, _ body: ([String: String]) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("g8-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    for (path, text) in files {
      let url = dir.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try text.write(to: url, atomically: true, encoding: .utf8)
    }
    let copy = sources(at: dir, scope: scope)
    #expect(copy == files.filter { scope($0.key) }, "the copy reads back as written")
    try body(copy)
  }

  static func planted(_ code: String, in path: String = sheetFile, scope: (String) -> Bool = inScope) throws -> [String: String] {
    var files = sources(at: root, scope: scope)
    let text = try #require(files[path], "\(path) is scanned")
    files[path] = text + "\n" + code + "\n"
    return files
  }

  @Test func aCatalogueIdLiteralIsReported() throws {
    let ids = try Self.catalogueIds()
    let id = try #require(ids.sorted().first)
    try Self.throughACopy(try Self.planted("""
      private let probeA = "\(id)"
      private let probeB = "x\\(["\(id)"].count)y"
      private let probeC = #"\(id)"#
      private let probeD = \"""
          \(id)
          \"""
      // "\(id)" in a comment is not a use
      /* "\(id)" /* nested */ either */
      """)) { files in
      let found = Self.catalogueLiterals(files, ids: ids)
      #expect(found.count == 4, "a plain literal, one inside an interpolation, a raw one and a multi-line one:\n\(found.joined(separator: "\n"))")
      #expect(found.allSatisfy { $0.hasPrefix(Self.sheetFile) && $0.contains("\"\(id)\"") })
    }
  }

  @Test func aNewSheetOfItsOwnIsReported() throws {
    let now = Self.sources(at: Self.root)
    try Self.throughACopy(try Self.planted("""
      struct FooSheet: View {
        var body: some View { EmptyView() }
      }
      // struct BarSheet: View {} in a comment is not one
      private let probe = "struct BazSheet: View {}"
      """)) { files in
      let found = Self.newSheets(now: files, base: now)
      #expect(found.count == 1 && found.first?.contains("FooSheet") == true, "\(found.joined(separator: "\n"))")
      // One the base already had is not new; nor is the one sheet.
      #expect(Self.newSheets(now: files, base: files).isEmpty)
      #expect(Self.sheets(files)["ExtensionSheet"] != nil && Self.newSheets(now: now, base: [:]).allSatisfy { !$0.contains(" ExtensionSheet is ") })
    }
    // A new one drawn by the standard dialog is not reported; one drawn by hand, or with the dialog inside something
    // else, still is.
    try Self.throughACopy(try Self.planted("""
      struct FooSheet: View {
        let close: () -> Void
        var body: some View {
          let title = "Foo"
          SecretsSheet(title: title, width: 460, close: close) {
            Text("x")
          }
          .sheetWidth(460)
        }
      }
      struct BarSheet: View {
        var body: some View {
          VStack { Text("x"); Button("Done") {} }
        }
      }
      struct BazSheet: View {
        let close: () -> Void
        var body: some View {
          VStack { SecretsSheet(title: "Baz", close: close) { Text("x") } }
        }
      }
      struct QuxSheet: View {
        let close: () -> Void
        var body: some View {
          SecretsSheet(title: "Qux", close: close) { Text("x") }
          Text("and something of its own beside it")
        }
      }
      """)) { files in
      let found = Self.newSheets(now: files, base: now)
      #expect(!found.contains { $0.contains("FooSheet") }, "\(found.joined(separator: "\n"))")
      #expect(["BarSheet", "BazSheet", "QuxSheet"].allSatisfy { n in found.contains { $0.contains(" \(n) is ") } },
              "\(found.joined(separator: "\n"))")
    }
    // Renaming one of the base's sheets is a new sheet too.
    var renamed = now
    let standard = Self.drawnBySecretsSheet(now)
    let (name, place) = try #require(Self.sheets(now).first { $0.key != "ExtensionSheet" && !standard.contains($0.key) })
    let path = String(place.prefix { $0 != ":" })
    renamed[path] = renamed[path]?.replacingOccurrences(of: "struct \(name)", with: "struct Other\(name)")
    #expect(Self.newSheets(now: renamed, base: now).contains { $0.contains("Other\(name)") })
  }

  @Test func aStringCaseInTheSheetsSwitchIsReported() throws {
    let kinds = try Self.schemaKinds()
    let clean = Self.sources(at: Self.root)
    let allowed = Self.allowedCases(clean)
    for (label, why) in [("case \"x\":", "a string case"), ("case let k where k.rawValue == \"x\":", "a string case"),
                         ("case let k where k == .token:", "a where clause"), ("case .passkey:", "not a case"), ("case let k:", "not a case")] {
      try Self.throughACopy(try Self.planted("""
        extension ExtensionSheet {
          func probe(_ k: SignIn.Kind) -> Int {
            switch k {
            \(label) 1
            default: 0
            }
          }
        }
        """)) { files in
        let found = Self.sheetSwitchProblems(files, allowed: allowed, kinds: kinds)
        #expect(found.count == 1 && found.first?.contains(why) == true, "\(label)\n\(found.joined(separator: "\n"))")
      }
    }
    // `if case` in a case's body is not a label; a binding of a case's value is fine.
    try Self.throughACopy(try Self.planted("""
      extension ExtensionSheet {
        func probe(_ k: SignIn.Kind, _ s: ExtState) -> Int {
          switch k {
          case .oauth2: if case .late = s { return 2 }; return 1
          default: return 0
          }
        }
      }
      """)) { files in
      #expect(Self.sheetSwitchProblems(files, allowed: allowed, kinds: kinds).isEmpty)
    }
    // A sign-in kind the schema gains that no switch of the sheet names; and no sheet at all.
    #expect(Self.sheetSwitchProblems(clean, allowed: allowed, kinds: kinds.union(["passkey"])).contains { $0.contains("no switch over every sign-in kind") })
    var gone = clean
    gone[Self.sheetFile] = nil
    #expect(Self.sheetSwitchProblems(gone, allowed: allowed, kinds: kinds).contains("no ExtensionSheet in the scanned files"))
  }

  /// The widened scope: any file of SuslikUI and the Secrets files are read; the demo's are not. The legacy Secrets
  /// files' ids may not grow.
  @Test func aCatalogueIdLiteralAnywhereInTheSharedScreensIsReported() throws {
    let ids = try Self.catalogueIds()
    let id = try #require(ids.sorted().first)
    var files = Self.sources(at: Self.root, scope: Self.inLiteralScope)
    files["Sources/SuslikUI/HealthWords.swift", default: ""] += "\nprivate let probe = \"\(id)\"\n"
    files["Sources/SuslikUI/ProbeView.swift"] = "let probe = \"\(id)\"\n"
    files["Sources/SuslikUI/SecretsPieces.swift", default: ""] += "\nprivate let probe = \"\(id)\"\n"
    files["Sources/SuslikKit/DemoProbe.swift"] = "let probe = \"\(id)\"\n"
    try Self.throughACopy(files, scope: Self.inLiteralScope) { copy in
      #expect(copy["Sources/SuslikKit/DemoProbe.swift"] == nil, "the demo's files are not read")
      let found = Self.catalogueLiterals(copy.filter { !Self.isLegacySecrets($0.key) }, ids: ids)
      #expect(found.count == 3 && ["HealthWords", "ProbeView", "SecretsPieces"].allSatisfy { n in found.contains { $0.contains(n) } },
              "\(found.joined(separator: "\n"))")
    }
    let scope = { (p: String) in Self.inLiteralScope(p) && Self.isLegacySecrets(p) }
    let secrets = Self.sources(at: Self.root, scope: scope)
    #expect(secrets["Sources/SuslikKit/Secrets.swift"] != nil && secrets["Sources/SuslikUI/SecretsPages.swift"] != nil && secrets["Sources/SuslikUI/SecretsPieces.swift"] == nil)
    try Self.throughACopy(try Self.planted("private let probe = \"\(id)\"", in: "Sources/SuslikKit/Secrets.swift", scope: scope), scope: scope) { copy in
      let found = Self.grownIdLiterals(now: copy, base: secrets, ids: ids)
      #expect(found.count == 1 && found.first?.hasPrefix("Sources/SuslikKit/Secrets.swift") == true, "\(found.joined(separator: "\n"))")
      #expect(Self.grownIdLiterals(now: secrets, base: copy, ids: ids).isEmpty, "fewer is fine")
    }
  }

  /// Rule (b) reads every Swift file of the apps: a sheet in a new file, whatever its name or folder, is new.
  @Test func aNewSheetInAnyFileIsReported() throws {
    let now = Self.sources(at: Self.root, scope: Self.inSheetScope)
    #expect(now.count > Self.sources(at: Self.root).count, "more than the name-prefixed files")
    var files = now
    files["Sources/SuslikUI/ProbePanel.swift"] = "import SwiftUI\nstruct ProbeSheet: View {\n  var body: some View { EmptyView() }\n}\n"
    files["Sources/Suslik/Deep/Er/Probe.swift"] = "import SwiftUI\nextension DeepProbeSheet: View {}\n"
    try Self.throughACopy(files, scope: Self.inSheetScope) { copy in
      let found = Self.newSheets(now: copy, base: now)
      #expect(found.count == 2 && found.contains { $0.hasPrefix("Sources/SuslikUI/ProbePanel.swift:2: ProbeSheet") }
              && found.contains { $0.hasPrefix("Sources/Suslik/Deep/Er/Probe.swift:2: DeepProbeSheet") }, "\(found.joined(separator: "\n"))")
    }
  }

  /// Rule (c)'s enums: one declared beside the sheet is not the model's; a new one in the model's files, or a new case
  /// of one, is caught against the base; a wire enum must say what enums.json says.
  @Test func anEnumOfItsOwnIsReported() throws {
    let kinds = try Self.schemaKinds(), enums = try Self.bundledEnums()
    let clean = Self.sources(at: Self.root)
    try Self.throughACopy(try Self.planted("""
      enum Probe { case x }
      extension ExtensionSheet {
        func probe(_ p: Probe) -> Int {
          switch p {
          case .x: 1
          }
        }
      }
      """)) { files in
      let found = Self.sheetSwitchProblems(files, allowed: Self.allowedCases(files), kinds: kinds)
      #expect(found.count == 1 && found.first?.contains("case .x: not a case of the extension model's enums") == true, "\(found.joined(separator: "\n"))")
    }
    let base = Self.otherEnums(Self.modelEnums(clean))
    #expect(Self.grownEnums(now: base, base: [:], baseHasModel: false).isEmpty, "the enums the standard brings, while main has no model")
    // Once the base has the model, `introduced` is off: an enum the base lacks is new even if it is listed there.
    var lost = base
    lost["ExtensionLayout.BlockState"] = nil
    let off = Self.grownEnums(now: base, base: lost, baseHasModel: true)
    #expect(off == ["ExtensionLayout.BlockState is an enum ExtensionSheet could switch over that the merge base did not have (shrink-only): a new kind is the schema's"], "\(off)")
    #expect(Self.grownEnums(now: base, base: lost, baseHasModel: false).isEmpty)
    let layout = "Sources/SuslikKit/ConnectExtensions.swift", model = "Sources/SuslikKit/Extensions.swift"
    try Self.throughACopy(try Self.planted("public enum Probe { case x }", in: layout)) { files in
      // Declared in the model, it is allowed in a switch, but it is new against the base.
      #expect(Self.allowedCases(files).contains("x"))
      let found = Self.grownEnums(now: Self.otherEnums(Self.modelEnums(files)), base: base, baseHasModel: true)
      #expect(found.count == 1 && found.first?.hasPrefix("Probe is an enum") == true, "\(found.joined(separator: "\n"))")
    }
    var grown = clean
    grown[layout] = try #require(grown[layout]).replacingOccurrences(of: "case header, signin,", with: "case header, probe, signin,")
    let more = Self.grownEnums(now: Self.otherEnums(Self.modelEnums(grown)), base: base, baseHasModel: true)
    #expect(more == ["ExtensionLayout.Section gained probe beyond the merge base (shrink-only)"], "\(more)")
    // The wire enums: clean; a kind enums.json does not list; a wire enum of its own.
    #expect(Self.wireProblems(Self.modelEnums(clean), enums: enums).isEmpty)
    var wire = clean
    wire[model] = try #require(wire[model]).replacingOccurrences(of: "case needsNothing = \"none\",", with: "case needsNothing = \"none\", passkey,")
    wire[model]! += "\npublic enum Probe: String, WireKind { case x }\n"
    let bad = Self.wireProblems(Self.modelEnums(wire), enums: enums)
    #expect(bad.count == 2 && bad.contains { $0.hasPrefix("SignIn.Kind's cases") } && bad.contains { $0.hasPrefix("Probe is a wire enum") }, "\(bad)")
    // Raw values: only unknown is ""; an empty one, an unknown that is not "", or one the lexer cannot read fails.
    let probe: [String: [String]] = ["probe": ["a", "b"]]
    func rawProblems(_ cases: String) -> [String] {
      Self.wireProblems(Self.enumDecls("public enum P: String, WireKind {\n  \(cases)\n  public static let enumsKey = \"probe\"\n}\n"), enums: probe)
        .filter { !$0.hasPrefix("no wire enum") }
    }
    #expect(rawProblems("case a, b, unknown = \"\"").isEmpty)
    #expect(rawProblems("case a = \"a\", b = \"\", unknown = \"\"").contains("P.b: an empty raw value (only unknown is \"\")"))
    #expect(rawProblems("case a, b, unknown = \"u\"").contains("P.unknown must be \"\" (it is never on the wire)"))
    #expect(rawProblems("case a = \"\\(x)\", b, unknown = \"\"").contains { $0.hasPrefix("P.a: a raw value this guard cannot read") })
    #expect(rawProblems("case a = \"a b\", b, unknown = \"\"").contains { $0.hasPrefix("P.a: a raw value this guard cannot read") })
  }
}
