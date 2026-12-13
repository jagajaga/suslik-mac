import QuickLook
import SwiftUI
import SuslikKit
import SuslikUI
import UniformTypeIdentifiers

// feature: files, files.sort_search
// iOS only: Files on the iPhone, one list grouped by date over SuslikKit's FilesModel (the Mac's FilesBrowser is a
// table and tiles with Quick Look thumbnails in AppKit); search, the kind filter and Quick Look to open.
struct FilesScreen: View {
  let store: Store
  /// The chat whose files these are (from its details, feature: chat.inspector), else every chat's.
  var chat: Chat? = nil
  @State private var model: FilesModel
  @State private var preview: URL?
  @State private var opening: String?
  @State private var requests = QuickLookRequests()

  init(store: Store, chat: Chat? = nil) {
    self.store = store
    self.chat = chat
    let model = FilesModel(backend: store.backend, chatId: chat?.id)
    if let chat { model.meetingIds = chat.meetingIds }
    _model = State(initialValue: model)
  }

  var body: some View {
    List {
      ForEach(model.groups) { g in
        Section(g.title) {
          ForEach(g.rows) { r in
            Button { open(r.item) } label: { FileRowView(file: r.item, opening: opening == r.item.id) }
              .buttonStyle(.plain)
          }
        }
      }
    }
    .listStyle(.plain)
    .scrollEdgeEffectStyle(.hard, for: .all)
    .overlay {
      if model.loading && model.items.isEmpty { ProgressView() }
      else if !model.loading && model.groups.isEmpty {
        if model.query.isEmpty && model.filters.isEmpty {
          ContentUnavailableView("No Files Yet", systemImage: "folder", description: Text("Files you and Suslik send in chats show here."))
        } else {
          ContentUnavailableView.search(text: model.query)
        }
      }
    }
    .searchable(text: $model.query, prompt: Text("Search files"))
    .navigationTitle(chat == nil ? String(localized: "Files") : String(localized: "Files in This Chat"))
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button { model.filters.types = [] } label: { Label("All", systemImage: model.filters.types.isEmpty ? "checkmark" : "") }
          ForEach(FileType.kinds) { t in
            Button {
              if model.filters.types == [t] { model.filters.types = [] } else { model.filters.types = [t] }
            } label: { Label(t.title, systemImage: model.filters.types == [t] ? "checkmark" : t.symbol) }
          }
        } label: { Image(systemName: model.filters.types.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") }
          .accessibilityLabel("Filter")
      }
    }
    .quickLookPreview($preview)
    .refreshable { await model.reload() }
    .task { if model.items.isEmpty { await model.reload() } }
  }

  /// Downloads it once (the shared FileCache), then Quick Look.
  /// A newer tap wins: an older, slower download that lands after it shows nothing.
  private func open(_ f: FileItem) {
    let n = requests.begin()
    opening = f.id
    Task {
      let u = try? await FileCache.shared.url(fileId: f.fileId, name: f.name, backend: store.backend)
      guard requests.isLatest(n) else { return }
      opening = nil
      if let u { preview = u }
    }
  }
}

// iOS only: a file's row in the iPhone's list (the Mac's are table cells and tiles).
struct FileRowView: View {
  let file: FileItem
  var opening = false

