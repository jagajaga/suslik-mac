import Foundation

/// A card's date and time fields in the server's wire format ("2026-12-05", "15:00", "2026-12-05T15:00"): what the
/// answer sends and the picker reads back, never shown (the DatePicker shows the value in his own format).
public enum CardDates {
  public static func format(_ d: Date, type: String) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.string(from: d)
  }
  public static func parse(_ s: String?, type: String) -> Date? {
    guard let s else { return nil }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = type == "date" ? "yyyy-MM-dd" : type == "time" ? "HH:mm" : "yyyy-MM-dd'T'HH:mm"
    return f.date(from: s)
  }
}
