import SwiftUI
import SuslikKit

// feature: settings.time_zone
/// Settings' "Time zone" row (the Mac's Account tab, the iPhone's Settings list): the zone the server takes for him now
/// and where it came from, and the way to choose his own or go back to automatic. Hidden on a server older than the
/// setting (404).
public struct TimeZoneRow: View {
  /// nil: not signed in (no row).
  let backend: Backend?
  @State private var setting: TimeZoneSetting?
  /// This device's id on the server (its "This Mac" in Devices), to say "from this Mac".
  @State private var thisDevice: Int64?
  @State private var error: String?
  @State private var choosing = false

  public init(backend: Backend?) { self.backend = backend }

  public var body: some View {
    Group {
      if let setting, let backend {
        row(setting, backend: backend)
      } else if let error {
        LoadState(loading: false, error: error) { await load() }
      }
    }
    .task { await load() }
  }

  @ViewBuilder private func row(_ s: TimeZoneSetting, backend: Backend) -> some View {
    let summary = s.summary(thisDevice: thisDevice, deviceKind: Platform.deviceKind)
    let chooser = TimeZoneChooser(backend: backend, setting: s, thisDevice: thisDevice) { setting = $0 }
    #if os(macOS)
    LabeledContent("Time zone") {
      HStack(spacing: 10) {
        Text(summary).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        Button("Change…") { choosing = true }.fixedSize()
      }
    }
    .sheet(isPresented: $choosing) { chooser }
    #else
    NavigationLink {
      chooser.navigationTitle("Time Zone").navigationBarTitleDisplayMode(.inline)
    } label: {
      Label {
        VStack(alignment: .leading, spacing: 2) {
          Text("Time zone")
          Text(summary).font(.subheadline).foregroundStyle(.secondary)
        }
      } icon: {
        Image(systemName: "globe")
      }
    }
    #endif
  }

  private func load() async {
    guard let backend else { return }
    do {
      let devices = Task { try? await backend.devices() }
      let s = try await backend.timeZone()
      thisDevice = await devices.value?.first(where: \.current)?.id
      setting = s
      error = nil
    } catch {
      self.error = settingsMessage(error)
    }
  }
}

// feature: settings.time_zone
/// The time zone chooser: Automatic (the zone the server would take by itself, and from where) first, then every
/// zone this device knows, searchable. A choice is sent at once; Automatic sends none.
public struct TimeZoneChooser: View {
  let backend: Backend
  let setting: TimeZoneSetting
  let thisDevice: Int64?
  let chose: (TimeZoneSetting) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var search = ""
  /// The choice being sent (nil: none; "" for Automatic).
  @State private var sending: String?
  @State private var error: String?

  public init(backend: Backend, setting: TimeZoneSetting, thisDevice: Int64?, chose: @escaping (TimeZoneSetting) -> Void) {
    self.backend = backend; self.setting = setting; self.thisDevice = thisDevice; self.chose = chose
  }

  /// Every zone that names a place, as this device knows them.
  static let zones: [String] = TimeZone.knownTimeZoneIdentifiers.filter(TimeZoneReport.looksLikeAPlace).sorted()

  /// The zones whose name has [query] in it (any case; a space finds an underscore).
  static func matching(_ query: String) -> [String] {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return zones }
    return zones.filter { TimeZoneSetting.name($0).localizedCaseInsensitiveContains(q) || $0.localizedCaseInsensitiveContains(q) }
  }

  public var body: some View {
    #if os(macOS)
    VStack(alignment: .leading, spacing: 12) {
      Text("Time Zone").font(.title3.weight(.semibold))
      TextField("Search time zones", text: $search).textFieldStyle(.roundedBorder)
      list.listStyle(.inset).clipShape(RoundedRectangle(cornerRadius: 10))
      HStack {
        if let error { Text(error).foregroundStyle(.red).lineLimit(2) }
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .padding(20)
    .frame(width: 440, height: 520)
    #else
    list
      .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search time zones")
      .safeAreaInset(edge: .bottom) {
        if let error {
          Text(error).font(.callout).foregroundStyle(.red).padding().frame(maxWidth: .infinity).background(.bar)
        }
      }
    #endif
  }

  private var list: some View {
    List {
      if search.trimmingCharacters(in: .whitespaces).isEmpty {
        Section {
          choice(setting.automaticChoice(thisDevice: thisDevice, deviceKind: Platform.deviceKind), id: "", picked: setting.chosen == nil)
        }
      }
      Section {
        ForEach(Self.matching(search), id: \.self) { z in
          choice(TimeZoneSetting.name(z), id: z, picked: setting.chosen == z)
        }
      }
    }
    .disabled(sending != nil)
  }

  private func choice(_ title: String, id: String, picked: Bool) -> some View {
    Button { send(id) } label: {
      HStack {
        Text(title).foregroundStyle(.primary)
        Spacer()
        if sending == id { ProgressView().controlSize(.small) }
        else if picked { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func send(_ id: String) {
    sending = id
    error = nil
    Task {
      do {
        let s = try await backend.setTimeZone(id.isEmpty ? nil : id)
        chose(s)
        dismiss()
      } catch {
        self.error = settingsMessage(error)
      }
      sending = nil
    }
  }
}
