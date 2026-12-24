import SwiftUI
import Charts

private enum AppPalette {
  static let background = Color(red: 0.035, green: 0.055, blue: 0.095)
  static let panel = Color(red: 0.075, green: 0.105, blue: 0.165)
  static let panelAlt = Color(red: 0.095, green: 0.135, blue: 0.205)
  static let blue = Color(red: 0.24, green: 0.56, blue: 1.0)
  static let cyan = Color(red: 0.20, green: 0.83, blue: 0.91)
  static let muted = Color(red: 0.59, green: 0.67, blue: 0.79)
  static let green = Color(red: 0.25, green: 0.86, blue: 0.62)
  static let orange = Color(red: 1.0, green: 0.68, blue: 0.29)
  static let red = Color(red: 1.0, green: 0.35, blue: 0.40)
}

private struct PremiumPanel<Content: View>: View {
  var padding: CGFloat = 16
  let content: Content
  init(padding: CGFloat = 16, @ViewBuilder content: () -> Content) {
    self.padding = padding
    self.content = content()
  }
  var body: some View {
    content
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(.white.opacity(0.055), lineWidth: 1))
  }
}

private struct Eyebrow: View {
  let title: String
  var body: some View {
    Text(title.uppercased())
      .font(.system(size: 11, weight: .bold, design: .rounded))
      .tracking(1.25)
      .foregroundStyle(AppPalette.muted)
  }
}

struct LoginView: View {
  @Environment(AppModel.self) private var model
  @State private var credentials = Keychain.load() ?? Credentials()
  @State private var demo = false
  @State private var working = false

  var body: some View {
    ZStack {
      LinearGradient(colors: [AppPalette.background, Color(red: 0.055, green: 0.105, blue: 0.19), AppPalette.background], startPoint: .topLeading, endPoint: .bottomTrailing)
        .ignoresSafeArea()
      ScrollView {
        VStack(alignment: .leading, spacing: 26) {
          VStack(alignment: .leading, spacing: 14) {
            ZStack {
              RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(LinearGradient(colors: [AppPalette.blue, AppPalette.cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 76, height: 76)
              Image(systemName: "wifi.router.fill")
                .font(.system(size: 34, weight: .medium))
                .foregroundStyle(.white)
            }
            Text("ZTEMonitor")
              .font(.system(size: 36, weight: .bold, design: .rounded))
              .foregroundStyle(.white)
            Text("Your network. Your rules.")
              .font(.title3)
              .foregroundStyle(AppPalette.muted)
            Text("Connect directly to your ZTE router to monitor devices, manage Wi-Fi and control traffic.")
              .font(.subheadline)
              .foregroundStyle(AppPalette.muted.opacity(0.9))
              .fixedSize(horizontal: false, vertical: true)
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 16) {
              Eyebrow(title: "Router connection")
              VStack(spacing: 12) {
                credentialField("Router address", text: $credentials.host, icon: "network")
                credentialField("Username", text: $credentials.user, icon: "person")
                VStack(alignment: .leading, spacing: 8) {
                  Label("Password", systemImage: "lock").font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
                  SecureField("Router password", text: $credentials.password)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(14)
                    .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 13))
                }
              }
              Toggle(isOn: $demo) {
                VStack(alignment: .leading, spacing: 2) {
                  Text("Demo mode").font(.subheadline.weight(.semibold))
                  Text("Preview the interface without changing your router").font(.caption).foregroundStyle(AppPalette.muted)
                }
              }.tint(AppPalette.cyan)
              Button {
                working = true
                Task { await model.connect(credentials, demo: demo); working = false }
              } label: {
                HStack {
                  if working { ProgressView().tint(.white) }
                  Text(working ? "Connecting…" : "Connect to router")
                  Spacer()
                  Image(systemName: "arrow.right")
                }
                .font(.headline)
                .foregroundStyle(.white)
                .padding(16)
                .background(LinearGradient(colors: [AppPalette.blue, Color(red: 0.20, green: 0.66, blue: 0.88)], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 15))
              }.disabled(working || (!demo && credentials.password.isEmpty))
              if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                  .font(.caption)
                  .foregroundStyle(AppPalette.red)
              }
            }
          }
          HStack(spacing: 8) {
            Image(systemName: "lock.shield.fill").foregroundStyle(AppPalette.green)
            Text("Credentials are stored securely in the iPhone Keychain.")
              .font(.caption)
              .foregroundStyle(AppPalette.muted)
          }
        }
        .padding(22)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
      }
    }
  }

  private func credentialField(_ title: String, text: Binding<String>, icon: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: icon).font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
      TextField(title, text: text)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(title == "Router address" ? .URL : .default)
        .padding(14)
        .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 13))
    }
  }
}

struct DashboardView: View {
  @Environment(AppModel.self) private var model

  private var latest: Sample? { model.samples.last }
  private var connectedCount: Int { model.snap.devices.filter { d in !model.blocked.contains(where: { $0.mac == d.mac }) }.count }

  var body: some View {
    NavigationStack {
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 18) {
          header
          if let error = model.error {
            HStack(alignment: .top, spacing: 10) {
              Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(AppPalette.orange)
              Text(error).font(.caption).foregroundStyle(.white)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(AppPalette.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
          }
          internetCard
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
            statCard("Connected devices", value: "\(connectedCount)", detail: "\(model.blocked.count) blocked", icon: "person.2.fill", tint: AppPalette.cyan)
            statCard("Traffic policies", value: model.qos.isAvailable ? "Active" : "Check", detail: "QoS management", icon: "slider.horizontal.3", tint: AppPalette.blue)
            statCard("Fiber RX", value: model.snap.rx.map { String(format: "%.1f dBm", $0) } ?? "—", detail: model.snap.los ? "Loss of signal" : "Optical level", icon: "wave.3.right", tint: model.snap.los ? AppPalette.red : AppPalette.green)
            statCard("Router uptime", value: model.snap.uptime.map { "\($0 / 86400)d \($0 % 86400 / 3600)h" } ?? "—", detail: "Since last restart", icon: "clock.fill", tint: AppPalette.orange)
          }
          devicesPreview
          routerHealth
        }
        .padding(.horizontal, 18)
        .padding(.top, 14)
        .padding(.bottom, 28)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
    }
  }

