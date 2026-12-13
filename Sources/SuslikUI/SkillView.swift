import SwiftUI
import SuslikKit

// feature: skills
/// A learned skill, from a "💾 Learned" notice: what changed (added lines marked, removed ones struck through), then the
/// whole skill. Shared by the Mac's chat panel and the iPhone's skill page; each app draws the Markdown its own way
/// ([markdown]: the Mac's MarkdownView with its selection, the iPhone's PhoneMarkdown) and says a failure in its words.
public struct SkillView<Rendered: View>: View {
  let backend: SectionsBackend
  let name: String
  let at: Int64?
  let words: (Error) -> String
  let markdown: (String) -> Rendered
  @State private var page: SkillPage?
  @State private var error: String?

  public init(backend: SectionsBackend, name: String, at: Int64?, words: @escaping (Error) -> String = { PlainReason.of($0) },
              @ViewBuilder markdown: @escaping (String) -> Rendered) {
    self.backend = backend; self.name = name; self.at = at; self.words = words; self.markdown = markdown
  }

  public var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let p = page {
          VStack(alignment: .leading, spacing: 4) {
            Text(p.archived ? String(localized: "Learned skill · archived") : String(localized: "Learned skill")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(p.heading).font(.title3.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(meta(p)).font(.caption).foregroundStyle(.secondary)
          }
          if !p.description.isEmpty { markdown(p.description) }
          if let c = p.change {
            InspectorSection(p.changeTitle) {
              Text(counts(c)).font(.caption).italic().foregroundStyle(.secondary)
              let lines = p.shownDiff
              if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                  ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
              }
            }
          }
          InspectorSection("The skill") { markdown(p.body) }
        } else if let error {
          ContentUnavailableView("Can't show this skill", systemImage: "brain", description: Text(error))
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .task(id: "\(name)-\(at ?? 0)") {
      do { page = try await backend.skill(name, at: at) } catch { self.error = words(error) }
    }
  }

  @ViewBuilder private func line(_ l: SkillPage.Shown) -> some View {
    switch l.kind {
    case .gap: Divider().padding(.vertical, 4)
    case .added:
      Text(l.text).fontWeight(l.heading ? .semibold : .regular)
        .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.green.opacity(0.18)))
        .accessibilityLabel(String(localized: "Added: \(l.text)"))
    case .removed:
      Text(l.text).strikethrough().foregroundStyle(.secondary).fontWeight(l.heading ? .semibold : .regular)
        .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.red.opacity(0.10)))
        .accessibilityLabel(String(localized: "Removed: \(l.text)"))
    case .same:
      Text(l.text).fontWeight(l.heading ? .semibold : .regular).foregroundStyle(.secondary).padding(.horizontal, 4)
    }
  }

  private func meta(_ p: SkillPage) -> String {
    var parts: [String] = []
    // Its file name (p.name) is the server's, not his: the heading names it.
    if p.updatedAt > 0 { parts.append(String(localized: "Updated \(When.long(Date(timeIntervalSince1970: p.updatedAt / 1000)))")) }
    if p.versions > 1 { parts.append(String(localized: "\(p.versions) versions")) }
    return parts.joined(separator: " · ")
  }

  private func counts(_ c: SkillPage.Change) -> String {
    var parts = [When.long(Date(timeIntervalSince1970: c.at / 1000))]
    if !c.created {
      parts.append(String(localized: "\(c.added) lines added"))
      parts.append(String(localized: "\(c.removed) removed"))
    }
    return parts.joined(separator: " · ")
  }
}
