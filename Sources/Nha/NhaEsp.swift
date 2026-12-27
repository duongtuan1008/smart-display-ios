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
                Section {
                    ForEach(esps) { e in
                        NavigationLink { NhaEspEditView(store: store, esp: e, reload: load) } label: { line(e) }
                    }
                    if loaded && esps.isEmpty { Text("Chưa ghép mạch nào.").foregroundColor(.secondary) }
                    Button { adding = true } label: { Label("Thêm mạch ESP", systemImage: "plus") }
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
            .sheet(isPresented: $adding) { NhaPairView(store: store, pair: nil, done: load) }
            .confirmationDialog("Xóa \(remove?.name ?? "")?", isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }), titleVisibility: .visible) {
                Button("Xóa", role: .destructive) {
                    if let d = remove { Task { await store.send("devices/\(d.id)/delete"); try? await store.loadDevices() } }
                }
                Button("Hủy", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .task {
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    private func line(_ e: NhaEsp) -> some View {
        HStack(spacing: 12) {
            Circle().fill(e.online ? Tech.lime : Color.gray).frame(width: 10, height: 10).accessibilityHidden(true)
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

    var body: some View {
        Form {
            Section("Tên và phòng") {
                TextField("Tên", text: $name)
                TextField("Phòng", text: $room)
                Button("Lưu") { run("esps/\(esp.id)", ["name": name, "room": room]) }.disabled(name.isEmpty)
            }
            NhaErrorText(error)
            Section("Thông tin") {
                info("Loại", NhaEsp.typeName(esp.id))
                info("Mã thiết bị", esp.id)
                info("Phiên bản", esp.fw.isEmpty ? "--" : esp.fw)
                info("Địa chỉ trong nhà", esp.ip ?? "--")
                info("Điều khiển", esp.devices.isEmpty ? "--" : esp.devices.joined(separator: ", "))
            }
            Section {
                Button("Gỡ mạch và thu hồi khóa", role: .destructive) { askDelete = true }
            } footer: {
                Text("Muốn đổi khóa mà giữ nguyên quyền đã cấp thì đừng gỡ. Hãy tạo khóa mới trên mạch, rồi thêm lại mạch đó.")
            }
        }
        .navigationTitle(esp.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if name.isEmpty { name = esp.name; room = esp.room } }
        .confirmationDialog("Gỡ \(esp.name)?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Gỡ mạch", role: .destructive) { run("esps/\(esp.id)/delete", [:]) }
            Button("Hủy", role: .cancel) {}
        } message: { Text("Thiết bị của mạch này và quyền đã cấp cho nó sẽ bị xóa.") }
    }

    private func info(_ a: String, _ b: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(a)
            Spacer()
            Text(b).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
        }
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

/// Thêm mạch bằng link ghép: mở từ QR, từ trang cài đặt của mạch, hoặc dán vào.
struct NhaPairView: View {
    @ObservedObject var store: NhaStore
    @State var pair: NhaPair?
    var done: () async -> Void = {}
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var name = ""
    @State private var room = ""
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                if store.me?.isOwner != true {
                    Text("Chỉ chủ nhà thêm được mạch.")
                } else if let p = pair {
                    Section {
                        HStack { Text(NhaEsp.typeName(p.id)); Spacer(); Text(p.id).font(.footnote).foregroundColor(.secondary) }
                    } footer: { Text("Chỉ thêm mạch của bạn. Nếu mã này không khớp với mạch, hãy bấm Hủy.") }
                    Section("Đặt tên") {
                        TextField("Tên, ví dụ Đèn sân", text: $name)
                        TextField("Phòng", text: $room)
                    }
                    Section { Button("Thêm vào nhà") { add(p) }.disabled(name.isEmpty) }
                } else {
                    Section {
                        TextField("smarthome://pair?id=…", text: $text)
                            .textInputAutocapitalization(.never).disableAutocorrection(true).keyboardType(.URL)
                        Button("Dán") { text = UIPasteboard.general.string ?? "" }
                        Button("Tiếp tục") { read() }.disabled(text.isEmpty)
                    } header: { Text("Link ghép của mạch") } footer: {
                        Text("Mạch có màn hình: mở app Camera của iPhone và quét mã QR trên mạch.\n\nMạch không có màn hình: nối WiFi \"ESP-Nha-…\" của mạch, mở 192.168.4.1 bằng Safari rồi bấm \"Thêm vào app\".")
                    }
                }
                NhaErrorText(error)
            }
            .navigationTitle("Thêm mạch ESP")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button("Hủy") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear { if let p = pair, name.isEmpty { name = p.name } }
    }

    private func read() {
        guard let p = NhaPair(text) else { error = "Link không đúng. Sao chép lại toàn bộ link trên mạch."; return }
        error = nil
        name = p.name
        pair = p
    }

    private func add(_ p: NhaPair) {
        Task {
            do {
                _ = try await store.api?.raw("esps", ["id": p.id, "key": p.key, "name": name, "room": room])
                try? await store.loadDevices()
                await done()
                dismiss()
            } catch let e {
                error = e.localizedDescription + ((e as? NhaError)?.status == 0 ? " Nối lại WiFi nhà rồi bấm Thêm lần nữa." : "")
            }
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
