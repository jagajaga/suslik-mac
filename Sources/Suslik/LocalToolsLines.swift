import SwiftUI
import SuslikKit

// feature: local_mcp.activity
/// What the bot ran on this Mac during the turn, under its reply: one line per call (tool and what came of it), in the
/// same quiet look as the other notes about a turn ("Thought for 20 s", a finished background task). Visibility, not
/// approval: these already ran. More than `shown` calls fold into "N more", opened in a popover.
struct LocalToolsLines: View {
  let runs: [LocalToolRun]
  var shown = 3
  @State private var open = false

  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      ForEach(Array(runs.prefix(runs.count > shown ? shown - 1 : shown).enumerated()), id: \.offset) { _, r in LocalToolRunLine(run: r) }
      if runs.count > shown {
        Button { open.toggle() } label: {
          HStack(spacing: 4) {
            Text("\(runs.count - shown + 1) more on your Mac")
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
          }
          .font(.callout).foregroundStyle(.secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $open, arrowEdge: .bottom) {
          VStack(alignment: .leading, spacing: 10) {
            Text("On your Mac").font(.headline)
            Divider()
            ScrollView {
              VStack(alignment: .leading, spacing: 6) { ForEach(Array(runs.enumerated()), id: \.offset) { _, r in LocalToolRunLine(run: r, wraps: true) } }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 360).fixedSize(horizontal: false, vertical: true)
          }
          .padding(14).frame(width: 380)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("On your Mac"))
  }
}

/// "🖥 Firefox · navigate_page — example.com — Example Domain · 1.2 s"; a failed one is marked.
struct LocalToolRunLine: View {
  let run: LocalToolRun
  var wraps = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Image(systemName: run.ok ? "desktopcomputer" : "exclamationmark.triangle")
        .font(.caption).foregroundStyle(run.ok ? Color.secondary : Color.orange)
        .frame(width: 16)
        .accessibilityLabel(Text(run.ok ? "Ran on your Mac" : "Failed on your Mac"))
      (Text(verbatim: "\(run.server) · \(run.tool)").foregroundStyle(.secondary)
        + Text(verbatim: run.summary.isEmpty ? "" : " — \(run.summary)").foregroundStyle(.secondary)
        + Text(verbatim: run.ms > 0 ? " · \(Self.duration(run.ms))" : "").foregroundStyle(.tertiary))
        .font(.callout)
        .lineLimit(wraps ? 4 : 1)
        .truncationMode(.tail)
        .help("\(run.server) · \(run.tool)\(run.summary.isEmpty ? "" : "\n\(run.summary)")")
    }
  }

  static func duration(_ ms: Int) -> String {
    ms < 1000 ? "\(ms) ms" : ms < 60_000 ? String(format: "%.1f s", Double(ms) / 1000) : "\(ms / 60_000) min \(ms % 60_000 / 1000) s"
  }
}
