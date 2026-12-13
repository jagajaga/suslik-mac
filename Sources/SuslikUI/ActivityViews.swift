#if os(macOS)
import AppKit
#endif
import SwiftUI
import SuslikKit

// The bot at work, on both Apple apps: "Thinking…" with its steps, the background tasks' cards and their finished
// lines, and a finished run's steps. The Mac draws them in its TGUIKit list's rows; the iPhone in its SwiftUI list.

// feature: chat.thinking
/// "Thinking…" with the bot's current steps (memory, notes, browsing), as in the Android app.
public struct ThinkingView: View {
  let activity: Activity

  public init(activity: Activity) { self.activity = activity }

  public var body: some View {
    ActivityCard(headline: activity.steps.last(where: { $0.status == "running" })?.label ?? String(localized: "Thinking…"),
                 steps: activity.steps)
  }
}

/// The card of work going on, at the end of the chat: a spinner, what it is doing, the steps behind a disclosure.
/// The bot's turn ("Thinking…") and its background tasks are this one card; [title] and [trailing] are a task's.
public struct ActivityCard<Trailing: View>: View {
  var title: String? = nil
  let headline: String
  /// Quiet text at the end of the headline's line (a task's model).
  var detail: String? = nil
  let steps: [ActivityStep]
  var trailing: Trailing
  @State private var expanded = false

  public init(title: String? = nil, headline: String, detail: String? = nil, steps: [ActivityStep], @ViewBuilder trailing: () -> Trailing) {
    self.title = title; self.headline = headline; self.detail = detail; self.steps = steps; self.trailing = trailing()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Button(action: toggle) {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
              // A task's title may take two lines in a narrow window; what it does now keeps its one.
              if let title { Text(title).fontWeight(.semibold).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
              if let detail {
                // The model goes first when the line is short of room.
                ViewThatFits(in: .horizontal) {
                  HStack(spacing: 8) {
                    Text(headline).lineLimit(1).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Text(detail).font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                  }
                  Text(headline).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                }
              } else {
                Text(headline).lineLimit(1).foregroundStyle(title == nil ? .primary : .secondary)
              }
            }
            Spacer(minLength: 0)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        trailing
        Button(action: toggle) {
          Image(systemName: expanded ? "chevron.up" : "chevron.down").foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(expanded ? "Hide the steps" : "Show the steps")
        .accessibilityLabel(expanded ? "Hide the steps" : "Show the steps")
      }
      if expanded {
        ForEach(steps) { s in
          HStack(alignment: .top, spacing: 8) {
            Image(systemName: s.status == "done" ? "checkmark.circle.fill" : s.status == "failed" ? "xmark.circle" : "circle.dotted")
              .foregroundStyle(s.status == "done" ? Color.accentColor : .secondary)
            VStack(alignment: .leading) {
              Text(s.label)
              if let sum = s.summary { Text(sum).font(.caption).foregroundStyle(.secondary) }
            }
          }
          .font(.callout)
        }
      }
    }
    .padding(12)
    .frame(maxWidth: 520, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
  }

  private func toggle() { withAnimation(.snappy) { expanded.toggle() } }
}

extension ActivityCard where Trailing == EmptyView {
  public init(title: String? = nil, headline: String, detail: String? = nil, steps: [ActivityStep]) {
    self.init(title: title, headline: headline, detail: detail, steps: steps) { EmptyView() }
  }
}

// feature: chat.background_work
/// A task the bot runs in the background, while it runs: the activity card with its title, what it is doing now, the
/// model, a live clock and Stop; the steps (its helpers' too) behind the disclosure.
public struct BackgroundCard: View {
  let work: BackgroundWork
  let store: Store?
  @State private var stopping = false
  /// The iPhone's questions (the Mac asks with its own alert on the window).
  @State private var asking = false
  @State private var refused: String?

  public init(work: BackgroundWork, store: Store?) { self.work = work; self.store = store }

