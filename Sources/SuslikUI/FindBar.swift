import SwiftUI
import SuslikKit

// feature: chat.find
/// Find in Chat (⌘F on the Mac), like Safari's find bar: the words, how many, previous and next, Done.
public struct FindBar: View {
  @Bindable var find: FindModel
  let step: (Int) -> Void
  let done: () -> Void
  @FocusState private var focused: Bool

  public init(find: FindModel, step: @escaping (Int) -> Void, done: @escaping () -> Void) {
    self.find = find; self.step = step; self.done = done
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TextField("Find in Chat", text: $find.query)
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .frame(maxWidth: 320)
          .onSubmit { step(Platform.shiftKeyDown ? 1 : -1) }
        Text(find.label)
          .font(.callout).foregroundStyle(.secondary).monospacedDigit()
          .frame(minWidth: 64, alignment: .leading)
        ControlGroup {
          Button { step(-1) } label: { Label("Previous", systemImage: "chevron.up") }
            .help("Earlier match (⌘G)")
          Button { step(1) } label: { Label("Next", systemImage: "chevron.down") }
            .help("Later match (⇧⌘G)")
        }
        .controlGroupStyle(.navigation)
        .disabled(find.hits.count < 2)
        .fixedSize()
        Spacer(minLength: 0)
        Button("Done", action: done)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 12).padding(.vertical, 6)
      Divider()
    }
    .background(.bar)
    .onAppear { focused = true }
  }
}
