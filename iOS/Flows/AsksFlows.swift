// SPDX-License-Identifier: GPL-2.0-or-later
import XCTest

/// Asks on the iPhone, tapped as he taps them, on the demo server: Send, Undo from the card's ⋯, and Send again on the
/// card that came back. A picture of every step goes to `FLOWS_SHOTS` (`scripts/ios-flows.sh`).
/// feature: asks.decide, asks.undo
final class AsksFlows: XCTestCase {
  private let env = ProcessInfo.processInfo.environment
  private var app: XCUIApplication!

  /// A picture of the screen as it is now.
  @MainActor private func shot(_ step: String) {
    let png = XCUIScreen.main.screenshot().pngRepresentation
    if let dir = env["FLOWS_SHOTS"] {
      try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["FLOWS_NAME"] ?? "phone")-asks-\(step).png"))
    }
    let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    a.name = step
    a.lifetime = .keepAlways
    add(a)
  }

  /// [e] scrolled into view, as his thumb does, then returned.
  @MainActor @discardableResult private func reach(_ e: XCUIElement, _ what: String) -> XCUIElement {
    _ = e.waitForExistence(timeout: 10)
    var tries = 0
    while !(e.exists && e.isHittable) && tries < 16 { app.swipeUp(velocity: .slow); tries += 1 }
    if !(e.exists && e.isHittable) { shot("x-\(what)") }
    XCTAssertTrue(e.exists && e.isHittable, "\(what) is there and can be tapped")
    return e
  }

  @MainActor private func waits(_ what: String, _ ok: @escaping () -> Bool) {
    let e = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in ok() }, object: nil)
    let done = XCTWaiter().wait(for: [e], timeout: 20) == .completed
    if !done { shot("x-\(what)") }
    XCTAssertTrue(done, what)
  }

  @MainActor func testSendUndoSendAgain() {
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", "asks", "-appearance", env["FLOWS_LOOK"] ?? "light", "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
    app.launch()
    let send = app.buttons.matching(NSPredicate(format: "label == 'Send' OR label ENDSWITH ', Send'"))
    let willSend = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Will send'"))
    let first = reach(send.firstMatch, "Send")
    let before = send.count
    shot("1-open")
    first.tap()
    waits("the card says when its answer goes") { willSend.count == 1 && send.count == before - 1 }
    shot("2-sent")
    // the ⋯ of that card: the first one under its line
    let line = willSend.firstMatch.frame.maxY
    let more = app.buttons.matching(NSPredicate(format: "label == 'More'")).allElementsBoundByIndex.filter { $0.frame.minY > line - 4 }.min { $0.frame.minY < $1.frame.minY }
    XCTAssertNotNil(more, "the card has its ⋯")
    reach(more!, "the card's ⋯").tap()
    let undo = app.buttons["Undo"]
    XCTAssertTrue(undo.waitForExistence(timeout: 10), "Undo is in it")
    shot("3-menu")
    undo.tap()
    waits("the card came back") { willSend.count == 0 && send.count == before }
    shot("4-came-back")
    let again = reach(send.firstMatch, "Send on the card that came back")
    for other in ["Edit", "Decline"] { XCTAssertTrue(app.buttons[other].firstMatch.exists, "\(other) beside it") }
    again.tap()
    waits("sent again") { willSend.count == 1 && send.count == before - 1 }
    shot("5-sent-again")
  }

  /// A sheet whose button is at its bottom (its title has no room beside it): with the keyboard open the button is above
  /// the keys and the field above the button.
  @MainActor func testTheSheetsButtonStaysAboveTheKeyboard() {
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", "asks-refused", "-appearance", env["FLOWS_LOOK"] ?? "light", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                           "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL"]
    app.launch()
    let field = app.textFields.matching(NSPredicate(format: "value CONTAINS 'example.net'")).firstMatch, review = app.buttons["Посмотреть"]
    XCTAssertTrue(field.waitForExistence(timeout: 20) && review.waitForExistence(timeout: 10), "his own answer is open")
    shot("6-own")
    field.tap()
    let keys = app.keyboards.firstMatch
    waits("the keyboard") { keys.exists && keys.frame.height > 150 }
    sleep(1)
    shot("7-own-keyboard")
    XCTAssertGreaterThan(review.frame.minY, field.frame.minY, "the button is under the field")
    XCTAssertLessThanOrEqual(review.frame.maxY, keys.frame.minY + 1, "the button is above the keys")
    let bar = app.navigationBars["Написать самому"]
    XCTAssertTrue(field.frame.minY >= bar.frame.maxY - 1 && field.frame.maxY <= review.frame.minY + 1, "the whole field is in view: \(field.frame) between \(bar.frame) and \(review.frame)")
    XCTAssertTrue(review.isHittable)
  }
}
