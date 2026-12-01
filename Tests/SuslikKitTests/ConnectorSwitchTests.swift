import Foundation
import Testing
@testable import SuslikKit

/// A server-drawn connector row's switches (feature: connect.modules): `settings[]` read from the row, a switch turned
/// with `PUT api/v1/connect/ext/:id {settings}`, and put back with the server's words when it refuses.
@MainActor @Suite(.serialized) struct ConnectorSwitchTests {
  @Test func readsTheSwitches() throws {
    let c = try MoreConnector.parse(Data(#"""
      {"id":"google-assistant","title":"Gmail and Calendar for the assistant","kind":"form","state":"connected","settings":[
        {"key":"GOOGLE_MAIL_TOOL","label":"Read and sort my mail","type":"switch","value":"true"},
        {"key":"GOOGLE_ACTIONS_SEND","label":"Send a draft","type":"switch","value":"false"},
        {"key":"SOME_PATH","label":"A path","type":"text","value":"/x"},
        {"label":"no key","type":"switch","value":"true"}]}
      """#.utf8))
    #expect(c.settings.map(\.key) == ["GOOGLE_MAIL_TOOL", "GOOGLE_ACTIONS_SEND", "SOME_PATH"])
    #expect(c.switches.map(\.key) == ["GOOGLE_MAIL_TOOL", "GOOGLE_ACTIONS_SEND"] && c.switches.map(\.on) == [true, false])
    #expect(try MoreConnector.parse(Data(#"{"id":"old"}"#.utf8)).settings.isEmpty, "an older server's row has none")
  }

  static func model() async -> (ConnectionsModel, DemoBackend) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoGoogleAssistant()
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return (m, demo)
  }

  static func value(_ m: ConnectionsModel, _ key: String) -> Bool? {
    m.connector("google-assistant")?.settings.first { $0.key == key }?.on
  }

  @Test func aSwitchIsSavedOnTheServer() async {
    let (m, _) = await Self.model()
    #expect(Self.value(m, "GOOGLE_ACTIONS_SEND") == false)
    await m.setSwitch("google-assistant", key: "GOOGLE_ACTIONS_SEND", on: true)
    #expect(Self.value(m, "GOOGLE_ACTIONS_SEND") == true && m.errors[ConnectionsModel.switchKey("google-assistant")] == nil)
    await m.load()
    #expect(Self.value(m, "GOOGLE_ACTIONS_SEND") == true, "the server kept it")
    await m.setSwitch("google-assistant", key: "GOOGLE_MAIL_TOOL", on: false)
    await m.load()
    #expect(Self.value(m, "GOOGLE_MAIL_TOOL") == false && Self.value(m, "GOOGLE_ACTIONS_SEND") == true)
  }

  @Test func aRefusalPutsItBack() async {
    let (m, _) = await Self.model()
    let i = m.list!.more!.connectors.firstIndex { $0.id == "google-assistant" }!
    m.list!.more!.connectors[i].settings.append(.init(key: "NOT_ITS", label: "Not its", value: "false"))
    await m.setSwitch("google-assistant", key: "NOT_ITS", on: true)
    #expect(m.list!.more!.connectors[i].settings.last?.on == false)
    #expect(m.errors[ConnectionsModel.switchKey("google-assistant")]?.isEmpty == false)
  }
}
