import AppKit
import SuslikKit
import SwiftUI
import UniformTypeIdentifiers

// feature: chat.attach
// feature: chat.paste
/// One thing a drop or a paste brings to a composer.
enum IncomingFile {
  /// A file (Finder; the screenshot thumbnail's own file, which it moves to the Desktop or deletes soon after).
  case file(URL)
  /// Files another app writes when asked (Photos, Mail's attachments, a browser's picture): NSFilePromiseReceiver.
  case promised(Promised)
  /// What a SwiftUI drop brings: a file's URL, or a promised file as a temporary copy that is gone once read.
  case provider(NSItemProvider)
  /// Only a picture's bytes (an image dragged out of a page or a document, with no file).
  case picture(Data)

  /// Promised files: how many, and how to have them written into a folder (each one reported, on any thread).
  struct Promised {
    let count: Int
    let receive: @MainActor (_ into: URL, _ each: @escaping @Sendable (URL?) -> Void) -> Void

    @MainActor static func of(_ r: NSFilePromiseReceiver) -> Promised {
      Promised(count: max(1, r.fileTypes.count)) { dir, each in
        r.receivePromisedFiles(atDestination: dir, options: [:], operationQueue: FileIntake.queue) { url, error in
          each(error == nil ? url : nil)
        }
      }
    }
  }

  /// The drag types a view taking files registers for.
  static let dragTypes: [NSPasteboard.PasteboardType] = {
    let promised: [NSPasteboard.PasteboardType] = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
    return [NSPasteboard.PasteboardType.fileURL] + promised + PasteContent.imageTypes
  }()

  /// Whether a drag brings anything a composer takes: files, promised files, or a picture that is not a picture of
  /// some text (PasteContent.hasRealText).
  @MainActor static func canTake(_ pb: NSPasteboard) -> Bool {
    if pb.canReadObject(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: [.urlReadingFileURLsOnly: true]) { return true }
    return pb.availableType(from: PasteContent.imageTypes) != nil && !PasteContent(text: pb.string(forType: .string)).hasRealText
  }

  /// What a drag (or the clipboard) brings, in its order: each item as a file, else as promised files; with neither, a
  /// lone picture. Read while the drop happens (a drag's promises can only be received then).
  @MainActor static func read(_ pb: NSPasteboard) -> [IncomingFile] {
    let objects = pb.readObjects(forClasses: [NSURL.self, NSFilePromiseReceiver.self], options: [.urlReadingFileURLsOnly: true]) ?? []
    let items: [IncomingFile] = objects.compactMap {
      if let r = $0 as? NSFilePromiseReceiver { return .promised(.of(r)) }
      if let u = $0 as? URL, u.isFileURL { return .file(u) }
      return nil
    }
    if !items.isEmpty { return items }
    let c = PasteContent.read(pb)
    if let d = c.image, !c.hasRealText { return [.picture(d)] }
    return []
  }

  /// The type a SwiftUI drop's item is read as when it is not a file URL: the first that is a file's contents (a
  /// picture, a PDF, a document), never plain or styled text or a web address (a text drag is not a file).
  static func fileType(of p: NSItemProvider) -> String? {
    p.registeredTypeIdentifiers.first { id in
      guard let t = UTType(id) else { return false }
      return t.conforms(to: .data) && !t.conforms(to: .text) && !t.conforms(to: .url)
    }
  }

  /// Whether a SwiftUI drop's item is a file a composer takes.
  static func usable(_ p: NSItemProvider) -> Bool {
    p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) || fileType(of: p) != nil
  }
}

/// Takes what is dropped or pasted into a composer: every file copied into a composer folder of its own at once
/// (ComposerFiles), and the copies given to the composer (in their order) once all of a drop's are in. A file on the
/// same disk is cloned during the drop itself (instant at any size); one from another disk is copied off the main
/// thread, and a promise is written by its app when asked. Those show as "Copying…" in the composer once they take a
/// moment (with the share done when known, and a way to stop waiting), and Send waits for them.
@MainActor @Observable
final class FileIntake {
  struct Job: Identifiable, Equatable {
    let id = UUID()
    /// The file's name (empty: not known yet, a promise).
    var name: String
    /// Bytes to copy (0: not known).
    var total: Int64 = 0
    var done: Int64 = 0
    /// Where the copy is being written: its size so far is the progress.
    var dest: URL?
    let since = Date()
    /// Shown once it takes a moment (most copies are over before the composer could draw them).
    var shown = false

