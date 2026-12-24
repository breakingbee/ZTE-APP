import SwiftUI
import Charts
struct LoginView: View {
  @Environment(AppModel.self) private var model
  @State private var c = Keychain.load() ?? Credentials()
  @State private var demo = false
  @State private var working = false
  var body: some View {
    Form {
      Section("ZTE F6600P") {
        TextField("Address", text: $c.host)
        TextField("Username", text: $c.user)
        SecureField("Password", text: $c.password)
      }.textInputAutocapitalization(.never).autocorrectionDisabled()
      Toggle("Demo / Mock Mode", isOn: $demo)
      Button(working ? "Connecting…" : "Connect") {
        working = true
        Task { await model.connect(c, demo: demo); working = false }
      }.disabled(working)
      if let e = model.error { Text(e).foregroundStyle(.red) }
    }
  }
}
struct Dial: View {
  let title: String, value: Double, range: ClosedRange<Double>, unit: String, color: Color
  var body: some View {
    VStack {
      Gauge(value: min(max(value, range.lowerBound), range.upperBound), in: range) { Text(unit) } currentValueLabel: { Text(value, format: .number.precision(.fractionLength(1))) }
        .gaugeStyle(.accessoryCircular).tint(color).scaleEffect(1.7).frame(height: 110)
        .animation(.spring, value: value)
      Text("\(title) (\(unit))").font(.caption)
    }.frame(maxWidth: .infinity)
  }
}
extension View {
  func card() -> some View { padding().frame(maxWidth: .infinity, alignment: .leading).background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20)) }
}
struct Tile: View {
  let title, value, icon: String
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.title2.bold().monospacedDigit())
    }.card()
  }
}
struct DashboardView: View {
  @Environment(AppModel.self) private var model
  @State private var confirmGaming = false
  private func total(_ id: String) -> Double { model.rates[id].map { $0.down + $0.up } ?? 0 }
  var body: some View {
    @Bindable var model = model
    let now = model.samples.last
    let links = model.snap.links.sorted { total($0.id) > total($1.id) }
    let peak = max(1, links.map { total($0.id) }.max() ?? 1)
    NavigationStack {
      ScrollView {
        VStack(spacing: 14) {
          if let e = model.error { Text(e).foregroundStyle(.red).card() }
          VStack(alignment: .leading) {
            HStack {
              speed("Download", now?.down ?? 0, "arrow.down")
              Spacer()
              speed("Upload", now?.up ?? 0, "arrow.up")
            }
            Chart(model.samples) { p in
              AreaMark(x: .value("Time", p.id), y: .value("Mbps", p.down), stacking: .unstacked).foregroundStyle(by: .value("Direction", "Down")).interpolationMethod(.monotone).opacity(0.6)
              AreaMark(x: .value("Time", p.id), y: .value("Mbps", p.up), stacking: .unstacked).foregroundStyle(by: .value("Direction", "Up")).interpolationMethod(.monotone).opacity(0.6)
            }.chartXAxis(.hidden).frame(height: 160)
          }.card()
          LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
            Tile(title: "CPU", value: model.snap.cpu.map { "\(Int($0))%" } ?? "–", icon: "cpu")
            Tile(title: "Memory", value: model.snap.mem.map { "\(Int($0))%" } ?? "–", icon: "memorychip")
            Tile(title: "Fiber RX", value: model.snap.rx.map { String(format: "%.1f dBm", $0) } ?? "–", icon: "light.max")
            Tile(title: "Uptime", value: model.snap.uptime.map { "\($0 / 86400)d \($0 % 86400 / 3600)h" } ?? "–", icon: "clock")
          }
          VStack(alignment: .leading, spacing: 12) {
            Text("Busiest networks and ports").font(.headline)
            ForEach(links) { l in
              VStack(alignment: .leading, spacing: 4) {
                Text(l.name).font(.subheadline)
                ProgressView(value: min(total(l.id) / peak, 1))
                Text(String(format: "↓ %.1f   ↑ %.1f Mbps", model.rates[l.id]?.down ?? 0, model.rates[l.id]?.up ?? 0)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              }
            }
          }.card()
          VStack(alignment: .leading, spacing: 10) {
            Button(model.gaming ? "Stop Gaming Mode" : "Gaming Mode", systemImage: "gamecontroller.fill") {
              if model.gaming { Task { await model.toggleGaming() } } else { confirmGaming = true }
            }.buttonStyle(.borderedProminent)
            Text("Blocks every device you haven't whitelisted. Needs the block request set in Settings.").font(.caption).foregroundStyle(.secondary)
            Toggle("Pause Polling", isOn: $model.paused)
          }.card()
        }.padding()
      }
      .background(Color(.systemGroupedBackground))
      .navigationTitle("My Router")
      .confirmationDialog("Block all non-whitelisted devices? Whitelist this iPhone and your access point first.", isPresented: $confirmGaming, titleVisibility: .visible) {
        Button("Start Gaming Mode", role: .destructive) { Task { await model.toggleGaming() } }
      }
    }
  }
  private func speed(_ title: String, _ value: Double, _ icon: String) -> some View {
    VStack(alignment: .leading) {
      Label(title, systemImage: icon).font(.caption).foregroundStyle(.secondary)
      Text(String(format: "%.1f", value)).font(.system(size: 40, weight: .bold, design: .rounded)).monospacedDigit() + Text(" Mbps").font(.footnote)
    }
  }
}
struct DevicesView: View {
  @Environment(AppModel.self) private var model
  @State private var editing: Device?
  @State private var nick = ""
  @State private var search = ""
  var body: some View {
    let online = model.snap.devices.filter { d in !model.blocked.contains { $0.mac == d.mac } }
    NavigationStack {
      List {
        if let e = model.error { Text(e).foregroundStyle(.red) }
        Section {
          Text("Live traffic and connection totals are available for Wi-Fi clients. Wired devices currently show identity only; the router exposes wired traffic by LAN port, not per device.")
            .font(.caption).foregroundStyle(.secondary)
        }
        let all = (online + model.blocked).filter { d in search.isEmpty || "\(model.nicknames[d.mac] ?? d.name) \(d.ip) \(d.mac)".localizedCaseInsensitiveContains(search) }
        let groups = Dictionary(grouping: all, by: \.link)
        ForEach(groups.keys.sorted(), id: \.self) { group in
         Section("\(group) · \(groups[group]?.count ?? 0)") {
          // strongest signal first
          ForEach((groups[group] ?? []).sorted { ($0.rssi ?? -999) > ($1.rssi ?? -999) }) { d in
            row(d)
          }
         }
        }
      }
      .searchable(text: $search)
      .navigationTitle("Devices")
      .alert("Nickname", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
        TextField("Name", text: $nick)
        Button("Save") { if let d = editing { model.nicknames[d.mac] = nick.isEmpty ? nil : nick } }
        Button("Cancel", role: .cancel) {}
      }
    }
  }
  private func formattedBytes(_ value: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
  }
  private func row(_ d: Device) -> some View {
          let isBlocked = model.blocked.contains { $0.mac == d.mac }
          return HStack {
            Image(systemName: isBlocked ? "snowflake" : d.icon).frame(width: 30)
            VStack(alignment: .leading, spacing: 3) {
              Text(model.nicknames[d.mac] ?? d.name)
              Text("\(d.ip) · \(d.mac)\(d.rssi.map { " · \($0) dBm" } ?? "")").font(.caption).foregroundStyle(.secondary)
              if d.downloadBytes != nil || d.uploadBytes != nil {
                if let down = d.downloadMbps, let up = d.uploadMbps {
                  Text(String(format: "↓ %.2f Mbps  ↑ %.2f Mbps", down, up))
                    .font(.caption.monospacedDigit()).foregroundStyle(.primary)
                } else {
                  Text("Measuring live traffic…").font(.caption).foregroundStyle(.secondary)
                }
                if let down = d.downloadBytes, let up = d.uploadBytes {
                  Text("Since Wi-Fi connection: ↓ \(formattedBytes(down)) · ↑ \(formattedBytes(up))")
                    .font(.caption2).foregroundStyle(.secondary)
                }
              }
            }
            Spacer()
            if model.allowed.contains(d.mac) { Image(systemName: "star.fill").foregroundStyle(.yellow) }
            if let r = d.rssi {
              // some firmware reports positive or zero values; only dBm is meaningful
              if r < 0 { Image(systemName: "cellularbars", variableValue: r > -55 ? 1 : r > -67 ? 0.75 : r > -75 ? 0.5 : 0.25).foregroundStyle(r > -67 ? .green : r > -75 ? .orange : .red) }
            }
          }
          .onTapGesture { nick = model.nicknames[d.mac] ?? d.name; editing = d }
          .swipeActions(edge: .trailing) {
            Button(isBlocked ? "Unfreeze" : "Freeze") { Task { await model.setBlocked(d, !isBlocked) } }.tint(isBlocked ? .green : .red)
          }
          .swipeActions(edge: .leading) {
            Button("Whitelist") { model.allowed.formSymmetricDifference([d.mac]) }.tint(.yellow)
          }
  }
}

