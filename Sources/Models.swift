import Foundation
import Security
struct Credentials: Codable { var host = "http://192.168.1.1", user = "admin", password = "" }
struct Device: Identifiable, Hashable {
  var mac, name, ip, link: String
  var rssi: Int?
  // Station counters reported by wlan_client_stat_lua.lua (Wi-Fi clients only).
  // TXBytes is traffic sent by the AP to the station; RXBytes is traffic received from it.
  var downloadBytes: UInt64? = nil
  var uploadBytes: UInt64? = nil
  var downloadMbps: Double? = nil
  var uploadMbps: Double? = nil
  var id: String { mac }
  var icon: String {
    let n = name.lowercased()
    if n.contains("iphone") || n.contains("android") { return "iphone" }
    if n.contains("mac") || n.contains("pc") { return "laptopcomputer" }
    if n.contains("tv") { return "tv" }
    if n.contains("playstation") || n.contains("ps5") || n.contains("xbox") { return "gamecontroller" }
    return "network"
  }
}
struct WiFiNeighbor: Identifiable, Hashable, Sendable {
  var ssid: String
  var bssid: String
  var band: String
  var signal: String
  var noise: String
  var channel: Int?
  var secondaryChannel: Int?
  var id: String {
    let address = bssid.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
    return address.isEmpty ? "\(band)|\(ssid)|\(channel ?? 0)" : "\(band)|\(address)"
  }
}
struct QoSRule: Identifiable, Hashable, Sendable {
  var id: String
  var kind: String
  var name: String
  var enabled: Bool?
  var details: String
}
struct DeviceSpeedLimit: Identifiable, Hashable, Sendable {
  var mac: String
  var downloadMbps: Double?
  var uploadMbps: Double?
  var id: String { mac }
}
struct QoSStatus: Hashable, Sendable {
  var queues: [QoSRule] = []
  var policers: [QoSRule] = []
  var shapers: [QoSRule] = []
  var deviceLimits: [DeviceSpeedLimit] = []
  var unavailable: [String] = []
  var isAvailable: Bool { !queues.isEmpty || !policers.isEmpty || !shapers.isEmpty || !deviceLimits.isEmpty }
}
struct WiFiRadio: Identifiable, Hashable, Sendable {
  let id: String
  var band: String
  var enabled: Bool?
  var channel: String
  var channelWidth: String
  var standard: String
  var availableChannels: [Int] = []
}
struct WiFiNetwork: Identifiable, Hashable, Sendable {
  let id: String
  var ssid: String
  var band: String
  var enabled: Bool?
  var hidden: Bool?
  var security: String
  var associatedClients: Int?
}
struct WiFiConfiguration: Hashable, Sendable {
  var radios: [WiFiRadio] = []
  var networks: [WiFiNetwork] = []
}
/// A Wi-Fi network or LAN port that has its own byte counters
struct Link: Identifiable { let id, name: String; var sent, received: Double }
struct Snapshot {
  var links: [Link] = []
  var devices: [Device] = []
  var sent = 0.0, received = 0.0   // router side: sent = client download
  var rx: Double?, tx: Double?, temp: Double?, los = false
  var losReported = false
  var fiberDown: Bool? {
    guard losReported || rx != nil else { return nil }
    return los || (rx.map { $0 < -27 } ?? false)
  }
  var cpu: Double?, mem: Double?, uptime: Int?
}
struct BlockRecipe: Codable { var view = "", data = "", block = "", unblock = "" }
protocol RouterAPI: Sendable {
  func snapshot() async throws -> Snapshot
  func wifiConfiguration() async throws -> WiFiConfiguration
  func scanWiFiNeighbors() async throws -> [WiFiNeighbor]
  func qosStatus() async throws -> QoSStatus
  func setDeviceSpeedLimits(_ mac: String, downloadMbps: Double?, uploadMbps: Double?) async throws
  func setWiFiNetwork(_ id: String, ssid: String, password: String?) async throws
  func setWiFiChannel(_ band: String, _ channel: String) async throws
  func setBlocked(_ mac: String, _ blocked: Bool, recipe: BlockRecipe) async throws
  func reboot() async throws
  func logout() async
}
enum Keychain {
  static let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "ztemonitor"]
  static func save(_ c: Credentials) {
    SecItemDelete(query as CFDictionary)
    var q = query
    q[kSecValueData] = try? JSONEncoder().encode(c)
    q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    SecItemAdd(q as CFDictionary, nil)
  }
  static func load() -> Credentials? {
    var q = query, out: CFTypeRef?
    q[kSecReturnData] = true
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return try? JSONDecoder().decode(Credentials.self, from: d)
  }
}
actor MockRouter: RouterAPI {
  var s = Snapshot(), blocked: Set<String> = []
  let all = [("AA:01","Breaking iPhone","5 GHz",-48), ("AA:02","MacBook Pro","5 GHz",-61), ("AA:03","Samsung TV","2.4 GHz",-72), ("AA:04","PlayStation 5","LAN1",0), ("AA:05","Unknown","2.4 GHz",-80)]
  var ticks = 0
  func snapshot() async throws -> Snapshot {
    ticks += 1
    s.sent += .random(in: 2e6...30e6); s.received += .random(in: 2e5...4e6)
    s.links = [Link(id: "w", name: "Demo Wi-Fi 5 GHz · ch 36", sent: s.sent * 0.7, received: s.received * 0.7), Link(id: "l", name: "LAN port 1", sent: s.sent * 0.3, received: s.received * 0.3)]
    s.devices = all.prefix(ticks > 5 ? 5 : 4).filter { !blocked.contains($0.0) }.map { Device(mac: $0.0, name: $0.1, ip: "192.168.1.\($0.0.suffix(2))", link: $0.2, rssi: $0.3 == 0 ? nil : $0.3) }
    s.rx = .random(in: -20 ... -19); s.tx = 2.3; s.temp = 44; s.cpu = .random(in: 8...30); s.mem = 47; s.uptime = 356_000 + ticks * 2
    return s
  }
  func wifiConfiguration() async throws -> WiFiConfiguration {
    WiFiConfiguration(
      radios: [
        WiFiRadio(id: "radio-24", band: "2.4 GHz", enabled: true, channel: demoChannel24, channelWidth: "20 MHz", standard: "802.11n/ax", availableChannels: [1, 6, 11]),
        WiFiRadio(id: "radio-5", band: "5 GHz", enabled: true, channel: demoChannel5, channelWidth: "80 MHz", standard: "802.11ac/ax", availableChannels: [36, 40, 44, 48, 149, 153, 157, 161])
      ],
      networks: demoNetworks
    )
  }
  var demoNetworks: [WiFiNetwork] = [
    WiFiNetwork(id: "ssid-1", ssid: "ExampleNet_2G", band: "2.4 GHz", enabled: true, hidden: false, security: "WPA2/WPA3", associatedClients: 2),
    WiFiNetwork(id: "ssid-2", ssid: "ExampleNet_5G", band: "5 GHz", enabled: true, hidden: false, security: "WPA2/WPA3", associatedClients: 2)
  ]
  var demoChannel24 = "6"
  var demoChannel5 = "36"
  func setWiFiNetwork(_ id: String, ssid: String, password: String?) async throws {
    guard let index = demoNetworks.firstIndex(where: { $0.id == id }) else { throw RouterError("Wi-Fi network not found in demo data.") }
    demoNetworks[index].ssid = ssid
  }
  func setWiFiChannel(_ band: String, _ channel: String) async throws {
    if band == "2.4 GHz" { demoChannel24 = channel }
    else { demoChannel5 = channel }
  }
  func scanWiFiNeighbors() async throws -> [WiFiNeighbor] {
    [
      WiFiNeighbor(ssid: "Neighbour_2G", bssid: "10:20:30:40:50:61", band: "2.4 GHz", signal: "-48", noise: "-94", channel: 1, secondaryChannel: nil),
      WiFiNeighbor(ssid: "HomeNet", bssid: "10:20:30:40:50:62", band: "2.4 GHz", signal: "-63", noise: "-92", channel: 6, secondaryChannel: nil),
      WiFiNeighbor(ssid: "OfficeWiFi", bssid: "10:20:30:40:50:63", band: "2.4 GHz", signal: "-77", noise: "-93", channel: 6, secondaryChannel: nil),
      WiFiNeighbor(ssid: "FastNet", bssid: "10:20:30:40:50:64", band: "5 GHz", signal: "-58", noise: "-96", channel: 36, secondaryChannel: nil)
    ]
  }
  func qosStatus() async throws -> QoSStatus {
    QoSStatus(
      queues: [QoSRule(id: "queue-1", kind: "Queue", name: "Default WAN queue", enabled: true, details: "WFQ · WAN · Weight 1")],
      policers: [QoSRule(id: "policer-1", kind: "Policer", name: "Default traffic policer", enabled: true, details: "Committed / peak rate configured by router")],
      shapers: [QoSRule(id: "shaper-1", kind: "Shaper", name: "WAN traffic shaper", enabled: true, details: "Router-managed shaping")],
      deviceLimits: Array(demoLimits.values)
    )
  }
  var demoLimits: [String: DeviceSpeedLimit] = [:]
  func setDeviceSpeedLimits(_ mac: String, downloadMbps: Double?, uploadMbps: Double?) async throws {
    let key = mac.uppercased()
    if downloadMbps == nil && uploadMbps == nil { demoLimits.removeValue(forKey: key) }
    else { demoLimits[key] = DeviceSpeedLimit(mac: key, downloadMbps: downloadMbps, uploadMbps: uploadMbps) }
  }
  func setBlocked(_ mac: String, _ on: Bool, recipe: BlockRecipe) async throws { if on { blocked.insert(mac) } else { blocked.remove(mac) } }
  func reboot() async throws { ticks = 0 }
  func logout() async {}
}
