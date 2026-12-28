import SwiftUI

/// Trang của chủ nhà: mọi mạch ESP đã ghép, mỗi mạch một khóa riêng.
struct NhaEspListView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.dismiss) private var dismiss
    @State private var esps: [NhaEsp] = []
    @State private var loaded = false
    @State private var adding = false
    @State private var remove: NhaDevice?

    private struct Esps: Decodable { var esps: [NhaEsp] }

    var body: some View {
        NavigationView {
            List {
                #if DEBUG
                if ProcessInfo.processInfo.environment["NHA_PAGE"] == "esp", let e = esps.first(where: { $0.update?.can == true }) {
                    NavigationLink(isActive: .constant(true)) { NhaEspEditView(store: store, esp: e, reload: load) } label: { Text(e.name) }
                }
                #endif
                Section {
                    ForEach(esps) { e in
                        NavigationLink { NhaEspEditView(store: store, esp: e, reload: load) } label: { line(e) }
                    }
                    if loaded && esps.isEmpty { Text("Chưa ghép mạch nào.").foregroundColor(.secondary) }
                    Button { adding = true } label: { Label("Thêm thiết bị", systemImage: "plus") }
                } header: { Text("Mạch ESP") } footer: { Text("Mỗi mạch có một khóa riêng. Gỡ mạch là khóa đó hết tác dụng.") }
                Section("Thiết bị không qua khóa") {
                    ForEach(store.devices.filter { !$0.esp }) { d in
                        HStack {
                            Text(d.name + (d.sim ? " (giả lập)" : ""))
                            Spacer()
                            Button("Xóa", role: .destructive) { remove = d }.buttonStyle(.borderless)
                        }
                    }
                    NavigationLink("Thêm camera bằng địa chỉ") { NhaAddCameraView(store: store) }
                }
            }
            .navigationTitle("Thiết bị")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
            .sheet(isPresented: $adding) { NhaAddView(store: store, pair: nil, done: load) }
            .confirmationDialog("Xóa \(remove?.name ?? "")?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible) {
                Button("Xóa", role: .destructive) {
                    if let d = remove { Task { await store.send("devices/\(d.id)/delete"); try? await store.loadDevices() } }
                }
                Button("Hủy", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func line(_ e: NhaEsp) -> some View {
        HStack(spacing: 12) {
            Circle().fill(e.online ? Nha.green : Color.gray).frame(width: 10, height: 10).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(e.name).font(.headline)
                Text([NhaEsp.typeName(e.id), e.room, status(e)].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func status(_ e: NhaEsp) -> String {
        if e.online { return "đang nối" }
        if e.id.hasPrefix("sw-") && e.seen == nil { return "dùng qua Bluetooth" }
        if let s = e.seen { return "mất kết nối từ " + nhaTime(s) }
        return "chưa nối lần nào"
    }

    private func load() async {
        do {
            let r: Esps? = try await store.api?.get("esps")
            esps = r?.esps ?? []
            loaded = true
        } catch { await store.handle(error, quiet: loaded) }
    }
}

struct NhaEspEditView: View {
    @ObservedObject var store: NhaStore
    var esp: NhaEsp
    var reload: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var room = ""
    @State private var error: String?
    @State private var askDelete = false
    @State private var features: [NhaFeature]?
    @State private var update: NhaEsp.Update?
    @State private var askUpdate = false
    @State private var online: Bool?

    private struct Esps: Decodable { var esps: [NhaEsp] }

    var body: some View {
        Form {
            Section("Tên và phòng") {
                TextField("Tên", text: $name)
                TextField("Phòng", text: $room)
                Button("Lưu") { run("esps/\(esp.id)", ["name": name, "room": room]) }.disabled(name.isEmpty)
            }
            NhaErrorText(error)
            if !(online ?? esp.online), !esp.id.hasPrefix("sw-") {
                Section {
                    Text("Mạch đang mất kết nối. Hãy kiểm tra nguồn và WiFi trong nhà.")
                } footer: {
                    Text("Bluetooth chỉ dùng một lần khi ghép. Nếu đã đổi WiFi, hãy cài lại mạch rồi thêm lại trong app: "
                         + (esp.id.hasPrefix("cam-") ? "giữ nút BOOT 8 giây, riêng ESP32-CAM thì rút, cắm nguồn 5 lần liên tiếp." : esp.id.hasPrefix("sd-") ? "rút, cắm nguồn 5 lần liên tiếp, mỗi lần rút khi logo vừa hiện." : "giữ nút BOOT 8 giây."))
                }
            }
            Section("Thông tin") {
                info("Loại", NhaEsp.typeName(esp.id))
                info("Mã thiết bị", esp.id)
                info("Phiên bản", esp.fw.isEmpty ? "--" : esp.fw)
                info("Địa chỉ trong nhà", esp.ip ?? "--")
            }
            if let u = update ?? esp.update, u.can { updateSection(u) }
            if let f = features ?? esp.features, !f.isEmpty { NhaFeatureSection(store: store, features: f, reload: refresh) }
            Section {
                Button("Gỡ mạch và thu hồi khóa", role: .destructive) { askDelete = true }
            } footer: {
                Text("Muốn đổi khóa mà giữ nguyên quyền đã cấp thì đừng gỡ. Hãy tạo khóa mới trên mạch, rồi thêm lại mạch đó.")
            }
        }
        .navigationTitle(esp.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if name.isEmpty { name = esp.name; room = esp.room } }
        .task {
            while !Task.isCancelled {
                await refreshUpdate()
                try? await Task.sleep(nanoseconds: (update?.busy == true ? 2 : 15) * 1_000_000_000)
            }
        }
        .confirmationDialog("Gỡ \(esp.name)?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Gỡ mạch", role: .destructive) { run("esps/\(esp.id)/delete", [:]) }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Thiết bị của mạch này và quyền đã cấp cho nó sẽ bị xóa.") }
    }

    private func updateSection(_ u: NhaEsp.Update) -> some View {
        Section {
            if u.busy {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(u.stateText)
                }
            } else if u.new {
                Button("Cập nhật lên bản \(u.latest ?? "")") { askUpdate = true }
            } else {
                Text(u.latest == nil ? "Chưa đọc được danh sách bản mới." : "Đang dùng bản mới nhất.").foregroundColor(.secondary)
            }
            if !u.busy, !u.stateText.isEmpty {
                Text(u.stateText).font(.footnote).foregroundColor(u.state == "loi" ? Nha.red : .secondary)
            }
        } header: { Text("Cập nhật firmware") } footer: {
            Text("Làm được từ bất cứ đâu, miễn là mạch đang nối mạng. Bản mới không chạy được thì mạch tự quay về bản cũ.")
        }
        .confirmationDialog("Cập nhật \(esp.name)?", isPresented: $askUpdate, titleVisibility: .visible) {
            Button("Cập nhật") { startUpdate() }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Mất vài phút. Mạch sẽ khởi động lại, thiết bị đang bật sẽ tắt. Đừng rút nguồn.") }
    }

    private func startUpdate() {
        Task {
            do {
                _ = try await store.api?.raw("esps/\(esp.id)/update", [:])
                error = nil
            } catch let e { error = e.localizedDescription }
            await refreshUpdate()
        }
    }

    private func refreshUpdate() async {
        if let r: Esps = try? await store.api?.get("esps") {
            let now = r.esps.first { $0.id == esp.id }
            update = now?.update
            online = now?.online
        }
    }

    private func info(_ a: String, _ b: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(a)
            Spacer()
            Text(b).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
    }

    private func refresh() async {
        if let r: Esps = try? await store.api?.get("esps") { features = r.esps.first { $0.id == esp.id }?.features }
        try? await store.loadDevices()
        await reload()
    }

    private func run(_ path: String, _ body: [String: Any]) {
        Task {
            do {
                _ = try await store.api?.raw(path, body)
                try? await store.loadDevices()
                await reload()
                dismiss()
            } catch let e { error = e.localizedDescription }
        }
    }
}

/// Dành cho camera chạy sẵn firmware khác (ví dụ CameraWebServer), không có khóa.
struct NhaAddCameraView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var room = ""
    @State private var url = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("Tên, ví dụ Sân sau", text: $name)
                TextField("Phòng", text: $room)
                TextField("http://192.168.1.50:81/stream", text: $url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                Button("Thêm camera") { add() }.disabled(name.isEmpty || url.isEmpty)
            } footer: { Text("Dùng cho camera chạy firmware khác. Cách này không có khóa riêng, ai trong WiFi nhà cũng mở được địa chỉ đó.") }
            NhaErrorText(error)
        }
        .navigationTitle("Camera theo địa chỉ")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func add() {
        Task {
            do {
                _ = try await store.api?.raw("cameras", ["name": name, "room": room, "url": url])
                try? await store.loadDevices()
                dismiss()
            } catch let e { error = e.localizedDescription }
        }
    }
}
