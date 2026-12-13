import Foundation

/// What a chat is about, for its page of details on the iPhone (feature: chat.inspector; the Mac shows the same things
/// in its inspector column, one at a time): the meetings it discusses or its replies link, the chats it was made from,
/// the people its replies name and the skills it taught ("💾 Learned" notices).
public struct ChatAbout: Hashable, Sendable {
  public struct Person: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
  }
  public struct Skill: Hashable, Sendable, Identifiable {
    public var name: String
    /// The newest change a notice in the chat announced (ms), as SkillNotice.link names it.
    public var at: Int64?
    public var id: String { name }
  }

  /// The chat's own meetings first, then those its replies link.
  public var meetingIds: [String]
  public var sourceChatIds: [Int64]
  public var people: [Person]
  public var skills: [Skill]

  public init(chat: Chat, messages: [Message]) {
    var meetings = chat.meetingIds
    var people: [Person] = []
    var skills: [Skill] = []
    for m in messages where m.fromBot && !m.streaming {
      for s in Markdown.sources(m.text) {
        switch s.kind {
        case .person where !people.contains(where: { $0.id == s.target }): people.append(Person(id: s.target, name: s.title))
        case .meeting where !meetings.contains(s.target): meetings.append(s.target)
        default: break
        }
      }
      let at: Int64? = m.date > 0 ? Int64((m.date * 1000).rounded()) : nil
      for name in SkillNotice.names(m.text) {
        if let i = skills.firstIndex(where: { $0.name == name }) { skills[i].at = at } else { skills.append(Skill(name: name, at: at)) }
      }
    }
    meetingIds = meetings
    sourceChatIds = chat.sourceChatIds
    self.people = people
    self.skills = skills
  }

  /// Nothing to show but the chat's files.
  public var isEmpty: Bool { meetingIds.isEmpty && sourceChatIds.isEmpty && people.isEmpty && skills.isEmpty }
}