  var body: some View {
    HStack(spacing: 12) {
      let type = FileType.of(mime: file.mimeType, kind: file.kind, name: file.name)
      Image(systemName: type.symbol).font(.title3).foregroundStyle(Color.accentColor)
        .frame(width: 40, height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
      VStack(alignment: .leading, spacing: 2) {
        Text(file.name).font(.body).lineLimit(1).truncationMode(.middle)
        Text([file.chatTitle, ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file), Dates.short(file.date)]
          .filter { !$0.isEmpty }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 0)
      if opening { ProgressView().controlSize(.small) }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }
}

// feature: meetings, meetings.recording
// iOS only: the iPhone's list of meetings (the Mac's MeetingsList is a sections column); each row is the shared
// MeetingRow, and a meeting opens its page (MeetingScreen).
struct MeetingsScreen: View {
  let store: Store
  /// A meeting a link asked for (suslik://meeting/<id>): opened once the list has it. feature: deeplinks
  @Binding var request: String?
  /// The map a link asked for (suslik://map[/person/<id>|/meeting/<id>]). feature: meetings.map, deeplinks
  @Binding var mapRequest: MeetingsMapRoute?
  /// The map, shown (the toolbar's Map, or a link). feature: meetings.map
  @State private var mapShown: MeetingsMapRoute?
  /// Test Upload Speed at the end of the list. feature: meetings.speedtest
  @State private var speedTest = UploadSpeedTest()
  @State private var recordings: [Recording]?
  @State private var summaries: [String: String] = [:]
  @State private var problem: String?
  @State private var query = ""
  /// Recordings sent from this iPhone (Files), above the list until the meeting is in it. feature: meetings.upload
  @State private var uploads: MeetingUploads
  @State private var picking = false

  init(store: Store, request: Binding<String?> = .constant(nil), mapRequest: Binding<MeetingsMapRoute?> = .constant(nil)) {
    self.store = store
    _request = request
    _mapRequest = mapRequest
    _uploads = State(initialValue: MeetingUploads { [weak store] in store?.backend })
  }

  // feature: live.room
  /// The in-person meeting screen (Live), and a meeting it saved, opened here.
  @State private var liveShown = false
  @State private var opened: Recording?
  private var live: PhoneLive { PhoneLive.shared }

  private var shown: [Recording] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return recordings ?? [] }
    return (recordings ?? []).filter { $0.displayTitle.lowercased().contains(q) || (summaries[$0.id] ?? "").lowercased().contains(q) }
  }

