import SwiftUI
import SuslikKit

// feature: meetings.voice_naming_progress
/// A voice change Meeting Sync works on, or has just finished, as one rounded strip above a page's content (the
/// meeting, Voices to Name, the person): what it does now ("Comparing voices · 120 of 297"), then what changed
/// ("Updated in 3 meetings", the voices joined on their own or that none changed, the similar ones left to review),
/// Details… (the progress sheet), Undo, Try Again. Every page shows changes with this one view (NamingBannerGuardTests),
/// on the Mac and the iPhone; each app says how its progress sheet opens (`openSheet`, with the change's id).
public struct NamingBanner: View {
  let naming: NamingActivity
  let job: NamingJob
  let openSheet: (String) -> Void

  public init(naming: NamingActivity, job: NamingJob, openSheet: @escaping (String) -> Void) {
    self.naming = naming; self.job = job; self.openSheet = openSheet
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 10) {
      icon.frame(width: 18, height: 18)
      VStack(alignment: .leading, spacing: 2) {
        // (No fixedSize on these texts: the window's minimum height is worked out with them wrapped at the narrowest
        // column, and it grew the window by 222 pt: Looks run 44140611713, 54-naming-done.)
        Text(NamingText.title(job)).font(.callout.weight(.semibold)).lineLimit(job.isRunning ? 1 : 2)
        let detail = NamingText.detail(job)
        if !detail.isEmpty {
          // While it works: one line that changes in place (the strip must not grow and shrink with the steps).
          Text(detail).font(.callout).foregroundStyle(job.isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            .lineLimit(job.isRunning ? 1 : 3)
            .monospacedDigit()
        }
        if let others = NamingText.others(job) {
          Text(others).font(.callout).foregroundStyle(.secondary).lineLimit(2)
        }
        if job.isDone, let n = job.task?.suggested.count, n > 0 {
          Button { openSheet(job.id) } label: { Text(verbatim: NamingText.similar(n) + " — " + String(localized: "Review…")) }
            .linkButton().font(.callout).multilineTextAlignment(.leading)
            .help("Every step, and the similar voices Meeting Sync found")
            .padding(.top, 2)
        }
      }
      Spacer(minLength: 8)
      actions
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .animation(.default, value: job.phase)
  }

  @ViewBuilder private var icon: some View {
    switch job.phase {
    case .starting, .running: ProgressView().controlSize(.small)
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.body)
    case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.body)
    case .lost: Image(systemName: "questionmark.circle").foregroundStyle(.secondary).font(.body)
    }
  }

  @ViewBuilder private var actions: some View {
    HStack(spacing: 6) {
      // A symbol, not "Details…": beside Try Again or Undo the words were cut to "Подроб…" at 900 pt in Russian (Looks
      // run 44150251012, 52-naming-failed).
      Button { openSheet(job.id) } label: { Image(systemName: "info.circle").font(.body) }
        .buttonStyle(.borderless).foregroundStyle(.secondary)
        .help("Every step, and the similar voices Meeting Sync found")
        .accessibilityLabel("Details…")
      // feature: people.voices.undo
      if job.canUndo {
        Button("Undo") { naming.undo(job.id) }
          .help("This speaker is not \(job.who): take the name off again")
      }
      if job.isFailed && job.canRetry {
        Button("Try Again") { naming.retry(job.id) }
      }
      if !job.isRunning {
        Button { naming.dismiss(job.id) } label: { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
          .buttonStyle(.borderless).foregroundStyle(.secondary)
          .help("Close")
          .accessibilityLabel("Close")
      }
    }
    .controlSize(.small)
  }
}

/// The changes a page shows, newest last, and the similar voices' review when asked for.
public struct NamingBanners: View {
  let naming: NamingActivity
  let jobs: [NamingJob]
  let openSheet: (String) -> Void

  public init(naming: NamingActivity, jobs: [NamingJob], openSheet: @escaping (String) -> Void) {
    self.naming = naming; self.jobs = jobs; self.openSheet = openSheet
  }

  public var body: some View {
    if !jobs.isEmpty {
      VStack(spacing: 8) {
        ForEach(jobs) { NamingBanner(naming: naming, job: $0, openSheet: openSheet) }
      }
    }
  }
}

/// The change whose progress sheet is open.
public struct NamingSheetTarget: Identifiable, Hashable {
  public var id: String
  public init(id: String) { self.id = id }
}