  private var header: some View {
    HStack {
      VStack(alignment: .leading, spacing: 5) {
        Eyebrow(title: "ZTE NETWORK CONTROL")
        Text("Overview").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
      }
      Spacer()
      HStack(spacing: 7) {
        Circle().fill(AppPalette.green).frame(width: 8, height: 8)
        Text("ONLINE").font(.system(size: 10, weight: .bold)).tracking(0.8)
      }
      .foregroundStyle(AppPalette.green)
      .padding(.horizontal, 11).padding(.vertical, 9)
      .background(AppPalette.green.opacity(0.11), in: Capsule())
    }
  }

  private var internetCard: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Label("INTERNET ACTIVITY", systemImage: "waveform.path")
          .font(.system(size: 11, weight: .bold)).tracking(1.0)
          .foregroundStyle(.white.opacity(0.75))
        Spacer()
        Image(systemName: "arrow.up.right")
          .font(.caption.weight(.bold))
          .foregroundStyle(.white.opacity(0.8))
      }
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(String(format: "%.1f", (latest?.down ?? 0) + (latest?.up ?? 0)))
          .font(.system(size: 43, weight: .bold, design: .rounded))
          .monospacedDigit()
          .foregroundStyle(.white)
        Text("Mbps").font(.subheadline.weight(.semibold)).foregroundStyle(.white.opacity(0.75))
      }
      HStack(spacing: 24) {
        speedMetric("Download", value: latest?.down ?? 0, icon: "arrow.down", tint: AppPalette.cyan)
        speedMetric("Upload", value: latest?.up ?? 0, icon: "arrow.up", tint: .white)
      }
      Chart(model.samples) { sample in
        AreaMark(x: .value("Time", sample.id), y: .value("Mbps", sample.down))
          .foregroundStyle(LinearGradient(colors: [AppPalette.cyan.opacity(0.48), AppPalette.cyan.opacity(0.02)], startPoint: .top, endPoint: .bottom))
          .interpolationMethod(.catmullRom)
        LineMark(x: .value("Time", sample.id), y: .value("Download", sample.down))
          .foregroundStyle(AppPalette.cyan)
          .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
          .interpolationMethod(.catmullRom)
        LineMark(x: .value("Time", sample.id), y: .value("Upload", sample.up))
          .foregroundStyle(.white.opacity(0.75))
          .lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [4, 4]))
          .interpolationMethod(.catmullRom)
      }
      .chartXAxis(.hidden).chartYAxis(.hidden)
      .frame(height: 92)
      HStack {
        Label("Live connection", systemImage: "checkmark.circle.fill").foregroundStyle(.white.opacity(0.8))
        Spacer()
        Text("Updates every 2.5 sec").foregroundStyle(.white.opacity(0.65))
      }.font(.caption2)
    }
    .padding(20)
    .background(LinearGradient(colors: [Color(red: 0.10, green: 0.33, blue: 0.65), Color(red: 0.10, green: 0.19, blue: 0.36), Color(red: 0.08, green: 0.14, blue: 0.26)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
    .overlay(alignment: .topTrailing) {
      Circle().fill(.white.opacity(0.045)).frame(width: 155, height: 155).blur(radius: 1).offset(x: 45, y: -65).allowsHitTesting(false)
    }
  }

  private var devicesPreview: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text("Network devices").font(.headline).foregroundStyle(.white)
          Text("Your busiest connected clients").font(.caption).foregroundStyle(AppPalette.muted)
        }
        Spacer()
        Text("\(connectedCount) ONLINE").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.green)
      }
      ForEach(model.snap.devices.filter { d in !model.blocked.contains(where: { $0.mac == d.mac }) }.prefix(4)) { device in
        HStack(spacing: 12) {
          Image(systemName: device.icon)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(AppPalette.cyan)
            .frame(width: 40, height: 40)
            .background(AppPalette.blue.opacity(0.14), in: RoundedRectangle(cornerRadius: 13))
          VStack(alignment: .leading, spacing: 3) {
            Text(model.nicknames[device.mac] ?? device.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            Text("\(device.ip) · \(device.link)").font(.caption2).foregroundStyle(AppPalette.muted)
          }
          Spacer()
          VStack(alignment: .trailing, spacing: 3) {
            Text(device.downloadMbps.map { String(format: "%.1f Mbps", $0) } ?? "—")
              .font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(.white)
            Text("download").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
          }
        }
        .padding(.vertical, 5)
      }
      if model.snap.devices.isEmpty {
        Text("Your connected devices will appear here.").font(.caption).foregroundStyle(AppPalette.muted)
      }
    }
    .padding(17)
    .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
  }

  private var routerHealth: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Router health").font(.headline).foregroundStyle(.white)
      HStack(spacing: 10) {
        healthMetric("CPU", value: model.snap.cpu.map { "\(Int($0))%" } ?? "—", icon: "cpu")
        healthMetric("Memory", value: model.snap.mem.map { "\(Int($0))%" } ?? "—", icon: "memorychip")
        healthMetric("Temperature", value: model.snap.temp.map { String(format: "%.0f°", $0) } ?? "—", icon: "thermometer")
      }
    }
    .padding(17)
    .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
  }

  private func speedMetric(_ title: String, value: Double, icon: String, tint: Color) -> some View {
    HStack(spacing: 8) {
      Image(systemName: icon).foregroundStyle(tint).font(.headline)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.caption2).foregroundStyle(.white.opacity(0.68))
        Text(String(format: "%.1f Mbps", value)).font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.white)
      }
    }
  }

  private func statCard(_ title: String, value: String, detail: String, icon: String, tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Image(systemName: icon).foregroundStyle(tint)
        Spacer()
        Circle().fill(tint.opacity(0.18)).frame(width: 26, height: 26).overlay(Image(systemName: "arrow.up.right").font(.system(size: 10, weight: .bold)).foregroundStyle(tint))
      }
      Text(value).font(.system(size: 25, weight: .bold, design: .rounded)).foregroundStyle(.white).monospacedDigit()
      Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
      Text(detail).font(.caption2).foregroundStyle(AppPalette.muted)
    }
    .padding(15)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
  }

  private func healthMetric(_ title: String, value: String, icon: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Image(systemName: icon).foregroundStyle(AppPalette.cyan)
      Text(value).font(.headline.monospacedDigit()).foregroundStyle(.white)
      Text(title).font(.caption2).foregroundStyle(AppPalette.muted)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(12)
    .background(AppPalette.panelAlt, in: RoundedRectangle(cornerRadius: 15))
  }
}