  var body: some View {
    List {
      ForEach(uploads.shown) { u in UploadRow(item: u, retry: { uploads.retry(u.id) }, cancel: { uploads.cancel(u.id) }) }
      ForEach(shown) { r in
        NavigationLink { MeetingScreen(store: store, recording: r) } label: {
          MeetingRow(recording: r, summary: summaries[r.id])
        }
        .task { await summary(r) }
      }
      // feature: meetings.speedtest
      // Under the meetings, as Android has it under Sent from this phone: uploads slow, the server's own test.
      if recordings != nil, query.isEmpty {
        SpeedTestButton(test: speedTest, backend: store.backend)
          .font(.subheadline)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
          .listRowSeparator(.hidden)
      }
    }
    .listStyle(.plain)
    .speedTestProblem(speedTest)
    // feature: meetings.upload
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { picking = true } label: { Label("Upload Recording", systemImage: "square.and.arrow.up") }
      }
    }
    // feature: meetings.map
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { mapShown = MeetingsMapRoute() } label: { Label("Map", systemImage: "map") }
          .accessibilityIdentifier("meetings.map")
      }
    }
    .navigationDestination(item: $mapShown) { MeetingsMapScreen(store: store, route: $0) }
    .task(id: mapRequest) {
      guard let r = mapRequest else { return }
      mapRequest = nil
      mapShown = r
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.audio, .movie, .audiovisualContent], allowsMultipleSelection: true) { r in
      if case .success(let urls) = r { uploads.add(urls) }
    }
    .scrollEdgeEffectStyle(.hard, for: .all)
    .overlay {
      if recordings == nil, problem == nil { ProgressView() }
      else if let problem, recordings == nil {
        ContentUnavailableView("Meetings", systemImage: "waveform", description: Text(problem))
      } else if shown.isEmpty && uploads.shown.isEmpty {
        if query.isEmpty { ContentUnavailableView("No Meetings Yet", systemImage: "waveform") } else { ContentUnavailableView.search(text: query) }
      }
    }
    .searchable(text: $query, prompt: Text("Search meetings"))
    .navigationTitle("Meetings")
    .refreshable { await load() }
    .task {
      uploads.onFinished = { _ in Task { await load() } }
      if recordings == nil { await load() }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { liveShown = true } label: {
          Label("Live", systemImage: live.active ? "record.circle" : "waveform.badge.mic")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(live.active ? Color.red : Color.accentColor)
        }
        .accessibilityIdentifier("meetings.live")
      }
    }
    // Start Live from the system (feature: live.control): the Live screen opens and starts listening.
    .onChange(of: live.startRequested, initial: true) { _, asked in if asked { liveShown = true } }
    .sheet(isPresented: $liveShown) {
      LiveRoomScreen(live: live, store: store) { id in
        Task {
          await load()
          opened = recordings?.first { $0.id == id }
        }
      }
    }
    .navigationDestination(item: $opened) { MeetingScreen(store: store, recording: $0, tab: MeetingScreen.demoTab) }
    .task { await demoLive() }
    .task { await demoMeeting() }
    // The captures' map (`-screen map`, demo only): the coffee meeting's place picked, its card over the map.
    .task {
      guard PhoneLaunch.current.screen == "map", store.backend is DemoBackend, mapShown == nil else { return }
      for _ in 0..<50 where recordings == nil { try? await Task.sleep(for: .milliseconds(100)) }
      mapShown = MeetingsMapRoute(meeting: "rec_coffee")
    }
    .task(id: request) {
      guard let id = request else { return }
      if recordings?.contains(where: { $0.id == id }) != true { await load() }
      request = nil
      if let r = recordings?.first(where: { $0.id == id }) { opened = r }
    }
  }

  /// The captures' meeting page (`-screen meeting-<people|speaker-change|transcript|naming>`, demo only): its People or
  /// Transcript, with a speaker's "Who is this?" picker open (MeetingScreen.demo).
  private func demoMeeting() async {
    guard let screen = PhoneLaunch.current.screen, screen.hasPrefix("meeting-"), store.backend is DemoBackend else { return }
    for _ in 0..<50 where recordings == nil { try? await Task.sleep(for: .milliseconds(100)) }
    opened = recordings?.first { $0.id == "rec_kickoff" }
  }

  /// The captures' live screens (`-screen live…`, demo only): before the start, listening with an answer, and the
  /// ends (too few words; saved, finishing and still saving, each with its answer).
  private func demoLive() async {
    guard let screen = PhoneLaunch.current.screen, screen.hasPrefix("live"), store.backend is DemoBackend, !liveShown else { return }
    // A sheet asked for while the tab is still appearing can be dropped: once the list is up.
    for _ in 0..<50 where recordings == nil { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(300))
    // `-screen live-follow` (feature: live.companion): the demo's Mac has a call going, followed on this screen.
    if screen == "live-follow" { DemoLive.following = "call" }
    liveShown = true
    guard screen != "live", screen != "live-follow" else { return }
    live.start(store: store, speed: screen == "live-listening" || screen == "live-answers" ? 2 : screen == "live-short" ? 1 : 8)
    switch screen {
    case "live-listening":
      for _ in 0..<60 where live.lines.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
    case "live-answers":
      // The answer card's three ends side by side: answered, still thinking, and lost with Try Again.
      for _ in 0..<60 where live.lines.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
      for _ in 0..<60 where live.answers.first?.state != "done" { try? await Task.sleep(for: .milliseconds(100)) }
      live.answers.insert(LiveAnswer(id: "demo-thinking", question: String(localized: "Who owns the next step?"), askedAt: live.elapsed), at: 0)
      live.answers.insert(LiveAnswer(id: "demo-lost", question: String(localized: "When is the follow-up?"), state: "error",
                                     error: String(localized: "The connection to the server was lost before the answer came."), askedAt: live.elapsed), at: 0)
      live.answerAdded += 1
    case "live-short":
      // The first line heard and final (a few words), then Stop.
      for _ in 0..<60 where live.partial == nil { try? await Task.sleep(for: .milliseconds(100)) }
      try? await Task.sleep(for: .milliseconds(800))
      live.stop()
    default:
      // "live-saved", "live-ending" (the server still writing the meeting) and "live-pending" (it has not said in time):
      // the whole meeting heard and a question answered, then Stop.
      if screen == "live-ending" { DemoLive.saveTime = 3600 }
      if screen == "live-pending" { DemoLive.saveTime = 3600; LiveEnd.patience = 1 }
      for _ in 0..<100 where live.lines.count < DemoLive.script.count { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
      for _ in 0..<60 where live.answers.first?.state != "done" { try? await Task.sleep(for: .milliseconds(100)) }
      live.stop()
    }
  }

  private func load() async {
    do { recordings = try await store.backend.recordings(); problem = nil }
    catch { problem = PlainReason.of(error) }
  }

  /// The row's two lines: the summary's description, fetched once per processed meeting.
  private func summary(_ r: Recording) async {
    guard r.done, summaries[r.id] == nil else { return }
    summaries[r.id] = ""
    if let d = try? await store.backend.recording(r.id) {
      summaries[r.id] = d.description.isEmpty ? d.keyPoints.first ?? "" : d.description
    }
  }
}

