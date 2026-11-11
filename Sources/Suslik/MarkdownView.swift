import SwiftUI
import SuslikKit

/// A bot reply: Markdown blocks (headings, lists, quotes, code with a copy button) with inline styling.
struct MarkdownView: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
        switch block {
        case .paragraph(let s):
          Text(Markdown.inline(s)).fixedSize(horizontal: false, vertical: true)
        case .heading(let level, let s):
          Text(Markdown.inline(s)).font(level == 1 ? .title2.bold() : level == 2 ? .title3.bold() : .headline)
            .padding(.top, 4)
        case .bullet(let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(Markdown.inline(item)).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        case .numbered(let start, let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
              HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(start + i).").monospacedDigit().foregroundStyle(.secondary)
                Text(Markdown.inline(item)).fixedSize(horizontal: false, vertical: true)
              }
            }
          }
        case .quote(let s):
          HStack(spacing: 10) {
            Rectangle().fill(Color.suslikGreen.opacity(0.6)).frame(width: 3)
            Text(Markdown.inline(s)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        case .code(let lang, let code):
          CodeBlock(language: lang, code: code)
        case .rule:
          Divider()
        }
      }
    }
    .font(.body)
  }
}

struct CodeBlock: View {
  let language: String
  let code: String
  @State private var copied = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button(copied ? "Copied" : "Copy") {
          NSPasteboard.general.clearContents(); NSPasteboard.general.setString(code, forType: .string)
          copied = true
          Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        }
        .buttonStyle(.borderless).font(.caption)
      }
      .padding(.horizontal, 12).padding(.vertical, 6)
      // Long lines wrap: nothing runs off the edge unseen (a chat is read, not edited).
      Text(code).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
  }
}

struct AvatarView: View {
  let avatar: Avatar
  let title: String
  let size: CGFloat

  var body: some View {
    ZStack {
      Circle().fill(Color(hex: avatar.color) ?? .gray)
      if !avatar.emoji.isEmpty {
        Text(avatar.emoji).font(.system(size: size * 0.5))
      } else {
        Text(initials).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
  }

  private var initials: String {
    title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
  }
}

struct AttachmentsView: View {
  let attachments: [Attachment]
  let store: Store
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(attachments) { a in
        HStack(spacing: 8) {
          Image(systemName: a.isImage ? "photo" : a.mimeType == "application/pdf" ? "doc.richtext" : "doc")
            .font(.title3).foregroundStyle(Color.suslikGreen)
          VStack(alignment: .leading, spacing: 1) {
            Text(a.name).lineLimit(1)
            Text(ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file)).font(.caption).foregroundStyle(.secondary)
          }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 12))
      }
    }
  }
}

extension Color {
  init?(hex: String) {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
  }
}
