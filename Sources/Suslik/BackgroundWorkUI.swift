import AppKit
import SwiftUI
import SuslikKit

// feature: chat.background_work
/// A task the bot runs in the background, while it runs: the activity card with its title, what it is doing now, the
/// model, a live clock and Stop; the steps (its helpers' too) behind the disclosure.
struct BackgroundCard: View {
  let work: BackgroundWork
  let store: Store?
  @State private var stopping = false

  var body: some View {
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
  }

  private func confirmStop() {
    let alert = NSAlert()
    alert.messageText = String(localized: "Stop “\(work.title)”?")
    alert.informativeText = String(localized: "Суслик stops this task and its helpers. What it has not saved yet is lost.")
    alert.addButton(withTitle: String(localized: "Stop"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.buttons.first?.hasDestructiveAction = true
    let stop = { (r: NSApplication.ModalResponse) in
      guard r == .alertFirstButtonReturn, let store else { return }
      stopping = true
      Task {
        if let why = await store.cancelBackground(work.id) {
          stopping = false
          let failed = NSAlert()
          failed.messageText = String(localized: "Could not stop it")
          failed.informativeText = why
          failed.runModal()
        }
      }
    }
    if let w = NSApp.keyWindow { alert.beginSheetModal(for: w, completionHandler: stop) } else { stop(alert.runModal()) }
  }
}

/// A finished background task, one line where it finished in the conversation ("Done · 18 min ›"), as the "Thought for"
/// line: a click shows what it reported and its steps.
struct BackgroundLine: View {
  let work: BackgroundWork
  @State private var open = false

  var body: some View {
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
