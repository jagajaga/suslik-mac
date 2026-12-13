import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// People on the iPhone, on the demo backend.
@MainActor @Suite struct PeoplePhoneTests {
  // feature: people.rename
  /// The person page's Edit sheet (the shared PersonEditor): a new name is sent trimmed, an unchanged or blank one is
  /// not sent at all, and an alias is added and removed at once; the page then shows the card the server answered.
  @Test func renameAndAliases() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let card = try await demo.personCard("p_marcus")
    #expect(card.registryId == "p_marcus", "the Edit button shows for a registry person")
    #expect(card.aliases == ["Mark"])

    #expect(PersonEdit.rename(card, to: "  \(card.name) ") == nil, "unchanged: Save only closes")
    #expect(PersonEdit.rename(card, to: "   ") == nil, "blank: never sent")
    let new = try #require(PersonEdit.rename(card, to: "  Marcus F. "))
    #expect(new == "Marcus F.")

    let renamed = try await demo.renamePerson("p_marcus", name: new)
    #expect(renamed.name == "Marcus F.")
    #expect(try await demo.personCard("p_marcus").name == "Marcus F.", "the page loaded again has the new name")

    let added = try await demo.setAlias("p_marcus", try #require(PersonEdit.clean(" Marc ")), remove: false)
    #expect(added.aliases.contains("Marc"))
    let removed = try await demo.setAlias("p_marcus", "Mark", remove: true)
    #expect(!removed.aliases.contains("Mark"))
    #expect(removed.aliases.contains("Marc"))

    // A voice that is nobody in the registry yet has nothing to rename: no Edit button.
    #expect(PersonCard(id: "v_jan", name: "Voice 7").registryId == nil)
  }
}
