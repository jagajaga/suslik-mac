import Darwin
import Foundation
import Synchronization

/// A time zone as a person reads it, in his language, from the system's CLDR data (ICU): its city and its country,
/// "Berlin, Germany", "Берлин, Германия". Nothing here is written by hand: the city is CLDR's exemplar city and
/// the country is the region CLDR files the zone under, named in his language. A zone with no country ("UTC") is
/// shown by its CLDR name, and one the system does not know by its IANA name.
public enum ZonePlace {
  public static func name(_ id: String, locale: Locale) -> String {
    let key = "\(locale.identifier) \(id)"
    if let known = cache.withLock({ $0[key] }) { return known }
    let made = make(id, locale: locale)
    cache.withLock { $0[key] = made }
    return made
  }

  private static let cache = Mutex<[String: String]>([:])

  private static func make(_ id: String, locale: Locale) -> String {
    let raw = id.replacingOccurrences(of: "_", with: " ")
    guard let tz = TimeZone(identifier: id) else { return raw }
    guard let region = region(of: id) else { return tz.localizedName(for: .generic, locale: locale) ?? raw }
    let country = locale.localizedString(forRegionCode: region)
    let f = DateFormatter()
    f.locale = locale
    f.timeZone = tz
    f.dateFormat = "VVV"
    let city = f.string(from: Date(timeIntervalSince1970: 0))
    return switch (city.isEmpty ? nil : city, country) {
    case let (c?, n?) where c != n: "\(c), \(n)"
    case let (c?, _): c
    case let (nil, n?): n
    case (nil, nil): raw
    }
  }

  /// The region CLDR files [id] under ("DE" for Europe/Berlin), or nil for a zone of no country.
  public static func region(of id: String) -> String? { regions[id] }

  /// Every zone ICU knows, aliases too, by its region: asked once, region by region.
  private static let regions: [String: String] = {
    typealias Open = @convention(c) (Int32, UnsafePointer<CChar>?, UnsafePointer<Int32>?, UnsafeMutablePointer<Int32>) -> OpaquePointer?
    typealias Next = @convention(c) (OpaquePointer?, UnsafeMutablePointer<Int32>?, UnsafeMutablePointer<Int32>) -> UnsafePointer<CChar>?
    typealias Close = @convention(c) (OpaquePointer?) -> Void
    guard let lib = dlopen("/usr/lib/libicucore.A.dylib", RTLD_LAZY),
          let o = dlsym(lib, "ucal_openTimeZoneIDEnumeration"), let n = dlsym(lib, "uenum_next"), let c = dlsym(lib, "uenum_close")
    else { return [:] }
    let open = unsafeBitCast(o, to: Open.self), next = unsafeBitCast(n, to: Next.self), close = unsafeBitCast(c, to: Close.self)
    var out: [String: String] = [:]
    for r in Locale.Region.isoRegions where r.identifier.count == 2 {
      var err: Int32 = 0
      let e = r.identifier.withCString { open(0, $0, nil, &err) }   // UCAL_ZONE_TYPE_ANY
      guard err <= 0, let e else { continue }
      defer { close(e) }
      while true {
        var len: Int32 = 0, err2: Int32 = 0
        guard let p = next(e, &len, &err2), err2 <= 0 else { break }
        out[String(cString: p)] = r.identifier
      }
    }
    return out
  }()
}
