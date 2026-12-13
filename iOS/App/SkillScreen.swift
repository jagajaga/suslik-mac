import SwiftUI
import SuslikKit
import SuslikUI

/// A learned skill a link asked for (suslik://skill/<name>[?at=<ms>]: a "Learned" notice, a search result).
struct SkillRoute: Hashable, Identifiable {
  let name: String
  let at: Int64?
  var id: String { "\(name)-\(at ?? 0)" }
}

// feature: skills
// iOS only: the page in the iPhone's navigation (the Mac shows the same SkillView in its chat panel).
/// A learned skill's page on the iPhone: the Mac's SkillView, shared (what changed, then the whole skill), its
/// Markdown drawn as a bot reply is (PhoneMarkdown).
struct SkillScreen: View {
  let store: Store
  let route: SkillRoute

  var body: some View {
    SkillView(backend: store.backend, name: route.name, at: route.at) { PhoneMarkdown(text: $0) }
      .navigationTitle("Skill")
      .navigationBarTitleDisplayMode(.inline)
  }
}
