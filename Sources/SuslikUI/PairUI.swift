import SwiftUI
import SuslikKit

// feature: auth.pair
/// Asks before a setup link signs this device in: names the server (and the one being left). The one place a pairing
/// starts from; the link itself never signs in.
public struct PairConfirmSheet<Model: SignInModel>: View {
  @Bindable var model: Model

  public init(model: Model) { self.model = model }

  public var body: some View {
    if let link = model.pendingPair {
      VStack(alignment: .leading, spacing: 14) {
        Text("Sign in to \(link.host)?").font(.title3.weight(.semibold))
        Text(PairWords.message(for: link, current: model.currentServer))
          .fixedSize(horizontal: false, vertical: true)
        if let error = model.error {
          Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
          Spacer()
          // While it signs in the pairing cannot be stopped halfway: Cancel (and Esc) wait for it.
          Button("Cancel") { model.pendingPair = nil }.keyboardShortcut(.cancelAction).disabled(model.signingIn)
          Button { Task { await model.confirmPair() } } label: {
            if model.signingIn { ProgressView().controlSize(.small) } else { Text("Sign In") }
          }
          .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(model.signingIn)
        }
      }
      .padding(24)
      .sheetWidth(420)
      .interactiveDismissDisabled(model.signingIn)
    }
  }
}

/// The pairing question's words: also the Mac's done screen's, when it is signed in elsewhere.
public enum PairWords {
  /// The words under the title: the server to connect to, and, when signed in, the server being left.
  public static func message(for link: PairLink, current: String?) -> String {
    let host = link.host
    #if os(macOS)
    var text = String(localized: "This connects Suslik on this Mac to the server at \(host). Continue only if you just set up this server or someone you trust sent you this link.")
    #else
    var text = String(localized: "This connects Suslik on this iPhone to the server at \(host). Continue only if you just set up this server or someone you trust sent you this link.")
    #endif
    if let current { text += " " + leaving(current) }
    return text
  }

  /// "You will be signed out of <host>."
  public static func leaving(_ current: String) -> String {
    let old = URLComponents(string: current)?.host ?? current
    return String(localized: "You will be signed out of \(old).")
  }
}