    var fraction: Double? { total > 0 ? min(1, Double(done) / Double(total)) : nil }
  }

  /// What is on its way (set here; tests set it to draw the rows).
  var jobs: [Job] = []
  /// A copy still on its way: Send waits for it.
  var busy: Bool { !jobs.isEmpty }
  @ObservationIgnored let files: ComposerFiles
  /// A promise that never delivers stops holding the composer after this long.
  @ObservationIgnored var promiseTimeout: TimeInterval = 120
  /// How that timeout is waited out (tests end it when they choose, not when a busy Mac's clock does).
  @ObservationIgnored var promiseWait: @Sendable (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
  @ObservationIgnored private var cancelled: Set<UUID> = []
  @ObservationIgnored private var ticking = false

  /// Where promised files are written from (NSFilePromiseReceiver wants a queue of its own, not the main one).
  nonisolated static let queue: OperationQueue = {
    let q = OperationQueue()
    q.qualityOfService = .userInitiated
    q.name = "Suslik file intake"
    return q
  }()

  init(files: ComposerFiles = .standard) { self.files = files }

  /// Copies [items] (one drop or one paste); [add] gets the copies, in the items' order, once every one is in.
  func take(_ items: [IncomingFile], add: @escaping @MainActor ([URL]) -> Void) {
    guard !items.isEmpty else { return }
    let batch = Batch(count: items.count, add: add)
    for (i, item) in items.enumerated() { start(item, at: i, in: batch) }
    if !jobs.isEmpty { tick() }
  }

  /// He gave up waiting for [id]: it is no longer waited for, and what it brings is thrown away when it comes.
  func cancel(_ id: UUID) {
    cancelled.insert(id)
    jobs.removeAll { $0.id == id }
  }

  private func start(_ item: IncomingFile, at i: Int, in batch: Batch) {
    let files = self.files
    if case .file(let url) = item, files.owns(url.path) { batch.finish(i, [url]); return }
    guard let dir = try? files.newFolder() else {
      if case .file(let url) = item { batch.finish(i, [url]) } else { batch.finish(i, []) }
      return
    }
    switch item {
    case .file(let url):
      // On one disk: a clone, at once, before the other app can take its file away.
      if let copy = files.clone(url, into: dir) { batch.finish(i, [copy]); return }
      let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
      let id = begin(Job(name: url.lastPathComponent, total: size, dest: dir.appendingPathComponent(url.lastPathComponent)))
      Task.detached(priority: .userInitiated) {
        // Gone already: the original, so the composer shows it and the send says it is no longer on this Mac.
        let copy = (try? files.copy(url, into: dir)) ?? url
        await self.end(id, i, [copy], dir, batch)
      }
    case .promised(let p):
      let id = begin(Job(name: ""))
      let got = Collected(expected: p.count)
      let finish: @Sendable ([URL]) -> Void = { urls in Task { @MainActor in self.end(id, i, urls, dir, batch) } }
      p.receive(dir) { url in if let all = got.add(url) { finish(all) } }
      Task { [promiseTimeout, promiseWait] in
        await promiseWait(promiseTimeout)
        if let all = got.close() { finish(all) }
      }
    case .provider(let p):
      let id = begin(Job(name: p.suggestedName ?? ""))
      IncomingFile.load(p, into: dir, files: files) { urls in Task { @MainActor in self.end(id, i, urls, dir, batch) } }
    case .picture(let data):
      let id = begin(Job(name: ""))
      Task.detached(priority: .userInitiated) {
        let url = PasteContent.png(data, named: "Dropped Image", in: dir)
        await self.end(id, i, url.map { [$0] } ?? [], dir, batch)
      }
    }
  }

  private func begin(_ job: Job) -> UUID {
    jobs.append(job)
    return job.id
  }

  private func end(_ id: UUID, _ i: Int, _ urls: [URL], _ dir: URL, _ batch: Batch) {
    jobs.removeAll { $0.id == id }
    var urls = urls
    if cancelled.remove(id) != nil {
      urls.forEach { files.release($0.path) }
      urls = []
    }
    // Nothing came (a failed promise): its folder goes.
    if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty ?? false { try? FileManager.default.removeItem(at: dir) }
    batch.finish(i, urls)
  }

  /// The progress of the copies, and which have taken long enough to show, while any is on its way.
  private func tick() {
    guard !ticking else { return }
    ticking = true
    Task {
      while !jobs.isEmpty {
        try? await Task.sleep(for: .milliseconds(150))
        for k in jobs.indices {
          if let d = jobs[k].dest, let n = (try? FileManager.default.attributesOfItem(atPath: d.path)[.size] as? NSNumber)?.int64Value { jobs[k].done = n }
          if !jobs[k].shown, Date().timeIntervalSince(jobs[k].since) > 0.25 { jobs[k].shown = true }
        }
      }
      ticking = false
    }
  }

  /// One drop's copies, given to the composer together and in order.
  @MainActor private final class Batch {
    private var results: [[URL]?]
    private let add: @MainActor ([URL]) -> Void
    init(count: Int, add: @escaping @MainActor ([URL]) -> Void) { results = Array(repeating: nil, count: count); self.add = add }
    func finish(_ i: Int, _ urls: [URL]) {
      guard results[i] == nil else { return }
      results[i] = urls
      if results.allSatisfy({ $0 != nil }) { add(results.flatMap { $0 ?? [] }) }
    }
  }

  /// A promise's files as they are written: all of them once [expected] have reported, or what came by the timeout.
  private final class Collected: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    private var reported = 0
    private var done = false
    private let expected: Int
    init(expected: Int) { self.expected = expected }
    /// The files, the first time all have reported.
    func add(_ url: URL?) -> [URL]? {
      lock.withLock {
        if let url { urls.append(url) }
        reported += 1
        guard !done, reported >= expected else { return nil }
        done = true
        return urls
      }
    }
    /// The files so far, unless they were given already.
    func close() -> [URL]? { lock.withLock { done ? nil : { done = true; return urls }() } }
  }
}

