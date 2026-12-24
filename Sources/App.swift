import SwiftUI
import UserNotifications
struct Sample: Identifiable { let id = Date(); let down, up: Double }
@Observable @MainActor final class AppModel {
  var router: (any RouterAPI)?
  var snap = Snapshot()
  var samples: [Sample] = []
  var error: String?
  var rates: [String: (down: Double, up: Double)] = [:]
  var wifi: WiFiConfiguration?
  var wifiError: String?
  var wifiLoading = false
  var wifiNeighbors: [WiFiNeighbor] = []
  var wifiScanLoading = false
  var wifiScanError: String?
  var fiberAlertsEnabled = UserDefaults.standard.object(forKey: "fiberAlertsEnabled") as? Bool ?? true {
    didSet { UserDefaults.standard.set(fiberAlertsEnabled, forKey: "fiberAlertsEnabled") }
  }
  var fiberAlertsPermissionMessage: String?
  var qos = QoSStatus()
  var qosLoading = false
  var qosError: String?
  var channelChanging = false
  var channelError: String?
  var paused = false
  var backgroundAlerts = UserDefaults.standard.bool(forKey: "backgroundAlerts") { didSet { UserDefaults.standard.set(backgroundAlerts, forKey: "backgroundAlerts") } }
  var demo = false
  var gaming = false
  var blocked: [Device] = []
  private var gamed: [Device] = []
  var nicknames = UserDefaults.standard.dictionary(forKey: "nick") as? [String: String] ?? [:] { didSet { UserDefaults.standard.set(nicknames, forKey: "nick") } }
  var allowed = Set(UserDefaults.standard.stringArray(forKey: "allow") ?? []) { didSet { UserDefaults.standard.set(Array(allowed), forKey: "allow") } }
  var recipe = (UserDefaults.standard.data(forKey: "recipe").flatMap { try? JSONDecoder().decode(BlockRecipe.self, from: $0) }) ?? BlockRecipe() { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(recipe), forKey: "recipe") } }
  private var last: (Snapshot, Date)?
  private var lastPollError: String?
  private var lastFiberDown: Bool?
  private var fiberAlertStorageKey = "fiber-health-state-real"
  private var key: String { demo ? "demo" : "real" }
  private func saveBlocked() { if !demo { UserDefaults.standard.set(blocked.map(\.mac), forKey: "blocked") } }
  func connect(_ c: Credentials, demo: Bool) async {
    self.demo = demo
    let target = demo ? "demo router" : DiagnosticsStore.routerHost(c.host)
    fiberAlertStorageKey = "fiber-health-state-\(demo ? "demo" : target)"
    lastFiberDown = UserDefaults.standard.object(forKey: fiberAlertStorageKey) as? Bool
    DiagnosticsStore.shared.log("INFO", "CONNECT", "Connecting to \(target); demoMode=\(demo).")
    let r: any RouterAPI = demo ? MockRouter() : ZTERouterService(c)
    do {
      let firstSnapshot = try await r.snapshot()
      DiagnosticsStore.shared.log("INFO", "CONNECT", "Initial router snapshot succeeded; devices=\(firstSnapshot.devices.count), links=\(firstSnapshot.links.count).")
      if !demo {
        Keychain.save(c)
        blocked = (UserDefaults.standard.stringArray(forKey: "blocked") ?? []).map { Device(mac: $0, name: $0, ip: "", link: "Blocked") }
      }
      router = r; error = nil; lastPollError = nil
      let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
      let notificationSettings = await UNUserNotificationCenter.current().notificationSettings()
      if notificationSettings.authorizationStatus == .denied {
        fiberAlertsPermissionMessage = "iOS has blocked notifications for ZTEMonitor. Enable them in Settings → Notifications."
      } else {
        fiberAlertsPermissionMessage = nil
      }
      DiagnosticsStore.shared.log("INFO", "NOTIFICATIONS", "Notification permission request completed; granted=\(granted), status=\(notificationSettings.authorizationStatus.rawValue).")
      alertFiberHealth(firstSnapshot)
    } catch {
      self.error = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "CONNECT", "Initial router connection failed: \(error.localizedDescription)")
    }
  }
  func setFiberAlertsEnabled(_ enabled: Bool) async {
    fiberAlertsEnabled = enabled
    fiberAlertsPermissionMessage = nil
    DiagnosticsStore.shared.log("INFO", "FIBER", "Fiber health notifications \(enabled ? "enabled" : "disabled") by user.")
    guard enabled else { return }

    let center = UNUserNotificationCenter.current()
    var settings = await center.notificationSettings()
    if settings.authorizationStatus == .notDetermined {
      _ = try? await center.requestAuthorization(options: [.alert, .sound])
      settings = await center.notificationSettings()
    }
    if settings.authorizationStatus == .denied {
      fiberAlertsPermissionMessage = "Notifications are blocked by iOS. Enable ZTEMonitor under Settings → Notifications."
      DiagnosticsStore.shared.log("WARN", "NOTIFICATIONS", "Fiber alerts are enabled in-app, but iOS notification permission is denied.")
    }
  }
  func refreshWiFi() async {
    guard let router, !wifiLoading else { return }
    wifiLoading = true
    defer { wifiLoading = false }
    DiagnosticsStore.shared.log("INFO", "WIFI", "Refreshing Wi-Fi radio and SSID configuration.")
    do {
      wifi = try await router.wifiConfiguration()
      wifiError = nil
      DiagnosticsStore.shared.log("INFO", "WIFI", "Wi-Fi refresh succeeded; radios=\(wifi?.radios.count ?? 0), networks=\(wifi?.networks.count ?? 0).")
    } catch {
      wifiError = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "WIFI", "Wi-Fi refresh failed: \(error.localizedDescription)")
    }
  }
  var wifiSaving = false
  func applyWiFiNetwork(_ id: String, ssid: String, password: String?) async {
    guard let router, !wifiSaving else { return }
    wifiSaving = true
    defer { wifiSaving = false }
    DiagnosticsStore.shared.log("INFO", "WIFI", "Saving Wi-Fi network settings; accessPointInstance=\(id), SSIDLength=\(ssid.utf8.count), newPasswordProvided=\(password != nil). Values omitted.")
    do {
      try await router.setWiFiNetwork(id, ssid: ssid, password: password)
      await refreshWiFi()
      wifiError = nil
      DiagnosticsStore.shared.log("INFO", "WIFI", "Wi-Fi network settings operation reported success.")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      wifiError = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "WIFI", "Wi-Fi network update failed: \(error.localizedDescription)")
      UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
  }
  func scanWiFi() async {
    guard let router, !wifiScanLoading else { return }
    wifiScanLoading = true
    defer { wifiScanLoading = false }
    DiagnosticsStore.shared.log("INFO", "WIFI", "User started a nearby-network scan.")
    do {
      wifiNeighbors = try await router.scanWiFiNeighbors()
      wifiScanError = nil
      DiagnosticsStore.shared.log("INFO", "WIFI", "Nearby-network scan succeeded; networks=\(wifiNeighbors.count).")
    } catch {
      wifiScanError = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "WIFI", "Nearby-network scan failed: \(error.localizedDescription)")
    }
  }
  func refreshQoS() async {
    guard let router, !qosLoading else { return }
    qosLoading = true
    defer { qosLoading = false }
    DiagnosticsStore.shared.log("INFO", "QOS", "User requested QoS configuration refresh.")
    do {
      qos = try await router.qosStatus()
      if qos.unavailable.isEmpty {
        qosError = nil
        DiagnosticsStore.shared.log("INFO", "QOS", "QoS refresh completed; queues=\(qos.queues.count), policers=\(qos.policers.count), shapers=\(qos.shapers.count), deviceLimits=\(qos.deviceLimits.count).")
      } else {
        qosError = qos.unavailable.joined(separator: "\n")
        DiagnosticsStore.shared.log("WARN", "QOS", "QoS refresh incomplete; queues=\(qos.queues.count), policers=\(qos.policers.count), shapers=\(qos.shapers.count), deviceLimits=\(qos.deviceLimits.count), unavailable=\(qos.unavailable.count).")
      }
    } catch {
      qosError = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "QOS", "QoS refresh failed: \(error.localizedDescription)")
    }
  }
  func applyDeviceSpeedLimits(_ device: Device, downloadMbps: Double?, uploadMbps: Double?) async {
    guard let router else { return }
    DiagnosticsStore.shared.log("INFO", "QOS", "User applied speed caps to \(DiagnosticsStore.maskedMAC(device.mac)); download=\(downloadMbps.map { String(format: "%.4f", $0) } ?? "remove"), upload=\(uploadMbps.map { String(format: "%.4f", $0) } ?? "remove") Mbps.")
    do {
      try await router.setDeviceSpeedLimits(device.mac, downloadMbps: downloadMbps, uploadMbps: uploadMbps)
      await refreshQoS()
      DiagnosticsStore.shared.log("INFO", "QOS", "Device speed-limit operation returned success.")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      self.error = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "QOS", "Device speed-limit operation failed: \(error.localizedDescription)")
      UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
  }
  func applyWiFiChannel(_ band: String, _ channel: String) async {
    guard let router, !channelChanging else { return }
    channelChanging = true
    defer { channelChanging = false }
    DiagnosticsStore.shared.log("INFO", "WIFI", "User requested channel change: \(band) -> \(channel).")
    do {
      try await router.setWiFiChannel(band, channel)
      channelError = nil
      DiagnosticsStore.shared.log("INFO", "WIFI", "Channel change returned success; refreshing configuration.")
      await refreshWiFi()
    } catch {
      channelError = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "WIFI", "Channel change failed: \(error.localizedDescription)")
    }
  }
  private func addingDeviceRates(to current: Snapshot, previous: (Snapshot, Date)?, now: Date) -> Snapshot {
    var updated = current
    guard let (previousSnapshot, previousTime) = previous else { return updated }
    let interval = now.timeIntervalSince(previousTime)
    guard interval > 0 else { return updated }
    let previousByMAC = Dictionary(uniqueKeysWithValues: previousSnapshot.devices.map { ($0.mac, $0) })
    for index in updated.devices.indices {
      guard let previous = previousByMAC[updated.devices[index].mac],
            let currentDown = updated.devices[index].downloadBytes,
            let previousDown = previous.downloadBytes,
            let currentUp = updated.devices[index].uploadBytes,
            let previousUp = previous.uploadBytes else {
        updated.devices[index].downloadMbps = nil
        updated.devices[index].uploadMbps = nil
        continue
      }
      // A counter reset (for example, after Wi-Fi reassociation) starts a new baseline.
      let downDelta = currentDown >= previousDown ? currentDown - previousDown : 0
      let upDelta = currentUp >= previousUp ? currentUp - previousUp : 0
      updated.devices[index].downloadMbps = Double(downDelta) * 8 / interval / 1_000_000
      updated.devices[index].uploadMbps = Double(upDelta) * 8 / interval / 1_000_000
    }
    return updated
  }
  func poll() async {
    last = nil
    while !Task.isCancelled, let router {
      do {
        let raw = try await router.snapshot(), now = Date()
        let s = addingDeviceRates(to: raw, previous: last, now: now)
        if let (p, t) = last {
          let dt = now.timeIntervalSince(t)
          let mbps = { (new: Double, old: Double) in max(0, new - old) * 8 / dt / 1e6 }
          samples = Array((samples + [Sample(down: mbps(s.sent, p.sent), up: mbps(s.received, p.received))]).suffix(60))
          for l in s.links {
            if let o = p.links.first(where: { $0.id == l.id }) { rates[l.id] = (mbps(l.sent, o.sent), mbps(l.received, o.received)) }
          }
        }
        last = (s, now); snap = s; error = nil
        alertFiberHealth(s)
        if let previousFailure = lastPollError {
          DiagnosticsStore.shared.log("INFO", "POLL", "Live router polling recovered after error: \(previousFailure)")
        }
        lastPollError = nil
        alertNew(s.devices)
      } catch {
        if !Task.isCancelled {
          self.error = error.localizedDescription
          if lastPollError != error.localizedDescription {
            DiagnosticsStore.shared.log("ERROR", "POLL", "Live router polling failed: \(error.localizedDescription)")
          }
          lastPollError = error.localizedDescription
        }
      }
      try? await Task.sleep(for: .seconds(2.5))
    }
    let r = router
    await Task.detached { await r?.logout() }.value
  }
  private func alertFiberHealth(_ snapshot: Snapshot) {
    guard let isDown = snapshot.fiberDown else { return }
    let previous = lastFiberDown
    guard previous != isDown else { return }

    lastFiberDown = isDown
    UserDefaults.standard.set(isDown, forKey: fiberAlertStorageKey)

    // Establish a healthy baseline silently; notify on an initial outage or a real transition.
    guard fiberAlertsEnabled else { return }
    let content = UNMutableNotificationContent()
    content.sound = .default
    content.threadIdentifier = "fiber-health"
    if isDown {
      content.title = "Fiber connection is down"
      if snapshot.los {
        content.body = "The router reports Loss of Signal (LOS). Check the fiber cable and provider line."
      } else if let rx = snapshot.rx {
        content.body = "Optical receive power is critically low (\(String(format: "%.2f", rx)) dBm)."
      } else {
        content.body = "The router reports that the fiber signal has been lost."
      }
    } else if previous == true {
      content.title = "Fiber connection restored"
      content.body = snapshot.rx.map { "Optical receive power is back to \(String(format: "%.2f", $0)) dBm." } ?? "The router reports that the fiber signal has returned."
    } else {
      return
    }

    let identifier = isDown ? "fiber-health-down-\(Int(Date().timeIntervalSince1970))" : "fiber-health-restored-\(Int(Date().timeIntervalSince1970))"
    let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
    DiagnosticsStore.shared.log(isDown ? "ERROR" : "INFO", "FIBER", isDown ? "Fiber outage detected; scheduling a local notification." : "Fiber signal recovered; scheduling a recovery notification.")
    UNUserNotificationCenter.current().add(request) { error in
      if let error {
        DiagnosticsStore.shared.log("ERROR", "NOTIFICATIONS", "Could not schedule fiber notification: \(error.localizedDescription)")
      }
    }
  }
  private func alertNew(_ devices: [Device]) {
    let stored = UserDefaults.standard.stringArray(forKey: "known-\(key)")
    var known = Set(stored ?? [])
    for d in devices where !known.contains(d.mac) {
      known.insert(d.mac)
      guard stored != nil else { continue }
      let c = UNMutableNotificationContent()
      c.title = "New device on your network"; c.body = "\(d.name) (\(d.mac))"; c.sound = .default
      UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: d.mac, content: c, trigger: nil))
    }
    UserDefaults.standard.set(Array(known), forKey: "known-\(key)")
  }
  func setBlocked(_ d: Device, _ on: Bool) async {
    DiagnosticsStore.shared.log("INFO", "FIREWALL", "User requested \(on ? "block" : "unblock") for \(DiagnosticsStore.maskedMAC(d.mac)).")
    do {
      try await router?.setBlocked(d.mac, on, recipe: recipe)
      blocked.removeAll { $0.mac == d.mac }
      if on { blocked.append(d) }
      saveBlocked()
      DiagnosticsStore.shared.log("INFO", "FIREWALL", "Internet access change succeeded for \(DiagnosticsStore.maskedMAC(d.mac)).")
      UINotificationFeedbackGenerator().notificationOccurred(.success)
    } catch {
      self.error = error.localizedDescription
      DiagnosticsStore.shared.log("ERROR", "FIREWALL", "Internet access change failed: \(error.localizedDescription)")
      UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
  }
  func toggleGaming() async {
    if !gaming && allowed.isEmpty { error = "Whitelist this iPhone first (swipe right on it in Devices)"; return }
    gaming.toggle()
    if gaming { gamed = snap.devices.filter { d in !allowed.contains(d.mac) && !blocked.contains { $0.mac == d.mac } } }
    for d in gamed { await setBlocked(d, gaming) }
  }
}
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound] }
}
private struct DeferredTab<Content: View>: View {
  private let build: () -> Content
  init(@ViewBuilder _ build: @escaping () -> Content) { self.build = build }
  var body: some View { build() }
}

