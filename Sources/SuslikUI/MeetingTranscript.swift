import SwiftUI
import SuslikKit

// feature: meetings.transcript
/// A meeting's transcript as speaker turns with their times, on the Mac and the iPhone: a tap (a click) on a line plays
/// the recording from there, the line playing is marked and kept in view, and the speaker's name over a turn is a
/// button: `speaker` decides what it opens ("Who is…?" for a voice nobody named, else their page). A line's menu has
/// Play from Here, Copy and, given `change`, "Change Who … Is…".
public struct MeetingTranscript: View {
  let detail: MeetingDetail
  let player: AudioPlayer
  /// The moment it was opened at (a search hit): marked and in view, even without audio.
  var moment: Double?
  let speaker: (Int) -> Void
  let change: ((Int) -> Void)?

  public init(detail: MeetingDetail, player: AudioPlayer, moment: Double? = nil, speaker: @escaping (Int) -> Void,
              change: ((Int) -> Void)? = nil) {
    self.detail = detail; self.player = player; self.moment = moment; self.speaker = speaker; self.change = change
  }

  private var current: Int? { MeetingTranscript.line(in: detail, at: player.time > 0 ? player.time : moment ?? 0) }

  /// The turn playing at `t` seconds: the last one started by then (nil before the first or at 0).
  nonisolated public static func line(in d: MeetingDetail, at t: Double) -> Int? {
    guard t > 0 else { return nil }
    return d.turns.last { $0.start <= t + 0.01 }?.index
  }

  /// The time column: as wide as the longest time in it ("1:02:03" past an hour).
  private var timeWidth: CGFloat {
    let long = (detail.turns.last?.start ?? 0) >= 3600
    #if os(macOS)
    return long ? 60 : 52
    #else
    return long ? 58 : 40
    #endif
  }

  public var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(detail.turns) { t in row(t).id(t.index) }
        }
        #if os(macOS)
        .padding(.horizontal, 14).padding(.vertical, 16)
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity)
        #else
        .padding(.horizontal, 8).padding(.vertical, 12)
        #endif
      }
      .overlay { if detail.turns.isEmpty { ContentUnavailableView("No transcript", systemImage: "text.quote") } }
      .onChange(of: current) { _, c in
        if let c, player.playing { withAnimation { proxy.scrollTo(c, anchor: .center) } }
      }
      // Opened at a moment: that line in the middle, marked (feature: search.universal).
      .task(id: moment) {
        guard moment != nil else { return }
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let c = current { withAnimation { proxy.scrollTo(c, anchor: .center) } }
      }
    }
  }

  private func row(_ t: MeetingDetail.Turn) -> some View {
    let first = t.index == 0 || detail.turns[t.index - 1].speaker != t.speaker
    let name = detail.name(of: t.speaker)
    return HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(MeetingDetail.clock(t.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        .frame(width: timeWidth, alignment: .trailing)
      VStack(alignment: .leading, spacing: 2) {
        if first {
          Button { speaker(t.speaker) } label: {
            Text(name).font(.subheadline.weight(.semibold))
              .foregroundStyle(Color(hex: Badge.color("s\(t.speaker)")) ?? .accentColor)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(speakerHelp(t.speaker))
          .accessibilityHint(speakerHelp(t.speaker))
          .accessibilityIdentifier("transcript.speaker.\(t.speaker)")
        }
        Text(t.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .padding(.vertical, 5).padding(.horizontal, 10)
    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(current == t.index ? Color.accentColor.opacity(0.14) : .clear))
    .contentShape(Rectangle())
    .onTapGesture { play(t) }
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction(named: Text("Play from Here")) { play(t) }
    .accessibilityAction(named: Text(speakerHelp(t.speaker))) { speaker(t.speaker) }
    .help("Play from \(MeetingDetail.clock(t.start))")
    .contextMenu {
      Button { play(t) } label: { Label("Play from Here", systemImage: "play") }
      Button { Platform.copy(t.text) } label: { Label("Copy", systemImage: "doc.on.doc") }
      if let change {
        Divider()
        Button { change(t.speaker) } label: { Label("Change Who “\(name)” Is…", systemImage: "person.crop.circle.badge.questionmark") }
      }
    }
    .padding(.top, first && t.index > 0 ? 8 : 0)
  }

  private func play(_ t: MeetingDetail.Turn) {
    guard detail.audio != nil else { return }
    player.play(from: t.start)
  }

  /// What a tap on the name does: who they are for a voice nobody named, else their page.
  private func speakerHelp(_ n: Int) -> String {
    guard let s = detail.speakers.first(where: { $0.speaker == n }) else { return "" }
    if s.owner { return String(localized: "That's you") }
    return s.unnamed ? String(localized: "Say who this is") : String(localized: "Open their page")
  }
}