struct DevicesView: View {
  @Environment(AppModel.self) private var model
  @State private var search = ""
  @State private var selected: Device?

  private var allDevices: [Device] {
    var merged = model.snap.devices
    for blocked in model.blocked where !merged.contains(where: { $0.mac == blocked.mac }) { merged.append(blocked) }
    return merged.filter { device in
      search.isEmpty || "\(model.nicknames[device.mac] ?? device.name) \(device.ip) \(device.mac)".localizedCaseInsensitiveContains(search)
    }
  }

  var body: some View {
    NavigationStack {
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 16) {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Eyebrow(title: "NETWORK CONTROL")
              Text("Devices").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
            Spacer()
            Text("\(model.snap.devices.count) online").font(.caption.weight(.semibold)).foregroundStyle(AppPalette.green)
          }
          HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(AppPalette.muted)
            TextField("Search name, IP or MAC", text: $search).textInputAutocapitalization(.never).autocorrectionDisabled()
          }
          .padding(13)
          .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 14))
          HStack(spacing: 10) {
            summaryChip("Online", value: "\(model.snap.devices.filter { d in !model.blocked.contains(where: { $0.mac == d.mac }) }.count)", tint: AppPalette.green)
            summaryChip("Blocked", value: "\(model.blocked.count)", tint: AppPalette.red)
            summaryChip("Wi-Fi", value: "\(model.snap.devices.filter { $0.downloadBytes != nil }.count)", tint: AppPalette.cyan)
          }
          VStack(spacing: 10) {
            ForEach(allDevices) { device in
              deviceCard(device)
            }
          }
          if allDevices.isEmpty {
            PremiumPanel {
              VStack(spacing: 8) {
                Image(systemName: "network").font(.largeTitle).foregroundStyle(AppPalette.muted)
                Text("No devices found").font(.headline).foregroundStyle(.white)
                Text("Devices appear here when the router reports them.").font(.caption).foregroundStyle(AppPalette.muted)
              }.frame(maxWidth: .infinity).padding(.vertical, 12)
            }
          }
          Text("Per-device traffic counters are supplied by the router for Wi-Fi clients. Wired clients show identity and connection status; the F6600P reports wired usage by LAN port.")
            .font(.caption2).foregroundStyle(AppPalette.muted).padding(.horizontal, 3)
        }
        .padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
      .sheet(item: $selected) { DeviceDetailView(device: $0) }
    }
  }

  private func summaryChip(_ title: String, value: String, tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(value).font(.title3.bold().monospacedDigit()).foregroundStyle(.white)
      Text(title).font(.caption2).foregroundStyle(tint)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(12).background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 14))
  }

  private func deviceCard(_ device: Device) -> some View {
    let blocked = model.blocked.contains { $0.mac == device.mac }
    return Button { selected = device } label: {
      HStack(spacing: 12) {
        Image(systemName: blocked ? "hand.raised.fill" : device.icon)
          .font(.system(size: 18, weight: .semibold))
          .foregroundStyle(blocked ? AppPalette.red : AppPalette.cyan)
          .frame(width: 46, height: 46)
          .background((blocked ? AppPalette.red : AppPalette.blue).opacity(0.13), in: RoundedRectangle(cornerRadius: 15))
        VStack(alignment: .leading, spacing: 4) {
          HStack(spacing: 7) {
            Text(model.nicknames[device.mac] ?? device.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
            if model.allowed.contains(device.mac) { Image(systemName: "star.fill").font(.caption2).foregroundStyle(AppPalette.orange) }
          }
          Text(device.ip.isEmpty ? device.mac : "\(device.ip) · \(device.mac)")
            .font(.caption2.monospaced()).foregroundStyle(AppPalette.muted).lineLimit(1)
          Text(blocked ? "Internet blocked" : "\(device.link) · Connected")
            .font(.caption2.weight(.medium)).foregroundStyle(blocked ? AppPalette.red : AppPalette.green)
        }
        Spacer(minLength: 5)
        VStack(alignment: .trailing, spacing: 3) {
          Text(device.downloadMbps.map { String(format: "%.1f", $0) } ?? "—")
            .font(.subheadline.bold().monospacedDigit()).foregroundStyle(.white)
          Text("Mbps ↓").font(.system(size: 9)).foregroundStyle(AppPalette.muted)
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(AppPalette.muted)
        }
      }
      .padding(13)
      .background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    .buttonStyle(.plain)
    .contextMenu {
      Button(blocked ? "Unblock Internet" : "Block Internet", systemImage: blocked ? "checkmark.circle" : "hand.raised", role: blocked ? nil : .destructive) {
        Task { await model.setBlocked(device, !blocked) }
      }
      Button("Rename device", systemImage: "pencil") { selected = device }
    }
  }
}

private struct DeviceDetailView: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let device: Device
  @State private var nickname = ""
  @State private var downloadCap = ""
  @State private var uploadCap = ""
  @State private var applyingCaps = false

  private var isBlocked: Bool { model.blocked.contains { $0.mac == device.mac } }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          VStack(spacing: 10) {
            Image(systemName: device.icon).font(.system(size: 36)).foregroundStyle(AppPalette.cyan)
              .frame(width: 82, height: 82).background(AppPalette.blue.opacity(0.16), in: RoundedRectangle(cornerRadius: 25))
            Text(model.nicknames[device.mac] ?? device.name).font(.title2.bold()).foregroundStyle(.white)
            Text(device.mac).font(.caption.monospaced()).foregroundStyle(AppPalette.muted)
            Text(isBlocked ? "Internet access blocked" : "Connected to your network")
              .font(.caption.weight(.semibold)).foregroundStyle(isBlocked ? AppPalette.red : AppPalette.green)
          }
          .frame(maxWidth: .infinity).padding(22).background(AppPalette.panel, in: RoundedRectangle(cornerRadius: 22))
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              Eyebrow(title: "DEVICE ACTIVITY")
              HStack {
                deviceValue("Download", value: device.downloadMbps.map { String(format: "%.2f Mbps", $0) } ?? "Unavailable", icon: "arrow.down")
                Spacer()
                deviceValue("Upload", value: device.uploadMbps.map { String(format: "%.2f Mbps", $0) } ?? "Unavailable", icon: "arrow.up")
              }
              if let down = device.downloadBytes, let up = device.uploadBytes {
                Divider().overlay(.white.opacity(0.08))
                LabeledContent("Downloaded", value: ByteCountFormatter.string(fromByteCount: Int64(clamping: down), countStyle: .file))
                LabeledContent("Uploaded", value: ByteCountFormatter.string(fromByteCount: Int64(clamping: up), countStyle: .file))
              }
              LabeledContent("IP address", value: device.ip.isEmpty ? "—" : device.ip)
              LabeledContent("Connection", value: device.link)
              if let rssi = device.rssi { LabeledContent("Signal", value: "\(rssi) dBm") }
            }.foregroundStyle(.white)
          }
          if let error = model.error {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .font(.caption).foregroundStyle(AppPalette.orange)
              .padding(12).frame(maxWidth: .infinity, alignment: .leading)
              .background(AppPalette.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              Eyebrow(title: "DEVICE SPEED LIMITS")
              Text("Set independent upload and download caps. Leave a field empty to remove that direction's cap.")
                .font(.caption).foregroundStyle(AppPalette.muted)
              HStack(spacing: 10) {
                limitField("Download Mbps", text: $downloadCap)
                limitField("Upload Mbps", text: $uploadCap)
              }
              Text("The F6600P QoS policer supports 0.008192–100 Mbps. This creates MAC-based upload/download classifier rules.")
                .font(.caption2).foregroundStyle(AppPalette.muted)
              Button {
                applyingCaps = true
                let down = downloadCap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Double(downloadCap.replacingOccurrences(of: ",", with: "."))
                let up = uploadCap.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : Double(uploadCap.replacingOccurrences(of: ",", with: "."))
                Task {
                  await model.applyDeviceSpeedLimits(device, downloadMbps: down, uploadMbps: up)
                  applyingCaps = false
                }
              } label: {
                HStack {
                  if applyingCaps { ProgressView().tint(.white) }
                  Text(applyingCaps ? "Applying QoS limits…" : "Apply speed limits")
                  Spacer()
                  Image(systemName: "gauge.with.dots.needle.67percent")
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                .padding(13).background(AppPalette.blue, in: RoundedRectangle(cornerRadius: 13))
              }.disabled(applyingCaps || (!downloadCap.isEmpty && Double(downloadCap.replacingOccurrences(of: ",", with: ".")) == nil) || (!uploadCap.isEmpty && Double(uploadCap.replacingOccurrences(of: ",", with: ".")) == nil))
            }
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 10) {
              Eyebrow(title: "PERSONALIZE")
              TextField("Device name", text: $nickname)
                .padding(13).background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
              Button("Save name") {
                model.nicknames[device.mac] = nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : nickname
              }.buttonStyle(.bordered).tint(AppPalette.cyan)
            }
          }
          Button {
            Task { await model.setBlocked(device, !isBlocked); dismiss() }
          } label: {
            Label(isBlocked ? "Restore Internet Access" : "Block Internet Access", systemImage: isBlocked ? "checkmark.circle.fill" : "hand.raised.fill")
              .font(.headline).frame(maxWidth: .infinity).padding(15)
          }
          .buttonStyle(.borderedProminent)
          .tint(isBlocked ? AppPalette.green : AppPalette.red)
        }.padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .navigationTitle("Device")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
      .onAppear {
        nickname = model.nicknames[device.mac] ?? device.name
        if let limit = model.qos.deviceLimits.first(where: { $0.mac == device.mac }) {
          downloadCap = limit.downloadMbps.map { String(format: "%.3f", $0) } ?? ""
          uploadCap = limit.uploadMbps.map { String(format: "%.3f", $0) } ?? ""
        }
      }
      .task {
        await model.refreshQoS()
        if let limit = model.qos.deviceLimits.first(where: { $0.mac == device.mac }) {
          if downloadCap.isEmpty { downloadCap = limit.downloadMbps.map { String(format: "%.3f", $0) } ?? "" }
          if uploadCap.isEmpty { uploadCap = limit.uploadMbps.map { String(format: "%.3f", $0) } ?? "" }
        }
      }
    }
    .preferredColorScheme(.dark)
  }

  private func limitField(_ title: String, text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
      TextField("No cap", text: text)
        .keyboardType(.decimalPad)
        .textInputAutocapitalization(.never)
        .padding(12)
        .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
        .foregroundStyle(.white)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func deviceValue(_ title: String, value: String, icon: String) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Label(title, systemImage: icon).font(.caption).foregroundStyle(AppPalette.muted)
      Text(value).font(.subheadline.bold().monospacedDigit()).foregroundStyle(.white)
    }
  }
}