extension View {
  /// The progress sheet, for the change picked on this page (its banner, a row's step, or right after a pick).
  /// `open`: a similar voice or its meeting ("person:<id>", "meeting:<id>:people"), as the app opens them.
  public func namingProgress(_ naming: NamingActivity, sheet: Binding<NamingSheetTarget?>, open: @escaping (String) -> Void) -> some View {
    self.sheet(item: sheet) { t in
      NamingProgressSheet(naming: naming, jobId: t.id, sheet: sheet, open: open)
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }
  }

  /// A link-looking button (the Mac's link style; on the iPhone the tint's plain text).
  @ViewBuilder func linkButton() -> some View {
    #if os(macOS)
    buttonStyle(.link)
    #else
    buttonStyle(.borderless)
    #endif
  }
}

/// A row's second line while its voice is being changed: a small spinner and the step, or why it failed. As tall as
/// the line it stands in for, so the row does not move.
public struct NamingRowStatus: View {
  let job: NamingJob
  /// A click on it opens the progress sheet.
  var open: () -> Void = {}

  public init(job: NamingJob, open: @escaping () -> Void = {}) { self.job = job; self.open = open }

  public var body: some View {
    Button(action: open) { line }
      .buttonStyle(.plain)
  }

  private var line: some View {
    HStack(spacing: 6) {
      if job.isRunning {
        ProgressView().controlSize(.mini)
        Text(NamingText.step(job, compact: true)).monospacedDigit().foregroundStyle(.secondary)
      } else if case .failed(let why) = job.phase {
        // The reason is in the banner above (and here as the tooltip): the row just says it did not happen.
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red).imageScale(.small)
        Text("The name was not saved").foregroundStyle(.red)
          .help(why)
      }
    }
    .font(.subheadline)
    .lineLimit(1)
    .contentShape(Rectangle())
    .help(job.isRunning ? NamingText.title(job) + " · " + String(localized: "Click for every step") : "")
  }
}

/// What Meeting Sync does after a voice change, live, as the phone's progress sheet (SusVoiceProgress): the steps (a
/// spinner on the running one, a check on finished ones, counts as they rise), the similar voices as they are found
/// (Same Person / Not Them / open), then one summary row; Try Again when it failed. Closing it stops nothing: the
/// banner, the row and the sidebar keep following it.
struct NamingProgressSheet: View {
  let naming: NamingActivity
  let jobId: String
  @Binding var sheet: NamingSheetTarget?
  let open: (String) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var showSteps = false

