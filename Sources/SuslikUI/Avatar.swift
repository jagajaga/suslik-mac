import SwiftUI
import SuslikKit

/// The backend, for views deep in the tree that fetch pictures (avatars).
private struct BackendKey: EnvironmentKey { static let defaultValue: Backend? = nil }
extension EnvironmentValues {
  public var backend: Backend? {
    get { self[BackendKey.self] }
    set { self[BackendKey.self] = newValue }
  }
}

extension Color {
  public init?(hex: String) {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
  }
}

// feature: chats.picture
/// A chat's picture: its image once downloaded, else its emoji, else the title's initials, on the chat's colour.
public struct AvatarView: View {
  public let avatar: Avatar
  public let title: String
  public let size: CGFloat
  @Environment(\.backend) private var backend
  @State private var picture: PlatformImage?

  public var body: some View {
    ZStack {
      Circle().fill(Color(hex: avatar.color) ?? .gray)
      if let picture {
        Image(platformImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: size, height: size).clipShape(Circle())
      } else if !avatar.emoji.isEmpty {
        Text(avatar.emoji).font(.system(size: size * 0.5))
      } else {
        Text(initials).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
    // The chat's picture (512×512 on its colour) once downloaded; `version` changes with every new picture.
    .task(id: "\(avatar.fileId ?? "")-\(avatar.version)") {
      guard let id = avatar.fileId, let backend else { picture = nil; return }
      if let u = try? await FileCache.shared.url(fileId: id, name: "avatar-v\(avatar.version)", backend: backend) { picture = PlatformImage.read(u) }
    }
  }

  private var initials: String {
    title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
  }

  public init(avatar: Avatar, title: String, size: CGFloat) {
    self.avatar = avatar
    self.title = title
    self.size = size
  }
}
