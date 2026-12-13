import Foundation

// One message exported (feature: chat.export; Android's message menu Export): as Markdown, or as a picture of it
// (SuslikUI's MessagePicture). The same words and file names on both apps; the iPhone hands the file to its share sheet,
// the Mac to its save panel.

public enum MessageExport {
  /// The message as Markdown: who wrote it and when, then its words (@-mentions as links), then its files' names.
  public static func markdown(_ m: Message) -> String {
    let who = m.fromBot ? "Суслик" : String(localized: "You")
    let date = Date(timeIntervalSince1970: m.date)
    var body = "**\(who)** · \(When.date(date)) \(When.time(date))\n\n" + MentionText.markdown(m.text, mentions: m.mentions)
    let files = m.attachments.map(\.name)
    if !files.isEmpty { body += "\n\n" + files.map { "- \($0)" }.joined(separator: "\n") }
    return body + "\n"
  }

  /// The message as Markdown in a file of its own, named after its chat.
  public static func markdownFile(_ m: Message, chat: String?) -> URL? {
    write(Data(markdown(m).utf8), named: fileName(chat, ext: "md"))
  }

  /// "<chat> – message.md", or "Message.png": a name the share sheet and the save panel show and Files keeps.
  public static func fileName(_ chat: String?, ext: String) -> String {
    let base = chat.map { String(localized: "\($0) – message") } ?? String(localized: "Message")
    let clean = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return "\(clean.prefix(80)).\(ext)"
  }

  /// [data] in a folder of its own under the temporary folder (two exports never meet); nil when it cannot be written.
  public static func write(_ data: Data, named name: String) -> URL? {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-export-\(UUID().uuidString)", isDirectory: true)
    guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
    let url = folder.appendingPathComponent(name)
    return (try? data.write(to: url)) != nil ? url : nil
  }
}
