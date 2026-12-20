import AppKit
import SwiftUI
import SuslikKit
import SuslikUI
import Synchronization

/// `--demo --screenshot DIR`: the app captures its own window (the chat list and an open chat, before and after
/// a streamed demo reply), writes PNGs, then quits. CI runs it at two sizes in light and dark.
@MainActor
enum Screenshots {
  static var logURL: URL?
  static func log(_ line: String) {
    guard let url = logURL else { return }
    let data = Data((line + "\n").utf8)
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(data); try? h.close() }
    else { try? data.write(to: url) }
  }

  /// Our own window in screenshot runs: SwiftUI's WindowGroup does not open one on a CI runner's session.
  static var window: NSWindow?

  static func run(into dir: String) {
    let model = AppModel()
    let size = LaunchOptions.current.size ?? CGSize(width: 1180, height: 780)
    let root = Group {
      // `--captures login`: the sign-in form a fresh install opens with, even in demo mode.
      if LaunchOptions.current.captures != "login", let store = model.store { RootView(store: store, signOut: {}) }
      else { LoginView(model: model) { RunOnThisMacLink() } }
    }
    .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : .light)
    .environment(\.contrastProbe, LaunchOptions.current.captures == "memory" ? windowProbe : nil)
    // Its top left corner at the screen's, whatever its size: a hosted runner's screen is 1024x768, smaller than the
    // window (CaptureWindow), and its title bar must stay reachable for the window to become key.
    let screen = (CaptureDisplay.screen ?? NSScreen.main)?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    let w = CaptureWindow(contentRect: NSRect(origin: CGPoint(x: screen.minX, y: screen.maxY - size.height - 30), size: size),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Suslik"
    w.titlebarAppearsTransparent = false
    w.appearance = NSAppearance(named: LaunchOptions.current.appearance == "dark" ? .darkAqua : .aqua)
    w.contentView = NSHostingView(rootView: root)
    for other in NSApp.windows where other !== w { other.close() }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    w.orderFrontRegardless()
    window = w
    Task { @MainActor in
      try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      logURL = URL(fileURLWithPath: dir).appendingPathComponent("log.txt")
      let started = Date()
      log("started; screen: \(NSScreen.main?.frame.size ?? .zero); capture display: \(CaptureDisplay.screen.map { "\($0.frame.size) at \($0.backingScaleFactor)x" } ?? "none"); windows: \(NSApp.windows.map { "\($0.className) \($0.frame) visible=\($0.isVisible)" })")
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      if let rounds = LaunchOptions.current.stress { await stress(rounds); NSApp.terminate(nil); return }
      if LaunchOptions.current.captures == "login" {   // in the run's look (--appearance), at its size and 900x640
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          try? await Task.sleep(nanoseconds: 1_000_000_000)
          await capture(to: "\(dir)/70-sign-in-\(Int(s.width))x\(Int(s.height)).png")
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      if LaunchOptions.current.captures == "graphs" {
        for (look, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
          NSApp.appearance = NSAppearance(named: appearance)
          w.appearance = NSAppearance(named: appearance)
          for s in [size, CGSize(width: 900, height: 640)] {
            w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
            await captureGraphs(into: dir, suffix: "-\(look)-\(Int(s.width))")
          }
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures memory-import` (feature: memory.page): its status in each demo state, in the run's look (the
      // window's colour scheme is fixed at launch), on the Memory page at the run's size and at 900x640.
      if LaunchOptions.current.captures == "memory-import" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          await captureMemoryImport(model: model, into: dir, look: look, size: s, appearance: w.appearance)
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures memory` (feature: memory.page): the sidebar's Memory and its page, in the run's look, at the run's
      // size and at 900x640 (captureMemory).
      if LaunchOptions.current.captures == "memory" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          await captureMemory(model: model, window: w, into: dir, look: look, size: s)
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures contours` (feature: contours.review, contours.edit, contours.floors, contours.quote, statements.edit):
      // every screen of Memory ▸ Contours, each first-run state of its page and its sheets, in the run's look, at the run's
      // size and at 900x640 (captureContours).
      if LaunchOptions.current.captures == "contours" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          await captureContours(model: model, into: dir, look: look, size: s)
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures circles` (feature: asks.list, circles.edit): Asks and the Circles screens, in the run's look, at the
      // run's size and at 900x640 (captureCircles).
      if LaunchOptions.current.captures == "circles" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          await captureCircles(model: model, window: w, into: dir, look: look, size: s)
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures memory-queue` (feature: memory.sources): Gmail's sheet with a choice held (changed elsewhere) and a
      // Feed Now that may have started, at the run's size.
      if LaunchOptions.current.captures == "memory-queue" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        await captureMemoryQueue(model: model, window: w, into: dir, look: look, size: size)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures upload` (feature: meetings.upload): a recording uploading in Meetings, held half-way, at the run's
      // size and at 900x640, in the run's look; then let go, the meeting in the list, processing.
      if LaunchOptions.current.captures == "upload" {
        await captureUpload(model: model, window: w, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", sizes: [size, CGSize(width: 900, height: 640)])
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures speakers` (feature: meetings.speaker_change): a meeting's People tab with Change… on every row, and
      // a speaker's "Who is this?" picker over it, at the run's size and at 900x640.
      if LaunchOptions.current.captures == "speakers" {
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          await captureSpeakerChange(into: dir, suffix: "-\(Int(s.width))")
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures voices` (feature: people.voices.samples): Marcus's page scrolled to his voice (what it is built
      // from, each sample's menu, Same Voice As…), at the run's size and at 900x640.
      if LaunchOptions.current.captures == "voices" {
        for s in [size, CGSize(width: 900, height: 640)] {
          w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
          NotificationCenter.default.post(name: .suslikShow, object: "person:v_marcus")
          try? await Task.sleep(nanoseconds: 3_000_000_000)
          scrollDetail(w, by: 2_000)
          try? await Task.sleep(nanoseconds: 800_000_000)
          await capture(to: "\(dir)/28-person-voice-\(Int(s.width)).png")
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures counts`: pages that say a count, in the catalog's words ("1 meeting" under a person's note).
      if LaunchOptions.current.captures == "counts" {
        for (target, name) in [("note:People/Marcus Fairweather.md", "80-note-person"), ("map:rec_coffee", "81-map")] {
          NotificationCenter.default.post(name: .suslikShow, object: target)
          try? await Task.sleep(nanoseconds: 3_000_000_000)
          await capture(to: "\(dir)/\(name).png")
        }
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures connections` (feature: connect.list): Settings ▸ Connections at two sizes, its sheets, a key it
      // needs opened in Settings ▸ Secrets, and Secrets as a set-up server publishes it (API keys only), in the run's look.
      if LaunchOptions.current.captures == "connections" {
        w.orderOut(nil)
        await captureConnections(model: model, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", appearance: w.appearance)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures appearance` (feature: settings.appearance): Settings ▸ Appearance at the settings window's width and
      // a wide one, at the usual text size and the largest, in the run's look.
      if LaunchOptions.current.captures == "appearance" {
        w.orderOut(nil)
        await captureAppearance(model: model, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", appearance: w.appearance)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures updates` (feature: updates): Settings ▸ Updates with an update waiting, up to date and on a
      // development build, at the settings window's width and a wide one, in the run's look.
      if LaunchOptions.current.captures == "updates" {
        w.orderOut(nil)
        await captureUpdates(model: model, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", appearance: w.appearance, main: w)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures import` (feature: connect.list): Import My History, each step, in the run's look (captureImport).
      if LaunchOptions.current.captures == "import" {
        w.orderOut(nil)
        await captureImport(model: model, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", window: w)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures google-setup` (feature: connect.google_setup): every step of the guided Google setup in a window of
      // its own, sized as a sheet, in the run's look and language, and Settings ▸ Connections at two sizes.
      if LaunchOptions.current.captures == "google-setup" {
        w.orderOut(nil)
        await captureGoogleSetup(model: model, into: dir, look: LaunchOptions.current.appearance == "dark" ? "dark" : "light", appearance: w.appearance)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures file-links` (feature: deeplinks, notes): a reply's workspace file clicked as a person clicks it.
      if LaunchOptions.current.captures == "file-links" {
        let ok = await captureFileLinks(into: dir, window: w, sizes: [size, CGSize(width: 900, height: 640)])
        if ok { log("captures done in \(Int(Date().timeIntervalSince(started))) s") }
        NSApp.terminate(nil); return
      }
      // `--captures tidy` (feature: chats.folders.tidy, chats.tidy.hint): Tidy up in the run's look at the run's size
      // (captureTidy).
      if LaunchOptions.current.captures == "tidy" {
        await captureTidy(model: model, into: dir, size: size)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures newthread` (feature: chats.new_thread): Continue in New Chat in the run's look at the run's size
      // (captureNewThread).
      if LaunchOptions.current.captures == "newthread" {
        await captureNewThread(model: model, into: dir, size: size)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures open-notice` (feature: deeplinks): a late answer's notice at the foot of the open chat, in the run's
      // look, at the run's size and 1600 wide (captureOpenNotice).
      if LaunchOptions.current.captures == "open-notice" {
        let look = LaunchOptions.current.appearance == "dark" ? "dark" : "light"
        await captureOpenNotice(model: model, window: w, into: dir, look: look, sizes: [size, CGSize(width: 1600, height: size.height)])
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures attach` (feature: chat.attach): two pictures and a PDF in the composer with text, then sent as one
      // message, at the run's size and 1600 wide (captureAttach).
      if LaunchOptions.current.captures == "attach" {
        await captureAttach(model: model, window: w, into: dir, sizes: [size, CGSize(width: 1600, height: size.height)])
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // `--captures live`: the live assistant's panel in its own window (captureLive).
      if LaunchOptions.current.captures == "live" {
        w.orderOut(nil)
        await captureLive(into: dir)
        log("captures done in \(Int(Date().timeIntervalSince(started))) s")
        NSApp.terminate(nil); return
      }
      // A picture named 1180x780 is of a window that size, or the run fails (scripts/looks.sh waits for "captures done").
      log("window \(w.frame.size) at \(w.backingScaleFactor)x")
      guard abs(w.frame.width - size.width) < 1, abs(w.frame.height - size.height) < 1 else {
        log("wrong size: the window is \(w.frame.size), not \(size)")
        NSApp.terminate(nil); return
      }
      await capture(to: "\(dir)/1-chat.png")
      // A demo turn: thinking steps, then the streamed answer.
      NotificationCenter.default.post(name: .suslikDemoSend, object: "How far along is the sample plan?")
      // The activity card under his message: the demo thinks for 1.3 s before its first word.
      try? await Task.sleep(nanoseconds: 500_000_000)
      await capture(to: "\(dir)/2-thinking.png")
      try? await Task.sleep(nanoseconds: 6_000_000_000)
      await capture(to: "\(dir)/3-answered.png")
      // Background work (feature: chat.background_work): a task's card at the end, the finished and failed ones' lines,
      // "working in background…" in the list and "working · 6 min" in the window's subtitle.
      NotificationCenter.default.post(name: .suslikShow, object: "chat:111")
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      await capture(to: "\(dir)/43-background-work.png")
      // Step 2: cards (open, answered), a picture and files, Files, Favourites, the forward sheet.
      for (target, name) in [("chat:103", "4-checklist"), ("chat:102", "5-buttons-photo"), ("chat:105", "6-answered-card"),
                             ("files", "7-files"), ("favourites", "8-favourites")] {
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      NotificationCenter.default.post(name: .suslikShow, object: "chat:102")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      NotificationCenter.default.post(name: .suslikShow, object: "forward:102")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/9-forward.png", sheet: true)
      NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
      // Folders: a folder with a suggestion about it, the suggestions, a drop target, New Folder, Delete.
      NotificationCenter.default.post(name: .suslikShow, object: "chat:101")
      for (target, name) in [("folder:1", "14-folder-suggestion"), ("suggestions", "15-suggestions")] {
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      NotificationCenter.default.post(name: .suslikShow, object: "chat:102")
      NotificationCenter.default.post(name: .suslikShow, object: "drop-preview:4")
      try? await Task.sleep(nanoseconds: 1_200_000_000)
      await capture(to: "\(dir)/16-drop-target.png")
      for (target, name) in [("new-folder", "17-new-folder"), ("delete-folder:3", "18-delete-folder")] {
        NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
        try? await Task.sleep(nanoseconds: 600_000_000)
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(to: "\(dir)/\(name).png", sheet: true)
      }
      NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
      try? await Task.sleep(nanoseconds: 600_000_000)
      // Re-sort Chats with AI, a pinned chat's drop target, a message's Export (ChatListCaptures.swift).
      await captureChatList(model: model, into: dir)
      // Step 4: a person and a meeting in the inspector, from the links in a reply.
      for (target, name) in [("inspect:person:p_marcus", "12-person"), ("inspect:meeting:rec_kickoff", "13-meeting")] {
        NotificationCenter.default.post(name: .suslikShow, object: "chat:101")
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      // The inspector made a narrow window wider for itself, and the window stays so when it closes (as any window a
      // person widened): back to the size these pictures are named for.
      @MainActor func backToSize() async {
        guard abs(w.frame.width - size.width) > 1 || abs(w.frame.height - size.height) > 1 else { return }
        log("window \(w.frame.size) after the inspector: back to \(size)")
        w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - size.height), size: size), display: true)
        try? await Task.sleep(nanoseconds: 500_000_000)
      }
      NotificationCenter.default.post(name: .suslikShow, object: "inspect:close")
      try? await Task.sleep(nanoseconds: 700_000_000)
      await backToSize()
      // Chat actions and reading: the Archive, a chat opened at its first unread reply (day lines, "New Messages"),
      // a draft in the list, message search, find in a chat, picking messages.
      model.store?.drafts.set(ChatDraft(text: "Ask Jan whether the sample can start in December"), for: 104)
      for (target, name) in [("archive", "20-archive"), ("chat:107", "21-unread"), ("search:sample", "22-search")] {
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      // The toolbar field's results in the middle column (feature: search.universal): a message picked (its chat, at it),
      // a meeting found by a moment in its transcript (opened there), a note, a file's card, a typo's hint, filters as
      // chips, inside a folder.
      for (targets, name) in [(["search-pick:message:"], "22a-search-message"), (["search-pick:meeting:"], "22b-search-meeting"),
                              (["search-pick:note:"], "22c-search-note"), (["search:fundation", "search-pick:meeting:"], "22d-search-typo"),
                              (["search:type:meeting from:jan"], "22e-search-chips"), (["search:has:file", "search-pick:file:"], "22f-search-file"),
                              (["search-in:2:chat"], "22g-search-folder")] {
        for t in targets {
          NotificationCenter.default.post(name: .suslikShow, object: t)
          try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      NotificationCenter.default.post(name: .suslikShow, object: "search:")
      NotificationCenter.default.post(name: .suslikShow, object: "chat:101")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      NotificationCenter.default.post(name: .suslikFind, object: "the")
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      await capture(to: "\(dir)/23-find.png")
      NotificationCenter.default.post(name: .suslikSelect, object: [Int64(1), 2])
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/24-select.png")
      NotificationCenter.default.post(name: .suslikShow, object: "chat:102")
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      // Answers: tables (fitting and stacked), a long code line, sources, a widget, a voice message, "Thought for".
      NotificationCenter.default.post(name: .suslikShow, object: "chat:110")
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      await capture(to: "\(dir)/14-answers.png")
      if case .table(let t)? = Markdown.blocks(DemoBackend.budgetChat(0)[3].text).first(where: { if case .table = $0 { true } else { false } }) {
        TableWindow.open(t)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        if let w = AuxWindow.front { await capture(to: "\(dir)/15-table-window.png", target: w); w.close() }
      }
      CodeWindow.open(language: "bash", code: "tool run --input data/input-2026.json --config config/default.json --seed 42 --timeout 600 --report out/report.json --verbose")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      if let w = AuxWindow.front { await capture(to: "\(dir)/16-code-window.png", target: w); w.close() }
      UserDefaults.standard.set(1.35, forKey: TextSize.key)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/17-bigger-text.png")
      UserDefaults.standard.removeObject(forKey: TextSize.key)
      // The sections: Inbox, a recording (transcript, people), a person, voices to name, a note, the map.
      for (target, name) in [("inbox:n_standup", "25-inbox"), ("meeting:rec_kickoff:transcript", "26-recording-transcript"),
                             ("meeting:rec_kickoff:people", "27-recording-people"), ("person:v_marcus", "28-person"), ("voices", "29-voices"),
                             ("note:Projects/Notes on item 1.md", "30-note"),
                             ("workspace:research/supplier-intros-2030-05-14.md", "30-workspace-document"), ("map:rec_coffee", "31-map")] {
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      await captureSpeakerChange(into: dir, suffix: "")
      await captureShareSummary(into: dir)
      await captureGraphs(into: dir, suffix: "")
      // Naming a voice with its progress (feature: meetings.voice_naming_progress): a speaker mid-way (the row with the
      // new name and the step, the meeting's banner, the sidebar's spinner) and its progress sheet, the person being
      // named, a failure with Try Again and its sheet, a voice from Voices to Name mid-way; then all done: what changed,
      // and the sheet's summary with the similar voices to answer.
      let demo = model.store?.backend as? DemoBackend
      func sheet(_ name: String) async {
        NotificationCenter.default.post(name: .suslikShow, object: "naming-sheet")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(to: "\(dir)/\(name).png", sheet: true)
        NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
        try? await Task.sleep(nanoseconds: 800_000_000)
      }
      for (target, name, wait, before) in [
        ("meeting:rec_coffee:people", nil, 2.0, DemoSections.NamingClock.frozen(3.6)), ("demo-name:rec_coffee:1:Jan Novak:p_jan", "50-naming-progress", 2.5, nil),
        ("person:p_jan", "51-naming-person", 3.0, nil),
        ("meeting:rec_hiring:people", nil, 2.0, nil), ("demo-name:rec_hiring:1:Lena Weiss", "52-naming-failed", 2.5, .frozen(3.6)),
        ("voices", nil, 1.5, nil), ("demo-name:voice:v_x:Lena Weiss", "53-naming-voices", 2.5, nil),
        ("meeting:rec_coffee:people", "54-naming-done", 3.5, .done),
      ] as [(String, String?, Double, DemoSections.NamingClock?)] {
        if let before { await demo?.demoNaming(before, failNext: name == "52-naming-failed") }
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        if let name { await capture(to: "\(dir)/\(name).png") }
        switch name {
        case "50-naming-progress": await sheet("55-naming-sheet-progress")
        case "52-naming-failed": await sheet("56-naming-sheet-failed")
        case "54-naming-done": await sheet("57-naming-sheet-done")
        default: break
        }
      }
      await demo?.demoNaming(.live)
      try? await Task.sleep(nanoseconds: 600_000_000)
      // Several chats and several notifications selected together (feature: chats.multiselect, inbox.multiselect).
      for (target, name) in [("select:102,103,104", "34-chats-selected"), ("inbox-select:n_brief,n_mail,n_birthday", "35-inbox-selected")] {
        NotificationCenter.default.post(name: .suslikShow, object: target)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      // Several suggestions selected together: chats for two folders, a new folder and a merge
      // (feature: chats.folders.suggestions.multiselect).
      NotificationCenter.default.post(name: .suslikShow, object: "suggestions-select")
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      await capture(to: "\(dir)/42-suggestions-selected.png")
      NotificationCenter.default.post(name: .suslikShow, object: "chats")
      // A learned skill beside the chat that announced it, and a chat made from two others.
      let learnedAt = Int64((Date().timeIntervalSince1970 - 250_000) * 1000)  // when the demo's "Learned" notice was written
      for (targets, name) in [(["chat:103", "skill:gmail-bulk-triage:\(learnedAt)"], "32-skill"), (["inspect:close", "chat:108"], "33-merged-chat")] {
        for t in targets {
          NotificationCenter.default.post(name: .suslikShow, object: t)
          try? await Task.sleep(nanoseconds: 1_500_000_000)
          if t == "inspect:close" { await backToSize() }
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await capture(to: "\(dir)/\(name).png")
      }
      // The message list's other cases: a table in a reply, a long message of his own with the activity card under
      // it, and the long reply to it.
      let table = DemoBackend.budgetChat(0)[3].id
      NotificationCenter.default.post(name: .suslikShow, object: "chat:110:\(table)")
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      await capture(to: "\(dir)/43-table.png")
      NotificationCenter.default.post(name: .suslikShow, object: "chat:104")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      NotificationCenter.default.post(name: .suslikDemoSend, object: """
        Three things about the list before Friday. First, sort the rows by how often each one was updated this year, \
        not by size: the big ones follow. Second, for each row add the person who last wrote about it in a note or \
        a chat (a short message is enough) and the link: \
        https://example.org/lists/list-1/rows-and-notes-with-the-people-who-wrote-them-reading-list?sort=updated&year=2026

        Third, mark the ones Jan already knows.
        """)
      try? await Task.sleep(nanoseconds: 600_000_000)
      await capture(to: "\(dir)/44-long-message.png")
      try? await Task.sleep(nanoseconds: 9_000_000_000)
      await capture(to: "\(dir)/45-long-reply.png")
      // @-mentions: the picker over the composer, two tokens, the sent message's tokens, just "@" (suggestions).
      NotificationCenter.default.post(name: .suslikShow, object: "chat:104")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      for (typed, wait, name) in [("Prep me for @fairw", 1.5, "46-mention-picker"), ("⏎and the @kick", 1.2, nil), ("⏎", 0.8, "47-mention-tokens"),
                                  ("⏎", 2.5, "48-mention-sent"), ("@", 1.5, "49-mention-suggest")] as [(String, Double, String?)] {
        NotificationCenter.default.post(name: .suslikDemoType, object: typed)
        try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        if let name { await capture(to: "\(dir)/\(name).png") }
      }
      // Step 3: the quick-ask panel over the app, and the menu bar window's content.
      QuickAsk.shared.show(store: model.store, ask: "What is on my plate this week?")
      try? await Task.sleep(nanoseconds: 7_000_000_000)
      if let p = QuickAsk.shared.panel { await capture(to: "\(dir)/10-quick-ask.png", target: p) }
      QuickAsk.shared.panel?.orderOut(nil)
      // The ⌘K search (feature: search.universal): empty, a plain query, a typo with a meeting moment, filters as chips,
      // the wrong keyboard layout, a group paged with "Show all".
      for (query, name) in [("", "36-search-empty"), ("sample", "37-search-results"), ("fundation", "38-search-typo"),
                            ("type:meeting from:jan", "39-search-chips"), ("vfhrec", "40-search-layout"), ("the", "41-search-show-all")] {
        SearchPalette.shared.show(store: model.store, query: query)
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if name == "41-search-show-all" { SearchPalette.shared.showAllFirstGroup(); try? await Task.sleep(nanoseconds: 1_000_000_000) }
        if let p = SearchPalette.shared.panel { await capture(to: "\(dir)/\(name).png", target: p) }
      }
      SearchPalette.shared.close()
      let menu = NSWindow(contentRect: NSRect(x: 200, y: 200, width: 340, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
      menu.appearance = w.appearance
      let host = NSHostingView(rootView: MenuBarContent(model: model).environment(\.backend, model.store?.backend)
        .background(.regularMaterial).preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : .light))
      menu.contentView = host
      menu.setContentSize(host.fittingSize)
      menu.orderFrontRegardless()
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/11-menu-bar.png", target: menu)
      menu.orderOut(nil)
      await captureSettings(model: model, into: dir, appearance: w.appearance)
      // scripts/looks.sh fails the run without this line: a run cut short must not pass as fewer pictures.
      log("captures done in \(Int(Date().timeIntervalSince(started))) s")
      NSApp.terminate(nil)
    }
  }

  /// Tidy up (feature: chats.folders.tidy, chats.tidy.hint, chats.folders.tidy.combine_all, chats.folders.tidy.background)
  /// at [size]: the 🧳 Trips folder with its row above the chats; its sheet with Combine All and no Recent; one group's
  /// "Before combining" and Combine All's (every group's asks in one); the rows combining in the background; the sheet
  /// closed meanwhile (the indicator, the new chats "summarising…"); the sheet once they are done ("Combined into …" with
  /// Open and Undo, the passport renewal failed with Retry); Retry under way; Undo's question; a combined chat opened
  /// with its bar; the 💶 Finance folder's sheet with Recent; a combine tried offline; and a new chat's continue hint.
  /// Named "9x-tidy-<what>-<width>x<height>.png".
  /// `--captures attach`: chat 101 with two pictures and a PDF waiting in its composer, then his words and Send: one
  /// message, the files above the text (owner: "send as a part of messages, plus text, not separately"). Named
  /// "96-attach-<composer|sent>-<width>x<height>.png".
  static func captureAttach(model: AppModel, window w: NSWindow, into dir: String, sizes: [CGSize]) async {
    guard let store = model.store else { return }
    NotificationCenter.default.post(name: .suslikShow, object: "chat:101")
    for s in sizes {
      w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let tag = "\(Int(s.width))x\(Int(s.height))"
      store.incoming[101] = (demoAttachFiles(), "")
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      await capture(to: "\(dir)/96-attach-composer-\(tag).png")
      NotificationCenter.default.post(name: .suslikDemoSend, object: "What is in these two pictures, and does the report agree?")
      try? await Task.sleep(nanoseconds: 4_000_000_000)
      await capture(to: "\(dir)/96-attach-sent-\(tag).png")
    }
  }

  /// Two pictures and a one-page PDF in the composer's own folders (ComposerFiles), as a paste or drop leaves them.
  static func demoAttachFiles() -> [URL] {
    var out: [URL] = []
    for (name, a, b) in [("Harbour.png", NSColor.systemTeal, NSColor.systemBlue), ("Garden.png", NSColor.systemGreen, NSColor.systemYellow)] {
      let image = NSImage(size: NSSize(width: 480, height: 360), flipped: false) { r in
        a.setFill(); r.fill()
        b.setFill(); NSBezierPath(ovalIn: NSRect(x: 150, y: 90, width: 180, height: 180)).fill()
        return true
      }
      guard let tiff = image.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
            let folder = try? ComposerFiles.standard.newFolder() else { continue }
      let url = folder.appendingPathComponent(name)
      if (try? png.write(to: url)) != nil { out.append(url) }
    }
    if let folder = try? ComposerFiles.standard.newFolder() {
      let url = folder.appendingPathComponent("Quarterly report.pdf")
      var box = CGRect(x: 0, y: 0, width: 595, height: 842)
      if let ctx = CGContext(url as CFURL, mediaBox: &box, nil) {
        ctx.beginPDFPage(nil)
        ctx.setFillColor(NSColor.systemOrange.cgColor); ctx.fill(CGRect(x: 60, y: 700, width: 300, height: 40))
        ctx.endPDFPage(); ctx.closePDF()
        out.append(url)
      }
    }
    return out
  }

  /// `--captures open-notice`: chat 101 open, then an answer that came after he typed: another chat ("Trip to Golvik is
  /// ready · Open"), a long name (whole on one line), a longer one (wrapped to two, then cut), and a link (Open Link).
  static func captureOpenNotice(model: AppModel, window w: NSWindow, into dir: String, look: String, sizes: [CGSize]) async {
    guard let store = model.store else { return }
    let requests = ShowRequests.shared
    NotificationCenter.default.post(name: .suslikShow, object: "chat:101")
    for s in sizes {
      w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      for name in ["chat", "long", "wrap", "link"] {
        guard let click = requests.click(from: store) else { log("no click"); return }
        requests.input()
        switch name {
        case "chat": requests.answer(click, "chat:102", title: store.chat(102)?.displayTitle ?? "")
        case "long": requests.answer(click, "chat:109", title: "Supplier shortlist for the harbour office, the spring fair and the new workshop")
        case "wrap":
          requests.answer(click, "chat:109", title: "Supplier shortlist for the harbour office, the spring fair, the new workshop, the boat repairs, "
                            + "the allotment waiting list and every quote we asked for in November and December")
        default: requests.answer(click, link: "https://docs.example/harbour-plan", title: "docs.example", target: nil) {}
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(to: "\(dir)/90-open-notice-\(name)-\(look)-\(Int(s.width))x\(Int(s.height)).png")
      }
    }
  }

  static func captureTidy(model: AppModel, into dir: String, size: CGSize) async {
    let tag = "\(Int(size.width))x\(Int(size.height))"
    func show(_ target: String, _ wait: Double) async {
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    func press(_ what: String, _ wait: Double) async {
      NotificationCenter.default.post(name: .suslikTidyPress, object: what)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }
    let trips = DemoTidy.tripsFolder, work = DemoTidy.workFolder
    await show("folder:\(trips)", 2.0)
    await capture(to: "\(dir)/90-tidy-folder-\(tag).png")
    await show("tidy:\(trips)", 2.0)
    await capture(to: "\(dir)/91-tidy-sheet-\(tag).png", sheet: true)
    // Scrolled to the end: Combine All stays in view above the groups. Then opened afresh, at the top.
    await press("scroll-end", 1.2)
    await capture(to: "\(dir)/91-tidy-sheet-end-\(tag).png", sheet: true)
    await show("dismiss", 0.8)
    await show("tidy:\(trips)", 2.0)
    await press("combine:1", 1.5)
    await capture(to: "\(dir)/92-tidy-confirm-\(tag).png", sheet: true)
    await press("cancel", 0.8)
    // Combine All: one question for the pinned hotel chat and the cabin's automation, then every group in the background.
    await press("combine-all", 1.5)
    await capture(to: "\(dir)/92-tidy-confirm-all-\(tag).png", sheet: true)
    await press("confirm-all", 1.6)
    await capture(to: "\(dir)/93-tidy-combining-\(tag).png", sheet: true)
    // Closed while they run: he goes on with his chats.
    await show("dismiss", 1.2)
    await capture(to: "\(dir)/93-tidy-closed-\(tag).png")
    await wait(6)
    await capture(to: "\(dir)/93-tidy-closed-later-\(tag).png")
    await wait(6)
    // The list once they are done: the new chats read (no unread count from their digests coming in).
    await capture(to: "\(dir)/93-tidy-list-done-\(tag).png")
    await show("tidy:\(trips)", 2.0)
    await capture(to: "\(dir)/94-tidy-done-\(tag).png", sheet: true)
    await press("retry:4", 1.2)
    await capture(to: "\(dir)/94-tidy-retry-\(tag).png", sheet: true)
    await press("undo-group:1", 1.5)
    await capture(to: "\(dir)/95-tidy-undo-\(tag).png", sheet: true)
    await press("cancel", 1.0)
    await press("open:1", 2.5)
    await capture(to: "\(dir)/95-tidy-opened-\(tag).png")
    await show("folder:\(work)", 1.5)
    await capture(to: "\(dir)/96-tidy-work-folder-\(tag).png")
    await show("tidy:\(work)", 2.0)
    await capture(to: "\(dir)/96-tidy-work-sheet-\(tag).png", sheet: true)
    // Offline: the app's own sentence, never a spinner.
    await (model.store?.backend as? DemoBackend)?.setUnreachable(true)
    await press("combine:2", 2.0)
    await capture(to: "\(dir)/97-tidy-offline-\(tag).png", sheet: true)
    await press("cancel", 0.8)
    await (model.store?.backend as? DemoBackend)?.setUnreachable(false)
    await show("dismiss", 1.0)
    await show("chat:\(DemoTidy.hintChat)", 2.5)
    await capture(to: "\(dir)/98-tidy-hint-\(tag).png")
  }

  /// Continue in New Chat (feature: chats.new_thread) at [size], from the demo's trip chat: its first message's menu,
  /// the chat while the server makes the new one, the new chat asking about the automation that can move, the new chat
  /// once it moved (with the note about the one that stays), the trip chat with its "→ Continued in" line, and the
  /// action tried with no connection. The steps are the menu item's own; only the clicks are the capture's. Named
  /// "8x-newthread-<what>-<width>x<height>.png".
  static func captureNewThread(model: AppModel, into dir: String, size: CGSize) async {
    let tag = "\(Int(size.width))x\(Int(size.height))"
    func show(_ target: String, _ wait: Double) async {
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    func press(_ what: String, _ wait: Double) async {
      NotificationCenter.default.post(name: .suslikNewThreadPress, object: what)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    func until(_ seconds: Double, _ ok: () -> Bool) async {
      for _ in 0..<Int(seconds * 10) where !ok() { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    let trip = DemoNewThread.tripChat
    await show("chat:\(trip)", 2.5)
    guard let store = model.store, let m = store.messages[trip]?.first(where: { $0.id == DemoNewThread.tripMessage }) else {
      log("newthread: no trip message"); return
    }
    // His question is above the reply's pictures: scrolled into view, as he would.
    ChatListController.current?.reveal(messageId: m.id)
    try? await Task.sleep(nanoseconds: 800_000_000)
    if let list = ChatListController.current, let (menu, row) = list.captureMenu(messageId: m.id) {
      await captureMenu(menu, over: row, to: "\(dir)/80-newthread-menu-\(tag).png")
    } else {
      log("newthread: no row for the menu")
    }
    ChatListController.continueInNewChat(m, store: store)
    try? await Task.sleep(nanoseconds: 600_000_000)
    await capture(to: "\(dir)/81-newthread-starting-\(tag).png")
    await until(6) { store.newThreadStarting.isEmpty }
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    await capture(to: "\(dir)/82-newthread-move-\(tag).png", sheet: true)
    await press("move", 2.0)
    await capture(to: "\(dir)/83-newthread-chat-\(tag).png")
    await show("chat:\(trip)", 2.0)
    await capture(to: "\(dir)/84-newthread-source-\(tag).png")
    // No connection: the app's own sentence, nothing sent or queued.
    let backend = store.backend as? DemoBackend
    await backend?.setOffline(true)
    await until(5) { !store.live }
    ChatListController.continueInNewChat(m, store: store)
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    await capture(to: "\(dir)/85-newthread-offline-\(tag).png", sheet: true)
    await press("ok", 0.8)
    await backend?.setOffline(false)
  }

  /// [menu] opened over [view] as a right-click opens it, and a picture of it with the window under it, taken while it
  /// is open (a menu is a window of its own, on the pop-up menu level), then closed.
  static func captureMenu(_ menu: NSMenu, over view: NSView, to path: String) async {
    guard let window = view.window else { return }
    for _ in 0..<30 where !NSApp.isActive || !window.isKeyWindow {
      NSApp.activate(ignoringOtherApps: true)
      window.makeKeyAndOrderFront(nil)
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    // The timer fires on the main thread, inside the menu's own tracking loop.
    nonisolated(unsafe) let menu = menu, main = window
    let timer = Timer(timeInterval: 1.2, repeats: false) { _ in
      MainActor.assumeIsolated {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let level = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let mine = info.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }
        log("menu windows: " + mine.map { "\($0[kCGWindowNumber as String] ?? "?")@\($0[kCGWindowLayer as String] ?? "?") \(($0[kCGWindowBounds as String] as? [String: Any]).map { "\($0)" } ?? "")" }.joined(separator: "; ")
            + " level=\(level) menuItems=\(menu.numberOfItems), app windows: " + NSApp.windows.filter(\.isVisible).map { "\($0.windowNumber) \($0.className) \($0.level.rawValue)" }.joined(separator: ", "))
        let menus = mine.filter { ($0[kCGWindowLayer as String] as? Int ?? 0) >= level }.compactMap { $0[kCGWindowNumber as String] as? Int }
        let picture = WindowPicture.of(menus + [main.windowNumber])
        if let picture, let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) {
          try? png.write(to: URL(fileURLWithPath: path))
        }
        log("menu picture \(menus): \(picture.map { "\($0.width)x\($0.height)" } ?? "none")")
        menu.cancelTracking()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    // Where his bubble is (the right of the row), as a right-click there opens it.
    menu.popUp(positioning: nil, at: NSPoint(x: max(40, view.bounds.width - 220), y: view.bounds.midY), in: view)
  }

  /// The Graphs section (feature: graphs): how you know someone (and its summary), the pulse, the circles and a picked
  /// bridge, a person's network, the meetings; then back to the chats. (The data's health is Memory's: `--captures memory`.)
  static func captureGraphs(into dir: String, suffix: String) async {
    for (targets, name, wait) in [(["graph-path:p_jan"], "60-graphs-intro", 3.0), (["graphs:pulse"], "61-graphs-pulse", 2.5),
                                  (["graphs:circles"], "62-graphs-circles", 3.0), (["graph-pick:p_anna"], "63-graphs-circles-picked", 1.5),
                                  (["graph-person:p_marcus"], "64-graphs-person", 3.0), (["graphs:meetings"], "65-graphs-meetings", 3.0)]
                                  as [([String], String, Double)] {
      for t in targets { NotificationCenter.default.post(name: .suslikShow, object: t) }
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
      await capture(to: "\(dir)/\(name)\(suffix).png")
    }
    NotificationCenter.default.post(name: .suslikShow, object: "chats")
    try? await Task.sleep(nanoseconds: 600_000_000)
  }

  /// The memory import's demo states (feature: memory.page) on the Memory page in the main window at [size].
  static func captureMemoryImport(model: AppModel, into dir: String, look: String, size: CGSize, appearance: NSAppearance?) async {
    let states: [MemoryImport.Demo] = [.importingAPIKey, .importingLive, .importingIdle, .stalled, .pausedByCap, .pausedSubscriptionWeek,
                                       .subscriptionUnknownTime, .done]
    guard let backend = model.store?.backend else { log("memory import: not signed in"); return }
    let feed = MemoryImportFeed.shared
    for d in states {
      await (backend as? DemoBackend)?.showMemoryImport(d)
      await feed.refresh(backend)
      NotificationCenter.default.post(name: .suslikShow, object: "memory:details")
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      await capture(to: "\(dir)/80-memory-import-\(d.rawValue)-\(look)-\(Int(size.width))x\(Int(size.height)).png")
    }
    await (backend as? DemoBackend)?.showMemoryImport(.importingGmail)
    await feed.refresh(backend)
    NotificationCenter.default.post(name: .suslikShow, object: "chats")
  }

  /// The words of the main window's pieces marked `.contrastProbe` (`--captures memory`), measured after each picture.
  static let windowProbe = ContrastProbe()

  /// `--captures memory` (feature: memory.page) at [size]: the sidebar with Memory and its badge (the chats open), the
  /// page as the demo has it (Gmail importing, Telegram and WhatsApp offered, two graph sources behind: a badge of 2),
  /// then paused by the cap with Telegram and WhatsApp importing (no badge: behind only because of the pause), and its
  /// data health; each picture's words measured (TextContrast). The demo's own state again at the end.
  // feature: meetings.upload
  static func captureUpload(model: AppModel, window w: NSWindow, into dir: String, look: String, sizes: [CGSize]) async {
    guard let demo = model.store?.backend as? DemoBackend else { log("upload: not the demo"); return }
    // A 22 MB demo recording (six chunks), held after about two.
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("Design review 14 March.m4a")
    try? Data(count: 22 << 20).write(to: file)
    // A recording that failed is in the list too, saying why (ui-truth: Meeting Sync's `reason`).
    await demo.demoFailedRecording(true)
    NotificationCenter.default.post(name: .suslikShow, object: "meetings")
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    NotificationCenter.default.post(name: .suslikShow, object: "demo-upload:\(file.path)")
    // About two chunks of 4 MB in (each takes the demo 0.35 s): hold the rest.
    try? await Task.sleep(nanoseconds: 1_000_000_000)
    demo.uploadsHeld.withLock { $0 = true }
    log("upload: held")
    for s in sizes {
      w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/97-upload-progress-\(look)-\(Int(s.width))x\(Int(s.height)).png")
    }
    demo.uploadsHeld.withLock { $0 = false }
    try? await Task.sleep(nanoseconds: 4_000_000_000)
    // The list read again: the new one processing, and the failed recording with its reason, at each size.
    for s in sizes.reversed() {
      w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/98-upload-processing-\(look)-\(Int(s.width))x\(Int(s.height)).png")
    }
    try? FileManager.default.removeItem(at: file)
  }

  // feature: memory.sources
  static func captureMemoryQueue(model: AppModel, window w: NSWindow, into dir: String, look: String, size: CGSize) async {
    guard let backend = model.store?.backend, backend is DemoBackend, let cache = model.store?.memorySources else { log("memory-queue: not the demo"); return }
    let feed = MemoryImportFeed.shared
    await feed.refresh(backend)
    var held = MemorySourcePending(source: "gmail", change: .priority(.high))
    held.state = .held; held.hold = .changedElsewhere; held.was = ["low"]
    var started = MemorySourcePending(source: "gmail", action: .feedNow)
    started?.state = .mayHaveStarted; started?.reachedAt = Date()
    cache.keep(held)
    if let started { cache.keep(started) }
    NotificationCenter.default.post(name: .suslikShow, object: "memory:health")
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    windowProbe.frames = [:]
    NotificationCenter.default.post(name: .suslikShow, object: "memory-source:gmail")
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    await capture(to: "\(dir)/99-memory-source-gmail-unconfirmed-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
    NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
    try? await Task.sleep(nanoseconds: 800_000_000)
  }

  /// Memory ▸ Contours on the demo server (feature: contours.review): the page in each first-run state, the proposal, the
  /// floors, a contour, its review queue, the items not sorted yet, Find items to quote with a search typed, the
  /// statements, a Delete…'s preview and a statement refused for naming someone else.
  static func captureContours(model: AppModel, into dir: String, look: String, size: CGSize) async {
    guard let store = model.store, let demo = store.backend as? DemoBackend else { log("contours: not the demo"); return }
    func shot(_ name: String, sheet: Bool = false) async {
      await capture(to: "\(dir)/\(name)-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: sheet)
    }
    func show(_ state: ContoursPage.State, _ target: String, wait: Double = 2.5) async {
      await demo.showContours(state)
      await store.contours.load()
      NotificationCenter.default.post(name: .suslikShow, object: "memory:overview")
      try? await Task.sleep(nanoseconds: 300_000_000)
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    for (state, name) in [(ContoursPage.State.start, "60-contours-start"), (.proposing, "61-contours-proposing"), (.proposal, "62-contours-proposal-ready"),
                          (.floors, "63-contours-floors-step"), (.labelling, "64-contours-labelling"), (.ready, "65-contours-ready")] {
      await show(state, "memory:contours")
      await shot(name)
    }
    await show(.proposal, "memory:contours-proposal")
    await shot("66-contours-proposal")
    await show(.floors, "memory:contours-floors")
    await shot("67-contours-floors")
    await show(.ready, "memory:contour-ct_mn2r5wpa")
    await shot("68-contour")
    await show(.ready, "memory:contour-review-ct_mn2r5wpa")
    await shot("69-contour-review")
    await show(.ready, "memory:contour-review-unsorted")
    await shot("70-contour-unsorted")
    ContoursPlace.captureFirst = "query:Alex"
    await show(.ready, "memory:contour-quote-ct_ts5v4nby", wait: 3)
    await shot("71-contour-quote")
    await show(.ready, "memory:contours-statements")
    await shot("72-statements")
    await show(.ready, "memory:overview")
    await shot("73-memory-with-contours")
    ContoursPlace.captureFirst = "preview:delete"
    await show(.ready, "memory:contour-ct_lg3p6dre", wait: 3)
    await shot("74-contour-delete-preview", sheet: true)
    NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
    ContoursPlace.captureFirst = "statement:Marcus Fairweather knows my flat's door code."
    await show(.ready, "memory:contours-statements", wait: 3)
    await shot("75-statement-refused", sheet: true)
    // Away from the screens: their sheets close with them (a sheet left open kept the app from quitting).
    NotificationCenter.default.post(name: .suslikShow, object: "memory:overview")
    try? await Task.sleep(nanoseconds: 1_000_000_000)
  }

  static func captureCircles(model: AppModel, window w: NSWindow, into dir: String, look: String, size: CGSize) async {
    guard let store = model.store, store.backend is DemoBackend else { log("circles: not the demo"); return }
    func shot(_ name: String) async {
      await capture(to: "\(dir)/\(name)-\(look)-\(Int(size.width))x\(Int(size.height)).png")
    }
    func show(_ target: String, wait: Double = 2.5) async {
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    await store.circles.loadState()
    await store.contours.load()
    await show("asks", wait: 3.5)
    await shot("80-asks")
    scrollDetail(w, by: 700)
    try? await Task.sleep(nanoseconds: 800_000_000)
    await shot("81-asks-cards")
    await show("circles")
    await shot("82-circles")
    let flags = ProcessInfo.processInfo.arguments
    if ["--circles-names", "--circles-behind", "--circles-warned", "--circles-unchecked", "--circles-desk-down", "--circles-removal"].contains(where: flags.contains) {
      await show("chats", wait: 1)
      return
    }
    if flags.contains("--circles-redraws") {
      // his own words while the ask is drawn again under them, then sent over the older card
      for (n, s) in [("98-own-changed", CirclesCapture.Sheet.changed), ("99-own-not-sent", .notSent)] {
        CirclesCapture.sheet = s
        await show("asks", wait: 6)
        await capture(to: "\(dir)/\(n)-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: s == .changed)
        CirclesCapture.sheet = nil
        NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        await show("chats", wait: 1)
      }
      return
    }
    if flags.contains("--circles-needs") {
      // his name and his home zone, both missing: the set-up's last step, which asks for them
      await show("chats", wait: 1)
      CirclesCapture.circlesSheet = "answerNeeds"
      await show("circles", wait: 4)
      await capture(to: "\(dir)/95-answer-needs-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
      CirclesCapture.circlesSheet = nil
      NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      await show("chats", wait: 1)
      return
    }
    scrollDetail(w, by: 700)
    try? await Task.sleep(nanoseconds: 800_000_000)
    await shot("83-circles-devices")
    await show("circles:circle:tc_CLOSEAAA")
    await shot("84-circle")
    await show("circles:person:pe_DANAAAAA", wait: 3)
    await shot("85-person")
    // the invite step: a fresh link, its card with the name it carries (prefilled, editable) and its QR
    CirclesCapture.inviteFirst = true
    await show("circles:circle:tc_CLOSEAAA", wait: 1)
    await show("circles:person:pe_DANAAAAA", wait: 4)
    scrollDetail(w, by: 700)
    try? await Task.sleep(nanoseconds: 800_000_000)
    await shot("87-invite")
    CirclesCapture.inviteFirst = false
    // a held verdict's own confirmation (spec §8.3): Edit on the sofa card, an answer that names someone, checked
    // and one held only for something with no label yet
    for (n, text) in [("86-held", "Sorry, I'm at the clinic with Marco Rossi that morning."), ("96-held-unlabelled", "Sorry, we're at the lake house that weekend.")] {
      CirclesCapture.heldText = text
      await show("asks", wait: 8)
      await capture(to: "\(dir)/\(n)-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
      CirclesCapture.heldText = nil
      NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      await show("chats", wait: 1)
    }
    // his home zone, chosen again
    CirclesCapture.circlesSheet = "zone"
    await show("circles", wait: 4)
    await capture(to: "\(dir)/97-zone-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
    CirclesCapture.circlesSheet = nil
    NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
    try? await Task.sleep(nanoseconds: 1_000_000_000)
    await show("chats", wait: 1)
    // the parts he can answer, the polite no, and his own words refused for a link: each sheet with the text it signs
    for (n, s) in [("88-partial", CirclesCapture.Sheet.partial), ("89-polite-no", .refusal), ("90-refused", .refused)] {
      CirclesCapture.sheet = s
      await show("asks", wait: 4)
      await capture(to: "\(dir)/\(n)-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
      CirclesCapture.sheet = nil
      NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      await show("chats", wait: 1)
    }
    // the new recovery code: the current one asked for, then (a demo its code opens) the new one shown
    for (n, s, typed) in [("93-new-code", "rotateRecovery", false), ("93-written-code", "genesis", false)] + (DemoBackend.circlesRecoveryCode == nil ? [] : [("94-new-code-shown", "rotateRecovery", true)]) {
      (CirclesCapture.circlesSheet, CirclesCapture.recoveryTyped) = (s, typed)
      await show("circles", wait: 4)
      await capture(to: "\(dir)/\(n)-\(look)-\(Int(size.width))x\(Int(size.height)).png", sheet: true)
      (CirclesCapture.circlesSheet, CirclesCapture.recoveryTyped) = (nil, false)
      NotificationCenter.default.post(name: CirclesCapture.done, object: nil)
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      await show("chats", wait: 1)
    }
    // a contour renamed in Memory, waiting for "Confirm name" beside one never confirmed
    await CirclesCapture.renameHealth(store.contours)
    await show("circles", wait: 3)
    await shot("92-names")
    await show("chats", wait: 1)
    // Stop all: nothing goes out, and the way back; lifted again, as the next size's pictures come after it
    await store.circles.stopAll()
    await show("asks", wait: 3)
    await shot("91-stopped")
    await show("chats", wait: 1)
    await store.circles.liftStops()
  }

  static func captureMemory(model: AppModel, window w: NSWindow, into dir: String, look: String, size: CGSize) async {
    guard let backend = model.store?.backend, let demo = backend as? DemoBackend else { log("memory: not the demo"); return }
    let feed = MemoryImportFeed.shared
    /// [measure]: the Memory page's words (another page's picture would get Memory's last frames, recorded as it left).
    func shot(_ name: String, measure: Bool = true) async {
      let path = "\(dir)/\(name)-\(look)-\(Int(size.width))x\(Int(size.height)).png"
      await capture(to: path)
      if measure { windowProbe.measure(path, window: w, as: (path as NSString).lastPathComponent) }
    }
    func show(_ target: String, wait: Double = 2.5) async {
      // Words of the page before are not this one's (they were last seen mid-transition): what appears records anew.
      windowProbe.frames = [:]
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    await demo.showMemoryImport(.importingGmail)
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "off") }
    await feed.refresh(backend)
    await show("chats")
    await shot("90-memory-sidebar")
    await show("memory:overview")
    await shot("91-memory-page")
    await demo.showMemoryImport(.pausedByCap)
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "importing") }
    await feed.refresh(backend)
    await show("memory:overview", wait: 1.5)
    await shot("92-memory-paused")
    // Each kind of problem to answer, and Details (feature: memory.page).
    await show("memory:review-bad_date", wait: 2)
    await shot("93-memory-review-dates")
    await show("memory:review-duplicate", wait: 2)
    await shot("94-memory-review-same")
    await show("memory:review-junk_person", wait: 2)
    await shot("95-memory-review-junk")
    await show("memory:details", wait: 1.5)
    await shot("96-memory-details")
    // A source's setup (feature: memory.sources), as a click on its row's chevron opens it: Telegram behind with its
    // fix, WhatsApp's phones with a backup running, Gmail's mail filter, the stray namespaces.
    await demo.showSourceAction("whatsapp", "backup-now", "running")
    // Garmin fed but still empty, its Feed now's real outcome on its line ("Done 18:26 · nothing new").
    await demo.showSourceAction("garmin", "feed-now", "done")
    await feed.refresh(backend)
    // Notes, fed every few hours by its job: its switch, its runs and the folders it feeds.
    for id in ["telegram", "whatsapp", "gmail", "garmin", "notes", "other"] {
      await show("memory:overview", wait: 1)
      windowProbe.frames = [:]
      NotificationCenter.default.post(name: .suslikShow, object: "memory-source:\(id)")
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let path = "\(dir)/99-memory-source-\(id)-\(look)-\(Int(size.width))x\(Int(size.height)).png"
      await capture(to: path, sheet: true)
      NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
      try? await Task.sleep(nanoseconds: 800_000_000)
    }
    await demo.showMemoryImport(.importingGmail)
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "off") }
    await feed.refresh(backend)
    // Your Cap… (feature: memory.page): a subscription's share changed from 20% to 35%, an API key's $5 a day to $10, each
    // with its effect on the time left; the import counted at the demo's cap again after.
    for (state, target, name) in [(MemoryImport.Demo.pausedSubscription, "memory-cap:share:0.35", "96-memory-cap-subscription"),
                                  (.importingAPIKey, "memory-cap:usd:10:day", "97-memory-cap-api-key")] {
      await demo.showMemoryImport(state)
      await feed.refresh(backend)
      await show("memory:import", wait: 1.5)
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let path = "\(dir)/\(name)-\(look)-\(Int(size.width))x\(Int(size.height)).png"
      await capture(to: path, sheet: true)
      NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
      try? await Task.sleep(nanoseconds: 800_000_000)
      // Its words measured on their own (the sheet's picture is the window's, with the sheet over it).
      if size == LaunchOptions.current.size ?? CGSize(width: 1180, height: 780), let cap = try? await backend.memoryImportCap() {
        let e = MemoryPage.editor(cap, backend: backend)
        if cap.mode == .subscription { e.pick(0.35) } else { e.text = "10" }
        let win = NSWindow(contentRect: NSRect(x: 220, y: 160, width: 460, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        win.appearance = w.appearance
        let probe = ContrastProbe()
        win.contentView = NSHostingView(rootView: MemoryCapSheet(editor: e) {}.environment(\.contrastProbe, probe)
          .preferredColorScheme(look == "dark" ? .dark : .light))
        win.makeKeyAndOrderFront(nil)
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        if let v = win.contentView { win.setContentSize(v.fittingSize) }
        try? await Task.sleep(nanoseconds: 500_000_000)
        let one = "\(dir)/\(name)-sheet-\(look).png"
        await capture(to: one, target: win)
        probe.measure(one, window: win, as: (one as NSString).lastPathComponent)
        win.orderOut(nil)
      }
    }
    // Your Cap… on the cap's line with the longest cap words ("Cap: $40 a month · $40 used this month").
    await demo.showMemoryImport(.pausedMonthlyLimit)
    await feed.refresh(backend)
    await show("memory:import", wait: 1.5)
    await shot("98-memory-cap-month")
    await demo.showMemoryImport(.importingGmail)
    await feed.refresh(backend)
    // The toolbar's band (DetailScroll): each detail page scrolled a little, so its text is under the floating toolbar.
    for (target, name) in [("memory:import", "memory"), ("graphs:pulse", "graphs-pulse"), ("graphs:meetings", "graphs-meetings"),
                           ("inbox:n_standup", "inbox"), ("person:v_marcus", "people"), ("note:Projects/Notes on item 1.md", "note")] {
      await show(target, wait: 3)
      scrollDetail(w, by: 90)
      try? await Task.sleep(nanoseconds: 800_000_000)
      await shot("95-band-\(name)", measure: name == "memory")
    }
    await show("chats", wait: 0.6)
  }

  /// Scrolls the detail column's scroll view (the rightmost tall one in [window]) down by [points], as a wheel would.
  static func scrollDetail(_ window: NSWindow, by points: CGFloat) {
    func all(_ v: NSView) -> [NSScrollView] { ((v as? NSScrollView).map { [$0] } ?? []) + v.subviews.flatMap(all) }
    guard let root = window.contentView else { return }
    let tall = all(root).filter { $0.frame.height > 250 && $0.documentView != nil }
    guard let s = tall.max(by: { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }) else {
      log("scroll: no scroll view"); return
    }
    let clip = s.contentView
    // Never past the page's end (a long scroll stops at its last row, as a wheel does).
    let to = NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + (clip.isFlipped ? points : -points))
    clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: to, size: clip.bounds.size)).origin)
    s.reflectScrolledClipView(clip)
    log("scrolled \(s.className) at \(Int(s.convert(s.bounds, to: nil).minX)) by \(Int(points))")
  }

  /// Settings ▸ Connections (feature: connect.list) in a window of its own, at the settings window's size and a larger
  /// one; each sign-in's sheet in its states (Google's and WhatsApp's forms, Telegram's code and password, the bot's
  /// token and its "send it a message"); the Set sheet a missing key opens in Settings ▸ Secrets; and Secrets as a
  /// set-up server publishes it (API keys only). The demo's states: DemoConnections.
  static func captureGoogleSetup(model: AppModel, into dir: String, look: String, appearance: NSAppearance?) async {
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    for shot in await GoogleSetupPictures.shots() {
      let win = NSWindow(contentRect: NSRect(x: 220, y: 160, width: 540, height: 300), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
      win.titlebarAppearsTransparent = true
      win.titleVisibility = .hidden
      for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { win.standardWindowButton(b)?.isHidden = true }
      win.appearance = appearance
      let probe = ContrastProbe()
      let host = NSHostingView(rootView: shot.view.environment(\.contrastProbe, probe).preferredColorScheme(scheme))
      host.safeAreaRegions = []
      win.contentView = host
      win.makeKeyAndOrderFront(nil)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      if let v = win.contentView { win.setContentSize(v.fittingSize) }
      try? await Task.sleep(nanoseconds: 400_000_000)
      let file = "97-google-setup-\(shot.name)-\(look)"
      await capture(to: "\(dir)/\(file).png", target: win)
      probe.measure("\(dir)/\(file).png", window: win, as: file)
      win.orderOut(nil)
    }
    // Settings ▸ Connections with Google not set up: its row offers the setup.
    guard let demo = model.store?.backend as? DemoBackend else { return }
    await demo.demoGoogleSetup(fresh: true)
    let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    sw.appearance = appearance
    sw.title = "Connections"
    let probe = ContrastProbe()
    sw.contentView = NSHostingView(rootView: SettingsView(model: model).environment(\.contrastProbe, probe).preferredColorScheme(scheme))
    sw.makeKeyAndOrderFront(nil)
    SettingsRouter.shared.tab = .connections
    for size in [CGSize(width: 640, height: 640), CGSize(width: 900, height: 900)] {
      sw.setContentSize(size)
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      let file = "97-google-setup-connections-\(look)-\(Int(size.width))x\(Int(size.height))"
      await capture(to: "\(dir)/\(file).png", target: sw)
      probe.measure("\(dir)/\(file).png", window: sw, as: file)
    }
    sw.orderOut(nil)
  }

  static func captureConnections(model: AppModel, into dir: String, look: String, appearance: NSAppearance?) async {
    guard let backend = model.store?.backend, let demo = backend as? DemoBackend else { log("connections: not the demo"); return }
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable],
                      backing: .buffered, defer: false)
    sw.appearance = appearance
    sw.title = "Connections"
    SettingsRouter.shared.tab = .connections
    let pageProbe = ContrastProbe()
    sw.contentView = NSHostingView(rootView: SettingsView(model: model).environment(\.contrastProbe, pageProbe).preferredColorScheme(scheme))
    sw.makeKeyAndOrderFront(nil)
    // The tab shows once the server answered (SettingsView hides it until then).
    try? await Task.sleep(nanoseconds: 2_500_000_000)
    SettingsRouter.shared.tab = .connections
    for size in [CGSize(width: 640, height: 640), CGSize(width: 900, height: 900)] {
      sw.setContentSize(size)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let name = "90-connections-\(look)-\(Int(size.width))x\(Int(size.height))"
      await capture(to: "\(dir)/\(name).png", target: sw)
      pageProbe.measure("\(dir)/\(name).png", window: sw, as: name)
    }
    // WhatsApp's phones (feature: connect.whatsapp): the page scrolled to them, at both sizes.
    ConnectionFocus.shared.id = ConnectionsSettings.phonesAnchor
    for size in [CGSize(width: 640, height: 640), CGSize(width: 900, height: 900)] {
      sw.setContentSize(size)
      ConnectionFocus.shared.id = ConnectionsSettings.phonesAnchor
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let name = "90-connections-phones-\(look)-\(Int(size.width))x\(Int(size.height))"
      await capture(to: "\(dir)/\(name).png", target: sw)
      pageProbe.measure("\(dir)/\(name).png", window: sw, as: name)
    }
    sw.setContentSize(CGSize(width: 640, height: 640))
    // Each sheet as the page opens it, in a window of its own (a sheet's window is drawn with its parent's otherwise).
    // As a sheet looks: no title bar over it (a titled window with its bar see-through and empty, so it can be key).
    func sheet(_ name: String, _ view: some View) async {
      let win = NSWindow(contentRect: NSRect(x: 220, y: 160, width: 460, height: 300), styleMask: [.titled, .fullSizeContentView],
                         backing: .buffered, defer: false)
      win.titlebarAppearsTransparent = true
      win.titleVisibility = .hidden
      for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { win.standardWindowButton(b)?.isHidden = true }
      win.appearance = appearance
      let probe = ContrastProbe()
      let host = NSHostingView(rootView: view.environment(\.contrastProbe, probe).preferredColorScheme(scheme))
      host.safeAreaRegions = []   // the see-through bar is not kept clear (it held the window 32 pt taller than the sheet)
      win.contentView = host
      win.makeKeyAndOrderFront(nil)
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      if let v = win.contentView { win.setContentSize(v.fittingSize) }
      try? await Task.sleep(nanoseconds: 400_000_000)
      let file = "91-connect-\(name)-\(look)"
      await capture(to: "\(dir)/\(file).png", target: win)
      probe.measure("\(dir)/\(file).png", window: win, as: file)
      win.orderOut(nil)
    }
    func loaded() async -> ConnectionsModel {
      let m = ConnectionsModel(backend: backend)
      await m.load()
      return m
    }
    await sheet("google", GoogleSetupSheet(connections: await loaded()) { _ in })
    // Telegram's and WhatsApp's rows open Import My History on their source (captureImport has every step).
    await sheet("whatsapp", HistoryImportSheet(model: await loaded(), only: .whatsapp, polls: false, close: {}))
    // Another WhatsApp phone's Sign In…: straight to Google's page for the account it backs up to.
    await sheet("whatsapp-phone", HistoryImportSheet(model: await loaded(), only: .whatsapp, phone: "447700900456", polls: false, close: {}))
    await demo.showConnectLogin("whatsapp", "none")
    await demo.showConnectLogin("telegram", "qr")
    await sheet("telegram-qr", HistoryImportSheet(model: await loaded(), only: .telegram, polls: false, close: {}))
    await demo.showConnectLogin("telegram", "password")
    await sheet("telegram-password", HistoryImportSheet(model: await loaded(), only: .telegram, polls: false, close: {}))
    await sheet("bot", BotConnectSheet(model: await loaded(), close: {}))
    await demo.showConnectLogin("bot", "waiting")
    await sheet("bot-waiting", BotConnectSheet(model: await loaded(), close: {}))
    await demo.showConnectLogin("bot", "none")
    await demo.showConnectLogin("telegram", "none")
    // More connectors: the first run's step, the catalog, a connector's form (Slack; Garmin asking for its code), his own
    // MCP server, and the step offline (its last list kept, the server away).
    await sheet("sources", ConnectSourcesSheet(model: await loaded(), server: "demo"))
    await sheet("catalog", ConnectorCatalogSheet(model: await loaded(), close: {}).environment(\.openLocalTools) {}.environment(\.askSuslik) { _ in })
    await sheet("form-slack", MoreConnectorSheet(id: "slack", model: await loaded(), close: {}))
    // The connector framework: Oura's ways to sign in, and a connector proposed for approval (Weather).
    await demo.showMoreConnector("oura", "off")
    await sheet("form-oura", MoreConnectorSheet(id: "oura", model: await loaded(), close: {}))
    await demo.showMoreConnector("oura", "reset")
    // How its last fetch ended: only part of its work, then skipped, each with why (RunEnd).
    for end in ["partial", "skipped"] {
      await demo.showMoreConnector("oura", end)
      await sheet("form-oura-\(end)", MoreConnectorSheet(id: "oura", model: await loaded(), close: {}))
    }
    await demo.showMoreConnector("oura", "reset")
    await sheet("approval-weather", ConnectorApprovalSheet(id: "my-weather", model: await loaded(), close: {}))
    await demo.showMoreConnector("garmin", "waiting")
    await sheet("form-garmin-code", MoreConnectorSheet(id: "garmin", model: await loaded(), close: {}))
    await demo.showMoreConnector("garmin", "reset")
    await sheet("custom", CustomServerSheet(model: await loaded(), close: {}))
    // One of his own modules that stopped answering (the server gave up restarting it): its reason and Restart; then
    // restarted from the sheet, the note and the row running again.
    await sheet("form-module-failed", MoreConnectorSheet(id: "reading-list", model: await loaded(), close: {}))
    let restarted = await loaded()
    await restarted.restart("reading-list")
    await sheet("form-module-restarted", MoreConnectorSheet(id: "reading-list", model: restarted, close: {}))
    await demo.showMoreConnector("reading-list", "reset")
    // One of his own modules that leaks processes (module doctor): its resources in the warning colour, its history and
    // the fix the assistant asks for.
    await sheet("form-module-care", MoreConnectorSheet(id: "example", model: await loaded(), close: {}))
    // Every service as an extension (feature: connect.extensions): Slack signed in (another account can be added), Oura,
    // Fireflies' key, and a row the server shows before it moves (read-only: its state's word and the server's text).
    await sheet("ext-slack", ExtensionSheet(id: "slack", model: await loaded(), close: {}))
    await sheet("ext-oura", ExtensionSheet(id: "oura", model: await loaded(), close: {}))
    await sheet("ext-fireflies", ExtensionSheet(id: "fireflies", model: await loaded(), close: {}))
    await sheet("ext-shown", ExtensionSheet(id: "demo-calendar-copy", model: await loaded(), close: {}))
    // The last list kept, the server away: polling gives up after three looks and says so (fast, for the picture).
    let away = ConnectionsModel(backend: DemoUnreachable(), fast: 0.2, slow: 0.2, seed: (await loaded()).list)
    await away.poll()
    await sheet("sources-offline", ConnectSourcesSheet(model: away, server: "demo"))
    // A key WhatsApp needs: Settings ▸ Secrets ▸ API Keys with its sheet open.
    SettingsRouter.shared.openSecret("WHATSAPP_DECRYPTION_KEY")
    try? await Task.sleep(nanoseconds: 3_000_000_000)
    if let s = sw.attachedSheet, let picture = WindowPicture.of([s.windowNumber, sw.windowNumber]),
       let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) {
      try? png.write(to: URL(fileURLWithPath: "\(dir)/92-connect-needs-key-\(look).png"))
      log("92-connect-needs-key: \(picture.width)x\(picture.height)")
      s.sheetParent?.endSheet(s)
    } else {
      log("92-connect-needs-key: no sheet (the Set sheet did not open)")
    }
    try? await Task.sleep(nanoseconds: 800_000_000)
    // Secrets on a set-up server: API keys only, no page picker. It runs on a Claude subscription with meeting notes on:
    // Required lists exactly the keys the server marks (the modules' keys), at both sizes.
    await demo.demoSecretsOnlyKeys(true)
    await demo.showConnectModule("meetings", on: true)
    sw.contentView = NSHostingView(rootView: SettingsView(model: model).preferredColorScheme(scheme))
    SettingsRouter.shared.tab = .secure
    try? await Task.sleep(nanoseconds: 2_500_000_000)
    for size in [CGSize(width: 640, height: 640), CGSize(width: 900, height: 900)] {
      sw.setContentSize(size)
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      await capture(to: "\(dir)/93-secrets-keys-only-\(look)-\(Int(size.width))x\(Int(size.height)).png", target: sw)
    }
    await demo.showConnectModule("meetings", on: false)
    await demo.demoSecretsOnlyKeys(false)
    sw.orderOut(nil)
  }

  /// Import My History (feature: connect.list): Settings ▸ Connections with its "Your Chat History" row and each
  /// history state, at the settings window's size and a larger one; the sheet at each step of both flows (the choice,
  /// Telegram's QR code, cloud password and a failure; WhatsApp's key, a wrong paste, this Mac's set-up, the account, Google's
  /// page, importing); the first run's card at two widths; the Memory page's sources with their opt-ins. Every piece of
  /// text is measured (ContrastProbe).
  static func captureImport(model: AppModel, into dir: String, look: String, window w: NSWindow) async {
    guard let backend = model.store?.backend, let demo = backend as? DemoBackend else { log("import: not the demo"); return }
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    let appearance = w.appearance
    func loaded() async -> ConnectionsModel {
      let m = ConnectionsModel(backend: backend, fast: 0.3, slow: 60)
      await m.load()
      return m
    }
    func flow(_ m: ConnectionsModel, only: HistorySource? = nil, enrolled: Bool = true) -> HistoryImportFlow {
      HistoryImportFlow(connections: m, secrets: SecretsModel(backend: backend, signer: DemoSigner.shared), only: only,
                        demoSetUpCode: enrolled ? DemoSecrets.code : nil)
    }
    func until(_ what: () -> Bool) async { for _ in 0..<100 where !what() { try? await Task.sleep(nanoseconds: 100_000_000) } }
    // A window of its own for the view, as a sheet or a page looks, its words measured.
    func shoot(_ name: String, _ view: some View, size: CGSize? = nil, titled: Bool = false) async {
      let win = NSWindow(contentRect: NSRect(x: 220, y: 160, width: size?.width ?? 480, height: size?.height ?? 300),
                         styleMask: titled ? [.titled, .closable, .resizable] : [.titled, .fullSizeContentView], backing: .buffered, defer: false)
      if !titled {
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { win.standardWindowButton(b)?.isHidden = true }
      } else {
        win.title = "Suslik"
      }
      win.appearance = appearance
      let probe = ContrastProbe()
      let host = NSHostingView(rootView: view.environment(\.contrastProbe, probe).preferredColorScheme(scheme))
      if !titled { host.safeAreaRegions = [] }
      win.contentView = host
      win.makeKeyAndOrderFront(nil)
      try? await Task.sleep(nanoseconds: 2_000_000_000)
      if let size { win.setContentSize(size) } else if let v = win.contentView { win.setContentSize(v.fittingSize) }
      try? await Task.sleep(nanoseconds: 500_000_000)
      await capture(to: "\(dir)/\(name).png", target: win)
      probe.measure("\(dir)/\(name).png", window: win, as: name)
      win.orderOut(nil)
    }

    // Settings ▸ Connections: nothing imported yet, then each history state.
    let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable],
                      backing: .buffered, defer: false)
    sw.appearance = appearance
    sw.title = "Connections"
    let pageProbe = ContrastProbe()
    sw.contentView = NSHostingView(rootView: SettingsView(model: model).environment(\.contrastProbe, pageProbe).preferredColorScheme(scheme))
    sw.makeKeyAndOrderFront(nil)
    try? await Task.sleep(nanoseconds: 2_500_000_000)
    SettingsRouter.shared.tab = .connections
    for (states, tag) in [([("telegram", "off"), ("whatsapp", "off")], "off"), ([("telegram", "importing"), ("whatsapp", "failed")], "importing"),
                          ([("telegram", "done"), ("whatsapp", "connecting")], "done")] {
      for (id, state) in states { await demo.showConnectHistory(id, state) }
      for size in [CGSize(width: 640, height: 640), CGSize(width: 900, height: 900)] {
        sw.setContentSize(size)
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        let name = "95-import-connections-\(tag)-\(look)-\(Int(size.width))x\(Int(size.height))"
        await capture(to: "\(dir)/\(name).png", target: sw)
        pageProbe.measure("\(dir)/\(name).png", window: sw, as: name)
      }
    }
    sw.orderOut(nil)
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "off") }
    await demo.showConnectLogin("telegram", "none")

    // The choice: nothing on yet; Telegram ticked; Telegram signed in (ticked for good, importing).
    let fresh = flow(await loaded())
    await fresh.load()
    await shoot("96-import-1-choose-\(look)", HistoryImportSheet(flow: fresh))
    fresh.toggle(.telegram)
    await shoot("96-import-1-choose-ticked-\(look)", HistoryImportSheet(flow: fresh))
    await demo.showConnectHistory("telegram", "importing")
    let on = flow(await loaded())
    await on.load()
    await shoot("96-import-1-choose-signed-in-\(look)", HistoryImportSheet(flow: on))
    await demo.showConnectHistory("telegram", "off")

    // Telegram: the QR code (it stays: no demo scan), the cloud password, a wrong password.
    let tg = flow(await loaded())
    await tg.load()
    tg.toggle(.telegram); tg.next()
    await until { tg.connections.login("telegram")?.state == .qr }
    await demo.showConnectLogin("telegram", "qr")
    await shoot("96-import-2-telegram-qr-\(look)", HistoryImportSheet(flow: tg))
    await demo.showConnectLogin("telegram", "password")
    tg.connections.follow("telegram")
    await until { tg.connections.login("telegram")?.state == .password }
    await shoot("96-import-3-telegram-password-\(look)", HistoryImportSheet(flow: tg))
    await demo.showConnectLogin("telegram", "failed")
    tg.connections.follow("telegram")
    await until { tg.connections.login("telegram")?.state == .failed }
    await shoot("96-import-4-telegram-failed-\(look)", HistoryImportSheet(flow: tg))
    tg.close()
    await demo.showConnectLogin("telegram", "none")

    // Both, as he would: Telegram first (the demo's phone scans its code), then WhatsApp: the key, a paste that is not
    // all of it, this Mac's one-time set-up, the account, Google's page, and both importing.
    let wa = flow(await loaded())
    await wa.load()
    wa.toggle(.telegram); wa.toggle(.whatsapp); wa.next()
    await until { wa.step == .whatsappKey }
    await shoot("96-import-5-whatsapp-key-\(look)", HistoryImportSheet(flow: wa))
    await wa.pasteKey(String(repeating: "1234 ", count: 12) + "123")
    await shoot("96-import-5-whatsapp-key-short-\(look)", HistoryImportSheet(flow: wa))
    let unset = flow(await loaded(), only: .whatsapp, enrolled: false)
    await unset.load()
    await unset.pasteKey(String(repeating: "1234-5678 ", count: 8))
    await shoot("96-import-6-whatsapp-set-up-mac-\(look)", HistoryImportSheet(flow: unset))
    unset.close()
    await wa.pasteKey(String(repeating: "1234-5678 ", count: 8))
    await until { wa.step == .whatsappAccount }
    await shoot("96-import-7-whatsapp-account-\(look)", HistoryImportSheet(flow: wa))
    wa.numbers = "+44 7700 900123"
    await wa.continueAccount()
    await shoot("96-import-8-whatsapp-google-\(look)", HistoryImportSheet(flow: wa))
    wa.googleToken("demo-demo-demo")
    await until { wa.step == .importing && wa.history(.whatsapp)?.state == .importing }
    await shoot("96-import-9-importing-\(look)", HistoryImportSheet(flow: wa))
    wa.close()

    // The first run's "Connect your sources" card, at the setup window's width and a wider one.
    for id in ["telegram", "whatsapp"] { await demo.showConnectHistory(id, "off") }
    let first = await loaded()
    for width in [640, 900] as [CGFloat] {
      await shoot("97-import-first-run-\(look)-\(Int(width))",
                  SetupScreen { SourcesFirstRun(model: first, server: "demo") } footer: { EmptyView() }, size: CGSize(width: width, height: 520), titled: true)
    }

    // The Memory page's sources with their opt-ins (feature: memory.page): Gmail importing, Telegram and WhatsApp off,
    // their words measured on their own at the page's narrowest (the whole page: `--captures memory`).
    let gmail = MemoryImport(state: .importing, ai: .apiKey, cap: .usd(5, .day), sources: [.init(id: "gmail", total: 1700, done: 500)],
                             total: 1700, done: 500, secondsLeft: 9 * 86_400, usdLeft: 24, spent: .usd(1.1, .day), updated: Date())
    let health = try? await backend.graphHealth()
    if let list = try? await backend.connections() {
      let rows = MemoryOverview(memoryImport: gmail, connections: list, health: health).sources
      await shoot("98-import-memory-sources-\(look)", MemorySources(sources: rows, backend: backend).environment(\.openConnections) {}.padding(20),
                  size: CGSize(width: 560, height: 330), titled: true)
    }
  }

  /// The live assistant's panel (feature: live.panel, live.quick) as the window server draws it: its own window and
  /// glass, in front of a white and then a black window (the call app or page behind it), at its narrowest and widest
  /// (344, 420), in the run's look and language: listening with the quick actions, "Reconnecting…" mid-call, and
  /// "Waiting for the server" after Stop. Not drawn offscreen: there the glass dropped the text colours in dark.
  /// Each picture's text is measured against what is behind it (TextContrast): the log says "contrast below 4.5"
  /// for any below WCAG's 4.5:1, and looks.yml fails on it.
  static func captureLive(into dir: String) async {
    let dark = LaunchOptions.current.appearance == "dark"
    NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)   // as the system's own look
    let screen = (CaptureDisplay.screen ?? NSScreen.main)?.frame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
    let size = LivePanel.size
    let origin = CGPoint(x: screen.minX + 80, y: screen.maxY - 80 - size.height)
    for (backName, colour) in [("on-white", NSColor.white), ("on-black", NSColor.black)] {
      let back = NSWindow(contentRect: NSRect(x: origin.x - 40, y: origin.y - 40, width: size.width + 80, height: size.height + 80),
                          styleMask: [.borderless], backing: .buffered, defer: false)
      back.backgroundColor = colour
      back.isOpaque = true
      back.orderFrontRegardless()
      for (state, live) in LiveCaptureSample.states() {
        // The card at its narrowest and widest (320, 396), in its window with the shadow's clear space around it.
        for card in [LivePanelView.minWidth, LivePanelView.width] {
          let width = FloatingCard.window(CGSize(width: card, height: 0)).width
          let panel = LivePanelWindow.make(size: CGSize(width: width, height: size.height))
          panel.sharingType = .readOnly   // the app's panel is left out of every picture; this one is for the record
          let tiles = TileFrames()
          let hooks = QuickActionsHooks(probe: { a, p in if case .frame(let r) = p { tiles.frames[a] = r } })
          let host = NSHostingView(rootView: LivePanelView(live: live, close: {}).environment(\.liveQuickHooks, hooks)
            .preferredColorScheme(dark ? .dark : .light))
          host.sizingOptions = []
          panel.contentView = host
          panel.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: size.height)), display: true)
          panel.orderFrontRegardless()
          // Twice as long the first time: the symbols and the glass come in after the first frame.
          try? await Task.sleep(nanoseconds: 1_500_000_000)
          let name = "live-\(state)-\(Int(card))-\(dark ? "dark" : "light")-\(backName)"
          if let picture = WindowPicture.of([panel.windowNumber, back.windowNumber]),
             let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
            log("\(name): \(picture.width)x\(picture.height), panel \(panel.frame) in \(back.frame) at \(panel.backingScaleFactor)x")
            // The text to read, in the panel's points from its top left (the panel is 40 pt inside the picture): the
            // state line under the title (the status words, or the waiting text after Stop) and each quick action's
            // title (from its tile, past its symbol). The disabled tiles after Stop are not text to read.
            let scale = CGFloat(picture.width) / back.frame.width
            // Nothing of the window shows around the card: its edge is what is behind it (the shadow faded out before).
            Self.logEdge(name, picture, window: CGRect(x: 40 * scale, y: 40 * scale, width: width * scale, height: size.height * scale).integral, back: colour)
            // The regions below are in the card's points from the window's top left when it had a 12-point margin.
            let (dx, dy) = (FloatingCard.space.leading - 12, FloatingCard.space.top - 12)
            let ended = state == "saved" || state == "diagnostics" || state == "follow"
            var regions: [(String, CGRect)] = state == "waiting"
              ? [("waiting text", CGRect(x: 26 + dx, y: 54 + dy, width: card - 28, height: 30))]
              : ended ? [("title", CGRect(x: 44 + dx, y: 18 + dy, width: 70, height: 22))]
              : [("status line", CGRect(x: 44 + dx, y: 56 + dy, width: (card + 24) / 2 - 44, height: 22))]
            if state != "waiting" && !ended {
              for a in LiveQuickAction.grid {
                guard let r = tiles.frames[a] else { regions.append(("tile \(a.rawValue): no frame", .zero)); continue }
                regions.append(("tile \(a.rawValue)", CGRect(x: r.minX + 34, y: r.minY + 5, width: r.width - 40, height: r.height - 10)))
              }
            }
            for (what, r) in regions {
              let px = CGRect(x: (r.minX + 40) * scale, y: (r.minY + 40) * scale, width: r.width * scale, height: r.height * scale).integral
              let ratio = TextContrast.ratio(picture, px) ?? 0
              log(String(format: "contrast %@ %@: %.2f", name, what, ratio) + (ratio < 4.5 ? " (contrast below 4.5)" : ""))
            }
          } else {
            log("\(name): no window picture")
          }
          panel.orderOut(nil)
        }
      }
      back.orderOut(nil)
    }
  }

  /// The live panel's window edge in a capture (feature: live.panel): the largest difference, in 8-bit levels, between
  /// the one-pixel ring just inside [window] (pixels of [picture]) and the [back] colour behind it. More than 2 and the
  /// window shows as a frame around the card (its shadow cut off): the log says "shadow cut", looks.yml fails on it.
  static func logEdge(_ name: String, _ picture: CGImage, window: CGRect, back: NSColor) {
    let rep = NSBitmapImageRep(cgImage: picture)
    let want = back.usingColorSpace(.sRGB) ?? back
    var worst = 0.0
    let (x0, y0, x1, y1) = (Int(window.minX), Int(window.minY), Int(window.maxX) - 1, Int(window.maxY) - 1)
    var ring: [(Int, Int)] = []
    for x in x0...x1 { ring.append((x, y0)); ring.append((x, y1)) }
    for y in y0...y1 { ring.append((x0, y)); ring.append((x1, y)) }
    for (x, y) in ring where x >= 0 && y >= 0 && x < rep.pixelsWide && y < rep.pixelsHigh {
      guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
      worst = max(worst, abs(c.redComponent - want.redComponent), abs(c.greenComponent - want.greenComponent), abs(c.blueComponent - want.blueComponent))
    }
    let levels = worst * 255
    log(String(format: "edge %@: %.1f levels", name, levels) + (levels > 2 ? " (shadow cut at the window's edge)" : ""))
  }

  /// The window of a capture run: as large as asked, also on a screen smaller than it (AppKit shrinks a window to its
  /// screen, so "1180x780" on a hosted runner's 1024x768 screen was a picture of 1024x675). The window server keeps the
  /// whole window, and its picture (WindowPicture) has it whole, the part off the screen too.
  final class CaptureWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  }

  /// Every way the window's content gets swapped (chats with and without a meeting, Files, Favourites, the panels,
  /// a sheet), at a pace a hurried owner could match. A layout loop in any of them ends the process here.
  static func stress(_ rounds: Int) async {
    let steps = ["chat:101", "inspect:meeting:rec_kickoff", "chat:103", "chat:102", "inspect:person:p_marcus", "files",
                 "chat:105", "favourites", "chat:101", "inspect:files:x", "forward:101", "dismiss", "chat:104", "files",
                 "archive", "chat:107",
                 "inbox", "meeting:rec_kickoff", "chat:108", "people", "person:v_marcus", "notes", "map", "voices", "chat:103",
                 "graphs:circles", "graph-pick:p_anna", "graph-person:p_marcus", "graphs:pulse", "graph-path:p_jan", "memory", "memory:health", "chat:101"]
    for r in 0..<rounds {
      for (i, s) in steps.enumerated() {
        // The window loses and regains the focus now and then, as when the owner clicks into another app.
        if (r + i) % 3 == 0 { NSApp.deactivate() }
        if (r + i) % 3 == 1 { NSApp.activate(ignoringOtherApps: true); window?.makeKeyAndOrderFront(nil) }
        NotificationCenter.default.post(name: .suslikShow, object: s)
        try? await Task.sleep(nanoseconds: UInt64(40_000_000 + ((r * 7 + i * 13) % 5) * 30_000_000))
      }
      if r % 10 == 0 { log("stress round \(r)") }
    }
    log("stress ok: \(rounds) rounds")
  }

  /// Settings ▸ Updates (feature: updates) in a window of its own: each demo state at 640 and 900 points wide.
  static func captureUpdates(model: AppModel, into dir: String, look: String, appearance: NSAppearance?, main: NSWindow? = nil) async {
    guard let demo = model.store?.backend as? DemoBackend else { log("updates: not the demo"); return }
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    SettingsRouter.shared.tab = .updates
    // Then the update held back by a local change he asked Suslik to rework: asked an hour ago, then ready (the server's
    // `waiting.rework`).
    let rework: [String: UpdatesInfo.Local.Waiting.Rework.State] = ["rework-asked": .asked, "rework-ready": .ready]
    for (state, upToDate, development) in [("available", false, false), ("uptodate", true, false), ("development", false, true),
                                           ("rework-asked", false, false), ("rework-ready", false, false), ("behind", false, false)] {
      // behind: this Mac far behind its releases, the warning at the top and the devices under This App.
      await demo.demoUpdates(upToDate: upToDate, development: development, behind: state == "behind")
      if let r = rework[state] { await demo.demoRework(r) }
      let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable],
                        backing: .buffered, defer: false)
      sw.appearance = appearance
      sw.title = "Updates"
      sw.contentView = NSHostingView(rootView: SettingsView(model: model).preferredColorScheme(scheme))
      sw.makeKeyAndOrderFront(nil)
      for size in [CGSize(width: 640, height: 720), CGSize(width: 900, height: 900)] {
        sw.setContentSize(size)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await capture(to: "\(dir)/96-updates-\(state)-\(look)-\(Int(size.width)).png", target: sw)
      }
      sw.orderOut(nil)
    }
    // This Mac far behind: the warning above the chat list in the main window, at two sizes.
    if let main {
      await demo.demoUpdates(upToDate: false, behind: true)
      UpdateWatch.shared.refresh(model.store, force: true)
      main.makeKeyAndOrderFront(nil)
      for size in [CGSize(width: 1180, height: 780), CGSize(width: 1600, height: 1000)] {
        main.setContentSize(size)
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        await capture(to: "\(dir)/97-updates-banner-\(look)-\(Int(size.width)).png", target: main)
      }
      main.orderOut(nil)
    }
  }

  // feature: settings.appearance
  static func captureAppearance(model: AppModel, into dir: String, look: String, appearance: NSAppearance?) async {
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    SettingsRouter.shared.tab = .appearance
    let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable],
                      backing: .buffered, defer: false)
    sw.appearance = appearance
    sw.title = "Appearance"
    sw.contentView = NSHostingView(rootView: SettingsView(model: model).preferredColorScheme(scheme))
    sw.makeKeyAndOrderFront(nil)
    let kept = UserDefaults.standard.object(forKey: TextSize.key)
    for (name, scale) in [("actual", 1.0), ("largest", TextSize.range.upperBound)] {
      UserDefaults.standard.set(scale, forKey: TextSize.key)
      for size in [CGSize(width: 640, height: AppearanceSettings.height + 60), CGSize(width: 900, height: AppearanceSettings.height + 60)] {
        sw.setContentSize(size)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await capture(to: "\(dir)/95-appearance-\(name)-\(look)-\(Int(size.width)).png", target: sw)
      }
    }
    if let kept { UserDefaults.standard.set(kept, forKey: TextSize.key) } else { UserDefaults.standard.removeObject(forKey: TextSize.key) }
    sw.orderOut(nil)
  }

  /// Every Settings tab, in a window of its own (the Settings scene does not open on a CI runner's session).
  static func captureSettings(model: AppModel, into dir: String, appearance: NSAppearance?) async {
    let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 580, height: 560), styleMask: [.titled, .closable],
                      backing: .buffered, defer: false)
    sw.appearance = appearance
    sw.contentView = NSHostingView(rootView: SettingsView(model: model)
      .preferredColorScheme(LaunchOptions.current.appearance == "dark" ? .dark : .light))
    // (The tabs themselves do not show here: in a window that is not the Settings scene's they all fold into the
    // toolbar's », whatever its toolbar style. The pages are what these pictures are for.)
    sw.makeKeyAndOrderFront(nil)
    // This Mac shows only with Suslik installed on the Mac (not in the demo).
    for (i, tab) in SettingsTab.allCases.filter({ $0 != .thisMac }).enumerated() {
      SettingsRouter.shared.tab = tab
      sw.title = "\(tab)"
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      if let v = sw.contentView { sw.setContentSize(v.fittingSize) }
      try? await Task.sleep(nanoseconds: 300_000_000)
      await capture(to: "\(dir)/\(20 + i)-settings-\(tab.rawValue).png", target: sw)
    }
    sw.orderOut(nil)
  }

  /// `--captures file-links`: at each size, the demo's reply with a workspace CSV link (80), a press on the link's
  /// letters as AppKit delivers a click (81: just after), the file's page (82: its card and table); then the same link
  /// opened from outside, as the Dock or a browser sends it (an Apple event to this app; 83). Every step logs the windows;
  /// more than one main window, or no table, fails the run (no "captures done"). The owner: the click
  /// "just opened one more suslik window with list of chats".
  static func captureFileLinks(into dir: String, window w: NSWindow, sizes: [CGSize]) async -> Bool {
    func mainWindows() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0.frame.width > 300 } }
    func note(_ step: String) -> Bool {
      let ws = mainWindows()
      log("\(step): \(ws.count) window(s): \(ws.map { "\($0.className) \($0.identifier?.rawValue ?? "-") \(Int($0.frame.width))x\(Int($0.frame.height))" })")
      if ws.count != 1 { log("FAIL \(step): \(ws.count) windows, expected the one"); return false }
      return true
    }
    func views(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(views) }
    let name = "supplier-calls.csv"
    for s in sizes {
      let tag = "\(Int(s.width))x\(Int(s.height))"
      w.setFrame(NSRect(origin: CGPoint(x: w.frame.minX, y: w.frame.maxY - s.height), size: s), display: true)
      NotificationCenter.default.post(name: .suslikShow, object: "chat:109")
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      await capture(to: "\(dir)/80-file-link-message-\(tag).png")
      guard note("message \(tag)") else { return false }
      guard let content = w.contentView,
            let tv = views(content).compactMap({ $0 as? MessageTextView }).first(where: { ($0.textStorage?.string ?? "").contains(name) }),
            let lm = tv.layoutManager, let tc = tv.textContainer else { log("FAIL: no reply with \(name)"); return false }
      let r = ((tv.textStorage?.string ?? "") as NSString).range(of: name)
      let g = lm.glyphRange(forCharacterRange: NSRange(location: r.location + r.length / 2, length: 1), actualCharacterRange: nil)
      var rect = lm.boundingRect(forGlyphRange: g, in: tc)
      rect.origin.x += tv.textContainerOrigin.x; rect.origin.y += tv.textContainerOrigin.y
      let p = tv.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
      log("link \(tag): at \(Int(p.x)),\(Int(p.y)) in the window; link attribute \(tv.textStorage?.attribute(.link, at: r.location, effectiveRange: nil) as? URL as Any)")
      func mouse(_ t: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseUp ? 0 : 1)!
      }
      // The release waits in the queue for the text view's tracking loop, as a real click's does.
      NSApp.postEvent(mouse(.leftMouseUp), atStart: false)
      w.sendEvent(mouse(.leftMouseDown))
      try? await Task.sleep(nanoseconds: 300_000_000)
      await capture(to: "\(dir)/81-file-link-clicked-\(tag).png")
      guard note("clicked \(tag)") else { return false }
      try? await Task.sleep(nanoseconds: 3_000_000_000)
      await capture(to: "\(dir)/82-file-preview-\(tag).png")
      guard note("preview \(tag)") else { return false }
      guard hasTable(content) else {
        log("FAIL \(tag): the file's page shows no table"); return false
      }
    }
    // From outside: kAEGetURL, as LaunchServices delivers a suslik:// link to the running app; from the chat again, so the
    // file's page is the link's doing.
    NotificationCenter.default.post(name: .suslikShow, object: "chat:109")
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    let me = NSAppleEventDescriptor(processIdentifier: ProcessInfo.processInfo.processIdentifier)
    let ev = NSAppleEventDescriptor(eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL), targetDescriptor: me,
                                    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    ev.setParam(NSAppleEventDescriptor(string: "suslik://workspace/research/" + name), forKeyword: AEKeyword(keyDirectObject))
    do { _ = try ev.sendEvent(options: [.noReply], timeout: 5) } catch { log("FAIL: the Apple event was not sent: \(error)"); return false }
    try? await Task.sleep(nanoseconds: 3_000_000_000)
    await capture(to: "\(dir)/83-opened-from-outside.png")
    guard note("opened from outside") else { return false }
    guard let content = w.contentView, hasTable(content) else { log("FAIL: the link from outside did not open the file's page"); return false }
    return true
  }

  /// Whether the page shows the demo CSV's table: a cell of its own ("Northwind Paper" in columns) or a stacked row's
  /// line ("supplier: Northwind Paper").
  private static func hasTable(_ v: NSView) -> Bool {
    func all(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(all) }
    return all(v).contains { t in
      guard let s = (t as? NSTextView)?.string else { return false }
      return s == "Northwind Paper" || s.hasPrefix("supplier: Northwind Paper")
    }
  }

  /// A meeting's People tab, then the picker of its second speaker (a named person) over it. feature: meetings.speaker_change
  static func captureSpeakerChange(into dir: String, suffix: String) async {
    NotificationCenter.default.post(name: .suslikShow, object: "meeting:rec_kickoff:people")
    try? await Task.sleep(nanoseconds: 3_000_000_000)
    await capture(to: "\(dir)/27a-speakers\(suffix).png")
    NotificationCenter.default.post(name: .suslikShow, object: "speaker-change:rec_kickoff:1")
    try? await Task.sleep(nanoseconds: 2_000_000_000)
    await capture(to: "\(dir)/27b-speaker-change\(suffix).png", sheet: true)
    NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
    try? await Task.sleep(nanoseconds: 800_000_000)
  }

  /// A meeting's Share sheet on its summary as text (Share Summary as Text… on the meeting's menu). feature: meetings.share_summary
  static func captureShareSummary(into dir: String) async {
    NotificationCenter.default.post(name: .suslikShow, object: "share-summary:rec_coffee")
    try? await Task.sleep(nanoseconds: 3_000_000_000)
    await capture(to: "\(dir)/27c-share-summary.png", sheet: true)
    NotificationCenter.default.post(name: .suslikShow, object: "dismiss")
    try? await Task.sleep(nanoseconds: 800_000_000)
  }

  static func capture(to path: String, sheet: Bool = false, target: NSWindow? = nil) async {
    let windows = NSApp.windows.filter { $0.contentView != nil && $0.frame.width > 300 }
    guard let main = Screenshots.window ?? windows.first(where: \.isVisible) ?? windows.first,
          let view = (sheet ? (main.attachedSheet ?? main) : main).contentView else {
      log("no window among \(NSApp.windows.map { "\($0.className) \($0.frame) visible=\($0.isVisible)" })")
      return
    }
    let window = target ?? (sheet ? (main.attachedSheet ?? main) : main)
    // Inactive windows draw titles and sidebar text grey; wait (up to 3 s) until ours is key in the active app.
    for _ in 0..<30 where (target == nil && !(main.isKeyWindow || window.isKeyWindow)) || !NSApp.isActive {
      NSApp.activate(ignoringOtherApps: true)
      if !sheet && target == nil { main.makeKeyAndOrderFront(nil); main.orderFrontRegardless() }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    try? await Task.sleep(nanoseconds: 200_000_000)  // let the active appearance redraw
    if !NSApp.isActive {
      // Something else holds the focus (a picture of the screen would need the screen-recording permission).
      log("inactive; front app: \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
    }
    log("key=\(window.isKeyWindow) main=\(window.isMainWindow) active=\(NSApp.isActive)")
    if target == nil, let list = ChatListController.current { log("\((path as NSString).lastPathComponent): \(list.looksState)") }
    // A sheet is captured with its window as the screen shows them: only what is on the screen (the rest came out
    // white). So the window is centred on the screen for the picture, the sheet in its middle with it, and the picture
    // is cut to the part of the window that was on the screen.
    var onScreen: CGRect?
    let home = main.frame.origin
    if sheet, target == nil, let screen = (main.screen ?? CaptureDisplay.screen ?? NSScreen.main)?.frame, !screen.contains(main.frame) {
      main.setFrameOrigin(CGPoint(x: (screen.midX - main.frame.width / 2).rounded(), y: home.y))
      try? await Task.sleep(nanoseconds: 400_000_000)
      let seen = main.frame.intersection(screen)
      onScreen = CGRect(x: seen.minX - main.frame.minX, y: main.frame.maxY - seen.maxY, width: seen.width, height: seen.height)
    }
    defer { if onScreen != nil { main.setFrameOrigin(home) } }
    // The window server's own picture of the window (glass and blur included), a sheet with its window; the view's
    // cached drawing when there is none.
    // A sheet's own sheet (an alert over it) too, front to back.
    var sheets: [NSWindow] = []
    var next = main.attachedSheet
    while let s = next { sheets.insert(s, at: 0); next = s.attachedSheet }
    let ids = (sheet && target == nil ? sheets + [main] : [window]).map(\.windowNumber)
    let picture = WindowPicture.of(ids)
    if let picture, let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) {
      try? png.write(to: URL(fileURLWithPath: path))
    }
    log("window picture \(ids): \(picture.map { "\($0.width)x\($0.height)" } ?? "none")")
    if picture != nil, FileManager.default.fileExists(atPath: path) {
      if let onScreen, let rep = NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()), let image = rep.cgImage {
        let k = CGFloat(image.width) / main.frame.width
        let cut = CGRect(x: onScreen.minX * k, y: onScreen.minY * k, width: onScreen.width * k, height: onScreen.height * k).integral
        if let part = image.cropping(to: cut) {
          try? NSBitmapImageRep(cgImage: part).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
          log("cut to the screen: \(Int(onScreen.width))x\(Int(onScreen.height)) of \(Int(main.frame.width))x\(Int(main.frame.height))")
        }
      }
      return
    }
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    log("\(path) from the view's drawing (no window server capture)")
  }
}

/// A picture of the app's own windows as the window server composes them (CGWindowListCreateImageFromArray).
/// An app may always take its own windows: no screen-recording permission, so no question on the screen (screencapture,
/// a separate tool, needs that permission, and CI's Mac cannot be given it: SIP keeps TCC's database read-only). The
/// call is gone from the SDK's headers since macOS 15, not from the system: found by name.
enum WindowPicture {
  private typealias FromArray = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
  private static let fromArray: FromArray? = {
    guard let h = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_NOW),
          let f = dlsym(h, "CGWindowListCreateImageFromArray") else { return nil }
    return unsafeBitCast(f, to: FromArray.self)
  }()

  /// [ids] front to back, at the screen's full resolution, without the shadow (as `screencapture -o -l`).
  static func of(_ ids: [Int]) -> CGImage? {
    guard let fromArray, !ids.isEmpty else { return nil }
    // kCGWindowID values as pointers, as the C array the call expects.
    var callbacks = kCFTypeArrayCallBacks
    callbacks.retain = nil; callbacks.release = nil; callbacks.copyDescription = nil; callbacks.equal = nil
    let pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
    let array = pointers.withUnsafeBufferPointer { b in
      CFArrayCreate(nil, UnsafeMutablePointer(mutating: b.baseAddress), b.count, &callbacks)
    }
    guard let array else { return nil }
    // kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution
    return fromArray(.null, array, (1 << 0) | (1 << 3))?.takeRetainedValue()
  }
}

extension Notification.Name {
  static let suslikDemoSend = Notification.Name("suslik.demoSend")
}

/// The quick actions' tiles as the panel laid them out (window points), for `--captures live`.
@MainActor final class TileFrames { var frames: [LiveQuickAction: CGRect] = [:] }

extension ContrastProbe {

  /// Logs "contrast <picture> <piece>: <ratio>" for each recorded piece inside [path]'s picture of [window] (the
  /// ones scrolled out of it, or out of their scroll view's sight, are left out), "(contrast below 4.5)" under WCAG's 4.5:1; looks.yml fails on that.
  func measure(_ path: String, window: NSWindow, as name: String) {
    guard let picture = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
          let content = window.contentView else { Screenshots.log("contrast \(name): no picture"); return }
    let scale = CGFloat(picture.width) / window.frame.width
    // SwiftUI's global frames are the window's, from its top left, title bar and toolbar included (as the picture is;
    // measured: the content view's own top was 52 pt off under Settings' toolbar).
    let bounds = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
    // The bar over a content view that is not under it, or the toolbar over one that is (the main window's full-size
    // content: words scrolled under its glass are not words to read).
    let below = max(window.frame.height - content.frame.height, window.frame.height - window.contentLayoutRect.maxY)
    for (what, r) in visibleFrames.sorted(by: { $0.key < $1.key }) {
      let px = CGRect(x: r.minX * scale, y: r.minY * scale, width: r.width * scale, height: r.height * scale).integral
      // Words scrolled under the toolbar or out of the window are not measured.
      guard bounds.contains(px), r.minY >= below, r.maxY <= window.frame.height else { continue }
      let ratio = TextContrast.ratio(picture, px) ?? 0
      Screenshots.log(String(format: "contrast %@ %@: %.2f", name, what, ratio) + (ratio < 4.5 ? " (contrast below 4.5)" : "")
        + " at \(Int(px.minX)),\(Int(px.minY)) \(Int(px.width))x\(Int(px.height))")
    }
  }
}

/// WCAG contrast of the text in part of a picture: its background (the colour most of its pixels have) against its ink
/// (the strongest 1% of its pixels: the middles of the strokes, at 2x).
enum TextContrast {
  static func luminance(_ c: (Double, Double, Double)) -> Double {
    func lin(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    return 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2)
  }

  static func ratio(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
    let (x, y) = (luminance(a), luminance(b))
    return (max(x, y) + 0.05) / (min(x, y) + 0.05)
  }

  /// [rect] in [image]'s pixels, from its top left; nil when it is empty or outside.
  static func ratio(_ image: CGImage, _ rect: CGRect) -> Double? {
    // In the picture's own colours (the display's, as the PNG keeps them): no conversion on the way.
    guard rect.width >= 4, rect.height >= 4, let part = image.cropping(to: rect),
          let space = part.colorSpace?.model == .rgb ? part.colorSpace : CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
    guard let data = ctx.data else { return nil }
    let bytes = data.bindMemory(to: UInt8.self, capacity: part.width * part.height * 4)
    var pixels: [(Double, Double, Double)] = [], keys: [Int] = []
    var counts: [Int: Int] = [:]
    for i in 0..<(part.width * part.height) {
      let (r, g, b) = (bytes[i * 4], bytes[i * 4 + 1], bytes[i * 4 + 2])
      pixels.append((Double(r) / 255, Double(g) / 255, Double(b) / 255))
      let key = (Int(r / 4) << 12) | (Int(g / 4) << 6) | Int(b / 4)
      keys.append(key)
      counts[key, default: 0] += 1
    }
    guard let mode = counts.max(by: { $0.value < $1.value })?.key else { return nil }
    let same = zip(pixels, keys).filter { $0.1 == mode }.map(\.0)
    let n = Double(max(same.count, 1))
    let back = (same.reduce(0) { $0 + $1.0 } / n, same.reduce(0) { $0 + $1.1 } / n, same.reduce(0) { $0 + $1.2 } / n)
    let ratios = pixels.map { ratio($0, back) }.sorted()
    let top = ratios.suffix(max(1, ratios.count / 100))
    return top.reduce(0, +) / Double(top.count)
  }
}

/// A call well under way for `--captures live` (as LiveTestSupport.sample in the tests): connected, two people, four
/// lines, a quick action's answer, one with quotes and one still thinking.
@MainActor
enum LiveCaptureSample {
  /// A link to a gateway that never answers: the panel looks connected (its quick actions are enabled).
  private struct Silent: LiveTransport {
    func connect() async throws -> LiveConnection { throw URLError(.notConnectedToInternet) }
  }

  static func states() -> [(String, LiveController)] {
    let reconnecting = call(), waiting = call()
    reconnecting.reconnecting = true
    waiting.phase = .ending
    waiting.reconnecting = true
    // After the call: saved (its meeting card), and after ⋯ ▸ Send Live Diagnostics (its confirmation).
    let saved = call(), diagnostics = call()
    saved.phase = .ended(state: "saved", meeting: LiveMeetingRef(id: "M1", title: "Northwind pilot pricing", link: "suslik://meeting/M1"))
    diagnostics.phase = saved.phase
    diagnostics.diagnosticsNote = .init(kind: .sent, text: "Diagnostics are in the chat “Live diagnostics”: they go to your server with its message, and the chat shows when they have.")
    // A question whose answer was lost with the connection: the card says so, with Try Again (feature: live.session).
    let answers = call()
    answers.answers.insert(LiveAnswer(id: "q3", question: "Who signs the contract?", voice: false, state: "error",
                                      error: "The connection to the server was lost before the answer came.", askedAt: 748), at: 0)
    // An in-person meeting (feature: live.room): this Mac on the table, one speaker, the room's level.
    let room = call()
    room.room = true
    room.source = nil
    room.event = nil
    room.people = []
    room.lines = DemoLive.script.prefix(4).enumerated().map { i, l in LiveSegment(seq: i + 1, speaker: .room, t0: l.at, t1: l.at + 3, text: l.text) }
    // Following a meeting in the room on another device (feature: live.companion): the demo's server has one going, and
    // the panel without a call of its own shows it.
    DemoLive.following = "room"
    LiveFollower.shared.follow(transport: DemoLiveTransport())
    return [("listening", call()), ("answers", answers), ("reconnecting", reconnecting), ("waiting", waiting), ("saved", saved), ("diagnostics", diagnostics),
            ("room", room), ("follow", LiveController())]
  }

  static func call() -> LiveController {
    let live = LiveController()
    live.client = LiveClient(transport: Silent())
    live.phase = .listening
    live.startedAt = Date().addingTimeInterval(-754)
    live.language = "en"
    live.source = "Zoom"
    live.event = LiveEventInfo(title: "Northwind pilot")
    live.people = [LivePerson(name: "Ann Lee", brief: "dm ×40"), LivePerson(name: "Bob Stone")]
    live.lines = [
      LiveSegment(seq: 1, speaker: .them, t0: 5, t1: 12, text: "Thanks for joining. The proposal is forty thousand for the pilot, three months."),
      LiveSegment(seq: 2, speaker: .me, t0: 21, t1: 24, text: "What does that include?"),
      LiveSegment(seq: 3, speaker: .them, t0: 30, t1: 38, text: "Setup, training for twenty people and support. Payment upfront."),
    ]
    live.answers = [
      LiveAnswer(id: "q2", question: LiveQuickAction.catchup.question, voice: false,
                 text: "• They offer the pilot at $40k for three months, paid upfront [00:30].",
                 state: "done", quotes: [LiveQuote(t: 30, speaker: .them, text: "Setup, training for twenty people and support. Payment upfront.")],
                 askedAt: 730, action: .catchup),
      LiveAnswer(id: "q1", question: "How much is the pilot?", voice: true, text: "", state: "thinking", askedAt: 700),
    ]
    return live
  }
}
