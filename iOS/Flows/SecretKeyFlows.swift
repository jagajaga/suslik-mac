// SPDX-License-Identifier: GPL-2.0-or-later
import XCTest

/// The iPhone's "Set the … key" buttons, tapped as he taps them, on the demo server: each opens that key's page
/// (SecretKeyScreen) over Connections, from a row of Your Connectors, from a row of Add a Service, and from inside a
/// service's sheet in Add a Service (both sheets close first). A picture of every step goes to `FLOWS_SHOTS`
/// (`scripts/ios-flows.sh`: two iPhones, light and dark), named `<FLOWS_NAME>-<flow>-<step>.png`.
/// feature: secrets.keys, connect.extensions
final class SecretKeyFlows: XCTestCase {
  private let env = ProcessInfo.processInfo.environment
  private var app: XCUIApplication!

  /// The demo, on Connections, in the look of this run.
  @MainActor private func launch() {
    continueAfterFailure = false
    // The app as ios-flows.sh installed it (its bundle id: the test target names no app of its own).
    app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", "connections", "-appearance", env["FLOWS_LOOK"] ?? "light"]
    app.launch()
    XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 20), "Connections opens")
  }

  @MainActor func testCopyCodexCode() {
    continueAfterFailure = false
    app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", "connections-ext-ai-code", "-appearance", env["FLOWS_LOOK"] ?? "light"]
    app.launch()
    let copy = app.buttons["Copy code"]
    XCTAssertTrue(copy.waitForExistence(timeout: 40))
    shot("codex", "1-code")
    XCTAssertTrue(copy.isHittable)
    copy.tap()
    XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5))
  }

  /// A picture of the screen as it is now.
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

  /// [e] scrolled into view (the list or the sheet under it scrolled up, as his thumb does), then returned.
  @MainActor @discardableResult private func reach(_ e: XCUIElement, in scroller: XCUIElement? = nil, _ what: String) -> XCUIElement {
    _ = e.waitForExistence(timeout: 5)
    var tries = 0
    while !(e.exists && e.isHittable) && tries < 16 { (scroller ?? app).swipeUp(velocity: .slow); tries += 1 }
    XCTAssertTrue(e.exists && e.isHittable, "\(what) is there and can be tapped")
    return e
  }

  /// The key's own page is on screen, over Connections, with no sheet left above it.
  @MainActor private func keyPageIsShown(_ flow: String, _ key: String) {
    let field = app.secureTextFields.firstMatch
    let there = field.waitForExistence(timeout: 15)
    if !there { shot(flow, "x-after-tap") }
    XCTAssertTrue(there, "\(flow): the key's page, with its field")
    XCTAssertTrue(app.navigationBars[key].exists, "\(flow): the page of the key tapped, \(key)")
    XCTAssertTrue(app.buttons["Save"].exists, "\(flow): and Save")
    XCTAssertFalse(app.navigationBars["Add a Service"].exists, "\(flow): Add a Service has closed")
    XCTAssertTrue(app.navigationBars.buttons["Connections"].exists, "\(flow): back goes to Connections")
  }

  /// A row of Your Connectors: its Set button opens the key's page; a value saved there connects it.
  @MainActor func testFromYourConnectors() {
    launch()
    shot("connections", "1-list")
    let set = reach(app.buttons["Set the SerpApi key…"], "Your Connectors' Set button")
    shot("connections", "2-button")
    set.tap()
    keyPageIsShown("connections", "SerpApi key")
    shot("connections", "3-key-page")
    app.secureTextFields.firstMatch.tap()
    app.secureTextFields.firstMatch.typeText("demo-not-a-real-key-0042")
    shot("connections", "4-typed")
    app.buttons["Save"].tap()
    sleep(2)
    shot("connections", "5-saved")
    app.navigationBars.buttons["Connections"].tap()
    XCTAssertTrue(app.navigationBars["Connections"].waitForExistence(timeout: 10))
    sleep(2)
    shot("connections", "6-back")
  }

  /// Add a Service, a service's sheet, its Set button: both sheets close and the key's page opens.
  @MainActor func testFromAServicesSheet() {
    launch()
    reach(app.buttons["Add a Service…"], "Add a Service…").tap()
    XCTAssertTrue(app.navigationBars["Add a Service"].waitForExistence(timeout: 10), "Add a Service opens")
    shot("sheet", "1-catalog")
    // The Details… on the Fireflies row: the one beside its title.
    let title = reach(app.staticTexts["Fireflies"], "the Fireflies row")
    let details = app.buttons.matching(NSPredicate(format: "label == %@", "Details…")).allElementsBoundByIndex
      .min { abs($0.frame.midY - title.frame.midY) < abs($1.frame.midY - title.frame.midY) }
    XCTAssertNotNil(details, "its Details…")
    details?.tap()
    XCTAssertTrue(app.navigationBars["Fireflies"].waitForExistence(timeout: 10), "its sheet opens")
    sleep(1)
    // Add a Service's row under the sheet has a button of the same name: the sheet's is the one that can be tapped.
    let named = app.buttons.matching(NSPredicate(format: "label == %@", "Set the Fireflies API key…"))
    var set = named.allElementsBoundByIndex.first { $0.isHittable }
    var tries = 0
    while set == nil && tries < 8 { app.swipeUp(velocity: .slow); tries += 1; set = named.allElementsBoundByIndex.first { $0.isHittable } }
    shot("sheet", "2-service")
    guard let set else { return XCTFail("the sheet's Set button can be tapped") }
    set.tap()
    keyPageIsShown("sheet", "Fireflies API key")
    sleep(1)
    shot("sheet", "3-key-page")
  }

  /// Add a Service's own row: its Set button closes Add a Service and opens the key's page.
  @MainActor func testFromAServicesRow() {
    launch()
    reach(app.buttons["Add a Service…"], "Add a Service…").tap()
    XCTAssertTrue(app.navigationBars["Add a Service"].waitForExistence(timeout: 10), "Add a Service opens")
    let set = reach(app.buttons["Set the Fireflies API key…"], "the row's Set button")
    shot("row", "1-catalog")
    set.tap()
    keyPageIsShown("row", "Fireflies API key")
    sleep(1)
    shot("row", "2-key-page")
  }
}
