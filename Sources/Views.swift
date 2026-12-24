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
struct DashboardView: View {
  @Environment(AppModel.self) private var model
  var body: some View {
    @Bindable var model = model
    List {
      if let e = model.error { Text(e).foregroundStyle(.red) }
      HStack {
        let s = model.samples.last
        let top = max(100, model.samples.map(\.down).max() ?? 0)
        Dial(title: "Download", value: s?.down ?? 0, range: 0...top, unit: "Mbps", color: .blue)
        Dial(title: "Upload", value: s?.up ?? 0, range: 0...top, unit: "Mbps", color: .green)
      }
      Chart(model.samples) { s in
        AreaMark(x: .value("Time", s.id), y: .value("Mbps", s.down), stacking: .unstacked).foregroundStyle(by: .value("Direction", "Down")).opacity(0.5)
        AreaMark(x: .value("Time", s.id), y: .value("Mbps", s.up), stacking: .unstacked).foregroundStyle(by: .value("Direction", "Up")).opacity(0.5)
      }.frame(height: 180)
      Section("Traffic by network and port") {
        ForEach(model.snap.links) { l in
          let r = model.rates[l.id]
          LabeledContent(l.name, value: String(format: "↓ %.1f  ↑ %.1f Mbps", r?.down ?? 0, r?.up ?? 0))
        }
      }
      Button(model.gaming ? "Stop Gaming Mode" : "Gaming Mode", systemImage: "gamecontroller.fill") { Task { await model.toggleGaming() } }
      Toggle("Pause Polling", isOn: $model.paused)
      LabeledContent("CPU", value: model.snap.cpu.map { "\(Int($0))%" } ?? "–")
      LabeledContent("Memory", value: model.snap.mem.map { "\(Int($0))%" } ?? "–")
      LabeledContent("Uptime", value: model.snap.uptime.map { "\($0 / 86400)d \($0 % 86400 / 3600)h \($0 % 3600 / 60)m" } ?? "–")
    }
  }
}
struct DevicesView: View {
  @Environment(AppModel.self) private var model
  @State private var editing: Device?
  @State private var nick = ""
  var body: some View {
    let online = model.snap.devices.filter { d in !model.blocked.contains { $0.mac == d.mac } }
    NavigationStack {
      List {
        if let e = model.error { Text(e).foregroundStyle(.red) }
        ForEach(online + model.blocked) { d in
          let isBlocked = model.blocked.contains { $0.mac == d.mac }
          HStack {
            Image(systemName: isBlocked ? "snowflake" : d.icon).frame(width: 30)
            VStack(alignment: .leading) {
              Text(model.nicknames[d.mac] ?? d.name)
              Text("\(d.link) · \(d.ip) · \(d.mac)").font(.caption).foregroundStyle(.secondary)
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
      .navigationTitle("Devices")
      .alert("Nickname", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
        TextField("Name", text: $nick)
        Button("Save") { if let d = editing { model.nicknames[d.mac] = nick.isEmpty ? nil : nick } }
        Button("Cancel", role: .cancel) {}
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
        Task { await model.router?.logout(); model.router = nil; model.samples = []; model.blocked = []; model.snap = Snapshot(); model.gaming = false }
      }
    }
  }
}
