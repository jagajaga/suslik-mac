import SwiftUI
import SuslikKit
import SuslikUI
import UserNotifications

// feature: settings.notifications
// iOS only: the shared Notifications page (NotificationSettingsPage) fed with the iPhone's own state: whether it may
// show notifications and whether the server sends it Apple push (the Mac's is fed from its Notifier, with its own
// reply text and sound options; the iPhone's notification words are fixed by the server's push).
struct PushNotificationsPage: View {
  @State private var access: NotificationAccess = .unknown
  private static var pushAvailable: Bool {
    PhonePush.supportsPush && (AppRun.demo || PhonePush.shared.serverSendsApplePush)
  }
  @State private var push: Bool? = Self.pushAvailable

  var body: some View {
    NotificationSettingsPage(access: access, push: push, openSystem: {
      if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
    }, refresh: {
      push = Self.pushAvailable
      access = NotificationAccess(await PhoneDiagnostics.notifications().status, demo: AppRun.demo)
      await PhonePush.shared.refresh()
      push = Self.pushAvailable
    }) { EmptyView() }
  }
}

// feature: settings.diagnostics
/// What this iPhone tells the server about itself (version, system, notifications, push), on sign-in and whenever the
/// app comes to the front and it changed (SuslikKit's DiagnosticsSender, as the Mac and the Android app do).
@MainActor
enum PhoneDiagnostics {
  static var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev" }
  static var appBuild: Int? { (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap { Int($0) } }

  /// What the demo shows for this iPhone: an invented model and system, so a picture names no real hardware.
  static let demoModel = "iPhone17,1 · iOS 26.2"

  static var model: String {
    if AppRun.demo { return demoModel }
    var info = utsname()
    uname(&info)
    let hw = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "\(hw.isEmpty ? "iPhone" : hw) · iOS \(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
  }

  /// Whether this iPhone may show notifications, and banners or alerts with them. The demo's are allowed (it never
  /// asks), so its pictures do not depend on the simulator's state.
  static func notifications() async -> (status: UNAuthorizationStatus, alerts: Bool) {
    if AppRun.demo { return (.authorized, true) }
    // The completion handler's plain values, not the settings object, cross back to the main actor.
    return await withCheckedContinuation { c in
      UNUserNotificationCenter.current().getNotificationSettings { s in c.resume(returning: (s.authorizationStatus, s.alertSetting == .enabled)) }
    }
  }

  static func current() async -> Diagnostics {
    let s = await notifications()
    let allowed = s.status == .authorized || s.status == .provisional || s.status == .ephemeral
    var d = Diagnostics(appVersionName: appVersion, appVersionCode: appBuild, model: model, notificationsPermission: allowed,
                        notificationsEnabled: allowed && s.alerts, backgroundConnection: false,
                        files: ["platform": .string("iOS"), "cacheBytes": .number(Double(await CacheInfo.size()))])
    d.pushActive = PhonePush.shared.registered
    return d
  }

  static func report(_ store: Store?) { DiagnosticsSender.report(to: store?.backend) { await current() } }
}

// feature: settings.diagnostics
// iOS only: the shared Diagnostics sections (DiagnosticsSections) with the iPhone's report: replies reach it by push
// when the app is closed (the Mac's come over its live connection).
struct DiagnosticsPage: View {
  let store: Store
  @State private var report: Diagnostics?

  var body: some View {
    Form {
      DiagnosticsSections(version: PhoneDiagnostics.appVersion, device: (String(localized: "iPhone"), PhoneDiagnostics.model), report: report,
                          replies: replies) {
        let d = await PhoneDiagnostics.current()
        report = d
        try await DiagnosticsSender.sendNow(d, to: store.backend)
      }
    }
    .task { report = await PhoneDiagnostics.current() }
  }

  private var replies: String {
    if report?.pushActive == true { return String(localized: "By push, also when Suslik is closed") }
    return store.live ? String(localized: "While Suslik is open, connected now") : String(localized: "While Suslik is open, not connected now")
  }
}
