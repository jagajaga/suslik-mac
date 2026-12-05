import SwiftUI
import SuslikKit
import SuslikUI

// feature: graphs
/// His meetings as storylines: meetings with the same people about the same thing make one thread (the server merges
/// topics across languages), one row each on a shared time axis, oldest on the left. Topics are the thread's tags,
/// the people who came its avatars; a meeting is a dot on the row, and a click on it shows it and opens it.
struct GraphThreadsPage: View {
  let answer: GraphAnswer
  let days: Int
  let model: GraphsModel
  @State private var width: CGFloat = 900

  /// Room for the thread's words beside its row; in a narrow column they go above it.
  private var side: Bool { width >= 760 }
  private var sideWidth: CGFloat { min(300, max(220, width * 0.28)) }

  private var rows: [GraphThread] {
    var out = answer.threads
    if !answer.loose.isEmpty {
      out.append(GraphThread(id: "loose", title: String(localized: "Other meetings"), meetings: answer.loose))
    }
    return out
  }

  private var axis: (start: String, end: String) {
    let all = rows.flatMap { $0.meetings.map(\.date) }.filter { !$0.isEmpty }
    let today = GraphTimeline.iso(Date())
    return GraphTimeline.range(days: days, today: today, meetings: all)
  }

  var body: some View {
    let axis = self.axis
    DetailScroll(pinnedHeader: true) {
      LazyVStack(alignment: .leading, spacing: 10, pinnedViews: [.sectionHeaders]) {
        Section {
          ForEach(rows) { t in
            GraphThreadRow(thread: t, answer: answer, axis: axis, side: side, sideWidth: sideWidth, model: model)
          }
        } header: {
          GraphThreadAxis(axis: axis, leading: side ? sideWidth + 28 : 14)
        }
      }
      .padding(.horizontal, 16)
      .padding(.top, 64)
      .padding(.bottom, 16)
    }
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }
}

/// The months along the top, over the rows' timelines.
struct GraphThreadAxis: View {
  let axis: (start: String, end: String)
  let leading: CGFloat

  var body: some View {
    GeometryReader { g in
      let w = max(40, g.size.width - leading - 14 - 14)
      ZStack(alignment: .topLeading) {
        ForEach(GraphTimeline.months(start: axis.start, end: axis.end), id: \.self) { m in
          let x = GraphTimeline.x(m, start: axis.start, end: axis.end, width: w)
          Text(GraphThreadAxis.month(m)).font(.caption).foregroundStyle(.secondary).fixedSize()
            .offset(x: leading + 14 + x - 2, y: 4)
        }
      }
    }
    .frame(height: 22)
    .background(Color(nsColor: GraphCanvasView.background).opacity(0.92))
  }

  static func month(_ iso: String) -> String {
    guard let d = PulseAnswer.day(iso) else { return iso }
    return When.month(d)
  }
}

/// One thread: its title, when, its tags and people; its meetings on the time axis.
struct GraphThreadRow: View {
  let thread: GraphThread
  let answer: GraphAnswer
  let axis: (start: String, end: String)
  let side: Bool
  let sideWidth: CGFloat
  let model: GraphsModel

  var body: some View {
    GraphCard(padding: 12) {
      if side {
        HStack(alignment: .top, spacing: 14) {
          words.frame(width: sideWidth, alignment: .leading)
          GraphThreadTimeline(thread: thread, answer: answer, axis: axis, model: model)
        }
      } else {
        VStack(alignment: .leading, spacing: 10) {
          words
          GraphThreadTimeline(thread: thread, answer: answer, axis: axis, model: model)
        }
      }
    }
  }

  private var words: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(thread.title).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true).help(thread.title)
      Text(when).font(.caption).foregroundStyle(.secondary)
      if !thread.topics.isEmpty {
        FlowRow(spacing: 4) { ForEach(thread.topics.prefix(6), id: \.self) { GraphTag(text: $0) } }
      }
      if !thread.people.isEmpty {
        HStack(spacing: -4) {
          ForEach(thread.people.prefix(7)) { p in GraphPersonBadge(person: p, model: model) }
          if thread.people.count > 7 {
            Text("+\(thread.people.count - 7)").font(.caption).foregroundStyle(.secondary).padding(.leading, 8)
          }
        }
      }
    }
  }

  private var when: String {
    let n = GraphText.meetings(thread.meetings.count)
    switch (thread.first, thread.last) {
    case let (f?, l?) where f != l: return n + " · " + GraphText.day(f) + " – " + GraphText.day(l)
    case let (f?, _): return n + " · " + GraphText.day(f)
    default: return n
    }
  }
}

/// Someone who came: their initials; a click offers their page, their network, how you know them.
struct GraphPersonBadge: View {
  let person: GraphThread.Person
  let model: GraphsModel

