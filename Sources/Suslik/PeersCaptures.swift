import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: peers.pair, peers.verify, peers.ask, peers.remove, peers.revoke
extension Screenshots {
  /// `--captures peers`: Settings ▸ Connected Susliks at the settings window's width and a wide one (the list before
  /// and after this Mac keeps the revocation, Dana's verified page, Marco's unverified one), Dana's person page with
  /// her Suslik, and each sheet in a window of its own, in the run's look. Every name and host is the demo's invented one.
  static func capturePeers(model: AppModel, into dir: String, look: String, appearance: NSAppearance?) async {
    guard let store = model.store else { log("peers: no store"); return }
    let scheme: ColorScheme = look == "dark" ? .dark : .light
    let peers = store.peers
    await store.circles.loadState()
    await peers.load()
    log("peers: available=\(String(describing: peers.available)) peers=\(peers.peers.count) cards=\(peers.cards.count)")
    func page(_ name: String, sizes: [CGSize], _ view: some View) async {
      let sw = NSWindow(contentRect: NSRect(x: 160, y: 120, width: 640, height: 640), styleMask: [.titled, .closable, .resizable],
                        backing: .buffered, defer: false)
      sw.appearance = appearance
      sw.title = "Connected Susliks"
      let probe = ContrastProbe()
      sw.contentView = NSHostingView(rootView: view.environment(\.contrastProbe, probe).preferredColorScheme(scheme))
      sw.makeKeyAndOrderFront(nil)
      for size in sizes {
        sw.setContentSize(size)
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        let file = "\(name)-\(look)-\(Int(size.width))x\(Int(size.height))"
        await capture(to: "\(dir)/\(file).png", target: sw)
        probe.measure("\(dir)/\(file).png", window: sw, as: file)
      }
      sw.orderOut(nil)
    }
    let sizes = [CGSize(width: 640, height: 720), CGSize(width: 960, height: 900)]
    await page("71-peers", sizes: sizes, PeersSettingsTab(store: store))
    await peers.keepRevocation()
    log("peers: revocation kept=\(peers.revocationKept)")
    await page("72-peers-kept", sizes: sizes, PeersSettingsTab(store: store))
    await page("73-peer-verified", sizes: sizes, PeersSettingsTab(store: store, route: .peer(DemoPeersShown.dana)))
    await page("74-peer-unverified", sizes: sizes, PeersSettingsTab(store: store, route: .peer(DemoPeersShown.marco)))
    await page("75-person-their-suslik", sizes: sizes, ScrollView {
      CirclesPlace(model: store.circles, route: .person("pe_DANAAAAA"), contourName: { _ in nil }, open: { _ in }, back: {})
        .environment(peers).padding(20)
    })
    // Each sheet as a sheet looks: no title bar over it.
    for (name, view) in PeersSheetCaptures.all(peers) {
      let win = NSWindow(contentRect: NSRect(x: 220, y: 160, width: 460, height: 300), styleMask: [.titled, .fullSizeContentView],
                         backing: .buffered, defer: false)
      win.titlebarAppearsTransparent = true
      win.titleVisibility = .hidden
      for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { win.standardWindowButton(b)?.isHidden = true }
      win.appearance = appearance
      let probe = ContrastProbe()
      let host = NSHostingView(rootView: view.environment(\.contrastProbe, probe).preferredColorScheme(scheme))
      host.safeAreaRegions = []
      win.contentView = host
      win.makeKeyAndOrderFront(nil)
      try? await Task.sleep(nanoseconds: 2_500_000_000)
      if let v = win.contentView { win.setContentSize(v.fittingSize) }
      try? await Task.sleep(nanoseconds: 400_000_000)
      let file = "76-peers-sheet-\(name)-\(look)"
      await capture(to: "\(dir)/\(file).png", target: win)
      probe.measure("\(dir)/\(file).png", window: win, as: file)
      win.orderOut(nil)
    }
  }
}