struct WiFiView: View {
  @Environment(AppModel.self) private var model
  @State private var editingNetwork: WiFiNetwork?
  @State private var pendingBand = ""
  @State private var pendingChannel = ""
  @State private var confirmChannelChange = false

  var body: some View {
    NavigationStack {
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 16) {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Eyebrow(title: "WIRELESS INTELLIGENCE")
              Text("Wi-Fi").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
            Spacer()
            Button {
              Task { await model.scanWiFi() }
            } label: {
              HStack(spacing: 7) {
                if model.wifiScanLoading { ProgressView().tint(.white) }
                else { Image(systemName: "waveform.path.ecg") }
                Text(model.wifiScanLoading ? "Scanning" : "Scan")
              }.font(.subheadline.weight(.semibold)).padding(.horizontal, 14).padding(.vertical, 11)
                .background(AppPalette.blue, in: Capsule()).foregroundStyle(.white)
            }.disabled(model.wifiScanLoading)
          }
          if let error = model.wifiError ?? model.wifiScanError ?? model.channelError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
              .font(.caption).foregroundStyle(AppPalette.orange)
              .padding(13).frame(maxWidth: .infinity, alignment: .leading)
              .background(AppPalette.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 13))
          }
          channelAdvice(band: "2.4 GHz")
          channelAdvice(band: "5 GHz")
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              HStack {
                VStack(alignment: .leading, spacing: 3) {
                  Text("Nearby networks").font(.headline).foregroundStyle(.white)
                  Text("Signal and channel overlap detected by your router").font(.caption).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Text("\(model.wifiNeighbors.count)").font(.title2.bold().monospacedDigit()).foregroundStyle(AppPalette.cyan)
              }
              if model.wifiNeighbors.isEmpty {
                Text("Run a scan to inspect nearby networks and compare channel occupancy.")
                  .font(.caption).foregroundStyle(AppPalette.muted).padding(.vertical, 10)
              } else {
                ForEach(model.wifiNeighbors.sorted { ($0.channel ?? 999) < ($1.channel ?? 999) }) { neighbor in
                  HStack(spacing: 10) {
                    Image(systemName: "wifi").foregroundStyle(AppPalette.cyan).frame(width: 26)
                    VStack(alignment: .leading, spacing: 3) {
                      Text(neighbor.ssid.isEmpty ? "Hidden network" : neighbor.ssid).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                      Text("\(neighbor.band) · Channel \(neighbor.channel.map(String.init) ?? "—") · Signal \(neighbor.signal)")
                        .font(.caption2).foregroundStyle(AppPalette.muted)
                    }
                    Spacer()
                  }.padding(.vertical, 5)
                }
              }
            }
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 8) {
              Label("How recommendations work", systemImage: "info.circle").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
              Text("The scan estimates interference from nearby networks, their channels and reported signal levels. It does not measure airtime utilization or internet speed. A channel with fewer strong overlapping networks is usually a better candidate.")
                .font(.caption).foregroundStyle(AppPalette.muted)
            }
          }
          wifiNetworks
        }
        .padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
      .confirmationDialog("Apply channel change?", isPresented: $confirmChannelChange, titleVisibility: .visible) {
        Button("Apply Channel \(pendingChannel)") {
          Task { await model.applyWiFiChannel(pendingBand, pendingChannel) }
        }
        Button("Cancel", role: .cancel) {}
      } message: {
        Text("Changing a channel can briefly interrupt Wi-Fi connections. The router setting will be read back after applying.")
      }
      .onAppear {
        DiagnosticsStore.shared.log("INFO", "WIFI", "Wi-Fi screen appeared; cachedConfiguration=\(model.wifi != nil), radios=\(model.wifi?.radios.count ?? 0), networks=\(model.wifi?.networks.count ?? 0).")
      }
      .task {
        DiagnosticsStore.shared.log("DEBUG", "WIFI", "Wi-Fi screen task started; loading=\(model.wifiLoading), cachedConfiguration=\(model.wifi != nil).")
        if model.wifi == nil { await model.refreshWiFi() }
      }
      .sheet(item: $editingNetwork) { network in
        WiFiNetworkEditor(network: network)
      }
    }
  }

  private var wifiNetworks: some View {
    PremiumPanel {
      VStack(alignment: .leading, spacing: 10) {
        Text("Your Wi-Fi networks").font(.headline).foregroundStyle(.white)
        if model.wifiLoading && model.wifi == nil {
          ProgressView("Loading router Wi-Fi settings…").tint(AppPalette.cyan).foregroundStyle(AppPalette.muted)
        } else if let config = model.wifi, !config.networks.isEmpty {
          ForEach(config.networks) { network in
            HStack {
              Image(systemName: "wifi").foregroundStyle(AppPalette.cyan)
              VStack(alignment: .leading, spacing: 2) {
                Text(network.ssid).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                Text("\(network.band) · \(network.security)").font(.caption2).foregroundStyle(AppPalette.muted)
              }
              Spacer()
              Circle().fill(network.enabled == false ? AppPalette.red : AppPalette.green).frame(width: 7, height: 7)
              Button { editingNetwork = network } label: {
                Image(systemName: "pencil").font(.caption.weight(.semibold))
                  .foregroundStyle(AppPalette.cyan).padding(9)
                  .background(AppPalette.blue.opacity(0.14), in: Circle())
              }
            }.padding(.vertical, 5)
          }
        } else {
          Text("Wi-Fi network details are not available from the router.").font(.caption).foregroundStyle(AppPalette.muted)
        }
      }
    }
  }

  private func channelAdvice(band: String) -> some View {
    let recommendation = recommendedChannel(for: band)
    let radio = model.wifi?.radios.first(where: { $0.band == band })
    let neighbors = model.wifiNeighbors.filter { $0.band == band && $0.channel != nil }
    return PremiumPanel {
      VStack(alignment: .leading, spacing: 13) {
        HStack {
          VStack(alignment: .leading, spacing: 3) {
            Text(band).font(.headline).foregroundStyle(.white)
            Text("\(neighbors.count) nearby networks detected").font(.caption).foregroundStyle(AppPalette.muted)
          }
          Spacer()
          Image(systemName: "antenna.radiowaves.left.and.right").font(.title2).foregroundStyle(AppPalette.cyan)
        }
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 4) {
            Eyebrow(title: "RECOMMENDED CHANNEL")
            if let recommendation {
              Text("Channel \(recommendation)").font(.system(size: 29, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.green)
              Text("Current: \(radio?.channel ?? "not reported")").font(.caption).foregroundStyle(AppPalette.muted)
            } else {
              Text("Run a scan").font(.title3.bold()).foregroundStyle(.white)
              Text("No channel comparison available yet").font(.caption).foregroundStyle(AppPalette.muted)
            }
          }
          Spacer()
          if let recommendation {
            Button {
              pendingBand = band
              pendingChannel = String(recommendation)
              confirmChannelChange = true
            } label: {
              if model.channelChanging { ProgressView().tint(.white) }
              else { Label("Apply", systemImage: "arrow.right") }
            }
            .buttonStyle(.borderedProminent)
            .tint(AppPalette.blue)
            .disabled(model.channelChanging || radio?.channel == String(recommendation))
          }
        }
        if let recommendation, let radio, radio.channel == String(recommendation) {
          Label("Your router is already using the suggested channel.", systemImage: "checkmark.circle.fill")
            .font(.caption).foregroundStyle(AppPalette.green)
        }
        if !neighbors.isEmpty {
          Text("Channel pressure").font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
          HStack(alignment: .bottom, spacing: 6) {
            ForEach(candidateChannels(for: band), id: \.self) { channel in
              let value = channelScore(channel, band: band)
              VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 5)
                  .fill(channel == recommendation ? AppPalette.green : AppPalette.blue.opacity(0.65))
                  .frame(height: max(8, CGFloat(min(value, 100) / 100) * 54))
                Text("\(channel)").font(.system(size: 10, weight: .semibold)).foregroundStyle(AppPalette.muted)
              }.frame(maxWidth: .infinity, alignment: .bottom)
            }
          }.frame(height: 82, alignment: .bottom)
          Text("Lower bars indicate fewer or weaker overlapping networks in this scan.")
            .font(.caption2).foregroundStyle(AppPalette.muted)
        }
      }
    }
  }

  private func candidateChannels(for band: String) -> [Int] {
    let allowed = model.wifi?.radios.first(where: { $0.band == band })?.availableChannels ?? []
    let legalRange = band == "2.4 GHz" ? (1...14) : (32...233)
    let validAllowed = Array(Set(allowed.filter { legalRange.contains($0) })).sorted()
    if !validAllowed.isEmpty { return validAllowed }
    if band == "2.4 GHz" { return [1, 6, 11] }
    return Array(Set(model.wifiNeighbors.filter { $0.band == band }.compactMap(\.channel).filter { legalRange.contains($0) })).sorted()
  }

  private func strength(_ raw: String) -> Double {
    guard let value = Double(raw), value.isFinite else { return 20 }
    if value < 0 { return min(100, max(1, 100 + value)) }
    return min(100, max(1, value))
  }

  private func channelScore(_ channel: Int, band: String) -> Double {
    model.wifiNeighbors.filter { $0.band == band }.reduce(0.0) { total, network in
      guard let neighborChannel = network.channel else { return total }
      // Convert before subtracting: router-provided Int values must never overflow abs(Int.min).
      let distance = abs(Double(neighborChannel) - Double(channel))
      if band == "2.4 GHz" {
        guard distance <= 4 else { return total }
        return total + strength(network.signal) * (5 - distance) / 5
      }
      return total + (distance == 0 ? strength(network.signal) : 0)
    }
  }

  private func recommendedChannel(for band: String) -> Int? {
    let candidates = candidateChannels(for: band)
    guard !candidates.isEmpty, model.wifiNeighbors.contains(where: { $0.band == band && $0.channel != nil }) else { return nil }
    return candidates.min { channelScore($0, band: band) < channelScore($1, band: band) }
  }
}