  public var body: some View {
    ActivityCard(title: work.title, headline: work.currentStep, detail: work.modelLine, steps: work.activitySteps) {
      HStack(spacing: 8) {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
          Text(BackgroundWork.clock(seconds: work.elapsed(now: ctx.date.timeIntervalSince1970 * 1000)))
            .monospacedDigit().foregroundStyle(.secondary)
            .help("Working for \(BackgroundWork.duration(seconds: work.elapsed(now: ctx.date.timeIntervalSince1970 * 1000)))")
        }
        if work.canCancel, store != nil {
          Button(stopping ? "Stopping…" : "Stop", action: confirmStop)
            .controlSize(.small)
            .disabled(stopping)
            .help("Stop this task and its helpers")
        }
      }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Working in the background: \(work.title)")
    .confirmationDialog("Stop “\(work.title)”?", isPresented: $asking, titleVisibility: .visible) {
      Button("Stop", role: .destructive) { stop() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Суслик stops this task and its helpers. What it has not saved yet is lost.")
    }
    .alert("Could not stop it", isPresented: Binding(get: { refused != nil }, set: { if !$0 { refused = nil } })) {
      Button("OK") { refused = nil }
    } message: { Text(refused ?? "") }
  }

  private func confirmStop() {
    #if os(macOS)
    // On the Mac the card lives in an AppKit table row: the question is the window's sheet, as the Mac's others are.
    let alert = NSAlert()
    alert.messageText = String(localized: "Stop “\(work.title)”?")
    alert.informativeText = String(localized: "Суслик stops this task and its helpers. What it has not saved yet is lost.")
    alert.addButton(withTitle: String(localized: "Stop"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.buttons.first?.hasDestructiveAction = true
    let answer = { (r: NSApplication.ModalResponse) in if r == .alertFirstButtonReturn { stop() } }
    if let w = NSApp.keyWindow { alert.beginSheetModal(for: w, completionHandler: answer) } else { answer(alert.runModal()) }
    #else
    asking = true
    #endif
  }

  private func stop() {
    guard let store else { return }
    stopping = true
    Task {
      if let why = await store.cancelBackground(work.id) {
        stopping = false
        #if os(macOS)
        let failed = NSAlert()
        failed.messageText = String(localized: "Could not stop it")
        failed.informativeText = why
        failed.runModal()
        #else
        refused = why
        #endif
      }
    }
  }
}

/// A finished background task, one line where it finished in the conversation ("Done · 18 min ›"), as the "Thought for"
/// line: a click shows what it reported and its steps.
public struct BackgroundLine: View {
  let work: BackgroundWork
  @State private var open = false

  public init(work: BackgroundWork) { self.work = work }

  public var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 4) {
        // Short of room, the title gives way: how it ended is what the line is for (the title is in its popover).
        ViewThatFits(in: .horizontal) {
          Text("\(work.title) · \(work.finishedLine)").lineLimit(1).fixedSize()
          Text(work.finishedLine).lineLimit(1).truncationMode(.tail)
        }
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(work.finishedLine)
    .popover(isPresented: $open, arrowEdge: .bottom) {
      StepsList(title: work.title, subtitle: subtitle, note: note, steps: work.activitySteps)
        .presentationCompactAdaptation(.popover)
    }
  }

  private var subtitle: String {
    var parts = [work.finishedLine]
    if let m = work.modelLine { parts.append(m) }
    return parts.joined(separator: " · ")
  }

  /// What it reported and the files it wrote.
  private var note: String? {
    var lines: [String] = []
    if let s = work.result?.summary, !s.isEmpty { lines.append(s) }
    let files = work.result?.files.map(\.name) ?? []
    if !files.isEmpty { lines.append(String(localized: "Files: \(files.joined(separator: ", "))")) }
    return lines.isEmpty ? nil : lines.joined(separator: "\n")
  }
}

/// "Thought for 14 s ›" above a reply whose steps this device saw: click for the steps.
public struct ThoughtLine: View {
  let run: FinishedRun
  @Binding var open: Bool

  public init(run: FinishedRun, open: Binding<Bool>) { self.run = run; _open = open }

  public var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 4) {
        Text(run.thoughtFor)
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
      }
      .font(.callout)
      .foregroundStyle(.secondary)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help("Show the steps")
    .popover(isPresented: $open, arrowEdge: .bottom) { StepsList(run: run).presentationCompactAdaptation(.popover) }
  }
}

/// A finished turn's steps: what the bot did, in order (Android SusThinkingSheet). A finished background task's too,
/// with what it reported ([note]).
public struct StepsList: View {
  let title: String
  let subtitle: String
  var note: String? = nil
  let steps: [ActivityStep]

  public init(run: FinishedRun) {
    title = run.thoughtFor
    subtitle = [run.stepsCount, run.startedAt > 0 ? When.time(Date(timeIntervalSince1970: run.startedAt / 1000)) : nil]
      .compactMap { $0 }.joined(separator: " · ")
    steps = run.steps
  }

  public init(title: String, subtitle: String, note: String?, steps: [ActivityStep]) {
    self.title = title; self.subtitle = subtitle; self.note = note; self.steps = steps
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.headline)
        Text(subtitle).font(.caption).foregroundStyle(.secondary)
      }
      if let note, !note.isEmpty { Text(note).font(.callout).fixedSize(horizontal: false, vertical: true) }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(steps) { s in StepRow(step: s) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 360)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(width: 340)
  }
}

/// One step of a run: its kind's symbol, what it did, and how it ended.
public struct StepRow: View {
  let step: ActivityStep

  public init(step: ActivityStep) { self.step = step }

  public static func symbol(_ kind: String) -> String {
    switch kind {
    case "thinking": "brain"
    case "memory": "clock.arrow.circlepath"
    case "note": "doc.text"
    case "command": "terminal"
    case "browse": "globe"
    case "agent": "person.2"
    case "wait": "hourglass"
    default: "wrench.and.screwdriver"
    }
  }

  public var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: step.status == "failed" ? "xmark.circle" : StepRow.symbol(step.kind))
        .foregroundStyle(step.status == "failed" ? Color.red : Color.secondary)
        .frame(width: 18)
      VStack(alignment: .leading, spacing: 1) {
        // A thinking step says what it thought about, when the model gave a summary.
        Text(step.kind == "thinking" && !(step.summary ?? "").isEmpty ? step.summary! : (step.label.isEmpty ? "Step" : step.label))
          .fixedSize(horizontal: false, vertical: true)
        if step.status == "failed" { Text("Didn't work").font(.caption).foregroundStyle(.red) }
        else if step.kind != "thinking", let s = step.summary, !s.isEmpty { Text(s).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .font(.callout)
  }
}