// feature: inbox, inbox.multiselect
// iOS only: the iPhone's Inbox list, as Mail on iPhone lists mail (the Mac's InboxList is a column of its sections'
// split view); the rows, the model and the item's page are the shared ones (InboxRow, InboxModel, InboxItemPage).
// Swipe to read or dismiss, Edit to pick several and read or dismiss them, or read them all.
struct InboxScreen: View {
  @Bindable var inbox: InboxModel
  @State private var query = ""
  @State private var chosen: Set<String> = []
  @State private var editMode: EditMode = .inactive

  private var shown: [InboxItem] { inbox.items.filter { $0.matches(query) } }
  private var editing: Bool { editMode.isEditing }

  var body: some View {
    List(selection: $chosen) {
      ForEach(shown) { item in
        NavigationLink(value: InboxItemRoute(id: item.id)) { InboxRow(item: item, pending: inbox.pending.contains(item.id)) }
          .swipeActions(edge: .leading) {
            if !item.read {
              Button { inbox.markRead(item.id) } label: { Label("Read", systemImage: "envelope.open") }.tint(.accentColor)
            }
          }
          .swipeActions(edge: .trailing) {
            Button(role: .destructive) { inbox.dismiss([item.id]) } label: { Label("Dismiss", systemImage: "xmark") }
          }
          .contextMenu {
            if !item.read { Button { inbox.markRead(item.id) } label: { Label("Mark as Read", systemImage: "envelope.open") } }
            Button(role: .destructive) { inbox.dismiss([item.id]) } label: { Label("Dismiss", systemImage: "xmark") }
          }
      }
    }
    .listStyle(.plain)
    .environment(\.editMode, $editMode)
    .overlay {
      if shown.isEmpty {
        if inbox.fresh.problem != nil, inbox.items.isEmpty {
          LoadProblemView(freshness: inbox.fresh, title: "Can't load the inbox", icon: "tray")
        } else if inbox.fresh.loading && !inbox.fresh.hasData {
          ProgressView()
        } else if query.isEmpty {
          ContentUnavailableView("Nothing New", systemImage: "tray", description: Text("Reminders, briefs and alerts from Суслик show up here."))
        } else {
          ContentUnavailableView.search(text: query)
        }
      }
    }
    .searchable(text: $query, prompt: Text("Search Inbox"))
    .navigationTitle("Inbox")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button(editing ? "Done" : "Edit") {
          withAnimation { editMode = editing ? .inactive : .active }
          if !editing { chosen = [] }
        }
        .disabled(inbox.items.isEmpty && !editing)
      }
      // Mail's bottom bar while editing: read what is picked (or everything), dismiss what is picked.
      if editing {
        ToolbarItem(placement: .bottomBar) {
          if chosen.isEmpty {
            Button("Mark All as Read") { Task { await inbox.markAllRead(); done() } }.disabled(inbox.unread == 0)
          } else {
            Button("Mark as Read") { Task { await inbox.markRead(chosen); done() } }
              .disabled(inbox.items.allSatisfy { !chosen.contains($0.id) || $0.read })
          }
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItem(placement: .bottomBar) {
          Button("Dismiss", role: .destructive) { inbox.dismiss(chosen); done() }.disabled(chosen.isEmpty)
        }
      }
    }
    .refreshable { await inbox.load() }
    .task { await inbox.load() }
  }

  private func done() {
    chosen = []
    withAnimation { editMode = .inactive }
  }
}

/// One Inbox item, by id (a row's tap, a suslik://inbox/<id> link).
struct InboxItemRoute: Hashable { let id: String }

// feature: inbox.open, inbox.reply, connect.proposals
// iOS only: the item as a page of the menu's stack; its content is the shared InboxItemPage, with the text in the
// iPhone's Markdown. Open follows its link in the app (a chat, a page; an add-on's approval sheet in Settings ▸
// Connections) or opens the chat it starts; a reply or a button opens the chat it went to.
struct InboxItemScreen: View {
  let inbox: InboxModel
  let id: String
  /// Opens a chat in Chats.
  let openChat: (Int64) -> Void
  @State private var problem: String?
  @State private var fetched: InboxItem?

  private var item: InboxItem? { inbox.items.first { $0.id == id } ?? fetched }

