import SwiftUI
import SuslikKit

// feature: meetings.speaker_change
/// "Who is this speaker?": the speaker with a sample to hear, a search of your people, then a person found, a new
/// person by the name typed, You, or Someone Else / Unknown (SpeakerChange). The Mac shows it as a sheet from the
/// People tab and the transcript, the iPhone from its meeting page; each hands it how to search, how to play the
/// sample and what to do with the choice.
public struct SpeakerChangePicker: View {
  let speaker: MeetingDetail.Speaker
  /// "Spoke 10:01 · 63%".
  let talk: String
  let search: (String) async -> [PersonEntry]
  /// Plays the speaker's longest line; nil without audio.
  let play: (() -> Void)?
  let playing: Bool
  let pick: (SpeakerChange.Choice) -> Void
  let cancel: () -> Void
  @State private var query = ""
  @State private var found: [PersonEntry] = []
  @State private var searched = false
  @FocusState private var focused: Bool

  public init(speaker: MeetingDetail.Speaker, talk: String, search: @escaping (String) async -> [PersonEntry], play: (() -> Void)?,
              playing: Bool, pick: @escaping (SpeakerChange.Choice) -> Void, cancel: @escaping () -> Void) {
    self.speaker = speaker; self.talk = talk; self.search = search; self.play = play; self.playing = playing
    self.pick = pick; self.cancel = cancel
  }

