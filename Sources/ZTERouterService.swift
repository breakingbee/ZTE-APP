import Foundation
import CryptoKit
import Security
import CommonCrypto
struct RouterError: LocalizedError { let errorDescription: String?; init(_ m: String) { errorDescription = m } }
/// Accepts the router's self-signed certificate, for that host only.
final class TrustRouter: NSObject, URLSessionDelegate {
  let host: String?
  init(_ host: String?) { self.host = host }
  func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
    if c.protectionSpace.host == host, let t = c.protectionSpace.serverTrust { return (.useCredential, URLCredential(trust: t)) }
    return (.performDefaultHandling, nil)
  }
}
actor ZTERouterService: RouterAPI {
  private let creds: Credentials
  private let session: URLSession
  private var loggedIn = false, busy = false
  private var loggedSnapshotFailures: [String: String] = [:]
  private var loggedSessionTimeout = false
  private var guid = Int(Date().timeIntervalSince1970 * 1000)
  init(_ c: Credentials) {
    creds = c
    let cfg = URLSessionConfiguration.ephemeral   // private HTTPCookieStorage
    // Local Network permission can temporarily make the route unavailable while
    // iOS presents the consent alert. Keep the request alive until the user decides.
    cfg.waitsForConnectivity = true
    cfg.timeoutIntervalForRequest = 30
    cfg.timeoutIntervalForResource = 90
    session = URLSession(configuration: cfg, delegate: TrustRouter(URL(string: c.host)?.host), delegateQueue: nil)
  }
  private func diagnosticEndpoint(_ query: String) -> String {
    var values: [String: String] = [:]
    for part in query.split(separator: "&") {
      let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
      if pair.count == 2, ["_type", "_tag", "APGetFrom"].contains(pair[0]) {
        values[pair[0]] = pair[1]
      }
    }
    let type = values["_type"] ?? "root"
    let tag = values["_tag"] ?? "entry"
    let scan = values["APGetFrom"].map { " APGetFrom=\($0)" } ?? ""
    return "\(type)/\(tag)\(scan)"
  }
  private func request(_ query: String, body: String? = nil, check: Bool = false) async throws -> String {
    guid += 1
    let endpoint = diagnosticEndpoint(query)
    let stamp = query.isEmpty ? "" : "?\(query)&_=\(guid)"
    guard let url = URL(string: "\(creds.host)/\(stamp)") else {
      DiagnosticsStore.shared.log("ERROR", "HTTP", "Invalid router URL for \(endpoint).")
      throw RouterError("Bad router address")
    }
    var r = URLRequest(url: url)
    r.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
    r.setValue(creds.host, forHTTPHeaderField: "Origin")
    r.setValue(creds.host + "/", forHTTPHeaderField: "Referer")
    r.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
    let method = body == nil ? "GET" : "POST"
    let pollingTags = ["menuView/ponopticalinfo", "menuView/statusMgr", "menuView/localNetStatus", "optical_info_lua.lua", "devmgr_statusmgr_lua.lua", "status_lan_info_lua.lua", "wlan_wlanstatus_lua.lua", "wlan_client_stat_lua.lua", "accessdev_landevs_lua.lua"]
    let isPollingRequest = pollingTags.contains { endpoint.contains($0) }
    if let body {
      r.httpMethod = "POST"; r.httpBody = Data(body.utf8)
      r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      if check {
        do { r.setValue(try sign(body), forHTTPHeaderField: "Check") }
        catch {
          DiagnosticsStore.shared.log("ERROR", "HTTP", "Request signing failed for \(endpoint): \(error.localizedDescription)")
          throw error
        }
      }
    }
    let started = Date()
    if !isPollingRequest {
      DiagnosticsStore.shared.log("DEBUG", "HTTP", "\(method) \(endpoint) started; bodyBytes=\(body.map { $0.utf8.count } ?? 0); signed=\(check)")
    }
    do {
      let (data, response) = try await session.data(for: r)
      guard let http = response as? HTTPURLResponse else {
        throw RouterError("Router returned a non-HTTP response for \(endpoint).")
      }
      let elapsed = Int(Date().timeIntervalSince(started) * 1000)
      if !isPollingRequest {
        DiagnosticsStore.shared.log("DEBUG", "HTTP", "\(method) \(endpoint) -> HTTP \(http.statusCode), \(data.count) response bytes, \(elapsed) ms")
      }
      guard http.statusCode == 200 else {
        throw RouterError("Router returned HTTP \(http.statusCode) for \(endpoint).")
      }
      if isPollingRequest { loggedSnapshotFailures.removeValue(forKey: endpoint) }
      return String(decoding: data, as: UTF8.self)
    } catch {
      let ns = error as NSError
      let elapsed = Int(Date().timeIntervalSince(started) * 1000)
      let failure = "\(ns.domain):\(ns.code):\(error.localizedDescription)"
      if !isPollingRequest || loggedSnapshotFailures[endpoint] != failure {
        DiagnosticsStore.shared.log("ERROR", "HTTP", "\(method) \(endpoint) failed after \(elapsed) ms: \(ns.domain) code=\(ns.code); \(error.localizedDescription)")
        if isPollingRequest { loggedSnapshotFailures[endpoint] = failure }
      }
      throw error
    }
  }
  private func sha(_ s: String) -> String { SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined() }
  private func sign(_ body: String) throws -> String {
    let attrs = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
    guard let der = Data(base64Encoded: routerKeyDER), let key = SecKeyCreateWithData(der as CFData, attrs, nil),
      let out = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(sha(body).utf8) as CFData, nil) else { throw RouterError("Signing failed") }
    return (out as Data).base64EncodedString()
  }
  private func json(_ s: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]) ?? [:] }
  private func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
  private func token() async throws -> String {
    guard let t = json(try await request("_type=loginData&_tag=login_entry"))["sess_token"] as? String else { throw RouterError("No session token (router locked?)") }
    return t
  }
  private func login() async throws {
    DiagnosticsStore.shared.log("INFO", "SESSION", "Router login sequence started for \(DiagnosticsStore.routerHost(creds.host)).")
    _ = try await request("")
    let t = try await token()
    let salt = try await request("_type=loginData&_tag=login_token")
      .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    let reply = json(try await request("_type=loginData&_tag=login_entry", body: "action=login&Password=\(sha(creds.password + salt))&Username=\(enc(creds.user))&_sessionTOKEN=\(enc(t))"))
    let msg = reply["loginErrMsg"] as? String ?? ""
    let lock = Int("\(reply["lockingTime"] ?? 0)") ?? 0
    guard !reply.isEmpty, msg.isEmpty, lock == 0 else {
      DiagnosticsStore.shared.log("ERROR", "SESSION", "Router login rejected; responseEmpty=\(reply.isEmpty), lockSeconds=\(lock), routerMessagePresent=\(!msg.isEmpty).")
      throw RouterError(msg.isEmpty ? "Login failed or locked" : msg)
    }
    let authenticatedHome = try await request("")
    loggedIn = true
    loggedSessionTimeout = false
    let qosMenus = ["qosType", "qosQueue", "qosSpeed", "qosShaper"]
      .map { "\($0)=\(authenticatedHome.contains($0))" }.joined(separator: ", ")
    DiagnosticsStore.shared.log("INFO", "SESSION", "Router login succeeded. Authenticated home exposes menu markers: \(qosMenus); scanMenu=\(authenticatedHome.contains("wlanStaScanAP")).")
  }
  /// Serialises operations: the router needs view-then-data with nothing in between.
  private func exclusive<T>(_ work: () async throws -> T) async throws -> T {
    while busy { try await Task.sleep(for: .milliseconds(50)) }
    busy = true; defer { busy = false }
    if !loggedIn { try await login() }
    do {
      return try await work()
    } catch let error as RouterError where error.errorDescription == "SessionTimeout" {
      DiagnosticsStore.shared.log("WARN", "SESSION", "Router reported SessionTimeout during an operation; refreshing login and retrying that operation once.")
      do {
        try await login()
        let retried = try await work()
        DiagnosticsStore.shared.log("INFO", "SESSION", "Operation succeeded after session renewal.")
        return retried
      } catch {
        DiagnosticsStore.shared.log("ERROR", "SESSION", "Operation still failed after session renewal: \(error.localizedDescription)")
        if let retryError = error as? RouterError, retryError.errorDescription == "SessionTimeout" {
          throw RouterError("The router session expired again after re-login. Reconnect to the router and share the Diagnostics log.")
        }
        throw error
      }
    }
  }
  private var writeToken: String?
  private func decodeTokenLiteral(_ raw: String) -> String {
    var out = ""
    var index = raw.startIndex
    while index < raw.endIndex {
      if raw[index] == "\\" {
        let x = raw.index(after: index)
        if x < raw.endIndex, raw[x] == "x" {
          let start = raw.index(after: x)
          if let end = raw.index(start, offsetBy: 2, limitedBy: raw.endIndex),
             let byte = UInt8(raw[start..<end], radix: 16) {
            out.unicodeScalars.append(UnicodeScalar(byte))
            index = end
            continue
          }
        }
      }
      out.append(raw[index])
      index = raw.index(after: index)
    }
    return out
  }
  private func openMenuView(_ view: String) async throws {
    let html = try await request("_type=menuView&_tag=\(view)&Menu3Location=0")
    if html.contains("SessionTimeout</IF_ERRORSTR>") {
      _ = try parse(html, context: "menuView/\(view)")
    }
    let pattern = #"_sessionTmpToken\s*=\s*["']([^"']+)["']"#
    if let regex = try? NSRegularExpression(pattern: pattern),
       let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
       let range = Range(match.range(at: 1), in: html) {
      let decoded = decodeTokenLiteral(String(html[range]))
      writeToken = decoded.isEmpty ? nil : decoded
    } else {
      writeToken = nil
    }
    guard let writeToken, !writeToken.isEmpty else {
      let rawTitle = matches("<title[^>]*>(.*?)</title>", html).first?.first ?? "no title"
      let title = rawTitle.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      let hasLoginMarker = html.localizedCaseInsensitiveContains("login")
      let hasErrorMarker = html.localizedCaseInsensitiveContains("error") || html.localizedCaseInsensitiveContains("SessionTimeout")
      DiagnosticsStore.shared.log("WARN", "PAGE", "menuView/\(view) did not provide _sessionTmpToken; bytes=\(html.utf8.count), title=\(title.prefix(80)), loginMarker=\(hasLoginMarker), errorMarker=\(hasErrorMarker). The page may be hidden or unsupported by this firmware.")
      throw RouterError("Router did not provide a page session token for \(view). This page may be unavailable in the current firmware.")
    }
    DiagnosticsStore.shared.log("DEBUG", "PAGE", "menuView/\(view) established page context and supplied a fresh session token.")
  }
  private func page(_ view: String, _ tag: String) async throws -> [[String: String]] {
    try await openMenuView(view)
    let xml = try await request("_type=menuData&_tag=\(tag)")
    return try parse(xml, context: "\(view)/\(tag)")
  }
  private func formEncode(_ value: String) -> String {
    let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return value.addingPercentEncoding(withAllowedCharacters: safe) ?? value
  }
  private func postSigned(_ view: String, _ tag: String, _ fields: [(String, String)]) async throws -> String {
    DiagnosticsStore.shared.log("INFO", "WRITE", "Preparing signed router write \(view)/\(tag); fields=[\(fields.map { $0.0 }.joined(separator: ","))]. Values are intentionally omitted.")
    try await openMenuView(view)
    guard let token = writeToken, !token.isEmpty else {
      DiagnosticsStore.shared.log("ERROR", "WRITE", "Router did not provide the write-session token for \(view)/\(tag).")
      throw RouterError("Router did not provide a write-session token. Reconnect and try again.")
    }
    let all = fields + [("_sessionTOKEN", token)]
    let body = all.map { "\(formEncode($0.0))=\(formEncode($0.1))" }.joined(separator: "&")
    let response = try await request("_type=menuData&_tag=\(tag)", body: body, check: true)
    if response.contains("SessionTimeout</IF_ERRORSTR>") {
      _ = try parse(response, context: "signed write \(view)/\(tag)")
    }
    guard response.contains("<IF_ERRORSTR>SUCC</IF_ERRORSTR>") || response.contains("<IF_ERRORTYPE>SUCC</IF_ERRORTYPE>") else {
      let errorText = matches("<IF_ERRORSTR>(.*?)</IF_ERRORSTR>", response).first?.first
        ?? matches("<IF_ERRORTYPE>(.*?)</IF_ERRORTYPE>", response).first?.first
        ?? "No router error field returned"
      DiagnosticsStore.shared.log("ERROR", "WRITE", "Router write \(view)/\(tag) was rejected; routerError=\(errorText.prefix(180)); responseBytes=\(response.utf8.count).")
      throw RouterError("Router rejected the change. No success response was returned.")
    }
    DiagnosticsStore.shared.log("INFO", "WRITE", "Router accepted signed write \(view)/\(tag).")
    return response
  }
  private func matches(_ pattern: String, _ s: String) -> [[String]] {
    let re = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
    return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
  }
  private func parse(_ xml: String, context: String = "router response") throws -> [[String: String]] {
    if xml.contains("SessionTimeout</IF_ERRORSTR>") {
      if !loggedSessionTimeout {
        DiagnosticsStore.shared.log("WARN", "SESSION", "Router XML returned SessionTimeout while reading \(context).")
        loggedSessionTimeout = true
      }
      throw RouterError("SessionTimeout")
    }
    return matches("<Instance>(.*?)</Instance>", xml).map { inst in
      Dictionary(matches("<ParaName>([^<]*)</ParaName>\\s*<ParaValue>([^<]*)</ParaValue>", inst[0]).map { ($0[0], $0[1]) }, uniquingKeysWith: { $1 })
    }
  }
  private func parseObject(_ xml: String, _ objectName: String) throws -> [[String: String]] {
    // Some firmware returns a session-expiry XML envelope before the requested object.
    // Route it through parse() so the shared one-time relogin path can recover.
    if xml.contains("SessionTimeout</IF_ERRORSTR>") {
      _ = try parse(xml, context: objectName)
    }
    let tag = NSRegularExpression.escapedPattern(for: objectName)
    guard let payload = matches("<\\(tag)>(.*?)</\\(tag)>", xml).first?.first else {
      DiagnosticsStore.shared.log("WARN", "PARSER", "Router response did not contain expected object \(objectName); responseBytes=\(xml.utf8.count).")
      return []
    }
    return try parse(payload, context: objectName)
  }
  private func encodedFields(_ xml: String) -> Set<String> {
    let values = matches("<encode>(.*?)</encode>", xml).compactMap { $0.first }
    return Set(values.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } })
  }
  private func randomDigits(_ count: Int) throws -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    guard status == errSecSuccess else { throw RouterError("Could not generate temporary Wi-Fi encryption material.") }
    return bytes.map { String(Int($0) % 10) }.joined()
  }
  private func aesTransform(_ input: Data, keyText: String, ivText: String, operation: CCOperation) throws -> Data {
    let key = Data(SHA256.hash(data: Data(keyText.utf8)))
    let ivHash = Data(SHA256.hash(data: Data(ivText.utf8)))
    let iv = Data(ivHash.prefix(kCCBlockSizeAES128))
    var data = input
    if operation == CCOperation(kCCEncrypt) {
      let padding = (kCCBlockSizeAES128 - data.count % kCCBlockSizeAES128) % kCCBlockSizeAES128
      if padding > 0 { data.append(Data(repeating: 0, count: padding)) }
    }
    guard !data.isEmpty, data.count % kCCBlockSizeAES128 == 0 else {
      throw RouterError("Invalid encrypted Wi-Fi field length.")
    }
    let outputCapacity = data.count + kCCBlockSizeAES128
    var output = Data(count: outputCapacity)
    var moved = 0
    let status: CCCryptorStatus = key.withUnsafeBytes { keyBytes in
      iv.withUnsafeBytes { ivBytes in
        data.withUnsafeBytes { inputBytes in
          output.withUnsafeMutableBytes { outputBytes in
            CCCrypt(
              operation,
              CCAlgorithm(kCCAlgorithmAES),
              CCOptions(0),
              keyBytes.baseAddress,
              kCCKeySizeAES256,
              ivBytes.baseAddress,
              inputBytes.baseAddress,
              data.count,
              outputBytes.baseAddress,
              outputCapacity,
              &moved
            )
          }
        }
      }
    }
    guard status == kCCSuccess else { throw RouterError("The router's Wi-Fi secret could not be encrypted or decrypted safely.") }
    output.count = moved
    if operation == CCOperation(kCCEncrypt) { return output }
    var bytes = [UInt8](output)
    while bytes.last == 0 { bytes.removeLast() }
    return Data(bytes)
  }
  private func aesEncrypt(_ plaintext: String, key: String, iv: String) throws -> String {
    guard !plaintext.isEmpty else { return "" }
    let cipher = try aesTransform(Data(plaintext.utf8), keyText: key, ivText: iv, operation: CCOperation(kCCEncrypt))
    return cipher.base64EncodedString()
  }
  private func aesDecrypt(_ ciphertext: String, key: String, iv: String) throws -> String {
    guard !ciphertext.isEmpty else { return "" }
    guard let data = Data(base64Encoded: ciphertext) else { throw RouterError("Router returned an invalid encrypted Wi-Fi field.") }
    let plain = try aesTransform(data, keyText: key, ivText: iv, operation: CCOperation(kCCDecrypt))
    guard let value = String(data: plain, encoding: .utf8) else { throw RouterError("Router returned a Wi-Fi secret that could not be decoded.") }
    return value
  }
  private func rsaEncryptText(_ value: String) throws -> String {
    let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary
    guard let der = Data(base64Encoded: routerKeyDER),
          let key = SecKeyCreateWithData(der as CFData, attributes, nil),
          let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionPKCS1, Data(value.utf8) as CFData, nil) else {
      throw RouterError("Could not encrypt Wi-Fi key material for this router.")
    }
    return (encrypted as Data).base64EncodedString()
  }
  func snapshot() async throws -> Snapshot {
    try await exclusive {
      var s = Snapshot()
      for i in try await page("ponopticalinfo", "optical_info_lua.lua") {
        if let v = i["RxPower"] { s.rx = Double(v); s.tx = Double(i["TxPower"] ?? ""); s.temp = Double(i["Temp"] ?? "") }
        if let l = i["LosInfo"] {
          s.losReported = true
          let value = l.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
          s.los = ["1", "true", "yes", "on", "los", "loss"].contains(value)
        }
      }
      for i in try await page("statusMgr", "devmgr_statusmgr_lua.lua") {
        let cores = (1...4).compactMap { Double(i["CpuUsage\($0)"] ?? "") }
        if !cores.isEmpty { s.cpu = cores.reduce(0, +) / Double(cores.count) }
        if let m = i["MemUsage"] { s.mem = Double(m) }
        if let u = i["PowerOnTime"] { s.uptime = Int(u) }
      }
      for i in try await page("localNetStatus", "status_lan_info_lua.lua") {
        let id = i["_InstID"] ?? ""
        guard let out = Double(i["OutBytes"] ?? ""), let inn = Double(i["InBytes"] ?? "") else { continue }
        s.links.append(Link(id: id, name: "LAN port \(id.last.map(String.init) ?? "?")", sent: out, received: inn))
      }
      // each network arrives twice (settings, then counters) under one _InstID
      var nets: [String: [String: String]] = [:]
      for i in try parse(await request("_type=menuData&_tag=wlan_wlanstatus_lua.lua"), context: "snapshot/wlan_wlanstatus_lua.lua") {
        if let id = i["_InstID"] { nets[id, default: [:]].merge(i) { $1 } }
      }
      for (id, n) in nets.sorted(by: { $0.key < $1.key }) where n["Enable"] == "1" {
        guard let out = Double(n["TotalBytesSent"] ?? ""), let inn = Double(n["TotalBytesReceived"] ?? "") else { continue }
        let name = [n["ESSID"], n["Band"], n["ChannelInUsed"].map { "ch \($0)" }].compactMap { $0 }.joined(separator: " · ")
        s.links.append(Link(id: id, name: name, sent: out, received: inn))
      }
      s.sent = s.links.reduce(0) { $0 + $1.sent }
      s.received = s.links.reduce(0) { $0 + $1.received }
      for (tag, wifi) in [("wlan_client_stat_lua.lua", true), ("accessdev_landevs_lua.lua", false)] {
        for i in try parse(await request("_type=menuData&_tag=\(tag)"), context: "snapshot/\(tag)") {
          guard let mac = i["MACAddress"]?.uppercased() else { continue }
          let alias = i["AliasName"] ?? ""
          if s.devices.contains(where: { $0.mac == mac }) { continue }
          let link = wifi ? (i["BAND"] ?? "Wi-Fi") : (alias.isEmpty ? "LAN" : alias)
          // F6600P station counters are per wireless client. RXBytes = client upload;
          // TXBytes = client download. Wired clients have no per-device byte counters
          // in the documented accessdev_landevs response, so keep these nil for LAN.
          let downloadBytes = wifi ? UInt64(i["TXBytes"] ?? "") : nil
          let uploadBytes = wifi ? UInt64(i["RXBytes"] ?? "") : nil
          s.devices.append(Device(mac: mac, name: i["HostName"] ?? mac, ip: i["IPAddress"] ?? "", link: link, rssi: i["RSSI"].flatMap(Int.init), downloadBytes: downloadBytes, uploadBytes: uploadBytes))
        }
      }
      return s
    }
  }
  private func pskForAP(_ rows: [[String: String]], apID: String) -> [String: String] {
    rows.first { ($0["_InstID"] ?? "").hasPrefix(apID + ".PSK") } ?? [:]
  }
  private func wepsForAP(_ rows: [[String: String]], apID: String) -> [[String: String]] {
    rows.filter { ($0["_InstID"] ?? "").hasPrefix(apID + ".WEP") }.sorted { ($0["_InstID"] ?? "") < ($1["_InstID"] ?? "") }
  }
  private func usesPSK(_ row: [String: String]) -> Bool {
    ["WPAAuthMode", "11iAuthMode", "WPA3AuthMode"].contains { key in
      let value = row[key] ?? ""
      return value.contains("PSK") || value.contains("SAE")
    }
  }
  private func validateSSID(_ ssid: String) throws {
    guard !ssid.isEmpty, ssid.utf8.count <= 32, ssid.utf8.allSatisfy({ $0 < 128 }) else {
      throw RouterError("Wi-Fi name must be 1–32 ASCII characters.")
    }
  }
  private func validateWiFiPassword(_ password: String) throws {
    guard (8...63).contains(password.utf8.count), password.utf8.allSatisfy({ $0 < 128 }) else {
      throw RouterError("Wi-Fi password must be 8–63 ASCII characters.")
    }
  }
  func setWiFiNetwork(_ id: String, ssid: String, password: String?) async throws {
    try await validateSSID(ssid)
    if let password { try validateWiFiPassword(password) }
    DiagnosticsStore.shared.log("INFO", "WIFI", "Router credential update started; accessPointInstance=\(id), SSIDLength=\(ssid.utf8.count), passwordChangeRequested=\(password != nil). No credential values are logged.")
    try await exclusive {
      try await openMenuView("wlanBasic")
      let xml = try await request("_type=menuData&_tag=wlan_wlansssidconf_lua.lua")
      let aps = try parseObject(xml, "OBJ_WLANAP_ID")
      let psks = try parseObject(xml, "OBJ_WLANPSK_ID")
      let weps = try parseObject(xml, "OBJ_WLANWEPKEY_ID")
      guard let ap = aps.first(where: { $0["_InstID"] == id }) else {
        throw RouterError("The selected Wi-Fi network was not returned by the router.")
      }
      guard let token = writeToken, !token.isEmpty else {
        throw RouterError("The router did not provide the Wi-Fi session token. Reconnect and try again.")
      }
      let psk = pskForAP(psks, apID: id)
      let wepRows = wepsForAP(weps, apID: id)
      let encoded = encodedFields(xml)
      let isPSK = usesPSK(ap)
      var currentPassword = psk["KeyPassphrase"] ?? ""
      if !currentPassword.isEmpty && encoded.contains("KeyPassphrase") {
        currentPassword = try aesDecrypt(currentPassword, key: token, iv: String(token.reversed()))
      }
      let targetPassword = password ?? currentPassword
      if isPSK { try validateWiFiPassword(targetPassword) }
      else if password != nil {
        throw RouterError("This network is not using a WPA/WPA2/WPA3 personal password, so its credential was not changed.")
      }

      let cryptoKey = try randomDigits(16)
      let cryptoIV = try randomDigits(16)
      let encryptedPassword = isPSK ? try aesEncrypt(targetPassword, key: cryptoKey, iv: cryptoIV) : ""
      var encryptedWEPs: [String] = []
      for row in wepRows.prefix(4) {
        var value = row["WEPKey"] ?? ""
        if !value.isEmpty && encoded.contains("WEPKey") {
          value = try aesDecrypt(value, key: token, iv: String(token.reversed()))
        }
        encryptedWEPs.append(try aesEncrypt(value, key: cryptoKey, iv: cryptoIV))
      }
      while encryptedWEPs.count < 4 { encryptedWEPs.append("") }

      var wepIDs = wepRows.prefix(4).enumerated().map { index, row in
        row["_InstID"] ?? "\(id).WEP\(index + 1)"
      }
      while wepIDs.count < 4 { wepIDs.append("\(id).WEP\(wepIDs.count + 1)") }
      let pskID = psk["_InstID"] ?? "\(id).PSK1"
      let encryptionType = ap["EncryptionType"] ?? "WPA2-PSK-AES"

      var fields: [(String, String)] = [
        ("IF_ACTION", "Apply"),
        ("_InstID", id),
        ("_WEPCONIG", (ap["BeaconType"] ?? "") == "Basic" ? "Y" : "N"),
        ("_PSKCONIG", isPSK ? "Y" : "N"),
        ("BeaconType", ap["BeaconType"] ?? ""),
        ("WEPAuthMode", ap["WEPAuthMode"] ?? ""),
        ("WPAAuthMode", ap["WPAAuthMode"] ?? ""),
        ("11iAuthMode", ap["11iAuthMode"] ?? ""),
        ("WPAEncryptType", ap["WPAEncryptType"] ?? ""),
        ("11iEncryptType", ap["11iEncryptType"] ?? ""),
        ("WPA3AuthMode", ap["WPA3AuthMode"] ?? ""),
        ("WPA3EncryptType", ap["WPA3EncryptType"] ?? ""),
        ("_InstID_WEP0", wepIDs[0]),
        ("_InstID_WEP1", wepIDs[1]),
        ("_InstID_WEP2", wepIDs[2]),
        ("_InstID_WEP3", wepIDs[3]),
        ("_InstID_PSK", pskID),
        ("MasterAuthServerIp", ap["MasterAuthServerIp"] ?? ""),
        ("_InstID_GUEST", ap["_InstID_GUEST"] ?? ""),
        ("_GUEST", ap["_GUEST"] ?? "N"),
        ("GuestWifi", ap["GuestWifi"] ?? ""),
        ("Enable", ap["Enable"] ?? "1"),
        ("ESSID", ssid),
        ("ESSIDHideEnable", ap["ESSIDHideEnable"] ?? "0"),
        ("PMFEnable", ap["PMFEnable"] ?? "0"),
        ("EncryptionType", encryptionType),
        ("KeyPassphrase", encryptedPassword),
        ("WEPKeyIndex", ap["WEPKeyIndex"] ?? "1"),
        ("ShowWEPKey", ""),
        ("WEPKey00", encryptedWEPs[0]),
        ("WEPKey01", encryptedWEPs[1]),
        ("WEPKey02", encryptedWEPs[2]),
        ("WEPKey03", encryptedWEPs[3]),
        ("VapIsolationEnable", ap["VapIsolationEnable"] ?? "0"),
        ("MaxUserNum", ap["MaxUserNum"] ?? "32"),
        ("Btn_cancel_WLANSSIDConf", ""),
        ("Btn_apply_WLANSSIDConf", "")
      ]
      if !encryptedPassword.isEmpty || encryptedWEPs.contains(where: { !$0.isEmpty }) {
        fields.append(("encode", try rsaEncryptText("\(cryptoKey)+\(cryptoIV)")))
      }
      _ = try await postSigned("wlanBasic", "wlan_wlansssidconf_lua.lua", fields)

      try await openMenuView("wlanBasic")
      let verifyXML = try await request("_type=menuData&_tag=wlan_wlansssidconf_lua.lua")
      let verifyAPs = try parseObject(verifyXML, "OBJ_WLANAP_ID")
      guard let verifiedAP = verifyAPs.first(where: { $0["_InstID"] == id }),
            verifiedAP["ESSID"] == ssid else {
        DiagnosticsStore.shared.log("ERROR", "WIFI", "SSID read-back mismatch for accessPointInstance=\(id); returnedAccessPoints=\(verifyAPs.count), requestedLength=\(ssid.utf8.count).")
        throw RouterError("The router did not confirm the new Wi-Fi name.")
      }
      if isPSK {
        let verifyToken = writeToken ?? ""
        let verifyPSKs = try parseObject(verifyXML, "OBJ_WLANPSK_ID")
        let verifyPSK = pskForAP(verifyPSKs, apID: id)
        var verifiedPassword = verifyPSK["KeyPassphrase"] ?? ""
        if !verifiedPassword.isEmpty && encodedFields(verifyXML).contains("KeyPassphrase") {
          verifiedPassword = try aesDecrypt(verifiedPassword, key: verifyToken, iv: String(verifyToken.reversed()))
        }
        guard verifiedPassword == targetPassword else {
          DiagnosticsStore.shared.log("ERROR", "WIFI", "Wi-Fi password read-back mismatch for accessPointInstance=\(id).")
          throw RouterError("The router did not confirm the new Wi-Fi password. Check the router settings before retrying.")
        }
      }
      DiagnosticsStore.shared.log("INFO", "WIFI", "Wi-Fi network read-back verified for accessPointInstance=\(id); SSID and applicable credential matched.")
    }
  }
  private func wifiBand(_ row: [String: String]) -> String {
    let raw = [row["Band"], row["WLANViewName"], row["_InstID"]].compactMap { $0 }.joined(separator: " ").lowercased()
    if raw.contains("5ghz") || raw.contains("5 ghz") || raw.contains("rd2") || raw.contains("wlan5") { return "5 GHz" }
    if raw.contains("2.4ghz") || raw.contains("2.4 ghz") || raw.contains("rd1") || raw.contains("wlan1") || raw.contains("wlan2") || raw.contains("wlan3") || raw.contains("wlan4") { return "2.4 GHz" }
    if let range = raw.range(of: #"ap([0-9]+)"#, options: .regularExpression),
       let number = Int(raw[range].dropFirst(2)) {
      return number >= 5 ? "5 GHz" : "2.4 GHz"
    }
    return row["Band"] ?? "Unknown band"
  }
  private func wifiBool(_ value: String?) -> Bool? {
    guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else { return nil }
    if ["1", "true", "yes", "on", "enabled"].contains(value) { return true }
    if ["0", "false", "no", "off", "disabled"].contains(value) { return false }
    return nil
  }
  private func wifiSecurity(_ row: [String: String]) -> String {
    let beacon = (row["BeaconType"] ?? "").lowercased()
    if beacon == "none" || beacon == "open" { return "Open" }
    if beacon == "basic" { return "WEP" }
    if beacon == "wpa" { return "WPA" }
    if beacon == "wpaand11i" { return "WPA/WPA2" }
    if beacon == "11i" {
      return row["WPA3AuthMode"] == nil ? "WPA2" : "WPA2/WPA3"
    }
    if let mode = row["EncryptionType"], !mode.isEmpty { return mode }
    return beacon.isEmpty ? "Unknown" : (row["BeaconType"] ?? "Unknown")
  }
  private func availableChannels(for radio: [String: String], channelRows: [[String: String]]) -> [Int] {
    let band = wifiBand(radio)
    let width = radio["BandWidth"] ?? radio["ChannelWidth"] ?? ""
    let country = radio["CountryCode"] ?? ""
    let matching = channelRows.first {
      wifiBand($0) == band &&
      ($0["BandWidth"] ?? "") == width &&
      ($0["CountryCode"] ?? "") == country
    } ?? channelRows.first {
      wifiBand($0) == band && ($0["BandWidth"] ?? "") == width
    }
    let raw = matching?["ChannelList"] ?? radio["ChannelList"] ?? ""
    let maximum = band == "2.4 GHz" ? 14 : 233
    let valid = raw.components(separatedBy: CharacterSet(charactersIn: ",; /|"))
      .compactMap(Int.init)
      .filter { $0 >= 1 && $0 <= maximum }
    return Array(Set(valid)).sorted()
  }
  func wifiConfiguration() async throws -> WiFiConfiguration {
    try await exclusive {
      // Keep the same whole-page parser path that was working on this F6600P.
      // This firmware's radio response contains multiple XML objects; extracting
      // OBJ_WLANSETTING_ID separately caused the app to terminate before parsing
      // completed on the user's device.
      DiagnosticsStore.shared.log("DEBUG", "WIFI", "Reading radio settings with the standard wlanBasic page parser.")
      let radioRows = try await page("wlanBasic", "wlan_wlanbasicadconf_lua.lua")
      DiagnosticsStore.shared.log("DEBUG", "WIFI", "Radio page parsed; records=\(radioRows.count).")
      let powerRows = try await page("wlanBasic", "wlan_wlanbasiconoff_lua.lua")
      DiagnosticsStore.shared.log("DEBUG", "WIFI", "Radio power page parsed; records=\(powerRows.count).")
      let ssidRows = try await page("wlanBasic", "wlan_wlansssidconf_lua.lua")
      DiagnosticsStore.shared.log("DEBUG", "WIFI", "SSID page parsed; records=\(ssidRows.count).")

      var powerByBand: [String: Bool] = [:]
      for row in powerRows where row["Band"] != nil {
        if let enabled = wifiBool(row["RadioStatus"]) {
          powerByBand[wifiBand(row)] = enabled
        }
      }

      let radios = radioRows
        .filter { $0["Band"] != nil && ($0["Channel"] != nil || $0["BandWidth"] != nil || $0["Standard"] != nil) }
        .map { row in
          let band = wifiBand(row)
          let auto = wifiBool(row["AutoChannelEnabled"]) == true
          let channelValue = (row["Channel"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
          let channel = auto ? "Auto" : (channelValue.isEmpty || channelValue == "NULL" ? "Not reported" : channelValue)
          let width = row["BandWidth"] ?? row["ChannelWidth"] ?? "Not reported"
          let standard = row["Standard"] ?? "Not reported"
          let enabled = powerByBand[band] ?? wifiBool(row["RadioStatus"]) ?? wifiBool(row["Enable"])
          let availableChannels = (row["ChannelList"] ?? "")
            .components(separatedBy: CharacterSet(charactersIn: ",; /|"))
            .compactMap(Int.init)
            .filter { $0 >= 1 && $0 <= (band == "2.4 GHz" ? 14 : 233) }
          return WiFiRadio(id: row["_InstID"] ?? band, band: band, enabled: enabled, channel: channel, channelWidth: width, standard: standard, availableChannels: Array(Set(availableChannels)).sorted())
        }

      let networks = ssidRows
        .filter { $0["ESSID"] != nil }
        .map { row in
          let fallbackID = row["Alias"] ?? row["ESSID"] ?? "network"
          return WiFiNetwork(
            id: row["_InstID"] ?? fallbackID,
            ssid: row["ESSID"] ?? "Unnamed network",
            band: wifiBand(row),
            enabled: wifiBool(row["Enable"]),
            hidden: wifiBool(row["ESSIDHideEnable"]),
            security: wifiSecurity(row),
            associatedClients: row["AssociatedClients"].flatMap(Int.init)
          )
        }

      DiagnosticsStore.shared.log("INFO", "WIFI", "Parsed Wi-Fi configuration with standard parser: radios=\(radios.count), networks=\(networks.count).")
      return WiFiConfiguration(radios: radios, networks: networks)
    }
  }
  func scanWiFiNeighbors() async throws -> [WiFiNeighbor] {
    DiagnosticsStore.shared.log("INFO", "WIFI", "Starting nearby access-point scan for 2.4 GHz and 5 GHz.")
    return try await exclusive {
      var found: [WiFiNeighbor] = []
      var seen = Set<String>()
      for (band, queryValue) in [("2.4 GHz", "ScanAP"), ("5 GHz", "ScanAP5g")] {
        try await openMenuView("wlanStaScanAP")
        guard let pageToken = writeToken, !pageToken.isEmpty else {
          throw RouterError("The router did not issue a scan-page token.")
        }
        let xml = try await request("_type=menuData&_tag=wlan_sta_wlan_profile_lua.lua&APGetFrom=\(queryValue)&_sessionTOKEN=\(formEncode(pageToken))")
        let rows = try parse(xml, context: "Wi-Fi scan \(band)")
        DiagnosticsStore.shared.log("DEBUG", "WIFI", "\(band) scan returned \(rows.count) rows.")
        for row in rows {
          let ssid = row["Essid"] ?? ""
          let bssid = row["MacAddr"] ?? ""
          let maximumChannel = band == "2.4 GHz" ? 14 : 233
          let channel = Int(row["Channel"] ?? "").flatMap { (1...maximumChannel).contains($0) ? $0 : nil }
          let secondary = Int(row["ScndChannel"] ?? "").flatMap { (1...233).contains($0) ? $0 : nil }
          let identity = "\(band)|\(bssid.uppercased())|\(ssid)|\(channel ?? 0)"
          guard seen.insert(identity).inserted else { continue }
          found.append(WiFiNeighbor(
            ssid: ssid,
            bssid: bssid,
            band: band,
            signal: row["Signal"] ?? "–",
            noise: row["Noise"] ?? "–",
            channel: channel,
            secondaryChannel: secondary
          ))
        }
      }
      DiagnosticsStore.shared.log("INFO", "WIFI", "Nearby scan completed; found \(found.count) networks.")
      return found
    }
  }
  func qosStatus() async throws -> QoSStatus {
    try await exclusive {
      var result = QoSStatus()
      var policerRows: [[String: String]] = []
      var classifierRows: [[String: String]] = []
      func makeRules(_ rows: [[String: String]], _ kind: String) -> [QoSRule] {
        rows.enumerated().map { index, row in
          let name = row["Alias"] ?? row["Name"] ?? "\(kind) \(index + 1)"
          let enabled = row["Enable"].map { $0 == "1" || $0.lowercased() == "true" }
          let details: String
          switch kind {
          case "Queue":
            details = [row["SchedulerAlgorithm"], row["QueueInterface"], row["Weight"].map { "Weight \($0)" }, row["ShapingRate"].map { "Shaping \($0)" }].compactMap { $0 }.joined(separator: " · ")
          case "Policer":
            details = [row["CommittedRate"].map { "Committed \($0) bps" }, row["MeterType"]].compactMap { $0 }.joined(separator: " · ")
          default:
            details = [row["Interface"], row["ShapingRate"].map { "Rate \($0) bps" }].compactMap { $0 }.joined(separator: " · ")
          }
          return QoSRule(id: row["_InstID"] ?? "\(kind)-\(index)", kind: kind, name: name, enabled: enabled, details: details.isEmpty ? "Router-defined settings" : details)
        }
      }
      do {
        let rows = try await page("qosQueue", "qos_queue_lua.lua")
        result.queues = makeRules(rows, "Queue")
        DiagnosticsStore.shared.log("INFO", "QOS", "Queue endpoint returned \(rows.count) records.")
      } catch {
        result.unavailable.append("Queues: \(error.localizedDescription)")
        DiagnosticsStore.shared.log("WARN", "QOS", "Queue endpoint unavailable: \(error.localizedDescription)")
      }
      do {
        policerRows = try await page("qosSpeed", "qos_speed_lua.lua")
        result.policers = makeRules(policerRows, "Policer")
        DiagnosticsStore.shared.log("INFO", "QOS", "Policer endpoint returned \(policerRows.count) records.")
      } catch {
        result.unavailable.append("Policers: \(error.localizedDescription)")
        DiagnosticsStore.shared.log("WARN", "QOS", "Policer endpoint unavailable: \(error.localizedDescription)")
      }
      do {
        let rows = try await page("qosShaper", "qos_shaper_lua.lua")
        result.shapers = makeRules(rows, "Shaper")
        DiagnosticsStore.shared.log("INFO", "QOS", "Shaper endpoint returned \(rows.count) records.")
      } catch {
        result.unavailable.append("Shapers: \(error.localizedDescription)")
        DiagnosticsStore.shared.log("WARN", "QOS", "Shaper endpoint unavailable: \(error.localizedDescription)")
      }
      do {
        classifierRows = try await page("qosType", "qos_type_lua.lua")
        DiagnosticsStore.shared.log("INFO", "QOS", "Classifier endpoint returned \(classifierRows.count) records.")
        var limits: [String: DeviceSpeedLimit] = [:]
        for rule in classifierRows {
          let alias = rule["Alias"] ?? ""
          guard alias.hasPrefix("ZTEMonitor_") else { continue }
          let direction: String
          if alias.hasSuffix("_UP") { direction = "UP" }
          else if alias.hasSuffix("_DOWN") { direction = "DOWN" }
          else { continue }
          let rawMAC = direction == "UP" ? (rule["MACSrc"] ?? "") : (rule["MACDest"] ?? "")
          let mac = normalizedMAC(rawMAC)
          guard !mac.isEmpty, mac != "00:00:00:00:00:00",
                let policerID = rule["PolicerQueue"],
                let policer = policerRows.first(where: { $0["_InstID"] == policerID }),
                let rate = Double(policer["CommittedRate"] ?? "") else { continue }
          var limit = limits[mac] ?? DeviceSpeedLimit(mac: mac, downloadMbps: nil, uploadMbps: nil)
          if direction == "UP" { limit.uploadMbps = rate / 1_000_000 }
          else { limit.downloadMbps = rate / 1_000_000 }
          limits[mac] = limit
        }
        result.deviceLimits = limits.values.sorted { $0.mac < $1.mac }
      } catch {
        result.unavailable.append("Per-device QoS rules: \(error.localizedDescription)")
        DiagnosticsStore.shared.log("WARN", "QOS", "Per-device classifier endpoint unavailable: \(error.localizedDescription)")
      }
      DiagnosticsStore.shared.log("INFO", "QOS", "QoS read finished: queues=\(result.queues.count), policers=\(result.policers.count), shapers=\(result.shapers.count), deviceLimits=\(result.deviceLimits.count), unavailable=\(result.unavailable.count).")
      if result.queues.isEmpty && result.policers.isEmpty && result.shapers.isEmpty && result.deviceLimits.isEmpty {
        DiagnosticsStore.shared.log("WARN", "QOS", "All QoS collections are empty; verify firmware support and returned instance structures.")
      }
      return result
    }
  }
  private func qosRateBps(_ mbps: Double) throws -> String {
    guard mbps.isFinite, mbps >= 0.008192, mbps <= 100 else {
      throw RouterError("Speed limit must be between 0.008192 and 100 Mbps.")
    }
    return String(Int((mbps * 1_000_000).rounded()))
  }
  private func qosAlias(_ mac: String, _ direction: String) -> String {
    "ZTEMonitor_\(mac.replacingOccurrences(of: ":", with: ""))_\(direction)"
  }
  private func deleteQoSRecord(_ view: String, _ tag: String, _ row: [String: String]) async throws {
    guard let instance = row["_InstID"], !instance.isEmpty else {
      throw RouterError("A QoS rule is missing its router instance ID; it cannot be safely removed.")
    }
    var fields: [(String, String)] = [("IF_ACTION", "Delete"), ("_InstID", instance)]
    if let alias = row["Alias"], !alias.isEmpty { fields.append(("Alias", alias)) }
    _ = try await postSigned(view, tag, fields)
  }
  private func upsertQoSPolicer(alias: String, rateBps: String, rows: [[String: String]]) async throws -> (id: String, created: Bool) {
    let existing = rows.first { $0["Alias"] == alias }
    let id = existing?["_InstID"] ?? "-1"
    let fields: [(String, String)] = [
      ("IF_ACTION", "Apply"),
      ("_InstID", id),
      ("Enable", "1"),
      ("Alias", alias),
      ("MeterType", "SimpleTokenBucket"),
      ("CommittedRate", rateBps),
      ("CommittedBurstSize", existing?["CommittedBurstSize"] ?? "1500"),
      ("ExcessBurstSize", existing?["ExcessBurstSize"] ?? "1500"),
      ("PeakRate", existing?["PeakRate"] ?? rateBps),
      ("PeakBurstSize", existing?["PeakBurstSize"] ?? "1500"),
      ("ConformingAction", existing?["ConformingAction"] ?? "Null"),
      ("PartialConformingAction", existing?["PartialConformingAction"] ?? "Null"),
      ("NonConformingAction", existing?["NonConformingAction"] ?? "Drop")
    ]
    DiagnosticsStore.shared.log("INFO", "QOS", "Writing policer alias=\(alias), rate=\(rateBps) bps, existing=\(existing != nil).")
    _ = try await postSigned("qosSpeed", "qos_speed_lua.lua", fields)
    let refreshed = try await page("qosSpeed", "qos_speed_lua.lua")
    guard let saved = refreshed.first(where: { $0["Alias"] == alias }),
          let savedID = saved["_InstID"], !savedID.isEmpty,
          saved["CommittedRate"] == rateBps else {
      DiagnosticsStore.shared.log("ERROR", "QOS", "Policer read-back mismatch for alias=\(alias), requestedRate=\(rateBps), returnedRows=\(refreshed.count).")
      throw RouterError("The router did not confirm the QoS policer rate.")
    }
    DiagnosticsStore.shared.log("INFO", "QOS", "Policer verified: alias=\(alias), instance=\(savedID), rate=\(rateBps) bps.")
    return (savedID, existing == nil)
  }
  private func upsertQoSClassifier(mac: String, direction: String, policerID: String, rows: [[String: String]]) async throws {
    let alias = qosAlias(mac, direction)
    let existing = rows.first { $0["Alias"] == alias }
    let instance = existing?["_InstID"] ?? "-1"
    let zeroMAC = "00:00:00:00:00:00"
    let sourceMAC = direction == "UP" ? mac : zeroMAC
    let destinationMAC = direction == "DOWN" ? mac : zeroMAC
    let fields: [(String, String)] = [
      ("IF_ACTION", "Apply"),
      ("_InstID", instance),
      ("Enable", "1"),
      ("Alias", alias),
      ("Order", existing?["Order"] ?? ""),
      ("AllInterface", "1"),
      ("DevIn", "LAN"),
      ("MACSrc", sourceMAC),
      ("MACDest", destinationMAC),
      ("VlanPrio", "-1"),
      ("VlanID", ""),
      ("L2Protocol", "IP"),
      ("IPSrc", ""),
      ("IPSrcMask", ""),
      ("IPDest", ""),
      ("IPDestMask", ""),
      ("L3ProtocolList", ""),
      ("DSCPCheck", "-1"),
      ("SrcPort", "-1"),
      ("SrcPortMax", "-1"),
      ("DestPort", "-1"),
      ("DestPortMax", "-1"),
      ("TcpAck", "0"),
      ("VlanPrioMark", "-1"),
      ("DscpMark", "-1"),
      ("PolicerQueue", policerID),
      ("TrafficClass", "1")
    ]
    DiagnosticsStore.shared.log("INFO", "QOS", "Writing classifier alias=\(alias), policerInstance=\(policerID), direction=\(direction).")
    _ = try await postSigned("qosType", "qos_type_lua.lua", fields)
    let refreshed = try await page("qosType", "qos_type_lua.lua")
    guard let saved = refreshed.first(where: { $0["Alias"] == alias }),
          saved["PolicerQueue"] == policerID,
          saved["Enable"] == "1" else {
      DiagnosticsStore.shared.log("ERROR", "QOS", "Classifier read-back mismatch for alias=\(alias), expectedPolicer=\(policerID), returnedRows=\(refreshed.count).")
      throw RouterError("The router did not confirm the device QoS classifier.")
    }
    DiagnosticsStore.shared.log("INFO", "QOS", "Classifier verified: alias=\(alias), policerInstance=\(policerID).")
  }
  private func configureQoSDirection(mac: String, direction: String, rateMbps: Double?, classifierRows: [[String: String]], policerRows: [[String: String]]) async throws {
    let ruleAlias = qosAlias(mac, direction)
    let profileAlias = ruleAlias + "_POLICER"
    let existingRule = classifierRows.first { $0["Alias"] == ruleAlias }
    let existingProfile = policerRows.first { $0["Alias"] == profileAlias }

    guard let rateMbps else {
      if let existingRule { try await deleteQoSRecord("qosType", "qos_type_lua.lua", existingRule) }
      if let existingProfile {
        let profileID = existingProfile["_InstID"] ?? ""
        let remainingRules = try await page("qosType", "qos_type_lua.lua")
        let stillUsed = remainingRules.contains { $0["PolicerQueue"] == profileID }
        if !stillUsed { try await deleteQoSRecord("qosSpeed", "qos_speed_lua.lua", existingProfile) }
      }
      return
    }

    let rate = try qosRateBps(rateMbps)
    let policer = try await upsertQoSPolicer(alias: profileAlias, rateBps: rate, rows: try await page("qosSpeed", "qos_speed_lua.lua"))
    do {
      let classifiers = try await page("qosType", "qos_type_lua.lua")
      try await upsertQoSClassifier(mac: mac, direction: direction, policerID: policer.id, rows: classifiers)
    } catch {
      if policer.created {
        let cleanupRows = try? await page("qosSpeed", "qos_speed_lua.lua")
        if let created = cleanupRows?.first(where: { $0["Alias"] == profileAlias }) {
          try? await deleteQoSRecord("qosSpeed", "qos_speed_lua.lua", created)
        }
      }
      throw error
    }
  }
  func setDeviceSpeedLimits(_ mac: String, downloadMbps: Double?, uploadMbps: Double?) async throws {
    let target = normalizedMAC(mac)
    guard !target.isEmpty, target != "00:00:00:00:00:00" else { throw RouterError("Invalid device MAC address.") }
    let label = DiagnosticsStore.maskedMAC(target)
    let downLabel = downloadMbps.map { String(format: "%.4f", $0) } ?? "remove"
    let upLabel = uploadMbps.map { String(format: "%.4f", $0) } ?? "remove"
    DiagnosticsStore.shared.log("INFO", "QOS", "Applying device caps for \(label): download=\(downLabel) Mbps, upload=\(upLabel) Mbps.")
    try await exclusive {
      let policers = try await page("qosSpeed", "qos_speed_lua.lua")
      let classifiers = try await page("qosType", "qos_type_lua.lua")
      // Reject rates before writing any object.
      if let downloadMbps { _ = try qosRateBps(downloadMbps) }
      if let uploadMbps { _ = try qosRateBps(uploadMbps) }
      try await configureQoSDirection(mac: target, direction: "DOWN", rateMbps: downloadMbps, classifierRows: classifiers, policerRows: policers)
      let refreshedPolicers = try await page("qosSpeed", "qos_speed_lua.lua")
      let refreshedClassifiers = try await page("qosType", "qos_type_lua.lua")
      try await configureQoSDirection(mac: target, direction: "UP", rateMbps: uploadMbps, classifierRows: refreshedClassifiers, policerRows: refreshedPolicers)
      let finalPolicers = try await page("qosSpeed", "qos_speed_lua.lua")
      let finalClassifiers = try await page("qosType", "qos_type_lua.lua")
      func verifiedRate(_ direction: String) -> Double? {
        let alias = qosAlias(target, direction)
        guard let rule = finalClassifiers.first(where: { $0["Alias"] == alias }),
              let profileID = rule["PolicerQueue"],
              let profile = finalPolicers.first(where: { $0["_InstID"] == profileID }),
              let raw = Double(profile["CommittedRate"] ?? "") else { return nil }
        return raw / 1_000_000
      }
      let verifiedDownload = verifiedRate("DOWN")
      let verifiedUpload = verifiedRate("UP")
      let downloadOK: Bool
      if let requested = downloadMbps, let verified = verifiedDownload {
        downloadOK = abs(requested - verified) < 0.00001
      } else if downloadMbps == nil {
        downloadOK = !finalClassifiers.contains(where: { $0["Alias"] == qosAlias(target, "DOWN") })
      } else {
        downloadOK = false
      }
      let uploadOK: Bool
      if let requested = uploadMbps, let verified = verifiedUpload {
        uploadOK = abs(requested - verified) < 0.00001
      } else if uploadMbps == nil {
        uploadOK = !finalClassifiers.contains(where: { $0["Alias"] == qosAlias(target, "UP") })
      } else {
        uploadOK = false
      }
      DiagnosticsStore.shared.log("INFO", "QOS", "Final verification for \(label): download=\(verifiedDownload.map { String(format: "%.4f", $0) } ?? "missing"), upload=\(verifiedUpload.map { String(format: "%.4f", $0) } ?? "missing"), downloadOK=\(downloadOK), uploadOK=\(uploadOK).")
      guard downloadOK && uploadOK else {
        DiagnosticsStore.shared.log("ERROR", "QOS", "Device cap verification failed for \(label).")
        throw RouterError("The router did not confirm both per-device speed limits. Review QoS settings before retrying.")
      }
      DiagnosticsStore.shared.log("INFO", "QOS", "Device cap operation completed and read-back matched for \(label).")
    }
  }
  func setWiFiChannel(_ band: String, _ channel: String) async throws {
    guard band == "2.4 GHz" || band == "5 GHz" else { throw RouterError("Unknown Wi-Fi band.") }
    let requested = channel.trimmingCharacters(in: .whitespacesAndNewlines)
    DiagnosticsStore.shared.log("INFO", "WIFI", "Changing \(band) channel to \(requested).")
    guard requested.lowercased() == "auto" || Int(requested) != nil else { throw RouterError("Choose a valid channel or Auto.") }
    try await exclusive {
      try await openMenuView("wlanBasic")
      let beforeXML = try await request("_type=menuData&_tag=wlan_wlanbasicadconf_lua.lua")
      let radioRows = try parseObject(beforeXML, "OBJ_WLANSETTING_ID")
      let channelRows = try parseObject(beforeXML, "OBJ_CHANNEL_ID")
      guard let radio = radioRows.first(where: { wifiBand($0) == band }),
            let instance = radio["_InstID"], !instance.isEmpty else {
        throw RouterError("Router did not return the \(band) radio configuration.")
      }
      let legal = availableChannels(for: radio, channelRows: channelRows)
      if let number = Int(requested), !legal.isEmpty, !legal.contains(number) {
        throw RouterError("Channel \(number) is not allowed by the router for \(band).")
      }
      var fields: [(String, String)] = [("IF_ACTION", "Apply"), ("_InstID", instance)]
      if requested.lowercased() == "auto" {
        fields.append(("AutoChannelEnabled", "1"))
      } else {
        fields.append(("AutoChannelEnabled", "0"))
        fields.append(("Channel", requested))
      }
      _ = try await postSigned("wlanBasic", "wlan_wlanbasicadconf_lua.lua", fields)
      let after = try await page("wlanBasic", "wlan_wlanbasicadconf_lua.lua")
      guard let updated = after.first(where: { $0["_InstID"] == instance }) else {
        throw RouterError("Router did not return the radio after the change.")
      }
      if requested.lowercased() == "auto" {
        guard wifiBool(updated["AutoChannelEnabled"]) == true else {
          throw RouterError("Router did not confirm automatic channel selection.")
        }
      } else if Int(updated["Channel"] ?? "") != Int(requested) || wifiBool(updated["AutoChannelEnabled"]) == true {
        DiagnosticsStore.shared.log("ERROR", "WIFI", "Channel read-back mismatch for \(band): requested=\(requested), actual=\(updated["Channel"] ?? "missing"), auto=\(updated["AutoChannelEnabled"] ?? "missing").")
        throw RouterError("Router read-back does not match the requested channel. Check the Wi-Fi settings before retrying.")
      }
      DiagnosticsStore.shared.log("INFO", "WIFI", "Channel change verified for \(band): requested=\(requested).")
    }
  }
  private func normalizedMAC(_ value: String) -> String {
    let hex = value.filter { $0.isHexDigit }.uppercased()
    guard hex.count == 12 else { return "" }
    return stride(from: 0, to: 12, by: 2).map { index in
      let start = hex.index(hex.startIndex, offsetBy: index)
      let end = hex.index(start, offsetBy: 2)
      return String(hex[start..<end])
    }.joined(separator: ":")
  }
  private func ruleMAC(_ row: [String: String]) -> String {
    for key in ["SrcMacAddr", "MACAddress", "MacAddress"] {
      let value = normalizedMAC(row[key] ?? "")
      if !value.isEmpty { return value }
    }
    return ""
  }
  func setBlocked(_ mac: String, _ on: Bool, recipe: BlockRecipe) async throws {
    _ = recipe
    let targetMAC = normalizedMAC(mac)
    guard !targetMAC.isEmpty else { throw RouterError("Invalid device MAC address.") }
    DiagnosticsStore.shared.log("INFO", "FIREWALL", "\(on ? "Blocking" : "Unblocking") Internet for device \(DiagnosticsStore.maskedMAC(targetMAC)).")
    try await exclusive {
      let globalRows = try await page("filterCriteria", "firewall_filterglobal_lua.lua")
      guard let global = globalRows.first else { throw RouterError("Router did not return its MAC-filter settings.") }
      let target = (global["MacFilterTarget"] ?? "").lowercased()
      guard target != "permit" else {
        throw RouterError("The router is in whitelist mode. Changing it could disconnect other devices, so this action was refused.")
      }
      guard target == "discard" else {
        throw RouterError("The router's MAC-filter mode is unknown. No changes were made.")
      }

      let currentRules = try await page("filterCriteria", "firewall_macfilterv3_lua.lua")
      let matches = currentRules.filter { ruleMAC($0) == targetMAC }

      if on {
        if !matches.isEmpty { return }
        if global["MacFilterEnable"] != "1" {
          var fields: [(String, String)] = [
            ("IF_ACTION", "Apply"),
            ("_InstID", global["_InstID"] ?? ""),
            ("MacFilterEnable", "1"),
            ("MacFilterTarget", "Discard")
          ]
          if let value = global["UrlFilterEnable"], !value.isEmpty { fields.append(("UrlFilterEnable", value)) }
          if let value = global["UrlFilterTarget"], !value.isEmpty { fields.append(("UrlFilterTarget", value)) }
          _ = try await postSigned("filterCriteria", "firewall_filterglobal_lua.lua", fields)
          let check = try await page("filterCriteria", "firewall_filterglobal_lua.lua")
          guard check.first?["MacFilterEnable"] == "1", (check.first?["MacFilterTarget"] ?? "").lowercased() == "discard" else {
            throw RouterError("Router did not confirm that the MAC blacklist was enabled.")
          }
        }
        var fields: [(String, String)] = [
          ("IF_ACTION", "Apply"),
          ("_InstID", "-1"),
          ("Name", "ZTEMonitor \(targetMAC.replacingOccurrences(of: ":", with: "").suffix(6))"),
          ("Type", "Route"),
          ("SrcMacAddr", targetMAC),
          ("DstMacAddr", "00:00:00:00:00:00"),
          ("Protocol", "ALL")
        ]
        for (index, octet) in targetMAC.split(separator: ":").enumerated() {
          fields.append(("sub_SrcMacAddr\(index)", String(octet)))
          fields.append(("sub_DstMacAddr\(index)", "00"))
        }
        _ = try await postSigned("filterCriteria", "firewall_macfilterv3_lua.lua", fields)
        let verify = try await page("filterCriteria", "firewall_macfilterv3_lua.lua")
        guard verify.contains(where: { ruleMAC($0) == targetMAC }) else {
          throw RouterError("The router did not confirm the new block rule. Check the router before retrying.")
        }
      } else {
        for rule in matches {
          guard let instance = rule["_InstID"], !instance.isEmpty else { throw RouterError("Router rule ID is missing; cannot safely remove this block.") }
          var fields: [(String, String)] = [("IF_ACTION", "Delete"), ("_InstID", instance)]
          for key in ["Name", "Type", "SrcMacAddr", "DstMacAddr", "Protocol"] {
            if let value = rule[key], !value.isEmpty { fields.append((key, value)) }
          }
          for (index, octet) in targetMAC.split(separator: ":").enumerated() {
            fields.append(("sub_SrcMacAddr\(index)", String(octet)))
          }
          _ = try await postSigned("filterCriteria", "firewall_macfilterv3_lua.lua", fields)
        }
        let verify = try await page("filterCriteria", "firewall_macfilterv3_lua.lua")
        guard !verify.contains(where: { ruleMAC($0) == targetMAC }) else {
          throw RouterError("The router still reports this device as blocked.")
        }
      }
    }
  }
  func reboot() async throws {
    DiagnosticsStore.shared.log("WARN", "MAINTENANCE", "Router reboot requested.")
    try await exclusive {
      _ = try await request("_type=menuView&_tag=rebootAndReset&Menu3Location=0")
      let body = "IF_ACTION=Restart&Btn_restart=&_sessionTOKEN=\(try await token())"
      let reply = try await request("_type=menuData&_tag=devmgr_restartmgr_lua.lua", body: body, check: true)
      guard reply.contains(">SUCC") else {
        DiagnosticsStore.shared.log("ERROR", "MAINTENANCE", "Router reboot response did not contain SUCC marker.")
        throw RouterError("Reboot rejected")
      }
      DiagnosticsStore.shared.log("INFO", "MAINTENANCE", "Router accepted reboot command; connection will be interrupted.")
      loggedIn = false
    }
  }
  func logout() async {
    guard loggedIn else { return }
    loggedIn = false
    _ = try? await request("_type=loginData&_tag=logout_entry", body: "IF_LogOff=1")
  }
}