struct WiFiView: View {
  @Environment(AppModel.self) private var model
  private func stateText(_ enabled: Bool?) -> String {
    guard let enabled else { return "Status not reported" }
    return enabled ? "Enabled" : "Disabled"
  }
  var body: some View {
    NavigationStack {
      List {
        if model.wifiLoading && model.wifi == nil {
          HStack { Spacer(); ProgressView("Reading router Wi-Fi settings…"); Spacer() }
        }
        if let error = model.wifiError {
          Section("Could not read Wi-Fi settings") {
            Text(error).foregroundStyle(.red)
          }
        }
        if let config = model.wifi {
          Section("Wireless radios") {
            ForEach(config.radios) { radio in
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(radio.band).font(.headline)
                  Spacer()
                  Text(stateText(radio.enabled))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(radio.enabled == true ? .green : radio.enabled == false ? .red : .secondary)
                }
                HStack(spacing: 14) {
                  Label("Channel \(radio.channel)", systemImage: "dot.radiowaves.left.and.right")
                  Label(radio.channelWidth, systemImage: "arrow.left.and.right")
                }.font(.caption).foregroundStyle(.secondary)
                Text(radio.standard).font(.caption).foregroundStyle(.secondary)
              }.padding(.vertical, 4)
            }
          }
          Section("Wi-Fi networks") {
            ForEach(config.networks) { network in
              VStack(alignment: .leading, spacing: 5) {
                HStack {
                  Text(network.ssid).font(.headline)
                  Spacer()
                  Text(stateText(network.enabled))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(network.enabled == true ? .green : network.enabled == false ? .red : .secondary)
                }
                HStack(spacing: 12) {
                  Text(network.band)
                  Text(network.security)
                  if network.hidden == true { Label("Hidden", systemImage: "eye.slash") }
                }.font(.caption).foregroundStyle(.secondary)
                if let count = network.associatedClients {
                  Text("\(count) connected client\(count == 1 ? "" : "s")")
                    .font(.caption2).foregroundStyle(.secondary)
                }
              }.padding(.vertical, 4)
            }
          }
        } else if !model.wifiLoading && model.wifiError == nil {
          Section {
            Text("Wi-Fi settings have not been loaded yet.")
              .foregroundStyle(.secondary)
          }
        }
        Section {
          Text("This screen reads settings from the router. It does not expose or store Wi-Fi passwords, and changes are not enabled here yet.")
            .font(.caption).foregroundStyle(.secondary)
        }
      }
      .navigationTitle("Wi-Fi")
      .toolbar {
        ToolbarItem(placement: .topBarTrailing) {
          Button {
            Task { await model.refreshWiFi() }
          } label: {
            if model.wifiLoading { ProgressView() }
            else { Label("Refresh", systemImage: "arrow.clockwise") }
          }.disabled(model.wifiLoading)
        }
      }
      .task {
        if model.wifi == nil && !model.wifiLoading { await model.refreshWiFi() }
      }
    }
  }
}

