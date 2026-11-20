import AppKit

/// `--capture-display` (with `--screenshot DIR`): a Retina display of the app's own for its capture run, gone when the
/// app quits. CI's Mac (suslik-mac) has no monitor: its screen session runs on a 1920x1080 stand-in at 1x, so pictures
/// taken there would be half the pixels of a MacBook's. This display is 1920x1200 points at 2x, the window is put on it,
/// and the pictures are 2x as on the owner's Mac. CoreGraphics' virtual display (CGVirtualDisplay, what display tools
/// use) is not public API: reached through the Objective-C runtime, and when it is missing the run goes on at the main
/// screen's scale (the log says which).
@MainActor
enum CaptureDisplay {
  private static var display: NSObject?
  static let name = "Suslik captures"

  /// The display's screen, once AppKit has it.
  static var screen: NSScreen? { NSScreen.screens.first { $0.localizedName == name } }

  /// Makes the display; false when the system does not offer it.
  @discardableResult
  static func start(width: Int = 1920, height: Int = 1200) -> Bool {
    guard display == nil else { return true }
    guard let Descriptor = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
          let Display = NSClassFromString("CGVirtualDisplay") as? NSObject.Type,
          let Settings = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
          let Mode = NSClassFromString("CGVirtualDisplayMode") as? NSObject.Type else { return false }
    let d = Descriptor.init()
    d.setValue(name, forKey: "name")
    d.setValue(UInt32(width * 2), forKey: "maxPixelsWide")
    d.setValue(UInt32(height * 2), forKey: "maxPixelsHigh")
    // A 15-inch panel's size: AppKit takes the mode's 2x from the settings, this only names a plausible screen.
    d.setValue(CGSize(width: 331, height: 207), forKey: "sizeInMillimeters")
    d.setValue(UInt32(0x5355), forKey: "vendorID")
    d.setValue(UInt32(0x4c4b), forKey: "productID")
    d.setValue(UInt32(1), forKey: "serialNum")
    d.setValue(DispatchQueue.main, forKey: "queue")

    typealias InitDisplay = @convention(c) (AnyObject, Selector, AnyObject) -> Unmanaged<NSObject>?
    let initDisplay = NSSelectorFromString("initWithDescriptor:")
    guard let blank = Display.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
          let f = blank.method(for: initDisplay),
          let made = unsafeBitCast(f, to: InitDisplay.self)(blank, initDisplay, d)?.takeRetainedValue() else { return false }

    typealias InitMode = @convention(c) (AnyObject, Selector, UInt32, UInt32, Double) -> Unmanaged<NSObject>?
    let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
    guard let blankMode = Mode.perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() as? NSObject,
          let g = blankMode.method(for: initMode),
          let mode = unsafeBitCast(g, to: InitMode.self)(blankMode, initMode, UInt32(width), UInt32(height), 60)?.takeRetainedValue() else { return false }
    let s = Settings.init()
    s.setValue(UInt32(1), forKey: "hiDPI")
    s.setValue([mode], forKey: "modes")
    typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
    let apply = NSSelectorFromString("applySettings:")
    guard let a = made.method(for: apply), unsafeBitCast(a, to: Apply.self)(made, apply, s) else { return false }
    display = made
    return true
  }
}
