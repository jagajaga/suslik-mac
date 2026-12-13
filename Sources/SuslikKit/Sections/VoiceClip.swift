import Foundation

/// A voice's sample made playable on this device: Meeting Sync's `/v1/voices/<id>/sample?format=m4a` (a few stitched
/// clips) is downloaded once with the device token and kept as it came; a server from before `?format=m4a` answers
/// Ogg Opus (which AVFoundation cannot read), decoded to a .caf here. Kept in Caches by voice for this run,
/// so the second Hear is instant.
public enum VoiceClip {
  public enum Failure: Error, Equatable { case notFound, unreadable }

  /// The local file to play for `source`, saved as `key` (a voice id). `fetch` is for tests.
  public static func playable(_ source: AudioSource, key: String, folder: URL? = nil,
                              fetch: @Sendable (AudioSource) async throws -> Data = VoiceClip.download) async throws -> URL {
    let dir = folder ?? FileManager.default.temporaryDirectory.appendingPathComponent("suslik-voice-samples", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let safe = String(key.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }.prefix(80))
    let data = try await fetch(source)
    guard !data.isEmpty else { throw Failure.notFound }
    if isOgg(data) {
      let ogg = dir.appendingPathComponent(safe + ".ogg"), caf = dir.appendingPathComponent(safe + ".caf")
      try data.write(to: ogg, options: .atomic)
      defer { try? FileManager.default.removeItem(at: ogg) }
      do { _ = try await Task.detached { try OggOpus.decode(from: ogg, to: caf) }.value } catch { throw Failure.unreadable }
      return caf
    }
    let out = dir.appendingPathComponent(safe + "." + fileExtension(of: data))
    try data.write(to: out, options: .atomic)
    return out
  }

  /// Ogg's capture pattern.
  public static func isOgg(_ d: Data) -> Bool { d.prefix(4) == Data("OggS".utf8) }

  /// What AVFoundation should take the bytes for (by their header): WAV, M4A/MP4, MP3, else M4A.
  public static func fileExtension(of d: Data) -> String {
    if d.prefix(4) == Data("RIFF".utf8) { return "wav" }
    if d.count > 8, d.subdata(in: 4..<8) == Data("ftyp".utf8) { return "m4a" }
    if d.prefix(3) == Data("ID3".utf8) || (d.count > 1 && d[d.startIndex] == 0xFF && d[d.startIndex + 1] & 0xE0 == 0xE0) { return "mp3" }
    if d.prefix(4) == Data("caff".utf8) { return "caf" }
    return "m4a"
  }

  /// The bytes at `source`: a local file as it is, else a GET with its headers (404: no sample for this voice).
  @Sendable public static func download(_ source: AudioSource) async throws -> Data {
    if source.url.isFileURL { return try Data(contentsOf: source.url) }
    var req = URLRequest(url: source.url, timeoutInterval: 60)
    for (k, v) in source.headers { req.setValue(v, forHTTPHeaderField: k) }
    let (data, response) = try await URLSession.shared.data(for: req)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 200
    if status == 404 { throw Failure.notFound }
    guard (200..<300).contains(status) else { throw GatewayError(status: status, message: "The sample could not be loaded") }
    return data
  }
}
