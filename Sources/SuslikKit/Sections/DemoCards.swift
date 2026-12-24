import Foundation

/// The demo's cards (GET /api/v1/graphs/cards), in the gateway's JSON: an invented life, with a long card and long
/// messages in Russian, one that is not certain, and one that only looks his.
enum DemoCards {
  private static let notes = "suslik://note/Projects/Notes%20on%20item%201.md"
  private static let marcus = "suslik://note/People/Marcus%20Fairweather.md"
  private static let jan = "suslik://note/People/Jan%20Novak.md"

  private static func quote(_ text: String, _ who: String, _ when: String, _ link: String = notes) -> [String: Any] {
    ["text": text, "who": who, "when": when, "link": link]
  }

  private static func card(_ id: String, _ name: String, also: [String] = [], status: String = "now", text: String, since: String = "",
                           until: String = "", sure: String = "certain", why: String = "", quotes: [[String: Any]] = []) -> [String: Any] {
    ["id": id, "name": name, "also": also, "status": status, "text": text, "since": since, "until": until, "sure": sure, "why": why, "quotes": quotes]
  }

  private static func subject(_ title: String, _ cards: [[String: Any]]) -> [String: Any] {
    func n(_ s: String) -> Int { cards.count { $0["status"] as? String == s } }
    return ["id": title.lowercased(), "title": title, "now": n("now"), "ended": n("ended"), "not_his": n("not_his"), "cards": cards]
  }

  static func answer() -> [String: Any] {
    ["view": "cards", "subjects": [
      subject("Vehicles", [
        card("demo-bike", "Green touring bike", also: ["the old bike", "зелёный велосипед"],
             text: "A steel touring bike, bought second-hand. It is in the shed behind the house and gets ridden most weekends; the rear wheel was rebuilt last spring.",
             since: "June 2021", why: "You wrote that you bought it, and you still arrange rides on it.", quotes: [
               quote("Picked up the green one today. Rides like a dream, the seller even threw in the panniers.", "You", "2021-06-12 19:04", marcus),
               quote("Забрал велосипед из мастерской: заднее колесо перебрали полностью, спицы новые, втулку почистили и смазали. Мастер сказал, что до осени можно ни о чём не думать, а потом лучше заехать ещё раз и проверить натяжение.",
                     "You", "2026-04-18 12:31", jan),
               quote("Bring the green bike on Sunday, the river path is dry again.", "Jan Novak", "2026-10-02 09:15", jan),
             ]),
        card("demo-car", "Семейный универсал с прицепом для лодки", also: ["универсал", "the estate car"],
             text: "Серый универсал, на котором вся семья ездит на дачу и в отпуск. Прицеп хранится отдельно, в гараже у соседа, и нужен только летом, когда лодку перевозят на озеро и обратно.",
             since: "autumn 2022", sure: "likely", why: "Several messages speak of it as yours, but none says whose name it is in.", quotes: [
               quote("Универсал прошёл осмотр, следующий через два года", "Вера Павлова", "2025-09-03 17:22"),
             ]),
        card("demo-scooter", "Electric scooter", text: "Kept at the office for short trips across town.", since: "2024", sure: "unsure",
             why: "It is mentioned once, and it may be the office's.", quotes: [quote("Take the scooter, it is charged", "Marcus Fairweather", "2024-05-21 13:40", marcus)]),
        card("demo-boat", "Wooden rowing boat", status: "ended", text: "Sold to a neighbour after the move.", since: "2017", until: "August 2023",
             why: "You wrote that it was sold and that the neighbour came for it.", quotes: [quote("The boat is gone, he came with a trailer this morning.", "You", "2023-08-19 11:02")]),
        card("demo-van", "Blue van", status: "ended", text: "Rented for the move, returned a week later.", since: "March 2023", until: "March 2023",
             quotes: [quote("Van is back with the rental place, no scratches", "You", "2023-03-27 18:55")]),
        card("demo-tram", "Vintage tram", status: "not_his", text: "It belongs to the transport museum; you helped at its open day.", sure: "",
             quotes: [quote("Our tram needs two more volunteers on Saturday", "Maya Lindgren", "2025-05-08 10:10")]),
      ]),
      subject("Home", [
        card("demo-flat", "Flat by the park", also: ["the new place"], text: "Two rooms on the third floor, facing the park.", since: "March 2023",
             why: "You moved in and pay its rent.", quotes: [quote("Keys in hand! Third floor, and you can see the park from the kitchen.", "You", "2023-03-20 15:48")]),
        card("demo-garden", "Shared garden plot", text: "Tomatoes and beans, shared with Lena Weiss.", since: "2025", quotes: [quote("The beans are up", "Lena Weiss", "2025-05-30 08:12")]),
        card("demo-old-flat", "Studio near the station", status: "ended", text: "The flat before the move.", since: "2016", until: "March 2023",
             quotes: [quote("Handed over the studio, deposit comes next week", "You", "2023-03-31 16:20")]),
      ]),
      subject("Work", [
        card("demo-item1", "Item 1", text: "The project you run with Marcus Fairweather and Jan Novak.", since: "January 2026",
             quotes: [quote("You lead item 1, I take part 2", "Jan Novak", "2026-01-14 11:30", jan)]),
        card("demo-talks", "Monthly design talks", text: "You host them on the first Thursday.", since: "2024",
             quotes: [quote("Same room as last month for the talk?", "Priya Raman", "2026-11-03 09:41")]),
        card("demo-course", "Evening course", status: "ended", text: "Taught two terms of typography.", since: "2022", until: "2023",
             quotes: [quote("Last class tonight, thank you all", "You", "2023-06-15 20:05")]),
      ]),
      subject("Languages", [
        card("demo-spanish", "Spanish lessons", text: "Twice a week, with a tutor.", since: "September 2025",
             quotes: [quote("Tuesday and Friday at eight, as usual", "Sofia Ricci", "2026-09-01 08:00")]),
      ]),
      subject("Travel and holidays", [
        card("demo-lake", "Summer weeks at the lake", text: "Two weeks every July.", since: "2019", quotes: [quote("Same house, same two weeks", "Anna Kovacs", "2026-02-11 21:17")]),
        card("demo-lyon", "Lyon trip", status: "ended", text: "A long weekend with Camille Dubois and Louis Martin.", since: "May 2025", until: "May 2025",
             quotes: [quote("Train back at six, see you at the platform", "Camille Dubois", "2025-05-11 14:03")]),
      ]),
    ]]
  }
}
