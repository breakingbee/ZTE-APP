import Foundation

/// A bounded, on-device diagnostic log. It never records request bodies or raw router replies.
final class DiagnosticsStore: @unchecked Sendable {
  static let shared = DiagnosticsStore()

  private let lock = NSLock()
  private let logURL: URL
  private let exportURL: URL
  private let maxLogBytes = 900_000

  private init() {
    let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let directory = root.appendingPathComponent("ZTEMonitor", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    logURL = directory.appendingPathComponent("diagnostics.log")
    exportURL = directory.appendingPathComponent("diagnostics-export.txt")
    if !FileManager.default.fileExists(atPath: logURL.path) {
      FileManager.default.createFile(atPath: logURL.path, contents: nil)
    }
    try? (directory as NSURL).setResourceValue(true, forKey: .isExcludedFromBackupKey)
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
    log("INFO", "APP", "Diagnostics initialized; app=\(version) (\(build)), iOS=\(ProcessInfo.processInfo.operatingSystemVersionString), device=\(ProcessInfo.processInfo.operatingSystemVersionString).")
  }

  var logFileURL: URL {
    lock.lock()
    defer { lock.unlock() }
    return logURL
  }

  static func routerHost(_ raw: String) -> String {
    URLComponents(string: raw)?.host ?? "router"
  }

  static func maskedMAC(_ raw: String) -> String {
    let parts = raw.uppercased().split(separator: ":")
    guard parts.count == 6 else { return "MAC-hidden" }
    return "\(parts[0]):\(parts[1]):\(parts[2]):**:**:\(parts[5])"
  }

  func log(_ level: String = "INFO", _ category: String, _ message: String) {
    let timestamp = ISO8601DateFormatter().string(from: Date())
    let line = "\(timestamp) [\(level.uppercased())] [\(category)] \(redact(message))\n"
    lock.lock()
    defer { lock.unlock() }

    if let attributes = try? FileManager.default.attributesOfItem(atPath: logURL.path),
       let size = attributes[.size] as? NSNumber, size.intValue > maxLogBytes {
      let existing = (try? Data(contentsOf: logURL)) ?? Data()
      let retained = Data(existing.suffix(maxLogBytes / 2))
      try? retained.write(to: logURL, options: .atomic)
    }

    guard let handle = try? FileHandle(forWritingTo: logURL) else { return }
    defer { try? handle.close() }
    do {
      try handle.seekToEnd()
      try handle.write(contentsOf: Data(line.utf8))
    } catch {
      // Logging must never interrupt router operations.
    }
  }

  func recentText(maxLines: Int = 100) -> String {
    lock.lock()
    defer { lock.unlock() }
    guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { return "" }
    return text.split(separator: "\n", omittingEmptySubsequences: false)
      .suffix(max(1, maxLines)).joined(separator: "\n")
  }

  func exportFileURL() -> URL {
    lock.lock()
    defer { lock.unlock() }
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
    let header = """
    ZTE Monitor diagnostic report
    Generated: \(ISO8601DateFormatter().string(from: Date()))
    App version/build: \(version) (\(build))
    iOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
    Device family: \(ProcessInfo.processInfo.operatingSystemVersionString)
    Privacy: request bodies, passwords, Wi-Fi keys and session tokens are not recorded.
    Router responses are summarized; raw response bodies are not included.
    ------------------------------------------------------------------------

    """
    let entries = (try? String(contentsOf: logURL, encoding: .utf8)) ?? "No diagnostic events recorded.\n"
    try? (header + entries).write(to: exportURL, atomically: true, encoding: .utf8)
    return exportURL
  }

  func clear() {
    lock.lock()
    defer { lock.unlock() }
    let line = "\(ISO8601DateFormatter().string(from: Date())) [INFO] [DIAGNOSTICS] Log cleared by user.\n"
    try? line.write(to: logURL, atomically: true, encoding: .utf8)
  }

  private func redact(_ input: String) -> String {
    var output = input
    let patterns: [(pattern: String, replacement: String)] = [
      (#"(?i)\b(password|keypassphrase|wepkey[0-9]*|_sessiontoken|_sessiontmptoken|authorization|check)\s*=\s*[^&\s,]+"#, "$1=[REDACTED]"),
      (#"(?i)bearer\s+[a-z0-9._~+/-]+=*"#, "Bearer [REDACTED]")
    ]
    for item in patterns {
      if let regex = try? NSRegularExpression(pattern: item.pattern) {
        output = regex.stringByReplacingMatches(
          in: output,
          range: NSRange(output.startIndex..., in: output),
          withTemplate: item.replacement
        )
      }
    }
    return String(output.prefix(700))
  }
}
