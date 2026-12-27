import AVFoundation
import SwiftUI

/// Thêm thiết bị: Bluetooth, quét QR hoặc nhập mã. Liên kết xong thì hiện các chức năng mạch tự báo.
struct NhaAddView: View {
    @ObservedObject var store: NhaStore
    @State var pair: NhaPair?
    var done: () async -> Void = {}
    @StateObject private var ble = NhaBle()
    @Environment(\.dismiss) private var dismiss
    @State private var mode = 0
    @State private var added: String?

    var body: some View {
        NavigationView {
            Group {
                if store.me?.isOwner != true {
                    Text("Chỉ chủ nhà thêm được thiết bị.").foregroundColor(Nha.dim)
                } else if let id = added {
                    NhaFoundView(store: store, espID: id)
                } else if let p = pair {
                    NhaPairForm(store: store, pair: p) { finish(p.id) }
                } else {
                    VStack(spacing: 0) {
                        if ble.step == .scan {
                            NhaSegments(titles: ["Bluetooth", "Quét QR", "Nhập mã"], index: $mode).padding(16)
                        }
                        switch mode {
                        case 1: NhaScanPage { pair = $0 }
                        case 2: NhaCodePage { pair = $0 }
                        default: NhaBleForm(store: store, ble: ble) { finish($0) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Nha.page.ignoresSafeArea())
            .navigationTitle("Thêm thiết bị IoT")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarLeading) { Button(added == nil ? "Hủy" : "Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .onAppear { WatchBLE.shared.pauseForPairing() }
        .onDisappear {
            ble.stop()
            WatchBLE.shared.resumeAfterPairing()
        }
    }

    private func finish(_ id: String) {
        added = id
        Task { try? await store.loadDevices(); await done() }
    }
}

/// Sau khi liên kết: chờ mạch nối vào nhà rồi hiện các chức năng nó tự báo.
struct NhaFoundView: View {
    @ObservedObject var store: NhaStore
    var espID: String
    @State private var esp: NhaEsp?
    @State private var waited = 0

    private struct Esps: Decodable { var esps: [NhaEsp] }

    var body: some View {
        Form {
            Section {
                Label("Đã liên kết \(esp?.name ?? "mạch")", systemImage: "checkmark.circle.fill").font(.headline).foregroundColor(Nha.green)
            }
            if let e = esp, let f = e.features, !f.isEmpty {
                NhaFeatureSection(store: store, features: f, reload: load)
            } else if espID.hasPrefix("sw-") {
                Text("Đồng hồ đã có trong Quản lý thiết bị. Nếu đồng hồ có camera, bật chế độ phát trên đồng hồ thì camera sẽ tự hiện ở đây.")
            } else {
                Section {
                    HStack(spacing: 12) {
                        if waited < 30 { ProgressView() }
                        Text(esp?.online == true && waited >= 5 ? "Mạch đã nối vào nhà nhưng không báo chức năng nào. Kiểm tra cáp camera hoặc cảm biến, và chọn đúng loại mạch khi nạp firmware."
                             : waited < 30 ? "Mạch đang khởi động lại và báo chức năng của nó…"
                             : "Mạch chưa nối vào nhà. Kiểm tra nguồn và WiFi. Khi nối được, chức năng của mạch sẽ tự hiện trong Quản lý thiết bị.")
                    }
                }
            }
        }
        .task {
            while !Task.isCancelled {
                await load()
                waited += 1
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func load() async {
        if let r: Esps = try? await store.api?.get("esps") { esp = r.esps.first { $0.id == espID } }
        try? await store.loadDevices()
    }
}

/// Danh sách chức năng mạch tự báo, bật tắt để thêm hoặc bỏ khỏi app.
struct NhaFeatureSection: View {
    @ObservedObject var store: NhaStore
    var features: [NhaFeature]
    var reload: () async -> Void
    @State private var edit: NhaFeature?

    var body: some View {
        Section {
            ForEach(features) { f in
                HStack(spacing: 12) {
                    Image(systemName: f.icon.symbol).foregroundColor(f.shown ? f.icon.color : Nha.dim).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.name)
                        Text(f.kindName).font(.footnote).foregroundColor(.secondary)
                    }
                    Spacer()
                    Button { edit = f } label: { Image(systemName: "pencil").frame(width: 40, height: 40) }
                        .buttonStyle(.borderless).accessibilityLabel("Đổi tên \(f.name)")
                    Toggle(f.name, isOn: Binding(get: { f.shown }, set: { on in
                        Task { await store.send("devices/\(f.id)/show", ["on": on]); await reload() }
                    }))
                    .labelsHidden()
                }
            }
        } header: { Text("Chức năng của mạch") } footer: {
            Text("Mạch tự báo các chức năng này. Tắt chức năng nào thì chức năng đó không hiện trong app nữa, bật lại lúc nào cũng được.")
        }
        .sheet(item: $edit) { NhaFeatureEdit(store: store, feature: $0, done: reload) }
    }
}

private struct NhaFeatureEdit: View {
    @ObservedObject var store: NhaStore
    var feature: NhaFeature
    var done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var room = ""
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                TextField("Tên", text: $name)
                TextField("Phòng", text: $room)
                NhaErrorText(error)
            }
            .navigationTitle("Đổi tên")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) { Button("Lưu") { save() }.disabled(name.isEmpty) }
            }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .onAppear { name = feature.name; room = feature.room }
    }

    private func save() {
        Task {
            do {
                _ = try await store.api?.raw("devices/\(feature.id)", ["name": name, "room": room])
                await done()
                dismiss()
            } catch let e { error = e.localizedDescription }
        }
    }
}

/// Đặt tên rồi thêm mạch từ mã ghép.
struct NhaPairForm: View {
    @ObservedObject var store: NhaStore
    var pair: NhaPair
    var done: () -> Void
    @State private var name = ""
    @State private var room = ""
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                HStack { Text(NhaEsp.typeName(pair.id)); Spacer(); Text(pair.id).font(.footnote).foregroundColor(.secondary) }
            } footer: { Text("Chỉ thêm mạch của bạn. Nếu mã này không khớp với mạch, hãy bấm Hủy.") }
            Section("Đặt tên") {
                TextField("Tên, ví dụ Đèn sân", text: $name)
                TextField("Phòng", text: $room)
            }
            NhaErrorText(error)
            Section { Button("Thêm vào nhà") { add() }.disabled(name.isEmpty) }
        }
        .onAppear { if name.isEmpty { name = pair.name } }
    }

