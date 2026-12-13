import SwiftUI
import SuslikKit

// feature: chat.mentions
/// The @ picker: above the composer, at the "@" (Mail's and Slack's completion list): one list of people, meetings,
/// chats, files, notes, folders and inbox items, best first; type chips (Tab / Shift-Tab), ↑↓, Return, Esc.
public struct MentionPicker: View {
  let model: MentionPickerModel
  var width: CGFloat = MentionPicker.width
  /// The height it may take (over the composer, under the chat's top): fewer rows show when it is short.
  var room: CGFloat = .infinity
  let pick: (MentionItem) -> Void

  public static let width: CGFloat = 360
  public static let rowHeight: CGFloat = 42
  public static let visibleRows = 6

  public init(model: MentionPickerModel, width: CGFloat = MentionPicker.width, room: CGFloat = .infinity, pick: @escaping (MentionItem) -> Void) {
    self.model = model; self.width = width; self.room = room; self.pick = pick
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      chips.padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 6)
      Divider().opacity(0.5)
      list
      #if os(macOS)
      // The keys that work it (the iPhone's is tapped).
      Divider().opacity(0.5)
      footer.padding(.horizontal, 12).padding(.vertical, 6)
      #endif
    }
    .frame(width: width)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
    .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("Mention"))
  }

  private var chips: some View { MentionChips(types: model.types, lit: model.shownType, choose: { model.setType($0) }) }

  private var list: some View {
    Group {
      if model.items.isEmpty {
        HStack(spacing: 8) {
          if model.loading { ProgressView().controlSize(.small) }
          Text(model.loading ? "Searching…" : model.error ?? String(localized: "Nothing to mention by that name"))
            .font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        .frame(maxWidth: .infinity, minHeight: MentionPicker.rowHeight, alignment: .leading)
        .padding(.horizontal, 14)
      } else {
        ScrollViewReader { proxy in
          ScrollView(.vertical) {
            VStack(spacing: 0) {
              ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                MentionRow(item: item, selected: i == model.selected)
                  .id(item.id)
                  .onTapGesture { pick(item) }
                  .onHover { if $0 { model.selected = i } }
              }
            }
            .padding(.vertical, 4)
          }
          .scrollIndicators(.never)
          .frame(height: CGFloat(min(model.items.count, rows)) * MentionPicker.rowHeight + 8)
          .onChange(of: model.selected) { _, i in
            if model.items.indices.contains(i) { proxy.scrollTo(model.items[i].id) }
          }
        }
      }
    }
  }

  /// Rows shown: six, or as many as fit in [room] beside the chips and the footer (at least two).
  private var rows: Int {
    #if os(macOS)
    let chrome: CGFloat = 36 + 30 + 8
    #else
    let chrome: CGFloat = 36 + 8
    #endif
    return max(2, min(MentionPicker.visibleRows, Int((room - chrome) / MentionPicker.rowHeight)))
  }

  private var footer: some View {
    HStack(spacing: 10) {
      MentionKey(keys: "↑↓", text: String(localized: "Choose"))
      MentionKey(keys: "⏎", text: String(localized: "Insert"))
      MentionKey(keys: "⇥", text: String(localized: "Type"))
      MentionKey(keys: "esc", text: String(localized: "Close"))
      Spacer(minLength: 0)
    }
    .font(.caption)
    .foregroundStyle(.secondary)
    .lineLimit(1)
  }

  /// The chip's name of a type ("People"), in the app's language: the names a typed prefix is read against too.
  public nonisolated static func typeTitle(_ type: String) -> String {
    MentionQuery.titleKeys[type].map { String(localized: String.LocalizationValue($0)) } ?? type
  }

  public nonisolated static func icon(_ type: String) -> String {
    switch type {
    case "person": "person.fill"
    case "meeting": "waveform"
    case "chat": "bubble.left.and.bubble.right.fill"
    case "file": "doc.fill"
    case "note": "note.text"
    case "folder": "folder.fill"
    case "inbox": "tray.fill"
    default: "at"
    }
  }
}

/// All, then a chip per type: the lit one says its name, the others are their icon (so they all fit in the picker's
/// width; MentionLayoutTests measures it).
public struct MentionChips: View {
  let types: [String]
  let lit: String?
  var title: (String?) -> String = { t in t.map { MentionPicker.typeTitle($0) } ?? String(localized: "All") }
  let choose: (String?) -> Void

  public init(types: [String], lit: String?, title: ((String?) -> String)? = nil, choose: @escaping (String?) -> Void) {
    self.types = types; self.lit = lit; self.choose = choose
    if let title { self.title = title }
  }

  public var body: some View {
    HStack(spacing: 4) {
      chip(nil)
      ForEach(types, id: \.self) { chip($0) }
      Spacer(minLength: 0)
    }
  }

  private func chip(_ type: String?) -> some View {
    let on = lit == type
    return Button { choose(type) } label: {
      HStack(spacing: 4) {
        if let type { Image(systemName: MentionPicker.icon(type)).font(.system(size: 10, weight: .semibold)) }
        if on || type == nil { Text(title(type)).font(.caption.weight(.medium)).lineLimit(1).fixedSize() }
      }
      .padding(.horizontal, 7).frame(height: 20)
      .foregroundStyle(on ? Color.white : Color.secondary)
      .background(Capsule().fill(on ? Color.accentColor : Color.primary.opacity(0.06)))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .help(title(type))
  }
}

private struct MentionKey: View {
  let keys: String
  let text: String
  var body: some View {
    HStack(spacing: 3) {
      Text(keys).font(.caption2.monospaced().weight(.medium))
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.08)))
      Text(text)
    }
  }
}

/// One person, meeting, chat, file, note, folder or inbox item: its icon, name (matches in bold) and one line about it.
public struct MentionRow: View {
  let item: MentionItem
  let selected: Bool

  public init(item: MentionItem, selected: Bool) { self.item = item; self.selected = selected }

  public var body: some View {
    HStack(spacing: 10) {
      ResultIcon(item: item.find, size: 26)
      VStack(alignment: .leading, spacing: 1) {
        Text(Highlight.text(item.find.title, item.find.titleHighlights, base: .primary))
          .font(.body.weight(.medium)).lineLimit(1)
        if let d = detail {
          Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 4)
      if item.context == "chat" { Image(systemName: "bubble.left").font(.caption2).foregroundStyle(.tertiary).help("In this chat") }
    }
    .padding(.horizontal, 10)
    .frame(height: MentionPicker.rowHeight)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Color.accentColor.opacity(0.22) : .clear).padding(.horizontal, 4))
    .contentShape(Rectangle())
  }

  /// A meeting's moment ("at 12:34 · …") or date and people, a file's kind, a note's folder, a chat's snippet.
  private var detail: AttributedString? {
    let f = item.find
    if let m = f.moment, item.t != nil {
      var a = AttributedString(String(localized: "at \(FindText.clock(m.t))") + " · ")
      a.foregroundColor = .accentColor
      return a + Highlight.text(m.snippet, m.highlights, base: .secondary)
    }
    var parts: [String] = []
    if f.type == "file", let m = f.mime { parts.append(FileKindLook.label(m)) }
    else if let s = f.subtitle, !s.isEmpty { parts.append(s) }
    if f.type == "meeting" || f.type == "inbox", let at = f.at { parts.insert(When.date(at), at: 0) }
    if parts.isEmpty, !f.snippet.isEmpty { return Highlight.text(f.snippet, f.highlights, base: .secondary) }
    return parts.isEmpty ? nil : AttributedString(parts.joined(separator: " · "))
  }
}
