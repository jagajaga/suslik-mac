// SPDX-License-Identifier: GPL-2.0-or-later
import XCTest

/// A drawing in an answer on the iPhone, tapped as he taps it, on the demo server: it opens full screen, zooms and
/// closes, and a long press offers its picture. A picture of every step goes to `FLOWS_SHOTS` (`scripts/ios-flows.sh`),
/// named `<FLOWS_NAME>-<flow>-<step>.png`. feature: chat.markdown
final class DrawingFlows: XCTestCase {
  private let env = ProcessInfo.processInfo.environment

  @MainActor private func shot(_ step: String) {
    let png = XCUIScreen.main.screenshot().pngRepresentation
    if let dir = env["FLOWS_SHOTS"] {
      try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(env["FLOWS_NAME"] ?? "phone")-drawing-\(step).png"))
    }
    let a = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    a.name = "drawing-\(step)"
    a.lifetime = .keepAlways
    add(a)
  }

  @MainActor func testOpensZoomsAndOffersItsPicture() {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "me.jagajaga.suslik.ios")
    app.launchArguments = ["-demo", "-screen", "reply-drawing", "-appearance", env["FLOWS_LOOK"] ?? "light"]
    app.launch()
    // Read aloud as its title, then its words.
    let drawing = app.images.matching(NSPredicate(format: "label BEGINSWITH 'The boat, ready for the weekend. 84'")).firstMatch
    XCTAssertTrue(drawing.waitForExistence(timeout: 20), "the drawing in the answer, by its title")
    XCTAssertTrue(drawing.label.contains("12.8 V"), "and its words: \(drawing.label)")
    drawing.tap()
    let done = app.buttons["Done"]
    XCTAssertTrue(done.waitForExistence(timeout: 10), "a tap opens it full screen")
    shot("1-open")
    app.windows.firstMatch.pinch(withScale: 2.5, velocity: 2)
    shot("2-zoomed")
    done.tap()
    XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Done closes it")
    drawing.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["Copy Picture"].waitForExistence(timeout: 5), "a long press offers its picture")
    shot("3-menu")
  }
}
