import SwiftUI
import SuslikKit
import SuslikUI

// MARK: data health

/// One source the bot has: whether it is in the graph, how far back, and when its export last wrote.
struct CatalogCard: View {
  let entry: GraphHealth.CatalogEntry
  /// Its source's state (SourceState), the one every screen reads; nil: an entry the sources list does not have, said
  /// by data health's own status.
  var state: SourceState?
  /// The service it comes from, when that is not connected (HealthWords.badge).
  var unconnected: String? = nil
  /// Under the pointer, opening its setup.
  var lit = false

  var body: some View {
    GraphCard(padding: 12, lit: lit) {
      VStack(alignment: .leading, spacing: 6) {
        // One layout for every card: its name, then its state on a line of its own.
        Text(HealthWords.name(entry.id, label: entry.label)).font(.headline).lineLimit(1).contrastProbe("catalog \(entry.id) name")
        let b = state.map { HealthWords.badge($0, reading: MemorySourceStates.reading(entry.id), unconnected: unconnected) }
          ?? HealthWords.status(entry.status, inGraph: entry.inGraph, id: entry.id)
        SecretsBadge(text: b.text, tone: b.tone, probe: "catalog \(entry.id) status", wraps: true).help(state.map(HealthWords.help) ?? "")
        if let n = entry.note {
          Text(PlainText.flow(n)).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("catalog \(entry.id) note")
        }
        if let w = entry.exportLastWrite {
          // Its export (a copy in his notes, or the file his phone sends), never a folder path.
          Text(entry.exportWhere?.hasPrefix("vault/") == true ? String(localized: "Last copied to your notes \(GraphText.day(w))")
               : String(localized: "Last export received \(GraphText.day(w))"))
            .font(.caption).foregroundStyle(SecretsBadge.quietText).lineLimit(1)
        }
        GoogleSetupOffer(id: entry.id)
      }
    }
  }

}

/// A Data health card that opens its source's setup (feature: memory.sources): a click anywhere on it, the card a shade
/// darker under the pointer, as a button for VoiceOver.
struct OpensSetup<Card: View>: View {
  let name: String
  let open: () -> Void
  @ViewBuilder let card: (Bool) -> Card
  @State private var hovering = false

  var body: some View {
    Button(action: open) { card(hovering).contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .help(String(localized: "Set Up \(name)…"))
      .accessibilityHint(Text("Opens its setup"))
  }
}
