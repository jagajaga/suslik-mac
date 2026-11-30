import CryptoKit
import Foundation

// feature: chat.files
/// One folder or file directly inside a folder of the app's, named by an id or a name that came from elsewhere (the
/// server's file ids and names, a chat's title). It is one path part, whatever the text holds. An ordinary id or name
/// is used as it is; one that can't be a part is replaced by its hash.
///
/// The result is checked as the system will get it, for the URL itself and for its `path` (callers use both): the
/// parent and exactly one part more. The URL returned is the one checked. When the hash does not pass either, it
/// throws: that one file can't be kept.
public enum SafeFilePath {
  /// The folder for [id] in [parent].
  public static func folder(id: String, in parent: URL) throws -> URL { try folder(id: id, in: parent, forms: .system) }

  /// The file named [name] in [parent]. A "/" or a zero byte left in the name becomes "-".
  public static func file(named name: String, in parent: URL) throws -> URL { try file(named: name, in: parent, forms: .system) }

  /// The folder named by the last part of [title] in [parent] ([other] when that is none), as a zip names its folder.
  public static func folder(titled title: String, or other: String, in parent: URL) throws -> URL {
    // Split by bytes: as characters, a "/" with a combining mark after it is not "/".
    let last = title.utf8.split(separator: slash).last.map { String(decoding: $0, as: UTF8.self) } ?? ""
    let name = isPart(last) ? last : other
    return try child([name, hash(name)], in: parent, isFolder: true, forms: .system)
  }

  static func folder(id: String, in parent: URL, forms: Forms) throws -> URL {
    try child(isHash(id) ? [hash(id)] : [id, hash(id)], in: parent, isFolder: true, forms: forms)
  }

  static func file(named name: String, in parent: URL, forms: Forms) throws -> URL {
    let scalars = name.unicodeScalars.map { (s: Unicode.Scalar) -> Unicode.Scalar in s == "/" || s == "\0" ? "-" : s }
    let plain = String(String.UnicodeScalarView(scalars))
    return try child([plain, hash(plain)], in: parent, isFolder: false, forms: forms)
  }

  /// How a URL's bytes are read for the check: for the URL, and for its path. Always [system] but in tests.
  struct Forms: Sendable {
    var url: @Sendable (URL) -> [UInt8]?
    var path: @Sendable (URL) -> [UInt8]?

    static let system = Forms(url: { Forms.bytes($0) }, path: { Forms.bytes(URL(fileURLWithPath: $0.path)) })

    private static func bytes(_ url: URL) -> [UInt8]? {
      url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> [UInt8]? in
        guard let p else { return nil }
        return Array(UnsafeRawBufferPointer(start: p, count: strlen(p)))
      }
    }
  }

  private static let slash = UInt8(ascii: "/")

  /// The first of [names] in [parent] that is a part and passes the check.
  private static func child(_ names: [String], in parent: URL, isFolder: Bool, forms: Forms) throws -> URL {
    for part in names where isPart(part) {
      let url = isFolder ? parent.appendingPathComponent(part, isDirectory: true) : parent.appendingPathComponent(part)
      if addsOnePart(forms.url(url), to: forms.url(parent)), addsOnePart(forms.path(url), to: forms.path(parent)) { return url }
    }
    throw CocoaError(.fileWriteInvalidFileName)
  }

  /// Whether [text] can be one part, by its bytes: not empty, not "." or "..", no "/" and no zero byte.
  private static func isPart(_ text: String) -> Bool { isPart(Array(text.utf8)) }

  private static func isPart(_ b: [UInt8]) -> Bool {
    !b.isEmpty && !b.contains(slash) && !b.contains(0) && b != Array(".".utf8) && b != Array("..".utf8)
  }

  /// Whether [child] is [parent] and exactly one part more. Either may end with one separator (a folder's URL can).
  static func addsOnePart(_ child: [UInt8]?, to parent: [UInt8]?) -> Bool {
    guard var child, var parent, parent.first == slash else { return false }
    if parent.last == slash { parent.removeLast() }
    guard parent.last != slash, child.starts(with: parent + [slash]) else { return false }
    child.removeFirst(parent.count + 1)
    if child.last == slash { child.removeLast() }
    return isPart(child)
  }

  /// [text]'s stand-in: "~" and the SHA-256 of its UTF-8 bytes.
  static func hash(_ text: String) -> String {
    "~" + SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Whether [id] looks like a [hash], in either case (a disk may not tell them apart): no id may take another's folder.
  private static func isHash(_ id: String) -> Bool {
    let b = Array(id.utf8)
    return b.count == 65 && b[0] == UInt8(ascii: "~") && b.dropFirst().allSatisfy {
      switch $0 {
      case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "a")...UInt8(ascii: "f"), UInt8(ascii: "A")...UInt8(ascii: "F"): true
      default: false
      }
    }
  }
}
