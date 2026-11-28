import Foundation

// feature: notes
/// The demo's assistant workspace (the gateway's GET /api/v1/notes/workspace[/file] and the workspace documents that
/// GET /api/v1/notes/note answers for a note link the bot got wrong): a Markdown report, a PDF opened as a file, a text
/// file, a CSV log, and a report that is gone.
enum DemoWorkspace {
  static let report = "research/supplier-intros-2030-05-14.md"
  static let deck = "research/price-sheet.pdf"
  static let export = "research/raw-ties.txt"
  /// A CSV log the bot keeps (a table on the page, Open in… for Numbers).
  static let calls = "research/supplier-calls.csv"
  /// Linked from the demo chat, no longer in the workspace: 404 file_gone.
  static let gone = "research/supplier-intros-2030-05-07.md"
  /// Where OpenClaw keeps the workspace on the server (what the bot's absolute and "../" paths point into).
  static let root = "home/node/.openclaw/workspace/"

  struct Doc { var kind: String; var body: Data; var contentType: String; var mtime: Double }

  static func docs(now t: Double) -> [String: Doc] {
    [
      report: Doc(kind: "markdown", body: Data(reportMarkdown.utf8), contentType: "text/markdown; charset=utf-8", mtime: t - 5_400),
      deck: Doc(kind: "file", body: pdf, contentType: "application/pdf", mtime: t - 5_000),
      export: Doc(kind: "text", body: Data("supplier,contact,through,ties\nNorthwind Paper,Clara Holt,Marcus Fairweather,14\nLindqvist Print,Erik Lindqvist,Jan Novak,6\n".utf8),
                  contentType: "text/plain; charset=utf-8", mtime: t - 5_200),
      calls: Doc(kind: "text", body: Data(callsCSV.utf8), contentType: "text/plain; charset=utf-8", mtime: t - 4_800),
    ]
  }

  /// The bot's path, as the server reads it: "../", "/" and "./" parts dropped; a path into OpenClaw's workspace
  /// (absolute or not) is a workspace path, anything else a vault path.
  static func normalise(_ raw: String) -> (workspace: Bool, path: String) {
    let parts = raw.split(separator: "/").filter { $0 != "." && $0 != ".." }.joined(separator: "/")
    if parts.hasPrefix(root) { return (true, String(parts.dropFirst(root.count))) }
    if let r = parts.range(of: ".openclaw/workspace/") { return (true, String(parts[r.upperBound...])) }
    return (false, parts)
  }

  /// The document's JSON, as the gateway writes it (CONTRACT: WORKSPACE DOCUMENT).
  static func json(_ path: String, _ d: Doc, vaultLinks: (String) -> [String: Any]) -> [String: Any] {
    let name = (path as NSString).lastPathComponent
    let text = String(data: d.body, encoding: .utf8) ?? ""
    let markdown = switch d.kind {
    case "markdown": text
    case "text": "```\n" + text + "```"
    default: ""
    }
    return ["source": "workspace", "path": path, "name": name, "title": name.hasSuffix(".md") ? String(name.dropLast(3)) : name,
            "kind": d.kind, "markdown": markdown, "mtime": d.mtime, "size": d.body.count, "contentType": d.contentType,
            "links": d.kind == "markdown" ? vaultLinks(text) : [:], "backlinks": [], "personId": NSNull(), "meetingId": NSNull(),
            "date": NSNull(), "aliases": []]
  }

  static func gone(_ path: String) -> GatewayError {
    GatewayError(status: 404, message: "This file is no longer in the assistant's workspace.",
                 body: try? JSONSerialization.data(withJSONObject: ["error": "This file is no longer in the assistant's workspace.", "code": "file_gone"]))
  }

  static func badPath() -> GatewayError {
    GatewayError(status: 400, message: "bad note path", body: try? JSONSerialization.data(withJSONObject: ["error": "bad note path", "code": "bad_path"]))
  }

  /// One row per call, as the bot keeps such a log: quoted fields with commas and quotes in them.
  static let callsCSV = """
    date,supplier,who,format,their questions,next step,follow-up
    2030-05-02,Northwind Paper,Clara Holt,video,"Volumes per month, and who signs off?",Send the sample order,2030-05-09
    2030-05-06,Lindqvist Print,Erik Lindqvist,phone,"Can we start with one run of 500?",Price for 500 and 2000,2030-05-13
    2030-05-08,Harbour Inks,Priya Raman,in person,"Asked about the ""eco"" line, recycled stock",Wait for their catalogue,
    2030-05-12,Northwind Paper,Clara Holt,video,Delivery windows and the warehouse address,Book the site visit,2030-05-20

    """

  static let reportMarkdown = """
    # Mutual connections report

    Suppliers on Marcus's list where you and their people know the same people, from your meetings, chats and notes.

    | Supplier | Contact | Through | Ties |
    |:-----|:--------|:--------|-----:|
    | Northwind Paper | Clara Holt | [[Marcus Fairweather]] | 14 |
    | Lindqvist Print | Erik Lindqvist | [[Jan Novak]] | 6 |
    | Harbour Inks | Priya Raman | Tobias | 2 |

    ## Best first intro

    **Clara Holt** at Northwind Paper: Marcus worked with her for three years and offered an intro on the kick-off call.

    ## How this was made

    - 297 people in your contacts, 41 of them with a tie to one of the suppliers
    - A tie is a shared meeting, a shared chat or a note that names both of you
    - People you met once at an event are left out
    """

  /// A one-page PDF ("Price sheet"), small and valid.
  static let pdf: Data = {
    let content = "BT /F1 24 Tf 72 720 Td (Price sheet) Tj ET"
    let objects = [
      "<< /Type /Catalog /Pages 2 0 R >>",
      "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
      "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
      "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    var out = "%PDF-1.4\n"
    var offsets: [Int] = []
    for (i, o) in objects.enumerated() {
      offsets.append(out.utf8.count)
      out += "\(i + 1) 0 obj\n\(o)\nendobj\n"
    }
    let xref = out.utf8.count
    out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n"
    for o in offsets { out += String(format: "%010d 00000 n \n", o) }
    out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    return Data(out.utf8)
  }()
}
