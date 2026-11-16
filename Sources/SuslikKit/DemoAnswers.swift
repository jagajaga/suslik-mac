import Foundation
import AVFoundation

/// The demo's "Sample budget" chat: what bot answers can hold besides text (tables that fit and one that does not, a
/// long code line, sources, a widget, a voice message), for the screenshots and for trying them by hand.
extension DemoBackend {
  public static func budgetChat(_ t: TimeInterval) -> [Message] {
    func bot(_ id: Int64, _ text: String, _ ago: Double) -> Message {
      Message(id: id, chatId: 110, role: "assistant", text: text, date: t - ago)
    }
    func me(_ id: Int64, _ text: String, _ ago: Double) -> Message {
      var m = Message(id: id, chatId: 110, role: "user", text: text, date: t - ago, clientId: "demo-110-\(id)")
      m.delivery = "sent"
      return m
    }
    var voice = me(1, "", 620_000)
    var a = Attachment(fileId: "demo-voice", name: "voice.ogg", mimeType: "audio/ogg", size: 9_800)
    a.duration = 4
    voice.attachments = [a]
    var widget = bot(7, """
      I put the split into a calculator: move the sliders and **Send** the result when it looks right.

      Based on the [kick-off call](suslik://meeting/rec_kickoff), [Marcus's notes](suslik://note/People/Marcus%20Fairweather) \
      and [Jan's email](suslik://inbox/mail_jan_scope).
      """, 600_500)
    widget.widget = .object(["id": .string("w_split"), "title": .string("Budget split"), "height": .number(230)])
    return [
      voice,
      bot(2, """
        Here is the budget for the first three months:

        | Item | Month 1 | Month 2 | Month 3 |
        |:-----|-------:|-------:|-------:|
        | Salaries | €18,000 | €18,000 | €24,000 |
        | Item 1 | €1,200 | €2,400 | €2,400 |
        | Item 2 | €900 | — | €1,500 |
        | **Total** | **€20,100** | **€20,400** | **€27,900** |

        Salaries step up in month 3, when Tobias joins.
        """, 619_000),
      me(3, "And list 1?", 610_000),
      bot(4, """
        These are the items [Marcus](suslik://person/p_marcus) listed, with what we know about each:

        | Item | Group | Lines of text | Open notes | Has checks | Notes from the call |
        |---|---|--:|--:|:-:|---|
        | Item 1 | Group A | 14,200 | 31 | no | The longest and the most notes; a clear first choice for the first round |
        | Item 2 | Group B | 22,800 | 12 | yes | Already well checked, smaller win |
        | Item 3 | Group C | 9,400 | 18 | partly | Short parts, easy to go through |
        """, 609_000),
      me(5, "How do I run the tool?", 605_000),
      bot(6, """
        One command; the flags keep it reproducible:

        ```bash
        tool run --input data/input-2026.json --config config/default.json --seed 42 --timeout 600 --report out/report.json --verbose
        ```
        """, 604_000),
      widget,
    ]
  }

  /// The demo's finished turns: thinking steps of the replies above.
  static func finishedTurns(now: TimeInterval) -> [Activity] {
    var a = Activity(chatId: 110, runId: "demo-run-4", phase: "done", active: false, startedAt: (now - 609_014) * 1000, steps: [
      ActivityStep(id: "1", kind: "memory", label: "Searching your meetings for “list 1”", summary: nil, status: "done"),
      ActivityStep(id: "2", kind: "note", label: "Reading “People/Marcus Fairweather”", summary: nil, status: "done"),
      ActivityStep(id: "3", kind: "thinking", label: "Thinking", summary: "Comparing the items by notes and size", status: "done"),
    ])
    a.messageId = 4
    a.thoughtMs = 14_000
    return [a]
  }

  /// A small mini-app in the theme's colours: two sliders, a sum, and Send (which the owner confirms).
  static let splitWidget = """
    <!doctype html><html><head><style>
    body{margin:0;padding:14px 16px}h3{margin:0 0 10px;font-size:15px}
    .row{display:flex;align-items:center;gap:10px;margin:8px 0}.row label{width:90px;color:var(--muted)}
    input[type=range]{flex:1;accent-color:var(--accent)}output{width:70px;text-align:right;font-variant-numeric:tabular-nums}
    .total{margin-top:12px;padding-top:10px;border-top:1px solid var(--border);display:flex;justify-content:space-between;align-items:center}
    button{background:var(--accent);color:var(--accent-fg);border:0;border-radius:6px;padding:5px 14px;font:inherit;cursor:pointer}
    </style></head><body>
    <h3>Monthly budget split</h3>
    <div class="row"><label>Salaries</label><input id="s" type="range" min="10" max="30" value="18"><output id="so"></output></div>
    <div class="row"><label>Compute</label><input id="c" type="range" min="0" max="6" step="0.2" value="2.4"><output id="co"></output></div>
    <div class="total"><b id="t"></b><button id="send">Send</button></div>
    <script>
    var s=document.getElementById('s'),c=document.getElementById('c');
    var saved=suslik.load('split');if(saved){try{var v=JSON.parse(saved);s.value=v.s;c.value=v.c}catch(e){}}
    function upd(){document.getElementById('so').textContent='€'+s.value+'k';document.getElementById('co').textContent='€'+c.value+'k';
    document.getElementById('t').textContent='Total €'+(+s.value+ +c.value).toFixed(1)+'k a month';suslik.save('split',{s:s.value,c:c.value})}
    s.oninput=c.oninput=upd;upd();
    document.getElementById('send').onclick=function(){suslik.send('Budget split: salaries €'+s.value+'k, compute €'+c.value+'k a month')};
    </script></body></html>
    """
}

extension DemoFiles {
  /// A 4-second voice note: syllable-like bursts of a voiced tone, as Ogg/Opus like a real one.
  static func voice() -> Data {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-demo-voice-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let pcm = dir.appendingPathComponent("v.caf"), ogg = dir.appendingPathComponent("v.ogg")
    let rate = 48_000.0, n = Int(rate * 4)
    guard let fmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
          let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)), let out = buf.floatChannelData?[0] else { return Data() }
    buf.frameLength = AVAudioFrameCount(n)
    for i in 0..<n {
      let t = Double(i) / rate
      // Syllables about 4 a second with pauses between words; a pitch that moves like a voice.
      let syllable = max(0, sin(.pi * t * 4.2)) * (t.truncatingRemainder(dividingBy: 1.3) < 1.0 ? 1 : 0.05)
      let f0 = 140 + 25 * sin(2 * .pi * 0.7 * t)
      let phase = 2 * .pi * f0 * t
      out[i] = Float(syllable * 0.35 * (sin(phase) + 0.5 * sin(2 * phase) + 0.25 * sin(3 * phase)))
    }
    do {
      let f = try AVAudioFile(forWriting: pcm, settings: fmt.settings)
      try f.write(from: buf)
    } catch { return Data() }
    guard (try? OggOpus.encode(from: pcm, to: ogg)) != nil else { return Data() }
    return (try? Data(contentsOf: ogg)) ?? Data()
  }
}
