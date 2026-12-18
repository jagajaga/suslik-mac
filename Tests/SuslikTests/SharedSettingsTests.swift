import Foundation
import SwiftUI
import Testing
import UserNotifications
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// The Settings pages both apps show (SuslikUI's SettingsSections): written once, never a page of the app's own.
@MainActor @Suite struct SharedSettingsTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  // feature: settings.notifications
  @Test func notificationAccessInPlainWords() {
    #expect(NotificationAccess(.authorized) == .on)
    #expect(NotificationAccess(.authorized, alertsOn: false) == .off, "allowed with every style off is off")
    #expect(NotificationAccess(.provisional) == .on)
    #expect(NotificationAccess(.denied) == .off)
    #expect(NotificationAccess(.notDetermined) == .notAsked)
    #expect(NotificationAccess(.notDetermined, demo: true) == .on, "the demo never asks")
  }

  // feature: settings.appearance
  @Test func theLookGivesTheWindowItsScheme() {
    #expect(AppAppearance.system.scheme == nil)
    #expect(AppAppearance.light.scheme == .light)
    #expect(AppAppearance.dark.scheme == .dark)
  }

  // feature: settings.devices
  @Test func aDeviceSaysWhenAndHow() {
    let d = DeviceInfo(id: 1, name: "Pixel 9 Pro", method: "passkey", createdAt: 0, lastSeenAt: nil)
    #expect(DevicesSections.detail(d).contains("with a passkey"))
    #expect(DevicesSections.icon(d) == "iphone")
    #expect(DevicesSections.icon(DeviceInfo(id: 2, name: "Mac · MacBook Pro")) == "laptopcomputer")
  }

  /// Passkeys, devices, Connect a Device, notifications, storage, the Telegram mirror, the look and diagnostics are
  /// SuslikUI's on both apps: neither app defines its own again (the Mac's Settings window and the iPhone's pages only
  /// put them in place).
  // feature: auth.passkeys, auth.pair.show_code, settings.storage, settings.telegram_mirror, settings.diagnostics, settings.time_zone
  @Test func bothAppsUseTheSharedPages() throws {
    let mac = try String(contentsOf: Self.root.appendingPathComponent("Sources/Suslik/SettingsView.swift"), encoding: .utf8)
    let phone = try String(contentsOf: Self.root.appendingPathComponent("iOS/App/SettingsScreen.swift"), encoding: .utf8)
    for use in ["PasskeysSection(", "DevicesSections(", "StorageSettings(", "TelegramMirrorSection(", "NotificationSettingsPage(", "DiagnosticsSections(", "TimeZoneRow("] {
      #expect(mac.contains(use), "the Mac's Settings no longer uses \(use)")
    }
    for use in ["PasskeysSection(", "DevicesSections(", "StorageSettings(", "TelegramMirrorSection(", "AppearanceLookSection(", "TimeZoneRow("] {
      #expect(phone.contains(use), "the iPhone's Settings no longer uses \(use)")
    }
    for own in ["backend.passkeys()", "backend.devices()", "CacheInfo.clear", "setTelegramMirror", "mintPairCode", "setTimeZone", "timeZone()"] {
      #expect(!mac.contains(own) && !phone.contains(own), "a Settings page calls \(own) itself instead of the shared section")
    }
  }
}