struct WiFiNetworkEditor: View {
  @Environment(AppModel.self) private var model
  @Environment(\.dismiss) private var dismiss
  let network: WiFiNetwork
  @State private var ssid: String
  @State private var password = ""
  @State private var saving = false

  init(network: WiFiNetwork) {
    self.network = network
    _ssid = State(initialValue: network.ssid)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              Eyebrow(title: "WIRELESS NETWORK")
              Text(network.band).font(.caption.weight(.semibold)).foregroundStyle(AppPalette.cyan)
              VStack(alignment: .leading, spacing: 6) {
                Text("Network name").font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
                TextField("SSID", text: $ssid)
                  .textInputAutocapitalization(.never)
                  .autocorrectionDisabled()
                  .padding(13).background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
              }
              VStack(alignment: .leading, spacing: 6) {
                Text("New Wi-Fi password").font(.caption.weight(.semibold)).foregroundStyle(AppPalette.muted)
                SecureField("Leave blank to keep current password", text: $password)
                  .textInputAutocapitalization(.never)
                  .autocorrectionDisabled()
                  .padding(13).background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
              }
              Text("SSID: 1–32 ASCII characters. Password: 8–63 ASCII characters. A blank password field keeps the current password.")
                .font(.caption2).foregroundStyle(AppPalette.muted)
            }
          }
          PremiumPanel {
            Label("Changing the password may disconnect this iPhone and other devices. Reconnect using the new password after saving.", systemImage: "exclamationmark.triangle.fill")
              .font(.caption).foregroundStyle(AppPalette.orange)
          }
          if let error = model.wifiError {
            Text(error).font(.caption).foregroundStyle(AppPalette.red)
          }
          Button {
            saving = true
            Task {
              await model.applyWiFiNetwork(network.id, ssid: ssid, password: password.isEmpty ? nil : password)
              saving = false
              if model.wifiError == nil { dismiss() }
            }
          } label: {
            HStack {
              if saving { ProgressView().tint(.white) }
              Text(saving ? "Saving Wi-Fi settings…" : "Save Wi-Fi settings")
              Spacer()
              Image(systemName: "checkmark")
            }
            .font(.headline).foregroundStyle(.white).padding(15)
            .background(AppPalette.blue, in: RoundedRectangle(cornerRadius: 14))
          }
          .disabled(saving || ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .navigationTitle("Edit Wi-Fi")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
    }
    .preferredColorScheme(.dark)
  }
}

