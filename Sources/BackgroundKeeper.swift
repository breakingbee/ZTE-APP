import AVFoundation

/// Loops silent audio so iOS keeps the app running, and therefore polling, in the background.
@MainActor final class BackgroundKeeper {
  static let shared = BackgroundKeeper()
  private var player: AVAudioPlayer?
  private var wanted = false

  private init() {
    // restart after a phone call or another interruption
    NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { _ in
      Task { @MainActor in BackgroundKeeper.shared.apply() }
    }
  }
  func set(_ on: Bool) { wanted = on; apply() }

  private func apply() {
    guard wanted else { player?.stop(); return }
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, options: .mixWithOthers)   // leaves your music playing
      try session.setActive(true)
      if player == nil { player = try AVAudioPlayer(data: Self.silence()) }
      player?.numberOfLoops = -1
      player?.play()
    } catch {
      DiagnosticsStore.shared.log("ERROR", "BACKGROUND", "Silent audio failed: \(error.localizedDescription)")
    }
  }
  /// One second of 8 kHz, 16-bit mono silence as a WAV file.
  private static func silence() -> Data {
    var d = Data()
    func text(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
    text("RIFF"); u32(36 + 16000); text("WAVEfmt "); u32(16); u16(1); u16(1); u32(8000); u32(16000); u16(2); u16(16)
    text("data"); u32(16000); d.append(Data(count: 16000))
    return d
  }
}
