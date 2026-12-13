import SwiftUI
import SuslikKit

// feature: people.rename
/// Rename a person and edit the other names they go by: the Mac's person page and the iPhone's open this one sheet.
/// A name is saved with Save; an alias is added or removed at once (the server answers with the person as it is now).
public struct PersonEditor: View {
  let backend: SectionsBackend
  let card: PersonCard
  /// The error in the app's words (the Mac's says 403 and 501 its own way).
  let reason: (Error) -> String
  let saved: (PersonCard) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var aliases: [String] = []
  @State private var newAlias = ""
  @State private var error: String?
  @State private var busy = false

  public init(backend: SectionsBackend, card: PersonCard, reason: @escaping (Error) -> String = PlainReason.of,
              saved: @escaping (PersonCard) -> Void) {
    self.backend = backend; self.card = card; self.reason = reason; self.saved = saved
  }

  public var body: some View {
    #if os(iOS)
    NavigationStack {
      form
        .navigationTitle("Edit Person")
        .navigationBarTitleDisplayMode(.inline)
    }
    #else
    form.frame(width: 380, height: 360)
    #endif
  }

  private var form: some View {
    Form {
      Section("Name") { TextField("Name", text: $name) }
      Section {
        ForEach(aliases, id: \.self) { a in
          HStack {
            Text(a)
            Spacer()
            Button { alias(a, remove: true) } label: { Image(systemName: "minus.circle.fill") }
              .buttonStyle(.borderless).foregroundStyle(.secondary)
              .accessibilityLabel(String(localized: "Remove \(a)"))
          }
        }
        HStack {
          TextField("Add a name", text: $newAlias).onSubmit { alias(newAlias, remove: false) }
          Button("Add") { alias(newAlias, remove: false) }.disabled(PersonEdit.clean(newAlias) == nil)
        }
      } header: { Text("Also known as") }
      if let error { Text(error).foregroundStyle(.red) }
    }
    .formStyle(.grouped)
    .disabled(busy)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(PersonEdit.clean(name) == nil) }
    }
    .onAppear { name = card.name; aliases = card.aliases }
  }

  private func alias(_ text: String, remove: Bool) {
    guard let t = PersonEdit.clean(text), let id = card.registryId else { return }
    Task {
      busy = true
      do { let c = try await backend.setAlias(id, t, remove: remove); aliases = c.aliases; newAlias = ""; error = nil; saved(c) }
      catch { self.error = reason(error) }
      busy = false
    }
  }

  private func save() {
    guard let id = card.registryId else { return }
    guard let t = PersonEdit.rename(card, to: name) else { dismiss(); return }
    Task {
      busy = true
      do { saved(try await backend.renamePerson(id, name: t)); dismiss() } catch { self.error = reason(error) }
      busy = false
    }
  }
}
