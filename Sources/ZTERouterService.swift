import Foundation
import CryptoKit
import Security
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
  private func request(_ query: String, body: String? = nil, check: Bool = false) async throws -> String {
    guid += 1
    let stamp = query.isEmpty ? "" : "?\(query)&_=\(guid)"
    guard let url = URL(string: "\(creds.host)/\(stamp)") else { throw RouterError("Bad router address") }
    var r = URLRequest(url: url)
    if let body {
      r.httpMethod = "POST"; r.httpBody = Data(body.utf8)
      r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
      if check { r.setValue(try sign(body), forHTTPHeaderField: "Check") }
    }
    let (data, resp) = try await session.data(for: r)
    guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw RouterError("Router returned an HTTP error") }
    return String(decoding: data, as: UTF8.self)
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
    _ = try await request("")
    let t = try await token()
    let salt = try await request("_type=loginData&_tag=login_token")
      .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    let reply = json(try await request("_type=loginData&_tag=login_entry", body: "action=login&Password=\(sha(creds.password + salt))&Username=\(enc(creds.user))&_sessionTOKEN=\(enc(t))"))
    let msg = reply["loginErrMsg"] as? String ?? ""
    let lock = Int("\(reply["lockingTime"] ?? 0)") ?? 0
    guard !reply.isEmpty, msg.isEmpty, lock == 0 else { throw RouterError(msg.isEmpty ? "Login failed or locked" : msg) }
    _ = try await request("")
    loggedIn = true
  }
  /// Serialises operations: the router needs view-then-data with nothing in between.
  private func exclusive<T>(_ work: () async throws -> T) async throws -> T {
    while busy { try await Task.sleep(for: .milliseconds(50)) }
    busy = true; defer { busy = false }
    if !loggedIn { try await login() }
    do {
      let v = try await work()
      return v
    } catch let e as RouterError where e.errorDescription == "SessionTimeout" {
      try await login()
      return try await work()
    }
  }
  private func page(_ view: String, _ tag: String) async throws -> [[String: String]] {
    _ = try await request("_type=menuView&_tag=\(view)&Menu3Location=0")
    return try parse(await request("_type=menuData&_tag=\(tag)"))
  }
  private func matches(_ pattern: String, _ s: String) -> [[String]] {
    let re = try! NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators)
    return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" } }
  }
  private func parse(_ xml: String) throws -> [[String: String]] {
    if xml.contains("SessionTimeout</IF_ERRORSTR>") { throw RouterError("SessionTimeout") }
    return matches("<Instance>(.*?)</Instance>", xml).map { inst in
      Dictionary(matches("<ParaName>([^<]*)</ParaName>\\s*<ParaValue>([^<]*)</ParaValue>", inst[0]).map { ($0[0], $0[1]) }, uniquingKeysWith: { $1 })
    }
  }
  func snapshot() async throws -> Snapshot {
    try await exclusive {
      var s = Snapshot()
      for i in try await page("ponopticalinfo", "optical_info_lua.lua") {
        if let v = i["RxPower"] { s.rx = Double(v); s.tx = Double(i["TxPower"] ?? ""); s.temp = Double(i["Temp"] ?? "") }
        if let l = i["LosInfo"] { s.los = l == "1" }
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
      for i in try parse(await request("_type=menuData&_tag=wlan_wlanstatus_lua.lua")) {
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
        for i in try parse(await request("_type=menuData&_tag=\(tag)")) {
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
  func wifiConfiguration() async throws -> WiFiConfiguration {
    try await exclusive {
      let radioRows = try await page("wlanBasic", "wlan_wlanbasicadconf_lua.lua")
      let powerRows = try await page("wlanBasic", "wlan_wlanbasiconoff_lua.lua")
      let ssidRows = try await page("wlanBasic", "wlan_wlansssidconf_lua.lua")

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
          return WiFiRadio(id: row["_InstID"] ?? band, band: band, enabled: enabled, channel: channel, channelWidth: width, standard: standard)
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

      return WiFiConfiguration(radios: radios, networks: networks)
    }
  }
  func setBlocked(_ mac: String, _ on: Bool, recipe: BlockRecipe) async throws {
    let template = on ? recipe.block : recipe.unblock
    guard !recipe.data.isEmpty, !template.isEmpty else { throw RouterError("Set up the block request in Settings first") }
    try await exclusive {
      let rows = try await page(recipe.view, recipe.data)
      let inst = rows.first { $0.values.contains { $0.caseInsensitiveCompare(mac) == .orderedSame } }?["_InstID"]
      if template.contains("{instid}") && inst == nil { throw RouterError("No router rule found for \(mac)") }
      let body = template.replacingOccurrences(of: "{mac}", with: enc(mac)).replacingOccurrences(of: "{instid}", with: enc(inst ?? "")) + "&_sessionTOKEN=\(enc(try await token()))"
      let reply = try await request("_type=menuData&_tag=\(recipe.data)", body: body, check: true)
      guard reply.contains(">SUCC") else { throw RouterError("Router rejected the block request") }
    }
  }
  func reboot() async throws {
    try await exclusive {
      _ = try await request("_type=menuView&_tag=rebootAndReset&Menu3Location=0")
      let body = "IF_ACTION=Restart&Btn_restart=&_sessionTOKEN=\(try await token())"
      let reply = try await request("_type=menuData&_tag=devmgr_restartmgr_lua.lua", body: body, check: true)
      guard reply.contains(">SUCC") else { throw RouterError("Reboot rejected") }
      loggedIn = false
    }
  }
  func logout() async {
    guard loggedIn else { return }
    loggedIn = false
    _ = try? await request("_type=loginData&_tag=logout_entry", body: "IF_LogOff=1")
  }
}
