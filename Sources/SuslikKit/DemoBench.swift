import Foundation

/// The scroll benchmark's chat (`--demo --bench-scroll`): a long conversation of everything a message can hold — long
/// text, headings, lists, quotes, tables that fit and one that does not, code, pictures, drawings, replies — in a fixed order, so
/// two runs scroll the same rows.
extension DemoBackend {
  public static let benchChatId: Int64 = 190

  public static func benchChat(count: Int, now t: TimeInterval) -> [Message] {
    let chat = benchChatId
    var out: [Message] = []
    out.reserveCapacity(count)
    let paragraph = """
      The sample keeps one promise: one short list, checked by hand, with every item timed on the clock and each odd \
      result we see written up. That is a result people can check, and it is what the two outside reviewers on the panel \
      asked to see first.
      """
    let bodies: [String] = [
      """
      ## Where the items stand

      \(paragraph)

      - **Team:** Marcus and Jan are in; Tobias is still deciding.
      - **Scope:** part 1 of the list, 1,900 lines, 41 open notes, three weeks left.
      - **Next:** the checks, then the first full results by Friday.
      """,
      """
      Here is the budget as it stands:

      | Item | Months | Cost |
      |:--|--:|--:|
      | Salaries | 6 | €18,000 |
      | Cloud and CI | 6 | €1,200 |
      | Training | 1 | €900 |
      | Reserve |  | €2,000 |

      The reserve covers a second module if the first one goes faster.
      """,
      """
      The function we check first:

      ```python
      def running_total(values: list[float], start: float = 0.0, step: float = 1.0) -> list[float]:
          out = [start]
          for i, v in enumerate(values, 1): out.append(out[-1] + max(v - step * i, step))
          return out
      ```

      It is short, and every later check starts from it.
      """,
      """
      > The list drops an item when two people edit it at the same second.

      That is note #212 from the log. \(paragraph) \(paragraph)
      """,
      """
      Three options for the kick-off, in order of fit:

      1. **Tuesday 10:00** at the office: everyone can come, the room has a screen.
      2. **Wednesday 15:00** online: Tobias is travelling, he can join from the train.
      3. **Friday 9:00**: the latest that still leaves time before the deadline.

      Want me to send the invitations for the first one?
      """,
      """
      A wider comparison of the options we looked at:

      | Option | Parts | Format | Learning curve | Support | Price | Fits the plan |
      |---|---|---|---|---|---|---|
      | Option A | 2 | text and tables | gentle | local, fast | €14,500 | yes |
      | Option B | 2 | tables only | moderate | regional | €16,900 | maybe |
      | Option C | 1 | text | steep | mail only | €8,200 | no |
      | Option D | 2 | text and images | gentle | local, slow | €13,800 | maybe |
      """,
      drawingAnswers[0],
      drawingAnswers[2],
    ]
    let questions = [
      "Summarise where the sample is at now.",
      "What does the budget look like now?",
      "Show me the first function.",
      "Which item do we start with, and why that one? I remember there was a discussion about the list losing items but I do not remember who raised it first.",
      "When can we do the kick-off?",
      "Compare the options for me.",
      "ok",
      "Thanks, that helps.",
    ]
    var id: Int64 = 1
    let step = 3_600.0 * 24 * 30 / Double(max(1, count))
    while out.count < count {
      let i = out.count
      let ago = Double(count - i) * step
      if i % 2 == 0 {
        var m = Message(id: id, chatId: chat, role: "user", text: questions[(i / 2) % questions.count], date: t - ago,
                        clientId: "bench-\(id)")
        m.delivery = "sent"
        if i % 10 == 4, let earlier = out.last(where: { $0.fromBot }) { m.replyTo = ReplyTo(messageId: earlier.id, quote: nil) }
        out.append(m)
      } else {
        var m = Message(id: id, chatId: chat, role: "assistant", text: bodies[(i / 2) % bodies.count], date: t - ago)
        if i % 14 == 7 {
          m.attachments = [Attachment(fileId: i % 28 == 7 ? "demo-photo" : "demo-plan", name: "picture.png", mimeType: "image/png",
                                      size: 40_000, width: i % 28 == 7 ? 1200 : 900, height: i % 28 == 7 ? 800 : 1400)]
        }
        out.append(m)
      }
      id += 1
    }
    return out
  }
}