  var body: some View {
    Menu {
      Text(person.name)
      if let l = person.link { Button("Open") { Sections.follow(l) } }
      if person.id.hasPrefix("p_") {
        Button("Network") { model.showPerson(person.id, name: person.name) }
        Button("How You Know Them") { model.showIntro(to: person.id, name: person.name) }
      }
    } label: {
      Badge(text: PeopleBook.initials(person.name), color: Badge.color(person.id), size: 22)
        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .help(person.count > 1 ? String(localized: "\(person.name), at \(GraphText.meetings(person.count))") : person.name)
  }
}

/// A thread's meetings on the shared axis: a line from the first to the last, a dot each (bigger with more people),
/// the day under the dots that have room; hover names a meeting, a click shows it.
struct GraphThreadTimeline: View {
  let thread: GraphThread
  let answer: GraphAnswer
  let axis: (start: String, end: String)
  let model: GraphsModel
  @State private var picked: String?
  @State private var hovered: String?

  static let height: CGFloat = 46
  static let lineY: CGFloat = 16

  var body: some View {
    GeometryReader { g in
      let w = max(40, g.size.width - 14)
      let xs = GraphTimeline.positions(thread.meetings, start: axis.start, end: axis.end, width: w, spacing: 13)
      let labels = GraphTimeline.labels(thread.meetings.compactMap { m in xs[m.id].map { (m.id, $0 + 7, GraphThreadTimeline.labelWidth(m)) } },
                                        in: g.size.width, first: [hovered, picked, thread.meetings.last?.id].compactMap { $0 })
      ZStack(alignment: .topLeading) {
        if let a = xs.values.min(), let b = xs.values.max(), b > a {
          Path { p in p.move(to: CGPoint(x: a + 7, y: Self.lineY)); p.addLine(to: CGPoint(x: b + 7, y: Self.lineY)) }
            .stroke(Color.accentColor.opacity(0.35), lineWidth: 2)
        }
        ForEach(thread.meetings) { m in
          if let x = xs[m.id] {
            dot(m).position(x: x + 7, y: Self.lineY)
            if let r = labels[m.id] {
              Text(GraphText.day(m.date)).font(.caption2.monospacedDigit()).foregroundStyle(m.id == picked || m.id == hovered ? .primary : .secondary)
                .fixedSize()
                .frame(width: r.width)
                .position(x: r.midX, y: Self.lineY + 20)
                .allowsHitTesting(false)
            }
          }
        }
      }
    }
    .frame(height: Self.height)
  }

  static func labelWidth(_ m: GraphThread.Meeting) -> CGFloat { CGFloat(GraphText.day(m.date).count) * 6.2 + 4 }

  private func dot(_ m: GraphThread.Meeting) -> some View {
    let size = CGFloat(min(16, 9 + 2 * max(0, m.people.count - 1)))
    let on = m.id == picked || m.id == hovered
    return Button { picked = m.id } label: {
      GraphDot(slot: 0, kind: .meeting, size: on ? size + 3 : size)
        .frame(width: 18, height: 18)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 ? m.id : (hovered == m.id ? nil : hovered) }
    .help(GraphText.day(m.date) + (m.time.map { " " + When.wallClock($0) } ?? "") + " · " + m.title)
    .popover(isPresented: Binding(get: { picked == m.id }, set: { if !$0, picked == m.id { picked = nil } }), arrowEdge: .bottom) {
      GraphMeetingCard(meeting: m, thread: thread, answer: answer, model: model)
    }
  }
}

/// One meeting: when, what, who came, about what; open it.
struct GraphMeetingCard: View {
  let meeting: GraphThread.Meeting
  let thread: GraphThread
  let answer: GraphAnswer
  let model: GraphsModel

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(meeting.title.isEmpty ? String(localized: "Meeting") : meeting.title).font(.headline).fixedSize(horizontal: false, vertical: true)
          .textSelection(.enabled)
        Text(GraphText.day(meeting.date) + (meeting.time.map { " · " + When.wallClock($0) } ?? "")).font(.callout).foregroundStyle(.secondary)
      }
      if !meeting.people.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Text("Who came").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          ForEach(meeting.people, id: \.self) { id in
            let p = thread.people.first { $0.id == id } ?? answer.threads.lazy.flatMap(\.people).first { $0.id == id }
            HStack(spacing: 6) {
              Text(p?.name ?? id).lineLimit(1)
              Spacer(minLength: 8)
              if id.hasPrefix("p_") {
                Button("How You Know") { model.showIntro(to: id, name: p?.name) }.controlSize(.mini)
              }
            }
          }
        }
      }
      if !meeting.topics.isEmpty {
        FlowRow(spacing: 4) { ForEach(meeting.topics.prefix(8), id: \.self) { GraphTag(text: $0) } }
      }
      if let l = meeting.link {
        Button("Open Meeting") { Sections.follow(l) }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(14)
    .frame(width: 300, alignment: .leading)
  }
}
