import SwiftUI
import SuslikKit
#if os(iOS)
import UIKit
#endif

// feature: live.companion
/// Following a live call or meeting that runs on another of the owner's devices (SuslikKit's LiveFollower): how it is
/// going, its questions with their answers (LiveAnswerCard, as on the device that listens), the transcript, and a box
/// to ask from here (answered here). The Mac shows it in its live panel's card, the iPhone on its Live screen as a
/// grouped list with the ask box at the bottom, as its own meeting in the room.
public struct LiveFollowView: View {
  @Bindable var follower: LiveFollower
  /// Opens a saved meeting (the Mac: its link; the iPhone: Meetings).
  let openMeeting: (LiveMeetingRef) -> Void
  @FocusState private var asking: Bool

  public init(follower: LiveFollower, openMeeting: @escaping (LiveMeetingRef) -> Void) {
    _follower = Bindable(follower)
    self.openMeeting = openMeeting
  }

  private var state: LiveFollowState { follower.state }

  public var body: some View {
    #if os(iOS)
    phoneList
    #else
    panel
    #endif
  }

  // MARK: - the pieces both apps show

  private var title: String {
    switch state.phase {
    case .ended(let s, _): Self.endedTitle(s)
    default: String(localized: "Following")
    }
  }

  /// How a followed call ended, in a few words.
  public static func endedTitle(_ state: String) -> String {
    switch state {
    case "saving": String(localized: "Saving the meeting…")
    case "saved": String(localized: "Saved to Meetings")
    case "discarded": String(localized: "Not kept")
    default: String(localized: "Not saved")
    }
  }

  /// "A call on another device · Zoom · Northwind pilot".
  private var whereLine: String {
    let what = state.room ? String(localized: "A meeting in the room on another device") : String(localized: "A call on another device")
    let app = state.room ? nil : state.session?.app
    return [what, app, state.session?.event?.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
  }

  private var symbol: (String, Color) {
    switch state.phase {
    case .ended("saved", _): ("checkmark.circle.fill", .green)
    case .ended("saving", _): ("clock.fill", Color.systemOrange)
    case .ended: ("exclamationmark.circle.fill", .secondary)
    default: ("dot.radiowaves.left.and.right", .red)
    }
  }

  /// The state line, where the call runs, the reminders, and (on the Mac) how it ended with its buttons.
  private func status(buttons: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Image(systemName: symbol.0).foregroundStyle(symbol.1)
        Text(title).font(.headline).lineLimit(1)
        if state.phase == .live, let start = state.startedAt {
          TimelineView(.periodic(from: start, by: 1)) { ctx in
            Text(LiveAnswerCard.clock(ctx.date.timeIntervalSince(start))).font(.headline.monospacedDigit()).foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 0)
      }
      Text(whereLine).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if state.phase == .live {
        Group {
          if follower.reconnecting {
            // The symbol in orange, the words in the text colour (orange words were hard to read on the Mac's glass).
            Label {
              Text("Reconnecting…")
            } icon: {
              Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.systemOrange)
            }
          }
          Label("What you ask here is answered on this device.", systemImage: "info.circle")
          if let n = state.notice { Label(n, systemImage: "exclamationmark.triangle") }
        }
        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if case .ended(let s, let meeting) = state.phase {
        endedText(s, meeting).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if buttons { endedButtons(s, meeting) }
      }
    }
  }

  @ViewBuilder private func endedText(_ s: String, _ meeting: LiveMeetingRef?) -> some View {
    switch s {
    case "saving": Text("It ended on the other device. Your server is making the meeting.")
    case "saved": Text("\(meeting?.title ?? String(localized: "Live meeting")): the summary, decisions and action items are in Meetings.")
    case "discarded": Text("Too few words were written down to make a meeting.")
    default: Text("The meeting could not be saved. Your server has the transcript and keeps trying to make the meeting.")
    }
  }

  private func endedButtons(_ s: String, _ meeting: LiveMeetingRef?) -> some View {
    HStack(spacing: 8) {
      if s == "saved", let meeting {
        Button("Open the Meeting") { openMeeting(meeting); follower.clearEnded() }
          .buttonStyle(.borderedProminent)
          .accessibilityIdentifier("live.follow.open")
      }
      Button("Done") { follower.clearEnded() }
        .buttonStyle(.bordered)
      Spacer(minLength: 0)
    }
  }