  var body: some View {
    Group {
      if let item {
        ScrollView {
          InboxItemPage(item: item, open: { await open(item) }, act: { a in await go { try await inbox.act(item, a) } },
                        reply: { t in await go { try await inbox.reply(item, text: t) } }) {
            PhoneMarkdown(text: item.body)
          }
          .padding(20)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
      } else if let problem {
        ContentUnavailableView("Inbox", systemImage: "tray", description: Text(problem))
      } else {
        ProgressView()
      }
    }
    // The page's own heading is the title: none in the bar (as Mail's message), so it is not said twice.
    .navigationTitle("")
    .navigationBarTitleDisplayMode(.inline)
    .alert("Can't do this", isPresented: Binding(get: { problem != nil && item != nil }, set: { if !$0 { problem = nil } })) {
      Button("OK") { problem = nil }
    } message: { Text(problem ?? "") }
    .task(id: id) {
      // A link to an item the list has not loaded (or has dismissed): fetched on its own.
      if inbox.items.first(where: { $0.id == id }) == nil {
        do { fetched = try await inbox.store.backend.inboxItem(id) } catch { problem = PlainReason.of(error) }
      }
      inbox.markRead(id)
    }
  }

  private func open(_ item: InboxItem) async {
    do {
      switch try await inbox.open(item) {
      case .target(let t):
        if let url = URL(string: t) { Platform.open(url) }
      case .chat(let chat): await show(chat)
      }
    } catch { problem = PlainReason.of(error) }
  }

  /// A reply or a button: the chat it went to; false (the text stays) when the server refused.
  private func go(_ send: () async throws -> Int64) async -> Bool {
    do { await show(try await send()); return true } catch { problem = PlainReason.of(error); return false }
  }

  /// A chat the server may have just made: in the list first, then opened.
  private func show(_ chat: Int64) async {
    let store = inbox.store
    if store.chat(chat) == nil { await store.refresh() }
    for _ in 0..<15 where store.chat(chat) == nil { try? await Task.sleep(for: .milliseconds(200)) }
    openChat(chat)
  }
}

// feature: chat.favourites, chats.sync.pins_favourites
// iOS only: the iPhone's Favourites place, a List of the shared FavouriteRow (the Mac's is a sidebar place with its
// detail column). A tap opens the chat at the message; swipe or touch and hold to remove one.
struct FavouritesScreen: View {
  @Bindable var store: Store
  /// Opens [f]'s chat at the message (PhoneRoot: Chats, the menu closed).
  var open: (Favourite) -> Void = { _ in }
  @State private var query = ""

  private var shown: [Favourite] {
    let q = query.trimmingCharacters(in: .whitespaces)
    guard !q.isEmpty else { return store.favourites }
    return store.favourites.filter { f in
      f.message.text.localizedCaseInsensitiveContains(q) || f.chatTitle.localizedCaseInsensitiveContains(q)
        || f.message.attachments.contains { $0.name.localizedCaseInsensitiveContains(q) }
    }
  }

  var body: some View {
    // Read here, so the rows get their chats' pictures when the list arrives after the Favourites (a List builds its rows
    // outside this body, where the store is not watched).
    let chats = Dictionary((store.chats + store.archived).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    List(shown) { f in
      Button { open(f) } label: { FavouriteRow(favourite: f, chat: chats[f.chatId]).contentShape(Rectangle()) }
        .buttonStyle(.plain)
        // The line under every row starts at its edge, not at a file's name.
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .swipeActions(edge: .trailing) {
          Button(role: .destructive) { Task { await store.setFavourite(f.message, false) } } label: { Label("Remove", systemImage: "star.slash") }
        }
        .contextMenu {
          Button("Open in Chat", systemImage: "bubble.left") { open(f) }
          Button("Copy", systemImage: "doc.on.doc") { Platform.copy(CardView.plainText(f.message.text)) }
          Button("Remove from Favourites", systemImage: "star.slash", role: .destructive) { Task { await store.setFavourite(f.message, false) } }
        }
    }
    .listStyle(.plain)
    .overlay {
      if store.favourites.isEmpty {
        ContentUnavailableView("No Favourites", systemImage: "star", description: Text("Touch and hold a message and choose Add to Favourites."))
      } else if shown.isEmpty {
        ContentUnavailableView.search(text: query)
      }
    }
    .searchable(text: $query, prompt: Text("Search Favourites"))
    .navigationTitle("Favourites")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await store.loadFavourites() }
    .task { await store.loadFavourites() }
  }
}
