import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var store: DisplayStore
    @State private var address = ""

    private let minutes = [1, 2, 5, 10, 15, 30, 60]

    var body: some View {
        NavigationStack {
            Form {
                if store.connection == .connected {
                    if let sleep = store.sleep { sleepSection(sleep) }
                    Section {
                        NavigationLink { WifiView() } label: {
                            LabeledContent("WiFi nhà", value: store.wifi?.connected == true ? (store.wifi?.ssid ?? "") : "Chưa nối")
                        }
                    } footer: {
                        Text("Mạch cần WiFi nhà để lấy giờ và thời tiết. Mạch chỉ bắt được WiFi 2.4 GHz.")
                    }
                }
                Section {
                    TextField(DisplayAPI.accessPointHost, text: $address)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit { Task { await store.useHost(address) } }
                    Button("Kết nối lại") { Task { await store.useHost(address) } }
                } header: {
                    Text("Địa chỉ mạch")
                } footer: {
                    Text("Bình thường app tự tìm. Chỉ nhập khi địa chỉ của mạch trong WiFi nhà đã đổi.")
                }
                Section {
                    Text("Vào Cài đặt iPhone, mở Bluetooth và chọn \"Smart Display\". Bấm Cho phép khi iPhone hỏi quyền hiện thông báo.")
                } header: {
                    Text("Hiện thông báo iPhone lên mạch")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.backdrop)
            .navigationTitle("Cài đặt")
            .onAppear { address = store.host }
            .onChange(of: store.host) { address = $0 }
        }
    }

    private func sleepSection(_ sleep: SleepSettings) -> some View {
        func save(enabled: Bool? = nil, minutes: Int? = nil, clock: Bool? = nil) {
            Task {
                await store.setSleep(enabled: enabled ?? sleep.enabled, minutes: minutes ?? sleep.timeoutMinutes,
                                     clock: clock ?? sleep.clock)
            }
        }
        return Section("Chế độ ngủ") {
            Toggle("Tự ngủ khi không chạm", isOn: Binding(get: { sleep.enabled }, set: { save(enabled: $0) }))
            if sleep.enabled {
                Picker("Ngủ sau", selection: Binding(get: { sleep.timeoutMinutes }, set: { save(minutes: $0) })) {
                    ForEach(Array(Set(minutes + [sleep.timeoutMinutes])).sorted(), id: \.self) { Text("\($0) phút").tag($0) }
                }
            }
            Toggle("Khi ngủ vẫn hiện giờ", isOn: Binding(get: { sleep.clock }, set: { save(clock: $0) }))
        }
    }
}

struct WifiView: View {
    @EnvironmentObject private var store: DisplayStore
    @State private var networks: [WifiNetwork] = []
    @State private var chosen: WifiNetwork?
    @State private var password = ""
    @State private var result: String?

    var body: some View {
        List {
            if let wifi = store.wifi {
                Section("Hiện tại") {
                    LabeledContent("Mạng", value: wifi.ssid.isEmpty ? "Chưa đặt" : wifi.ssid)
                    LabeledContent("Trạng thái", value: wifi.connected ? "Đã nối" : "Chưa nối")
                    if !wifi.connected, !wifi.message.isEmpty {
                        Text(wifi.message).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Chọn WiFi nhà") {
                ForEach(networks) { network in
                    Button { password = ""; chosen = network } label: {
                        HStack {
                            Text(network.ssid).foregroundStyle(.white)
                            Spacer()
                            if network.secure { Image(systemName: "lock.fill").font(.caption) }
                            Text(network.rssi > -65 ? "Mạnh" : network.rssi > -78 ? "Vừa" : "Yếu")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Button("Tìm WiFi") { Task { networks = await store.scanWifi() } }
            }
            .disabled(store.busy != nil)
        }
        .scrollContentBackground(.hidden)
        .background(Color.backdrop)
        .navigationTitle("WiFi nhà")
        .alert(chosen?.ssid ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
               presenting: chosen) { network in
            if network.secure { SecureField("Mật khẩu", text: $password) }
            Button("Kết nối") {
                Task {
                    let joined = await store.joinWifi(ssid: network.ssid, password: password)
                    if store.errorText == nil {
                        result = joined
                            ? "Mạch đã vào \(network.ssid). Bạn có thể đưa iPhone về WiFi nhà."
                            : (store.wifi?.message.isEmpty == false ? store.wifi!.message : "Mạch chưa vào được mạng này.")
                    }
                }
            }
            Button("Hủy", role: .cancel) {}
        } message: { _ in
            Text("Mạch sẽ nhớ mạng này.")
        }
        .alert("Kết quả", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(result ?? "")
        }
    }
}