  private var placeholder: LocalizedStringKey {
    // Reconnecting, the box waits (off) with its usual words; once the call has ended it takes no more questions.
    if state.phase != .live { return "No more questions" }
    return state.room ? "Ask about the meeting…" : "Ask about the call…"
  }

  /// The question box and its send button.
  private var askField: some View {
    HStack(alignment: .center, spacing: 8) {
      TextField(placeholder, text: $follower.question, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(1...4)
        .focused($asking)
        .disabled(!follower.canAsk)
        .onSubmit { follower.ask() }
        .accessibilityIdentifier("live.follow.ask")
      Button { follower.ask(); asking = false } label: {
        Image(systemName: "arrow.up.circle.fill").font(.title2)
      }
      .buttonStyle(.borderless)
      .disabled(!follower.canAsk || follower.question.trimmingCharacters(in: .whitespaces).isEmpty)
      .accessibilityLabel("Ask")
    }
  }

  /// Try Again on a card whose question got no answer, while the call goes on.
  private func retry(_ a: LiveAnswer) -> (() -> Void)? {
    guard follower.canAsk else { return nil }
    let f = follower, id = a.id
    return { f.retry(id) }
  }

  @ViewBuilder private var transcriptRows: some View {
    if state.lines.isEmpty { Text("Nothing said yet.").font(.callout).foregroundStyle(.tertiary) }
    ForEach(state.lines.suffix(200)) { FollowedLine(segment: $0) }
  }

  // MARK: - the Mac's panel

  #if os(macOS)
  private var panel: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 10) {
        status(buttons: true)
        if state.phase == .live {
          HStack(alignment: .center, spacing: 8) {
            Image(systemName: "sparkle").foregroundStyle(Color.accentColor)
            askField
          }
          .padding(.horizontal, 12).padding(.vertical, 9)
          .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(0.06)))
        }
      }
      .padding(16)
      Divider().opacity(0.5)
      ScrollViewReader { scroll in
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(state.answers) { a in LiveAnswerCard(answer: a, retry: retry(a)).id(a.id) }
            HStack(spacing: 4) {
              Text("Transcript").font(.caption.weight(.semibold))
              Text("\(state.lines.count)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            transcriptRows
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        // A new card goes at the top of the list: brought into view, also when the transcript was scrolled down.
        .onChange(of: follower.answerAdded) {
          guard let first = state.answers.first?.id else { return }
          scroll.scrollTo(first, anchor: .top)
        }
      }
    }
  }
  #endif

  // MARK: - the iPhone's list

  #if os(iOS)
  private var phoneList: some View {
    ScrollViewReader { proxy in
      List {
        Section { status(buttons: false).padding(.vertical, 4) }
        if !state.answers.isEmpty {
          Section("Answers") {
            ForEach(state.answers) { a in
              LiveAnswerCard(answer: a, boxed: false, retry: retry(a))
                .id(a.id)
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            }
          }
        }
        Section {
          transcriptRows
        } header: {
          Text("Transcript")
        }
      }
      .listStyle(.insetGrouped)
      // What scrolls under the title and the ask box is hidden, not read through the glass.
      .scrollEdgeEffectStyle(.hard, for: .all)
      .onChange(of: follower.answerAdded) { _, _ in
        guard let first = state.answers.first?.id else { return }
        withAnimation { proxy.scrollTo(first, anchor: .top) }
      }
    }
    .safeAreaBar(edge: .bottom) { phoneBar }
  }

  @ViewBuilder private var phoneBar: some View {
    if case .ended(let s, let meeting) = state.phase {
      endedButtons(s, meeting)
        .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 8)
    } else {
      askField
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 6)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .padding(.horizontal, 16).padding(.vertical, 8)
    }
  }
  #endif
}

/// A line of the followed transcript: when, who (on a call: Me or Them; in the room nobody is told apart), what.
private struct FollowedLine: View {
  let segment: LiveSegment
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(LiveAnswerCard.clock(segment.t0)).font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 40, alignment: .leading)
      if segment.speaker != .room {
        Text(segment.speaker == .me ? "Me" : "Them").font(.caption.weight(.semibold))
          .foregroundStyle(segment.speaker == .me ? Color.accentColor : .orange).frame(width: 40, alignment: .leading)
      }
      Text(segment.text).font(.callout).fixedSize(horizontal: false, vertical: true)
    }
  }
}
