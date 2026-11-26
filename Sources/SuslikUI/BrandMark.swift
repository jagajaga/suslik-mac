import SwiftUI

// The brand: Суслик's own picture (Resources/suslik-avatar.jpg, the Android launcher's and the Mac icon's source),
// round and cropped to the face exactly as they crop it (x 23%, y 5.3% from the top, 58% wide). Never an emoji in its
// place (scripts/check_shared_ui.py). Each app ships the one file in its main bundle: the Mac's scripts/bundle.sh
// copies it into Contents/Resources, the iPhone's Xcode project takes it from Resources/.
public struct BrandMark: View {
  let size: CGFloat

  public init(size: CGFloat) { self.size = size }

  /// The picture, read once from the app's bundle; nil in a bundle without it (unit tests).
  @MainActor static let picture: PlatformImage? = Bundle.main.url(forResource: "suslik-avatar", withExtension: "jpg").flatMap(PlatformImage.read)

  /// Where the face is in the square picture, as fractions of its side.
  static let crop = (x: 0.23, y: 0.053, side: 0.58)

  public var body: some View {
    let whole = size / Self.crop.side
    ZStack(alignment: .topLeading) {
      // The plate of the Mac icon, under the picture (and alone where the picture is missing).
      Color(.sRGB, red: 31 / 255, green: 78 / 255, blue: 95 / 255)
      if let p = Self.picture {
        Image(platformImage: p).resizable().interpolation(.high)
          .frame(width: whole, height: whole)
          .offset(x: -whole * Self.crop.x, y: -whole * Self.crop.y)
      }
    }
    .frame(width: size, height: size, alignment: .topLeading)
    .clipShape(Circle())
    .overlay(Circle().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
    .accessibilityLabel(Text("Суслик"))
  }
}
