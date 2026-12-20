import CirclesCore
import SuslikKit
import SwiftUI

// feature: circles.settings
// His name and his home time zone, without which no answer is drafted: the last step of the first set-up, a row each in
// Settings ▸ Circles, and a row each at the top of Asks while one is missing, all with the same fields.

/// The fields for [needs]. His account's name is in its field to start with, this device's zone is a button: nothing is
/// taken before he saves and confirms it.
struct AnswerNeedFields: View {
  @Bindable var model: CirclesModel
  let needs: [AnswerNeed]
  @Binding var name: String
  @Binding var zone: String?
  @State private var search = ""

  var body: some View {
    ForEach(needs) { n in
      VStack(alignment: .leading, spacing: 8) {
        // one alone is named by the sheet's title
        if needs.count > 1 { Text(model.needTitle(n)).font(.headline).contrastProbe("need title") }
        switch n {
        case .name:
          TextField(model.needTitle(n), text: $name).textFieldStyle(.roundedBorder).autocorrectionDisabled().labelsHidden()
        case .zone:
          if let zone {
            Label { Text(model.zoneChange(zone)).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "checkmark") }
              .font(.body.weight(.medium)).contrastProbe("home zone")
          } else {
            ContourIntro(text: model.needLine(n))
          }
          TextField(model.needTitle(n), text: $search, prompt: Text(model.zoneName(model.deviceZone ?? "Europe/Berlin"))).textFieldStyle(.roundedBorder).autocorrectionDisabled().labelsHidden()
          #if os(iOS)
            .textInputAutocapitalization(.words)
          #endif
          FlowRow {
            ForEach(found, id: \.self) { z in
              Button(model.zoneName(z)) { (zone, search) = (z, "") }.buttonStyle(.bordered)
            }
          }
        }
      }
    }
    .onAppear {
      if name.isEmpty { name = model.ledger.ownerName ?? model.accountName }
      zone = zone ?? model.ledger.home?.tz
    }
  }

  /// What he typed finds, or this device's own zone while he typed nothing.
  private var found: [String] {
    (search.trimmingCharacters(in: .whitespaces).isEmpty ? model.deviceZone.map { [$0] } ?? [] : model.zones(matching: search)).filter { $0 != zone }
  }
}

/// [needs] with one Save and one confirmation: both in the first set-up, one from its own row.
struct AnswerNeedSheet: View {
  @Bindable var model: CirclesModel
  let needs: [AnswerNeed]
  /// The set-up's step, which he may leave for later.
  var step = false
  let close: () -> Void
  @State private var name = ""
  @State private var zone: String?
  @State private var working = false
  @State private var problem: String?

  var body: some View {
    SecretsSheet(title: needs.count == 1 ? model.needTitle(needs[0]) : needs.map(model.needTitle).joined(separator: " · "), action: model.word("save"), canAct: canAct, act: act,
                 closeTitle: step ? model.word("later") : model.word("cancel"), close: close) {
      AnswerNeedFields(model: model, needs: needs, name: $name, zone: $zone)
      if let problem { Text(problem).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true) }
    }
    .sheetWidth(460)
  }

  private var newName: String? { needs.contains(.name) ? CirclesModel.nameToSign(name) : nil }
  private var newZone: String? { needs.contains(.zone) ? zone : nil }

  /// Every field filled in, and something other than what is signed.
  private var canAct: Bool {
    guard model.canApprove, !working, needs.allSatisfy({ $0 == .name ? newName != nil : newZone != nil }) else { return false }
    return newName.map { $0 != model.ledger.ownerName } ?? false || newZone.map { $0 != model.ledger.home?.tz } ?? false
  }

  private func act() {
    working = true
    problem = nil
    Task {
      if await model.setAnswerNeeds(name: newName, zone: newZone) { close() } else { problem = model.notice?.text }
      working = false
    }
  }
}

/// At the top of Asks: a row for each of the two that is missing, which opens its sheet.
struct AnswerNeedRows: View {
  @Bindable var model: CirclesModel
  let open: (AnswerNeed) -> Void

  var body: some View {
    let needs = model.canApprove ? model.answerNeeds : []
    if !needs.isEmpty {
      MemoryRows(needs, tap: open) { n in
        MemoryRow(symbol: CirclesPlace.symbol(n.rawValue), tint: MemoryRow.amber, title: model.needTitle(n), detail: model.needLine(n), opens: true,
                  probe: "asks need \(n.rawValue)")
      }
    }
  }
}