  private var name: String { speaker.owner ? String(localized: "You") : speaker.label }
  private var options: [SpeakerChange.Option] { SpeakerChange.options(for: speaker, query: query, found: found) }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      #if os(iOS)
      HStack {
        Button("Cancel", role: .cancel) { cancel() }
        Spacer()
      }
      .padding(.horizontal, 20).padding(.top, 14)
      #endif
      header.padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 14)
      field.padding(.horizontal, 20).padding(.bottom, 10)
      list
      #if os(macOS)
      Divider()
      HStack {
        Text("Changes this meeting only: its transcript, summary and talk time.").font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Cancel", role: .cancel) { cancel() }.keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20).padding(.vertical, 12)
      #endif
    }
    .task(id: query) {
      if !query.isEmpty { try? await Task.sleep(nanoseconds: 200_000_000) }
      guard !Task.isCancelled else { return }
      found = await search(SpeakerChange.clean(query))
      searched = true
    }
    #if os(macOS)
    // Typing a name is the quickest on the Mac; on the iPhone the keyboard would hide the people (it opens on a tap).
    .onAppear { focused = true }
    #endif
  }

  /// The question on one line where it fits beside "Hear Them"; else "Hear Them" shrinks to its symbol (the SE had
  /// "Who Is / Voice 7?" broken over two lines beside it), and only then does the question wrap.
  private var header: some View {
    ViewThatFits(in: .horizontal) {
      header(title: 1, hear: true)
      header(title: 1, hear: false)
      header(title: 2, hear: false)
    }
  }

  private func header(title lines: Int, hear words: Bool) -> some View {
    HStack(spacing: 12) {
      Badge(text: speaker.owner ? String(localized: "You").prefix(1).uppercased() : PeopleBook.initials(speaker.unnamed ? "?" : speaker.label),
            color: speaker.unnamed ? "#8E8E93" : Badge.color(speaker.voice ?? speaker.label), size: 40)
      VStack(alignment: .leading, spacing: 2) {
        Text("Who Is \(name)?").font(.title3.weight(.semibold)).lineLimit(lines).fixedSize(horizontal: lines == 1, vertical: true)
        Text(talk).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 8)
      if let play {
        Button(action: play) {
          Label(playing ? "Playing…" : "Hear Them", systemImage: playing ? "speaker.wave.2.fill" : "play.circle")
            .labelStyle(HearLabelStyle(words: words))
        }
        .help("Play a sample of this voice to check who it is")
        .accessibilityLabel(playing ? "Playing…" : "Hear Them")
        .fixedSize()
      }
    }
  }


  private var field: some View {
    HStack(spacing: 6) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
      TextField("Search your people or type a name", text: $query)
        .textFieldStyle(.plain).focused($focused)
        .onSubmit { if let first = options.first(where: { $0.kind != .me && $0.kind != .unknown }) { pick(first.choice) } }
        #if os(iOS)
        .textInputAutocapitalization(.words).autocorrectionDisabled()
        #endif
      if !query.isEmpty {
        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
          .buttonStyle(.plain).help("Clear")
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 8)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.secondary.opacity(0.12)))
  }

  private var list: some View {
    let all = options
    let people = all.filter { $0.kind == .likely || $0.kind == .person || $0.kind == .newName }
    let other = all.filter { $0.kind == .me || $0.kind == .unknown }
    #if os(macOS)
    // The Mac: rows in a scroll view, lined up with the header and the field above (an inset list drew its section
    // rule from edge to edge, and a plain one lost its first rows under its own insets).
    return VStack(alignment: .leading, spacing: 0) {
      Text(query.isEmpty ? "Your People" : "Found").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.bottom, 6)
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(people.enumerated()), id: \.element.id) { i, o in
            if i > 0 { Divider().padding(.leading, 58).padding(.trailing, 20) }
            row(o).padding(.horizontal, 20).padding(.vertical, 3)
          }
          if people.isEmpty && searched {
            Text(query.isEmpty ? "Type a name to find someone." : "Nobody found.").foregroundStyle(.secondary)
              .padding(.horizontal, 20).padding(.vertical, 8)
          }
          if !other.isEmpty {
            Divider().padding(.horizontal, 20).padding(.vertical, 8)
            ForEach(Array(other.enumerated()), id: \.element.id) { i, o in
              if i > 0 { Divider().padding(.leading, 58).padding(.trailing, 20) }
              row(o).padding(.horizontal, 20).padding(.vertical, 3)
            }
          }
        }
        .padding(.bottom, 12)
      }
    }
    #else
    return List {
      Section {
        ForEach(people) { row($0) }
        if people.isEmpty && searched {
          Text(query.isEmpty ? "Type a name to find someone." : "Nobody found.").foregroundStyle(.secondary)
        }
      } header: {
        Text(query.isEmpty ? "Your People" : "Found")
      }
      if !other.isEmpty {
        Section { ForEach(other) { row($0) } }
      }
    }
    .listStyle(.insetGrouped)
    #endif
  }

  private func row(_ o: SpeakerChange.Option) -> some View {
    Button { pick(o.choice) } label: {
      HStack(spacing: 10) {
        icon(o)
        VStack(alignment: .leading, spacing: 1) {
          Text(o.title).foregroundStyle(.primary).lineLimit(1)
          if let s = o.subtitle { Text(s).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer(minLength: 4)
        if o.kind == .likely { Text("Likely").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor) }
      }
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  @ViewBuilder private func icon(_ o: SpeakerChange.Option) -> some View {
    switch o.choice {
    case .person(let id, let name): Badge(text: PeopleBook.initials(name), color: Badge.color(id), size: 28)
    case .me: symbol("person.crop.circle.fill", Color.accentColor)
    case .newName: symbol("person.crop.circle.badge.plus", Color.accentColor)
    case .unknown: symbol("questionmark.circle.fill", Color.secondary)
    }
  }

  private func symbol(_ name: String, _ color: Color) -> some View {
    Image(systemName: name).font(.system(size: 24)).foregroundStyle(color).frame(width: 28, height: 28)
  }
}

/// "Hear Them" with its words, or its symbol alone (a little larger) where the header has no room for them.
private struct HearLabelStyle: LabelStyle {
  let words: Bool
  func makeBody(configuration: Configuration) -> some View {
    if words { Label(configuration) } else { configuration.icon.font(.title2) }
  }
}