    private func add() {
        Task {
            do {
                _ = try await store.api?.raw("esps", ["id": pair.id, "key": pair.key, "name": name, "room": room])
                done()
            } catch let e {
                error = e.localizedDescription + ((e as? NhaError)?.status == 0 ? " Kiểm tra mạng rồi bấm Thêm lần nữa." : "")
            }
        }
    }
}

private struct NhaCodePage: View {
    var found: (NhaPair) -> Void
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("Dán link ghép hiện trên mạch hoặc trên máy tính").foregroundColor(Nha.dim).multilineTextAlignment(.center)
                NhaField("smarthome://pair?id=…", "link", $text, keyboard: .URL)
                Button("Dán") { text = UIPasteboard.general.string ?? "" }.frame(minHeight: 44)
                NhaErrorText(error)
                NhaButton("Tiếp tục") {
                    if let p = NhaPair(text) { found(p) } else { error = "Link không đúng. Sao chép lại toàn bộ link trên mạch." }
                }
            }
            .padding(24)
        }
    }
}

private struct NhaScanPage: View {
    var found: (NhaPair) -> Void
    @State private var allowed: Bool?
    @State private var wrong = false

    var body: some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: 20).fill(Color.black)
                if allowed == true {
                    NhaScanner { text in
                        if let p = NhaPair(text) { found(p) } else { wrong = true }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                } else if allowed == false {
                    Text("Hãy cho app dùng camera trong Cài đặt của iPhone.").foregroundColor(.white).multilineTextAlignment(.center).padding()
                }
                Image(systemName: "viewfinder").font(.system(size: 210, weight: .ultraLight)).foregroundColor(.white.opacity(0.9)).allowsHitTesting(false)
            }
            .aspectRatio(1, contentMode: .fit)
            Text(wrong ? "Mã này không phải mã ghép của mạch." : "Quét mã QR trên màn hình của mạch để liên kết")
                .foregroundColor(wrong ? Nha.red : Nha.dim).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(.horizontal, 24)
        .task { allowed = await AVCaptureDevice.requestAccess(for: .video) }
    }
}

private struct NhaScanner: UIViewRepresentable {
    var found: (String) -> Void

    func makeCoordinator() -> Reader { Reader() }
    func makeUIView(context: Context) -> Preview {
        let v = Preview()
        context.coordinator.found = found
        context.coordinator.start(v)
        return v
    }
    func updateUIView(_ v: Preview, context: Context) { context.coordinator.found = found }
    static func dismantleUIView(_ v: Preview, coordinator: Reader) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var video: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var found: (String) -> Void = { _ in }
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "nha.qr")
        private var last = ""

        func start(_ v: Preview) {
            v.video.session = session
            v.video.videoGravity = .resizeAspectFill
            queue.async { [self] in
                guard let cam = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: cam), session.canAddInput(input) else { return }
                session.addInput(input)
                let out = AVCaptureMetadataOutput()
                guard session.canAddOutput(out) else { return }
                session.addOutput(out)
                out.setMetadataObjectsDelegate(self, queue: .main)
                out.metadataObjectTypes = [.qr]
                session.startRunning()
            }
        }

        func stop() { queue.async { [self] in session.stopRunning() } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let text = (objects.first as? AVMetadataMachineReadableCodeObject)?.stringValue, text != last else { return }
            last = text
            found(text)
        }
    }
}
