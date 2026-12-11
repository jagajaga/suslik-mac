// SPDX-License-Identifier: GPL-2.0-or-later
import XCTest

/// Tidy Chats Now on the iPhone, tapped as he taps it, on the demo server: the chat list's ⋯ menu, the sheet with the
/// chats Suslik would archive (Keep turned on for one: "Archive N" counts one less), Archive closing it at once with
/// "Archived N chats" and Undo; then Settings ▸ Chats ▸ Auto-archive. A picture of every step goes to `FLOWS_SHOTS`
/// (`scripts/ios-flows.sh`), named `<FLOWS_NAME>-<flow>-<step>.png`. feature: chats.tidy_now, chats.auto_archive_level
final class TidyNowFlows: XCTestCase {
  private let env = ProcessInfo.processInfo.environment
  private var app: XCUIApplication!

  @MainActor private func launch(_ screen: String) {
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", screen, "-appearance", env["FLOWS_LOOK"] ?? "light"]
    app.launch()
  }

  @MainActor private func shot(_ flow: String, _ step: String) {
    let png = XCUIScreen.main.screenshot().pngRepresentation
    if let dir = env["FLOWS_SHOTS"] {
      try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["FLOWS_NAME"] ?? "phone")-\(flow)-\(step).png"))
    }
    let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    a.name = "\(flow)-\(step)"
    a.lifetime = .keepAlways
    add(a)
  }

  @MainActor func testTidyFromTheMenuKeepArchiveUndo() {
    launch("chats")
    let menu = app.buttons["chat-list-menu"]
    XCTAssertTrue(menu.waitForExistence(timeout: 20), "the chat list's ⋯ menu")
    menu.tap()
    let item = app.buttons["Tidy Chats Now"]
    XCTAssertTrue(item.waitForExistence(timeout: 5), "Tidy Chats Now in it")
    shot("tidy", "1-menu")
    item.tap()
    // The demo's Normal level: five chats, the reference one first.
    XCTAssertTrue(app.staticTexts["Archive 5 chats?"].waitForExistence(timeout: 10), "the sheet, titled with what it archives")
    XCTAssertTrue(app.staticTexts["Reference"].exists || app.otherElements["reference-mark"].exists, "the reference chat is marked")
    let archive = app.buttons["Archive 5"]
    XCTAssertTrue(archive.exists, "Archive 5 before any Keep")
    shot("tidy", "2-sheet")
    let keep = app.switches["Keep Week plan"]
    XCTAssertTrue(keep.exists, "Keep on the week plan's row")
    // On the switch itself (the right end of the control), as a thumb would.
    // A cold simulator may still be settling the sheet's appearance: one more tap if the first did not land.
    keep.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    if !app.buttons["Archive 4"].waitForExistence(timeout: 3), app.buttons["Archive 5"].exists {
      keep.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
    }
    XCTAssertTrue(app.buttons["Archive 4"].waitForExistence(timeout: 3), "Archive counts one less once a chat is kept")
    XCTAssertTrue(app.staticTexts["Archive 4 chats?"].exists, "and the title with it")
    shot("tidy", "3-kept")
    app.buttons["Archive 4"].tap()
    XCTAssertTrue(app.staticTexts["Archived 4 chats"].waitForExistence(timeout: 3), "the notice with Undo at once")
    XCTAssertFalse(app.staticTexts["Archive 4 chats?"].exists, "the sheet closed")
    shot("tidy", "4-archived")
    app.buttons["Undo"].tap()
    XCTAssertTrue(app.staticTexts["Archived 4 chats"].waitForNonExistence(timeout: 3), "Undo takes the notice away")
    // The archiving stops and leaves no run behind: no "Archived …" note with its own Undo.
    XCTAssertTrue(app.staticTexts["Archiving 4 chats…"].waitForNonExistence(timeout: 10), "the archiving stopped")
    let note = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Archived '")).firstMatch
    XCTAssertFalse(note.waitForExistence(timeout: 3), "nothing stayed archived: \(note.exists ? note.label : "")")
    shot("tidy", "5-undone")
  }

  @MainActor func testAutoArchiveLevel() {
    launch("settings-chats")
    XCTAssertTrue(app.staticTexts["Auto-archive"].waitForExistence(timeout: 20) || app.staticTexts["AUTO-ARCHIVE"].exists, "the section")
    XCTAssertTrue(app.staticTexts["Gentle"].exists && app.staticTexts["Normal"].exists && app.staticTexts["Aggressive"].exists, "the three levels")
    shot("level", "1-normal")
    app.staticTexts["Aggressive"].tap()
    let picked = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Aggressive'")).firstMatch
    XCTAssertTrue(picked.waitForExistence(timeout: 3) && picked.isSelected, "Aggressive is picked")
    shot("level", "2-aggressive")
  }
}
