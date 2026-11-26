#if canImport(Carbon)
import Carbon
#endif
import Foundation

// feature: search.universal
/// The keyboard layouts the Mac knows, as key positions: what each key types in each layout, read from the OS's own
/// layout data (Text Input Sources, `UCKeyTranslate`), so a word typed with the wrong layout on ("ghbdtn" for "привет")
/// can be read back in the layout the user meant.
public struct KeyboardLayouts: Sendable {
  struct Layout: Sendable {
    var id: String
    /// What each key types: slot `keyCode * 2 + shift`.
    var chars: [Int: Character]
    /// The key that types each character (the lowest slot: unshifted first).
    var keys: [Character: Int]
  }

  let layouts: [Layout]

  /// The keyboard layouts the user has enabled (System Settings → Keyboard → Input Sources), read once.
  public static let enabled = KeyboardLayouts(sources: nil)

  /// Specific installed layouts by their input source id (e.g. "com.apple.keylayout.US"), enabled or not.
  public init(ids: [String]) { self.init(sources: ids) }

  private init(sources ids: [String]?) {
    layouts = Thread.isMainThread ? Self.load(ids) : DispatchQueue.main.sync { Self.load(ids) }
  }

  /// On the main thread: Text Input Sources is not thread-safe (two threads reading it at once abort the process) and
  /// AppKit reads it there while the user types.
  private static func load(_ ids: [String]?) -> [Layout] {
    #if canImport(Carbon)
    let props = [kTISPropertyInputSourceType as String: kTISTypeKeyboardLayout as String]
    let list = TISCreateInputSourceList(props as CFDictionary, ids != nil)?.takeRetainedValue() as? [TISInputSource] ?? []
    var found: [Layout] = []
    for source in list {
      guard let id = property(source, kTISPropertyInputSourceID) as? String, ids?.contains(id) ?? true,
            let data = property(source, kTISPropertyUnicodeKeyLayoutData) as? Data else { continue }
      found.append(read(id, data))
    }
    if let ids { found.sort { (ids.firstIndex(of: $0.id) ?? 0) < (ids.firstIndex(of: $1.id) ?? 0) } }
    return found
    #else
    return []   // iOS: no Text Input Sources to read; no layout swaps (swaps(_:) returns []).
    #endif
  }

  #if canImport(Carbon)

  private static func property(_ source: TISInputSource, _ key: CFString) -> AnyObject? {
    TISGetInputSourceProperty(source, key).map { Unmanaged<AnyObject>.fromOpaque($0).takeUnretainedValue() }
  }

  /// Every key code, without modifiers and with Shift, through the layout's `uchr` data; keys that type nothing
  /// printable (Return, arrows, function keys) are left out.
  private static func read(_ id: String, _ data: Data) -> Layout {
    var chars: [Int: Character] = [:], keys: [Character: Int] = [:]
    let kind = UInt32(LMGetKbdType())
    data.withUnsafeBytes { raw in
      guard let uchr = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
      for code in 0..<128 {
        for shift in 0...1 {
          var dead: UInt32 = 0, length = 0
          var out = [UniChar](repeating: 0, count: 4)
          let modifiers = shift == 1 ? UInt32(shiftKey >> 8) & 0xFF : 0
          guard UCKeyTranslate(uchr, UInt16(code), UInt16(kUCKeyActionDown), modifiers, kind, OptionBits(kUCKeyTranslateNoDeadKeysBit),
                               &dead, out.count, &length, &out) == noErr,
                length > 0 else { continue }
          let s = String(utf16CodeUnits: out, count: length)
          guard s.count == 1, let c = s.first, !s.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
          let slot = code * 2 + shift
          chars[slot] = c
          if keys[c] == nil { keys[c] = slot }
        }
      }
    }
    return Layout(id: id, chars: chars, keys: keys)
  }
  #endif

  /// `word` as the same keys type it in each other layout, when all of it was typed in one layout: lower case,
  /// without the word itself; [] with a single layout.
  public func swaps(_ word: String) -> [String] {
    var out: [String] = []
    for from in layouts where word.allSatisfy({ from.keys[$0] != nil }) {
      for to in layouts where to.id != from.id {
        var s = ""
        for c in word {
          guard let ch = to.chars[from.keys[c]!] else { s = ""; break }
          s.append(ch)
        }
        let w = s.lowercased()
        if !w.isEmpty, w != word, !out.contains(w) { out.append(w) }
      }
    }
    return out
  }
}