struct QoSView: View {
  @Environment(AppModel.self) private var model
  private var allRules: [QoSRule] { model.qos.queues + model.qos.policers + model.qos.shapers }

  var body: some View {
    NavigationStack {
      ScrollView(showsIndicators: false) {
        VStack(alignment: .leading, spacing: 16) {
          HStack {
            VStack(alignment: .leading, spacing: 4) {
              Eyebrow(title: "TRAFFIC MANAGEMENT")
              Text("QoS").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
            }
            Spacer()
            Button { Task { await model.refreshQoS() } } label: {
              Image(systemName: model.qosLoading ? "hourglass" : "arrow.clockwise")
                .font(.headline).foregroundStyle(.white).padding(12).background(AppPalette.panelAlt, in: Circle())
            }.disabled(model.qosLoading)
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Image(systemName: "slider.horizontal.3").font(.title2).foregroundStyle(AppPalette.cyan)
                Spacer()
                Text(model.qos.isAvailable ? "CONFIGURATION FOUND" : (model.qos.unavailable.count >= 4 ? "PAGES UNAVAILABLE" : "CHECKING FIRMWARE"))
                  .font(.system(size: 9, weight: .bold)).tracking(0.8)
                  .foregroundStyle(model.qos.isAvailable ? AppPalette.green : AppPalette.orange)
              }
              Text("Quality of Service").font(.title2.bold()).foregroundStyle(.white)
              Text("Queues decide traffic priority. Shapers control interface throughput. Policers enforce rate policies where the firmware connects them to a traffic class.")
                .font(.caption).foregroundStyle(AppPalette.muted)
              HStack(spacing: 8) {
                countBadge("Queues", model.qos.queues.count)
                countBadge("Policers", model.qos.policers.count)
                countBadge("Shapers", model.qos.shapers.count)
              }
            }
          }
          if model.qosLoading && allRules.isEmpty {
            HStack { Spacer(); ProgressView("Reading QoS configuration…"); Spacer() }.padding(20)
          }
          if let error = model.qosError {
            Text(error).font(.caption).foregroundStyle(AppPalette.orange)
          }
          ruleSection("Traffic queues", subtitle: "Priority and scheduling", icon: "list.number", rules: model.qos.queues)
          ruleSection("Policers", subtitle: "Committed and peak rates", icon: "gauge.with.dots.needle.67percent", rules: model.qos.policers)
          ruleSection("Traffic shapers", subtitle: "Interface rate shaping", icon: "speedometer", rules: model.qos.shapers)
          PremiumPanel {
            VStack(alignment: .leading, spacing: 10) {
              Label("Per-device policies", systemImage: "person.crop.square").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
              Text("Set independent upload and download limits from each device's details page. The app uses MAC-based QoS classifications and policers, then reads the router configuration back.")
                .font(.caption).foregroundStyle(AppPalette.muted)
              if model.qos.deviceLimits.isEmpty {
                Text("No ZTEMonitor device limits are currently configured.")
                  .font(.caption2).foregroundStyle(AppPalette.muted)
              } else {
                ForEach(model.qos.deviceLimits) { limit in
                  VStack(alignment: .leading, spacing: 3) {
                    Text(limit.mac).font(.caption.monospaced().weight(.semibold)).foregroundStyle(.white)
                    HStack {
                      Text("↓ \(limit.downloadMbps.map { String(format: "%.2f Mbps", $0) } ?? "Uncapped")")
                      Spacer()
                      Text("↑ \(limit.uploadMbps.map { String(format: "%.2f Mbps", $0) } ?? "Uncapped")")
                    }.font(.caption2).foregroundStyle(AppPalette.cyan)
                  }.padding(.vertical, 4)
                }
              }
            }
          }
          if !model.qos.unavailable.isEmpty {
            PremiumPanel {
              VStack(alignment: .leading, spacing: 6) {
                Text("Firmware notes").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                ForEach(model.qos.unavailable, id: \.self) { note in
                  Text(note).font(.caption2).foregroundStyle(AppPalette.orange)
                }
              }
            }
          }
          if !model.qos.isAvailable && !model.qosLoading {
            Text(model.qos.unavailable.count >= 4
              ? "The router is not opening the QoS page contexts. This firmware may hide QoS from its web menu; the app will not attempt configuration writes until those pages are available."
              : "No readable QoS objects were returned. This can mean QoS is disabled or the ISP firmware does not expose these handlers.")
              .font(.caption).foregroundStyle(AppPalette.muted)
          }
        }.padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
      .task { if allRules.isEmpty { await model.refreshQoS() } }
    }
  }

  private func countBadge(_ title: String, _ count: Int) -> some View {
    VStack(spacing: 3) {
      Text("\(count)").font(.title3.bold().monospacedDigit()).foregroundStyle(.white)
      Text(title).font(.system(size: 9, weight: .medium)).foregroundStyle(AppPalette.muted)
    }
    .frame(maxWidth: .infinity).padding(.vertical, 9).background(AppPalette.panelAlt, in: RoundedRectangle(cornerRadius: 12))
  }

  private func ruleSection(_ title: String, subtitle: String, icon: String, rules: [QoSRule]) -> some View {
    PremiumPanel {
      VStack(alignment: .leading, spacing: 11) {
        HStack(spacing: 9) {
          Image(systemName: icon).foregroundStyle(AppPalette.cyan)
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.headline).foregroundStyle(.white)
            Text(subtitle).font(.caption2).foregroundStyle(AppPalette.muted)
          }
        }
        if rules.isEmpty {
          Text("No entries reported by the router.").font(.caption).foregroundStyle(AppPalette.muted).padding(.vertical, 5)
        } else {
          ForEach(rules) { rule in
            VStack(alignment: .leading, spacing: 5) {
              HStack {
                Text(rule.name).font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                Spacer()
                Text(rule.enabled == true ? "Enabled" : rule.enabled == false ? "Disabled" : "Status unknown")
                  .font(.system(size: 9, weight: .bold))
                  .foregroundStyle(rule.enabled == true ? AppPalette.green : AppPalette.muted)
              }
              Text(rule.details).font(.caption2).foregroundStyle(AppPalette.muted)
            }.padding(.vertical, 5)
          }
        }
      }
    }
  }
}

