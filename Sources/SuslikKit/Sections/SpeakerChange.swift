import Foundation

// feature: meetings.speaker_change
/// "Change…" on a meeting's speaker: who that speaker really is. The picker offers the people found by a search, You,
/// a new name, and Someone else / unknown; every choice is one `nameSpeaker` request for this speaker of this meeting
/// (Meeting Sync's POST /v1/recordings/<id>/speakers/<n>/name), which relabels the transcript, the summary's
/// attributions and the talk time, and moves the voice's link to the person picked. It never names the voice in all its
/// meetings (`nameVoice`) nor joins two voices (`merge`): those fold one name into another person's aliases, and a
/// change of who spoke must add nobody's name to anyone. Swapping two speakers is two changes, one per row.
public enum SpeakerChange {
  public enum Choice: Hashable, Sendable {
    /// A person from the search (a registry person "p_…", or a named voice).
    case person(id: String, name: String)
    case me
    /// Someone not in your people yet, by the name typed.
    case newName(String)
    /// Not who it says, and nobody you can name: the speaker goes back to an unnamed voice.
    case unknown
  }

  /// One line of the picker.
  public struct Option: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case likely, person, me, newName, unknown }
    public var kind: Kind
    public var choice: Choice
    public var title: String
    public var subtitle: String?
    public var id: String {
      switch choice {
      case .person(let id, _): "\(kind == .likely ? "likely" : "person"):\(id)"
      case .me: "me"
      case .newName(let n): "new:\(n)"
      case .unknown: "unknown"
      }
    }
  }

  /// The request for a choice: always this speaker of this meeting, never the voice everywhere.
  public static func request(recording: String, speaker: Int, choice: Choice) -> NamingRequest {
    switch choice {
    case .person(let id, let name):
      // Only a registry person is linked by id; a named voice is found by its name.
      return .nameSpeaker(recording: recording, speaker: speaker, name: name, personId: id.hasPrefix("p_") ? id : nil)
    case .me: return .nameSpeaker(recording: recording, speaker: speaker, name: "me", personId: nil)
    case .newName(let n):
      return .nameSpeaker(recording: recording, speaker: speaker, name: clean(n), personId: nil)
    case .unknown: return .nameSpeaker(recording: recording, speaker: speaker, name: "", personId: nil)
    }
  }

  /// What the row says at once, while Meeting Sync works.
  public static func shownAs(_ choice: Choice, speaker: Int) -> String {
    switch choice {
    case .person(_, let name): name
    case .me: String(localized: "You")
    case .newName(let n): clean(n)
    case .unknown: String(localized: "Speaker \(speaker + 1)")
    }
  }

  /// The picker's lines for `s`, with `found` from the people search for `query`: the transcript's guess first (an
  /// unnamed speaker), the people found, a new person by the name typed, You, and Someone else / unknown. Who the
  /// speaker already is is left out.
  public static func options(for s: MeetingDetail.Speaker, query: String, found: [PersonEntry]) -> [Option] {
    var out: [Option] = []
    let typed = clean(query)
    let current = s.unnamed ? nil : s.label.lowercased()
    if s.unnamed, let g = s.guess, typed.isEmpty {
      let sure = g.confidence.map { String(localized: "\(Int(($0 * 100).rounded()))% sure from the transcript") }
      out.append(Option(kind: .likely, choice: .person(id: g.personId ?? g.name, name: g.name), title: g.name, subtitle: sure))
    }
    for p in found where p.name.lowercased() != current && !(s.person != nil && p.id == s.person) {
      guard !out.contains(where: { $0.title.lowercased() == p.name.lowercased() }) else { continue }
      out.append(Option(kind: .person, choice: .person(id: p.id, name: p.name), title: p.name,
                        subtitle: p.meetings > 0 ? String(localized: "\(p.meetings) meetings") : nil))
    }
    if !typed.isEmpty, !found.contains(where: { $0.name.caseInsensitiveCompare(typed) == .orderedSame }), typed.lowercased() != current {
      out.append(Option(kind: .newName, choice: .newName(typed), title: String(localized: "New Person “\(typed)”"), subtitle: nil))
    }
    if !s.owner {
      out.append(Option(kind: .me, choice: .me, title: String(localized: "You"), subtitle: nil))
    }
    if !s.unnamed {
      out.append(Option(kind: .unknown, choice: .unknown, title: String(localized: "Someone Else / Unknown"),
                        subtitle: String(localized: "Not \(s.owner ? String(localized: "you") : s.label), and nobody you can name")))
    }
    return out
  }

  /// A name as it is sent: one space between words, at most 80 characters (Meeting Sync's limit).
  public static func clean(_ s: String) -> String {
    String(s.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(80))
  }
}