  private var job: NamingJob? { naming.job(jobId) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let job {
        VStack(alignment: .leading, spacing: 4) {
          Text(NamingText.title(job)).font(.title2.weight(.semibold)).lineLimit(2)
          Text(NamingText.note(job)).foregroundStyle(job.isFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary)).lineLimit(3)
        }
        .padding(.bottom, 14)
        // As tall as what it shows (a fixed height left a gap under two similar voices: Looks run 44150251012,
        // 57-naming-sheet-done), scrolling only when that is more than the sheet can hold.
        ViewThatFits(in: .vertical) {
          content(job)
          ScrollView { content(job) }.scrollBounceBehavior(.basedOnSize)
        }
        footer(job).padding(.top, 14)
      }
    }
    .padding(20)
    #if os(macOS)
    .frame(width: 520)
    .frame(maxHeight: 560)
    #else
    .frame(maxHeight: .infinity, alignment: .top)
    #endif
    .animation(.default, value: job?.phase)
  }

  private func content(_ job: NamingJob) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      steps(job)
      if let matches = job.task?.matches, !matches.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Similar voices in other recordings").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
          box { ForEach(Array(matches.enumerated()), id: \.element.id) { i, m in
            if i > 0 { Divider().padding(.leading, 52) }
            match(m, job)
          } }
        }
      }
    }
  }

  /// The four steps (the ones run), or once done one summary row ("Relabelled 2 recordings") that opens them again.
  @ViewBuilder private func steps(_ job: NamingJob) -> some View {
    box {
      if job.isDone && !showSteps {
        HStack(alignment: .center, spacing: 12) {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3).frame(width: 24)
          VStack(alignment: .leading, spacing: 2) {
            Text(NamingText.summaryRow(job))
            if let d = NamingText.summaryDetail(job) { Text(d).font(.subheadline).foregroundStyle(.secondary).monospacedDigit() }
          }
          Spacer(minLength: 8)
          Button("Show Steps") { showSteps = true }.linkButton().font(.subheadline)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
      } else {
        let lines = NamingText.lines(job)
        ForEach(Array(lines.enumerated()), id: \.element.key) { i, line in
          if i > 0 { Divider().padding(.leading, 48) }
          step(line)
        }
      }
    }
  }

  private func step(_ line: NamingLine) -> some View {
    HStack(alignment: .center, spacing: 12) {
      Group {
        switch line.state {
        case .running: ProgressView().controlSize(.small)
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        default: Image(systemName: "clock").foregroundStyle(.tertiary)
        }
      }
      .font(.title3).frame(width: 24, height: 24)
      VStack(alignment: .leading, spacing: 2) {
        Text(line.text).foregroundStyle(line.state == .pending ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)).lineLimit(1)
        if let d = line.detail { Text(d).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
      }
      Spacer(minLength: 8)
      // How far a counting step is (comparing 120 of 297): a small bar at the row's end, so the row keeps its height.
      if let f = line.fraction {
        ProgressView(value: f).progressViewStyle(.linear).frame(width: 72).controlSize(.small)
      }
    }
    .padding(.horizontal, 12)
    .frame(minHeight: 46)
  }

  // feature: people.voices.similar
  private func match(_ m: VoiceTask.Match, _ job: NamingJob) -> some View {
    let answer = job.answers[m.id]
    return HStack(spacing: 10) {
      Badge(text: m.named || m.owner ? PeopleBook.initials(m.label) : "?", color: m.named || m.owner ? Badge.color(m.id) : "#8E8E93", size: 32)
      VStack(alignment: .leading, spacing: 2) {
        Text(m.label).font(.headline).lineLimit(1)
        Text(NamingText.match(m, answer: answer)).font(.subheadline).monospacedDigit()
          .foregroundStyle(answer.map { if case .failed = $0 { true } else { false } } == true ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
          .lineLimit(1)
        // Where it was heard, on a line of its own (cut short beside the counts: Looks run 44140611713, 55-naming-similar).
        if answer == nil, !m.merged, let t = m.recordings.first?.title {
          Text(t).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      if !m.merged {
        switch answer {
        case .sending?: ProgressView().controlSize(.small)
        case .same?: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .not?: Image(systemName: "minus.circle").foregroundStyle(.secondary)
        default:
          Button("Same Person") { naming.answer(jobId, match: m.id, same: true) }
            .help("Join this voice with \(job.who)")
          Button("Not Them") { naming.answer(jobId, match: m.id, same: false) }
            .help("Don't suggest this voice for them again")
        }
        Menu {
          Button("Open Voice") { show("person:\(m.id)") }
          if let r = m.recordings.first {
            Button("Open “\(r.title ?? String(localized: "the meeting"))”") { show("meeting:\(r.id):people") }
          }
        } label: { Image(systemName: "ellipsis.circle") }
          #if os(macOS)
          .menuStyle(.borderlessButton)
          #endif
          .menuIndicator(.hidden).fixedSize()
          .help("Open this voice or its meeting")
      }
    }
    .controlSize(.small)
    .padding(.horizontal, 12).padding(.vertical, 8)
  }

  @ViewBuilder private func footer(_ job: NamingJob) -> some View {
    HStack {
      if job.canUndo { Button("Undo") { naming.undo(jobId); dismiss() } }
      Spacer()
      switch job.phase {
      case .starting, .running:
        Button("Hide — Keep Working") { dismiss() }.keyboardShortcut(.defaultAction)
      case .done:
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      case .failed, .lost:
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        if job.canRetry {
          Button("Try Again") { naming.retry(jobId); retried(job) }.keyboardShortcut(.defaultAction)
        }
      }
    }
  }

  /// Try Again starts a new change for the same row: the sheet follows that one.
  private func retried(_ old: NamingJob) {
    if let next = naming.jobs.last(where: { $0.id != old.id && $0.request == old.request }) {
      sheet = NamingSheetTarget(id: next.id)
    }
  }

  /// Rows in a rounded box, as a grouped form draws them.
  private func box<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    VStack(spacing: 0) { content() }
      .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
      .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
  }

  private func show(_ target: String) {
    dismiss()
    open(target)
  }
}