extension IncomingFile {
  /// A SwiftUI drop's item read into [dir]: a file URL copied (ComposerFiles), a promised file's temporary copy copied
  /// while it still exists (it is removed when the handler returns), under the other app's name for it. Any thread.
  nonisolated static func load(_ p: NSItemProvider, into dir: URL, files: ComposerFiles, done: @escaping @Sendable ([URL]) -> Void) {
    if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      _ = p.loadObject(ofClass: URL.self) { url, _ in
        guard let url else { return done([]) }
        done([(try? files.copy(url, into: dir)) ?? url])
      }
      return
    }
    guard let type = fileType(of: p) else { return done([]) }
    let suggested = p.suggestedName
    _ = p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
      guard let url else { return done([]) }
      let dest = dir.appendingPathComponent(ComposerFiles.name(suggested: suggested, file: url))
      done((try? FileManager.default.copyItem(at: url, to: dest)) != nil ? [dest] : [])
    }
  }
}

/// A file still on its way into the composer (a big file from another disk, a promise its app is still writing), shown
/// among the composer's file chips once it takes a moment: how much of it is in, and a way to stop waiting for it.
struct IntakeChip: View {
  let job: FileIntake.Job
  let cancel: () -> Void

  var body: some View {
    HStack(spacing: 4) {
      Group {
        if let f = job.fraction { ProgressView(value: f).progressViewStyle(.circular) } else { ProgressView() }
      }
      .controlSize(.mini).frame(width: 14, height: 14)
      Group {
        if job.name.isEmpty { Text("Receiving a file…") } else { Text(job.name) }
      }
      .lineLimit(1).truncationMode(.middle).frame(maxWidth: 240, alignment: .leading).fixedSize(horizontal: false, vertical: true)
      if let f = job.fraction { Text(f, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary) }
      Button(action: cancel) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).help("Don't attach it")
    }
    .font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
    .glassEffect(.regular, in: .capsule)
    .help(job.name.isEmpty ? String(localized: "Receiving a file…") : String(localized: "Copying \(job.name)…"))
  }
}

/// Drops on the chat outside its message list (the composer, the bars): files, promised files and pictures, never a
/// text drag (FileIntake copies them).
struct FileDrop: DropDelegate {
  static let types: [UTType] = [.fileURL, .data]
  @Binding var targeted: Bool
  let take: ([IncomingFile]) -> Void

  func validateDrop(info: DropInfo) -> Bool { info.itemProviders(for: Self.types).contains(where: IncomingFile.usable) }
  func dropEntered(info: DropInfo) { targeted = true }
  func dropExited(info: DropInfo) { targeted = false }
  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .copy) }
  func performDrop(info: DropInfo) -> Bool {
    targeted = false
    let items = info.itemProviders(for: Self.types).filter(IncomingFile.usable).map(IncomingFile.provider)
    guard !items.isEmpty else { return false }
    take(items)
    return true
  }
}
