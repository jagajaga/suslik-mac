import SwiftUI
import QuickLook
import SuslikKit

// feature: chat.cards
/// Shared by chat cards and agent results, including the result sheet.
struct MediaGallery: View {
  let items: [CardMedia]
  @State private var selection: Int?
  @State private var preview: URL?
  @State private var files = [URL]()
  @State private var failed = false

  var body: some View {
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 6) {
        if items.count <= 3 {
          HStack(spacing: 8) { tiles }.frame(maxWidth: .infinity, alignment: .leading)
        } else {
          ScrollView(.horizontal) {
            LazyHStack(spacing: 8) { tiles }
          }
          .frame(height: 110)
          .scrollIndicators(.hidden)
        }
        if selection != nil {
          Button("Cancel download") { selection = nil }.buttonStyle(.borderless)
        } else if failed {
          Text("Couldn’t open this file. Tap to retry.").font(.caption).foregroundStyle(.secondary)
        }
      }
      .quickLookPreview($preview, in: files)
      .task(id: selection) {
        guard let selected = selection else { return }
        await MediaFiles.load(items, selected: selected) { loaded in
          if Task.isCancelled {
            remove(loaded.map(\.url).filter { !files.contains($0) })
            return
          }
          if let pick = QuickLookPick.pick(clicked: selected, loaded: loaded) {
            files = pick.items
            if preview == nil { preview = pick.shown }
          }
        }
        if !Task.isCancelled { failed = files.isEmpty; selection = nil }
      }
      .onChange(of: preview) { _, value in
        if value == nil { selection = nil; remove(files); files = [] }
      }
      .onDisappear { if preview == nil { remove(files); files = [] } }
    }
  }

  private var tiles: some View {
    ForEach(items.indices, id: \.self) { index in
      Button { failed = false; selection = index } label: {
        MediaTile(item: items[index], loading: selection == index)
          .frame(width: items.count > 3 ? 146 : nil)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(items[index].caption ?? (items[index].type == .video ? "Video" : "Photo"))
      .accessibilityValue("\(index + 1) of \(items.count)")
    }
  }

  private func remove(_ urls: [URL]) {
    for file in urls { try? FileManager.default.removeItem(at: file) }
  }
}

/// Recent thumbnails only, keyed by their exact download address. No disk cache.
@MainActor enum GalleryThumbnails {
  static let cache: NSCache<NSURL, CGImage> = {
    let cache = NSCache<NSURL, CGImage>()
    cache.totalCostLimit = 24 << 20
    cache.countLimit = 60
    return cache
  }()
  static func store(_ image: CGImage, for media: CardMedia) {
    cache.setObject(image, forKey: (media.preview ?? media.url) as NSURL, cost: image.height * image.bytesPerRow)
  }
  static func image(_ media: CardMedia) -> CGImage? {
    cache.object(forKey: (media.preview ?? media.url) as NSURL)
  }
}

private struct MediaTile: View {
  let item: CardMedia
  let loading: Bool
  @State private var thumbnail: CGImage?
  var body: some View {
    ZStack {
      Rectangle().fill(.quaternary)
      if let thumbnail = thumbnail ?? GalleryThumbnails.image(item) {
        GeometryReader { proxy in
          Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
            .frame(width: proxy.size.width, height: proxy.size.height).clipped()
        }
      }
      if loading {
        ProgressView().padding(8).background(.regularMaterial, in: Circle())
      } else if item.type == .video {
        Image(systemName: "play.fill").foregroundStyle(.white).padding(10).background(.black.opacity(0.65), in: Circle())
      } else if thumbnail == nil && GalleryThumbnails.image(item) == nil {
        Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: 200).frame(height: 110)
    .overlay(alignment: .bottomLeading) {
      if let caption = item.caption, !caption.isEmpty {
        Text(caption).font(.caption).lineLimit(1).foregroundStyle(.white).padding(.horizontal, 7)
          .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).background(.black.opacity(0.7))
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .contentShape(Rectangle())
    .task(id: item) {
      thumbnail = GalleryThumbnails.image(item)
      if thumbnail == nil, let image = try? await MediaFiles.thumbnail(item), !Task.isCancelled {
        GalleryThumbnails.store(image, for: item)
        thumbnail = image
      }
    }
  }
}