struct FiberHealthView: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    let s = model.snap
    let status: (String, Color) = s.los ? ("LOS: no light", .red) : s.rx.map { $0 < -27 ? ("Critical", .red) : $0 < -25 ? ("Warning", .orange) : $0 > -8 ? ("Too strong", .orange) : ("Healthy", .green) } ?? ("No data", .gray)
    List {
      if let rx = s.rx { Dial(title: "RX power", value: rx, range: -35 ... -5, unit: "dBm", color: status.1) }
      LabeledContent("Status") { Text(status.0).foregroundStyle(status.1) }
      LabeledContent("TX power", value: s.tx.map { String(format: "%.1f dBm", $0) } ?? "–")
      LabeledContent("Module temperature", value: s.temp.map { String(format: "%.0f °C", $0) } ?? "–")
    }
  }
}
struct SettingsView: View {
  @Environment(AppModel.self) private var model
  @State private var confirm = false
  var body: some View {
    @Bindable var model = model
    Form {
      Toggle("Pause Polling (use the web UI)", isOn: $model.paused)
      Section("Block request (copy from the router web UI)") {
        TextField("menuView tag", text: $model.recipe.view)
        TextField("menuData tag (…_lua.lua)", text: $model.recipe.data)
        TextField("Block body, use {mac}", text: $model.recipe.block)
        TextField("Unblock body, use {instid}", text: $model.recipe.unblock)
      }.textInputAutocapitalization(.never).autocorrectionDisabled()
      Button("Reboot router", role: .destructive) { confirm = true }
        .confirmationDialog("Reboot now?", isPresented: $confirm) {
          Button("Reboot", role: .destructive) { Task { do { try await model.router?.reboot() } catch { model.error = error.localizedDescription } } }
        }
      Button("Disconnect") {
        Task { await model.router?.logout(); model.router = nil; model.samples = []; model.blocked = []; model.snap = Snapshot(); model.wifi = nil; model.wifiError = nil; model.gaming = false }
      }
    }
  }
}
