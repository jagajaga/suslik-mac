import Foundation

// feature: auth.pair
/// A pairing code the server minted (setup contract §4): 8 symbols and when it stops working.
public struct PairCode: Codable, Hashable, Sendable {
  public var code: String
  public var expires: Date
  public init(code: String, expires: Date) { self.code = code; self.expires = expires }
}

public enum PairError: Error, Equatable {
  /// 401: the code is wrong, used or expired.
  case invalid
  /// 429: too many tries; try again after this many seconds (600 when the server did not say).
  case tooManyTries(retryAfter: Int)
}

/// This Mac's id for pairing: a UUID made once and kept. Not a secret.
public enum DeviceID {
  static let key = "suslik.pairing.deviceID"
  public static func current(_ d: UserDefaults = .standard) -> String {
    if let id = d.string(forKey: key), UUID(uuidString: id) != nil { return id }
    let id = UUID().uuidString.lowercased()
    d.set(id, forKey: key)
    return id
  }
}

/// The `platform` this app pairs as: "ios" on the iPhone, "mac" on the Mac.
public enum PairPlatform {
  #if os(iOS)
  public static let current = "ios"
  #else
  public static let current = "mac"
  #endif
}

extension GatewayClient {
  /// POST api/v1/pair {code, device_name, platform, device_id}. The session keeps the URL this client reached;
  /// a `server_url` with another origin is not an error (contract §4).
  /// A server from before "ios" knows only "android" and "mac" and answers another platform 401 without spending the
  /// code, so a 401 for "ios" is tried once more as "mac".
  public func pair(code: String, deviceName: String, deviceID: String, platform: String = PairPlatform.current) async throws -> Session {
    let data: Data
    do {
      do {
        data = try await pairCall(code: code, deviceName: deviceName, deviceID: deviceID, platform: platform)
      } catch let e as GatewayError where e.status == 401 && platform != "mac" {
        data = try await pairCall(code: code, deviceName: deviceName, deviceID: deviceID, platform: "mac")
      }
    } catch let e as GatewayError where e.status == 401 {
      throw PairError.invalid
    } catch let e as GatewayError where e.status == 429 {
      throw PairError.tooManyTries(retryAfter: e.retryAfter ?? 600)
    }
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    guard let t = obj["token"] as? String else { throw GatewayError(status: 500, message: String(localized: "No token in the answer")) }
    let owner = (obj["owner"] as? [String: Any])?["name"] as? String ?? ""
    let bot = (obj["bot"] as? [String: Any])?["name"] as? String ?? "Суслик"
    return Session(server: base.absoluteString, token: t, ownerName: owner, botName: bot)
  }

  private func pairCall(code: String, deviceName: String, deviceID: String, platform: String) async throws -> Data {
    try await call(try request("api/v1/pair", method: "POST", json: [
      "code": code, "device_name": deviceName, "platform": platform, "device_id": deviceID,
    ]))
  }

  /// POST api/v1/pair/codes (signed in): a fresh code for another device.
  public func mintPairCode() async throws -> PairCode {
    let data = try await call(try request("api/v1/pair/codes", method: "POST", json: [String: Any]()))
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
    guard let c = obj["pair_code"] as? String, let e = (obj["pair_expires"] as? NSNumber)?.doubleValue else {
      throw GatewayError(status: 500, message: String(localized: "No pairing code in the answer"))
    }
    return PairCode(code: c, expires: Date(timeIntervalSince1970: e))
  }
}
