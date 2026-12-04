import Testing
@testable import SuslikKit

/// The live answers read without their "[mm:ss]" marks on the Mac and the iPhone alike (the iPhone showed them raw,
/// 2026-12-04); the quotes under the answer show those moments. feature: live.session
@Suite struct LiveCitationsTests {
  @Test func theMarksGoWithTheSpaceBeforeThem() {
    #expect(LiveCitations.plain("The pilot is $40k [00:05], payment upfront [1:00:30].") == "The pilot is $40k, payment upfront.")
    #expect(LiveCitations.plain("So far: ships on the twelfth [00:04], budget stays [00:14].") == "So far: ships on the twelfth, budget stays.")
    #expect(LiveCitations.plain("• Ann asked for the price [12:34]\n• Bob signs [02:10]") == "• Ann asked for the price\n• Bob signs")
  }

  /// What only looks like a mark stays: other brackets, a time without brackets.
  @Test func otherTextStays() {
    #expect(LiveCitations.plain("Meet at 10:30 [room 4] [a:bc]") == "Meet at 10:30 [room 4] [a:bc]")
  }
}
