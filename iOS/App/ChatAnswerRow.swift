import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.answer_row, chat.sources
// iOS only: what goes under a bot reply in the iPhone's conversation (the Mac's rows lay the same parts out in its
// AppKit list, RowPart): the sources it read as chips, then the shared AnswerRow (Copy, Reply, Read Aloud, Share, ⋯,
// the sources' discs, the time) under every finished reply, as Android has it; a reply still coming, or not yet on
// the server, keeps the plain time line.
struct AnswerFooter: View {
  let message: Message
  let store: Store
  let act: MessageActs
  /// The reply's "Thought for …" steps, opened by Show Steps in the ⋯ menu.
  @Binding var stepsOpen: Bool

  var body: some View {
    let sources = message.streaming ? [] : Markdown.sources(message.text)
    if !sources.isEmpty { SourceChips(sources: sources) }
    if !message.streaming && message.id > 0 {
      let m = message
      AnswerRow(message: m, store: store, sources: sources, visible: true,
                onReply: { act.reply(m) },
                onForward: { act.forward(m) },
                onShowSteps: { stepsOpen = true },
                onSelect: { act.select(m) },
                onDelete: { act.delete(m) })
    } else {
      HStack(spacing: 10) {
        Text(When.time(Date(timeIntervalSince1970: message.date)))
        if message.favourite { Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("In Favourites") }
        // feature: chat.read_aloud
        if !message.streaming && !message.text.isEmpty {
          ReadAloudButton(message: message, backend: store.backend)
            .frame(width: 32, height: 24).contentShape(Rectangle())
        }
      }
      .font(.caption2).foregroundStyle(.secondary)
    }
  }
}