@main struct ZTEMonitorApp: App {
  @State private var model = AppModel()
  @State private var selectedTab = 0
  @Environment(\.scenePhase) private var phase
  private let notifier = Notifier()

  init() {
    UNUserNotificationCenter.current().delegate = notifier
  }

  private var tabSelection: Binding<Int> {
    Binding(
      get: { selectedTab },
      set: { newValue in
        let names = ["Home", "Devices", "Wi-Fi", "QoS", "More"]
        let name = names.indices.contains(newValue) ? names[newValue] : "Unknown"
        // Write this breadcrumb synchronously before SwiftUI evaluates the selected tab body.
        DiagnosticsStore.shared.log("WARN", "UI", "Tab selection requested: index=\(newValue), name=\(name).")
        UserDefaults.standard.set(name, forKey: "ztelastselectedtab")
        selectedTab = newValue
      }
    )
  }

  var body: some Scene {
    WindowGroup {
      Group {
        if model.router == nil {
          LoginView()
        } else {
          TabView(selection: tabSelection) {
            DeferredTab { DashboardView() }
              .tabItem { Label("Home", systemImage: "house.fill") }
              .tag(0)
            DeferredTab { DevicesView() }
              .tabItem { Label("Devices", systemImage: "square.grid.2x2.fill") }
              .tag(1)
            DeferredTab { WiFiView() }
              .tabItem { Label("Wi-Fi", systemImage: "wifi") }
              .tag(2)
            DeferredTab { QoSView() }
              .tabItem { Label("QoS", systemImage: "slider.horizontal.3") }
              .tag(3)
            DeferredTab { SettingsView() }
              .tabItem { Label("More", systemImage: "ellipsis") }
              .tag(4)
          }
          .tint(.cyan)
        }
      }
      .environment(model)
      .preferredColorScheme(.dark)
      // Restarts on resume; cancels (and logs out) in background or when paused.
      .task(id: "\(model.router != nil)\(phase == .background && !model.backgroundAlerts)\(model.paused)") {
        if (phase != .background || model.backgroundAlerts) && !model.paused { await model.poll() }
      }
      .onChange(of: model.backgroundAlerts && model.router != nil && !model.paused, initial: true) { _, on in
        BackgroundKeeper.shared.set(on)
      }
    }
  }
}