struct FiberHealthView: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let snapshot = model.snap
    let state: (String, Color) = snapshot.los ? ("Loss of signal", AppPalette.red) :
      snapshot.rx.map { $0 < -27 ? ("Critical", AppPalette.red) : $0 < -25 ? ("Warning", AppPalette.orange) : $0 > -8 ? ("Too strong", AppPalette.orange) : ("Healthy", AppPalette.green) } ?? ("No data", AppPalette.muted)
    return ScrollView {
      VStack(alignment: .leading, spacing: 15) {
        Eyebrow(title: "OPTICAL DIAGNOSTICS")
        Text("Fiber health").font(.system(size: 30, weight: .bold, design: .rounded)).foregroundStyle(.white)
        PremiumPanel {
          VStack(alignment: .leading, spacing: 12) {
            Text("Optical receive power").font(.headline).foregroundStyle(.white)
            Text(snapshot.rx.map { String(format: "%.2f dBm", $0) } ?? "—")
              .font(.system(size: 36, weight: .bold, design: .rounded)).foregroundStyle(state.1)
            Text(state.0).font(.subheadline.weight(.semibold)).foregroundStyle(state.1)
            if let rx = snapshot.rx {
              Gauge(value: min(max(rx, -35), -5), in: -35 ... -5) { Text("RX") }
                .tint(state.1).gaugeStyle(.linearCapacity)
            }
          }
        }
        PremiumPanel {
          VStack(spacing: 12) {
            LabeledContent("Transmit power", value: snapshot.tx.map { String(format: "%.2f dBm", $0) } ?? "—")
            Divider().overlay(.white.opacity(0.08))
            LabeledContent("Module temperature", value: snapshot.temp.map { String(format: "%.0f °C", $0) } ?? "—")
            Divider().overlay(.white.opacity(0.08))
            LabeledContent("CPU usage", value: snapshot.cpu.map { "\(Int($0))%" } ?? "—")
            Divider().overlay(.white.opacity(0.08))
            LabeledContent("Memory usage", value: snapshot.mem.map { "\(Int($0))%" } ?? "—")
          }.foregroundStyle(.white)
        }
      }.padding(18)
    }
    .background(AppPalette.background.ignoresSafeArea())
  }
}

