import SwiftUI
import SuslikKit

// feature: setup.local_mac
/// What Suslik needs to know before it sets up: the owner's name, the time zone, which AI to use and its key, and the
/// monthly limit. The tunnel note comes first; the subscription warning is always visible while one is picked.
struct SetupAnswersView: View {
  @Binding var answers: SetupAnswers
  let onContinue: () -> Void

  private enum Field: Hashable { case anthropic, openai }
  @FocusState private var focus: Field?
  @State private var verdicts: [AIProvider: KeyVerdict] = [:]
  @State private var subscriptions = false
  private static let zones = TimeZone.knownTimeZoneIdentifiers.sorted()

  static func tunnelNote() -> String {
    String(localized: "So your phone reaches this Mac from anywhere, Suslik gives it a secure public address through Tailscale Funnel. You will sign in to Tailscale (free) with your Apple, Google, GitHub or Microsoft account. Tailscale passes the encrypted traffic on and cannot read it.")
  }

  static func warning() -> String {
    String(localized: "Subscription sign-in is not an officially supported way for other apps to use these plans. It may stop working without notice and counts against your plan's limits. API keys are the dependable choice.")
  }

  static func hint(_ p: AIProvider, _ problem: SetupAnswers.Problem) -> String {
    switch problem {
    case .noName: String(localized: "Enter your name.")
    case .noKey: String(localized: "Enter the API key.")
    case .badCharacters: String(localized: "A field has a character that cannot be used: a quote, $, backslash or a line break.")
    case .badLimit: String(localized: "Enter the monthly limit as a whole number of US dollars.")
    case .badTimeZone: String(localized: "Choose a time zone.")
    }
  }

  var body: some View {
    let problems = answers.problems()
    SetupScreen {
      Text("Your answers").font(.title2.weight(.semibold))
      SetupNotice(kind: .info, text: Self.tunnelNote())
      SetupCard {
        LabeledContent("Your name") { TextField("Your name", text: $answers.ownerName).labelsHidden().textFieldStyle(.roundedBorder) }
        LabeledContent("Time zone") {
          Picker("Time zone", selection: $answers.timeZone) {
            ForEach(Self.zones.contains(answers.timeZone) ? Self.zones : [answers.timeZone] + Self.zones, id: \.self) { Text($0).tag($0) }
          }.labelsHidden()
        }
      }
      SetupCard(title: String(localized: "Which AI should Suslik use?")) {
        choice(.anthropicKey, String(localized: "Anthropic API key (Claude)"))
        choice(.openaiKey, String(localized: "OpenAI API key"))
        DisclosureGroup(isExpanded: $subscriptions) {
          VStack(alignment: .leading, spacing: 10) {
            choice(.claudeSubscription, String(localized: "Claude subscription"))
            choice(.chatgptSubscription, String(localized: "ChatGPT subscription"))
          }.padding(.top, 8)
        } label: { Text("Use a subscription instead") }
        if answers.provider.isSubscription { SetupNotice(kind: .warning, text: Self.warning()) }
      }
      if !answers.provider.isSubscription { SetupCard(title: String(localized: "Keys")) {
        if answers.provider == .anthropicKey { keyField(.anthropicKey, String(localized: "Anthropic API key"), $answers.anthropicKey, .anthropic) }
        if answers.provider == .openaiKey { keyField(.openaiKey, String(localized: "OpenAI API key"), $answers.openaiKey, .openai) }
        if !answers.provider.isSubscription {
          VStack(alignment: .leading, spacing: 6) {
            Text("Your monthly spend limit at the provider (USD), so Suslik warns you before it is reached")
              .font(.callout).fixedSize(horizontal: false, vertical: true)
            TextField("Limit in USD", text: $answers.monthlyLimitUSD, prompt: Text(verbatim: "50")).textFieldStyle(.roundedBorder).frame(width: 120)
          }
        }
      } }
    } footer: {
      if let first = problems.first {
        Text(Self.hint(answers.provider, first)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
      }
      Spacer(minLength: 0)
      Button("Set Up Suslik", action: onContinue).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!problems.isEmpty)
    }
    .onAppear { subscriptions = answers.provider.isSubscription }
    .onChange(of: answers.provider) { _, p in if p.isSubscription { subscriptions = true } }
    .onChange(of: focus) { old, _ in
      if old == .anthropic { Task { await verify(.anthropicKey, answers.anthropicKey) } }
      if old == .openai { Task { await verify(.openaiKey, answers.openaiKey) } }
    }
  }

  private func choice(_ p: AIProvider, _ title: String) -> some View {
    Button { answers.provider = p } label: {
      HStack(spacing: 8) {
        Image(systemName: answers.provider == p ? "largecircle.fill.circle" : "circle")
          .foregroundStyle(answers.provider == p ? Color.accentColor : Color.secondary)
        Text(title)
        Spacer(minLength: 0)
      }.contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(answers.provider == p ? [.isSelected] : [])
  }

  private func keyField(_ p: AIProvider, _ label: String, _ text: Binding<String>, _ field: Field) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.callout)
      SecureField(label, text: text, prompt: Text(verbatim: "")).labelsHidden().textFieldStyle(.roundedBorder).focused($focus, equals: field)
        .onChange(of: text.wrappedValue) { _, _ in verdicts[p] = nil }
      switch verdicts[p] {
      case .rejected:
        Group {
          if p == .anthropicKey { Text("This key is not accepted by Anthropic.") } else { Text("This key is not accepted by OpenAI.") }
        }.font(.caption).foregroundStyle(.red)
      case .unreachable:
        Text("Could not check the key now; it will be used as typed.").font(.caption).foregroundStyle(.secondary)
      default: EmptyView()
      }
    }
  }

  private func verify(_ p: AIProvider, _ key: String) async {
    guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    let v = await KeyCheck.check(p, key: key)
    // A key edited while the check ran has its own verdict coming.
    if (p == .anthropicKey ? answers.anthropicKey : answers.openaiKey) == key { verdicts[p] = v }
  }
}
