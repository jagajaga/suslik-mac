import Foundation

// feature: search.universal
/// Keyboard layouts as key positions: what each key types in each layout, so a word typed with the wrong layout on
/// ("ghbdtn" for "привет") can be read back in the layout the user meant. The demo's search reads through them.
/// The layouts are the OS's own (US, Russian, German), read once from its layout data by scripts/keyboard-layouts.swift
/// into KeyboardLayoutData.swift, not at run time: Text Input Sources answers through a session service, and in the
/// Mac builder's test session that service at times never answered: the main thread waited on it for good and the
/// whole test process hung (2026-12-05, DemoFindTests under load).
public struct KeyboardLayouts: Sendable {
  struct Layout: Sendable {
    var id: String
    /// What each key types: slot `keyCode * 2 + shift`.
    var chars: [Int: Character]
    /// The key that types each character (the lowest slot: unshifted first).
    var keys: [Character: Int]
  }

  let layouts: [Layout]

  /// The demo's layouts: US and Russian (its chats are in English and Russian).
  public static let demo = KeyboardLayouts(ids: ["com.apple.keylayout.US", "com.apple.keylayout.Russian"])

  /// Layouts by their input source id (e.g. "com.apple.keylayout.US"), in that order; an id with no data is left out.
  public init(ids: [String]) {
    layouts = ids.compactMap { id in Self.data[id].map { Self.layout(id, $0) } }
  }

  /// A layout from its slots (keyCode * 2 + shift), "\u{0}" where a key types nothing printable.
  private static func layout(_ id: String, _ slots: String) -> Layout {
    var chars: [Int: Character] = [:], keys: [Character: Int] = [:]
    for (slot, c) in slots.enumerated() where c != "\u{0}" {
      chars[slot] = c
      if keys[c] == nil { keys[c] = slot }
    }
    return Layout(id: id, chars: chars, keys: keys)
  }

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