struct DiagnosticsView: View {
  @State private var entries = DiagnosticsStore.shared.recentText(maxLines: 120)
  @State private var confirmClear = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Eyebrow(title: "TROUBLESHOOTING")
          Text("Diagnostics").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              Label("Router request log", systemImage: "doc.text.magnifyingglass")
                .font(.headline).foregroundStyle(.white)
              Text("Records login/session events, router endpoint names, HTTP status, response sizes, QoS write steps and read-back results. Request bodies and raw router replies are not stored.")
                .font(.caption).foregroundStyle(AppPalette.muted)
              HStack(spacing: 10) {
                ShareLink(
                  item: DiagnosticsStore.shared.logFileURL,
                  subject: Text("ZTE Monitor diagnostic log"),
                  message: Text("Sanitized app and router troubleshooting log.")
                ) {
                  Label("Share log", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(12)
                }
                .buttonStyle(.borderedProminent)
                .tint(AppPalette.blue)
                Button {
                  reload()
                } label: {
                  Image(systemName: "arrow.clockwise")
                    .font(.headline).frame(width: 44, height: 44)
                }
                .buttonStyle(.bordered)
                .tint(AppPalette.cyan)
              }
              Button(role: .destructive) { confirmClear = true } label: {
                Label("Clear diagnostic log", systemImage: "trash")
                  .font(.caption.weight(.semibold))
              }
              .confirmationDialog("Clear the diagnostic log?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear log", role: .destructive) {
                  DiagnosticsStore.shared.clear()
                  reload()
                }
                Button("Cancel", role: .cancel) {}
              }
            }
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 10) {
              HStack {
                Text("Recent events").font(.headline).foregroundStyle(.white)
                Spacer()
                Text("LATEST 120").font(.system(size: 9, weight: .bold)).tracking(0.8).foregroundStyle(AppPalette.muted)
              }
              Text(entries.isEmpty ? "No events recorded yet." : entries)
                .font(.system(size: 10, weight: .regular, design: .monospaced))
                .foregroundStyle(AppPalette.muted)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(AppPalette.background, in: RoundedRectangle(cornerRadius: 12))
            }
          }
          Text("The log stays on this iPhone. Use Share log, then attach the .log file to a GitHub issue or send it here. There is no automatic upload of your router data.")
            .font(.caption2).foregroundStyle(AppPalette.muted)
        }.padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
    }
    .onAppear { reload() }
  }

  private func reload() {
    entries = DiagnosticsStore.shared.recentText(maxLines: 120)
  }
}

struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var confirmReboot = false

  var body: some View {
    @Bindable var model = model
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          Eyebrow(title: "ROUTER PREFERENCES")
          Text("Settings").font(.system(size: 31, weight: .bold, design: .rounded)).foregroundStyle(.white)
          PremiumPanel {
            VStack(alignment: .leading, spacing: 14) {
              Toggle(isOn: $model.paused) {
                VStack(alignment: .leading, spacing: 3) {
                  Text("Pause live monitoring").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                  Text("Stops router polling while you use the router's web interface").font(.caption2).foregroundStyle(AppPalette.muted)
                }
              }.tint(AppPalette.cyan)
              Divider().overlay(.white.opacity(0.08))
              Toggle(isOn: $model.backgroundAlerts) {
                VStack(alignment: .leading, spacing: 3) {
                  Text("Background alerts").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                  Text("Keeps checking with the app in the background. Uses more battery.").font(.caption2).foregroundStyle(AppPalette.muted)
                }
              }.tint(AppPalette.cyan)
              Divider().overlay(.white.opacity(0.08))
              Toggle(isOn: Binding(
                get: { model.fiberAlertsEnabled },
                set: { enabled in Task { await model.setFiberAlertsEnabled(enabled) } }
              )) {
                VStack(alignment: .leading, spacing: 3) {
                  Text("Fiber health notifications").font(.subheadline.weight(.semibold)).foregroundStyle(.white)
                  Text("Notify on loss of signal or critical optical receive power").font(.caption2).foregroundStyle(AppPalette.muted)
                }
              }.tint(AppPalette.cyan)
              Text("Alerts are checked while live monitoring is running. In the background this needs Background alerts, and they stop if you swipe the app closed.")
                .font(.caption2).foregroundStyle(AppPalette.muted)
              if let message = model.fiberAlertsPermissionMessage {
                Label(message, systemImage: "bell.slash.fill").font(.caption2).foregroundStyle(AppPalette.orange)
              }
              Divider().overlay(.white.opacity(0.08))
              NavigationLink {
                FiberHealthView()
              } label: {
                Label("Fiber and router diagnostics", systemImage: "waveform.path.ecg").foregroundStyle(.white)
              }
              Divider().overlay(.white.opacity(0.08))
              NavigationLink {
                DiagnosticsView()
              } label: {
                Label("Diagnostics and request logs", systemImage: "doc.text.magnifyingglass").foregroundStyle(.white)
              }
            }
          }
          PremiumPanel {
            VStack(alignment: .leading, spacing: 12) {
              Label("Router maintenance", systemImage: "gearshape.2.fill").font(.headline).foregroundStyle(.white)
              Button(role: .destructive) { confirmReboot = true } label: {
                Label("Reboot router", systemImage: "power").frame(maxWidth: .infinity, alignment: .leading)
              }
              .buttonStyle(.bordered)
              .tint(AppPalette.red)
              .confirmationDialog("Reboot the ZTE router?", isPresented: $confirmReboot, titleVisibility: .visible) {
                Button("Reboot router", role: .destructive) {
                  Task {
                    do { try await model.router?.reboot() }
                    catch { model.error = error.localizedDescription }
                  }
                }
                Button("Cancel", role: .cancel) {}
              } message: {
                Text("All connected devices will briefly lose their connection.")
              }
            }
          }
          Button(role: .destructive) {
            Task {
              await model.router?.logout()
              model.router = nil
              model.samples = []
              model.blocked = []
              model.snap = Snapshot()
              model.wifi = nil
              model.wifiError = nil
              model.wifiNeighbors = []
              model.wifiScanError = nil
              model.qos = QoSStatus()
              model.qosError = nil
              model.gaming = false
            }
          } label: {
            Label("Disconnect router", systemImage: "rectangle.portrait.and.arrow.right")
              .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity).padding(14)
          }
          .buttonStyle(.bordered)
          .tint(AppPalette.red)
        }.padding(18)
      }
      .background(AppPalette.background.ignoresSafeArea())
      .toolbar(.hidden, for: .navigationBar)
    }
  }
}
