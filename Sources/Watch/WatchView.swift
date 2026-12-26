import PhotosUI
import SwiftUI

/// Tab "Đồng hồ": gửi ảnh, bản đồ, thông báo và câu trả lời Gemini sang đồng hồ ESP32-S3 qua Bluetooth.
struct WatchView: View {
    @StateObject private var ble = WatchBLE()
    @State private var showPicker = false
    @State private var image: UIImage?
    @State private var fill = false
    @State private var saveToCard = false
    @State private var mapSpan = 1000.0
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var question = ""
    @State private var answer = ""
    @State private var asking = false
    @State private var geminiKey = ""
    @State private var geminiModel = ""
    @State private var status: String?
    @State private var locator = OneShotLocation()

    var body: some View {
        NavigationView {
            Form {
                connectionSection
                if ble.state == .connected {
                    photoSection
                    mapSection
                    noteSection
                }
                geminiSection
            }
            .navigationTitle("Đồng hồ")
            .overlay(alignment: .top) {
                if let p = ble.progress {
                    ProgressView(value: p) { Text("Đang gửi ảnh \(Int(p * 100))%") }
                        .padding(12)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 24)
                }
            }
            .alert("Đồng hồ", isPresented: Binding(get: { ble.message != nil || status != nil },
                                                   set: { if !$0 { ble.message = nil; status = nil } })) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(ble.message ?? status ?? "")
            }
            .onAppear {
                geminiKey = Keychain.get(Gemini.keyAccount) ?? ""
                geminiModel = UserDefaults.standard.string(forKey: Gemini.modelKey) ?? ""
            }
            .sheet(isPresented: $showPicker) {
                ImagePicker { picked in image = picked ?? image }
            }
            .onChange(of: ble.pendingQuestion) { q in
                guard let q, !asking else { return }
                ble.pendingQuestion = nil
                question = q
                Task { await ask(q) }
            }
            .onChange(of: ble.locationRequested) { requested in
                guard requested else { return }
                ble.locationRequested = false
                Task { await sendLocation(quiet: true) }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: các mục

    private var connectionSection: some View {
        Section {
            switch ble.state {
            case .off:
                Text("Bật Bluetooth trên iPhone và cho phép app dùng Bluetooth.").foregroundStyle(.secondary)
            case .connected:
                HStack { Text("Đã nối"); Spacer(); Text(ble.watchName).foregroundColor(.secondary) }
                Button("Ngắt kết nối", role: .destructive) { ble.disconnect() }
            case .connecting:
                HStack { ProgressView(); Text("Đang nối \(ble.watchName)...") }
            case .idle, .scanning:
                Button(ble.state == .scanning ? "Đang tìm..." : "Tìm đồng hồ") { ble.scan() }
                    .disabled(ble.state == .scanning)
                ForEach(ble.found, id: \.identifier) { p in
                    Button(p.name ?? "SmartWatch") { ble.connect(p) }
                }
            }
        } header: {
            Text("Đồng hồ SmartWatch S3")
        } footer: {
            Text("Trên đồng hồ mở app Bluetooth để đồng hồ hiện lên trong danh sách. Lần sau app tự nối lại.")
        }
    }

    private var photoSection: some View {
        Section("Gửi ảnh lên màn hình") {
            Button { showPicker = true } label: { Label("Chọn ảnh", systemImage: "photo") }
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
                    .frame(width: 240, height: 180)
                    .background(Color.black)
                    .clipped()
                    .frame(maxWidth: .infinity)
                Toggle("Lấp đầy màn hình (cắt bớt viền)", isOn: $fill)
                Toggle("Lưu vào thẻ nhớ của đồng hồ", isOn: $saveToCard)
                Button("Gửi ảnh") {
                    Task {
                        guard let jpeg = WatchMedia.screenJPEG(from: image, fill: fill) else { status = "Không xử lý được ảnh."; return }
                        if await ble.sendImage(jpeg, save: saveToCard) { status = "Đã gửi ảnh (\(jpeg.count / 1024) KB)." }
                    }
                }
                .disabled(ble.busy)
            }
        }
    }

    private var mapSection: some View {
        Section {
            Picker("Vùng bản đồ", selection: $mapSpan) {
                Text("500 m").tag(500.0)
                Text("1 km").tag(1000.0)
                Text("3 km").tag(3000.0)
                Text("10 km").tag(10000.0)
            }
            Button("Gửi bản đồ quanh tôi") { Task { await sendMap() } }.disabled(ble.busy)
            Button("Chỉ gửi vị trí (app Bản đồ trên đồng hồ tự tải)") { Task { await sendLocation(quiet: false) } }
        } header: {
            Text("Bản đồ")
        } footer: {
            Text("iPhone chụp bản đồ Apple Maps rồi gửi ảnh qua Bluetooth, nên đồng hồ không cần WiFi.")
        }
    }

    private var noteSection: some View {
        Section("Gửi lời nhắn") {
            TextField("Tiêu đề", text: $noteTitle)
            TextField("Nội dung", text: $noteBody)
            Button("Gửi lên đồng hồ") {
                Task { if await ble.sendNote(title: noteTitle, body: noteBody) { status = "Đã gửi lời nhắn." } }
            }
            .disabled(noteBody.isEmpty && noteTitle.isEmpty)
        }
    }

    private var geminiSection: some View {
        Section {
            TextField("Hỏi Gemini...", text: $question)
            Button(asking ? "Đang hỏi..." : "Hỏi và hiện lên đồng hồ") { Task { await ask(question) } }
                .disabled(asking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            if !answer.isEmpty { Text(answer).font(.callout) }
            DisclosureGroup("Khóa API Gemini") {
                SecureField("Dán khóa từ aistudio.google.com", text: $geminiKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Model (mặc định \(Gemini.defaultModel))", text: $geminiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Lưu") {
                    Keychain.set(Gemini.keyAccount, geminiKey.trimmingCharacters(in: .whitespacesAndNewlines))
                    UserDefaults.standard.set(geminiModel.trimmingCharacters(in: .whitespaces), forKey: Gemini.modelKey)
                    status = geminiKey.isEmpty ? "Đã xóa khóa Gemini." : "Đã lưu khóa Gemini trong Keychain của iPhone."
                }
            }
        } header: {
            Text("Gemini")
        } footer: {
            Text("Câu hỏi gõ trên đồng hồ cũng được iPhone hỏi Gemini và gửi câu trả lời về, khi đồng hồ đang nối Bluetooth.")
        }
    }

    // MARK: hành động

    private func ask(_ q: String) async {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        asking = true
        defer { asking = false }
        do {
            let text = try await Gemini.ask(q)
            answer = text
            if ble.state == .connected { _ = await ble.sendAnswer(question: q, text: text) }
        } catch {
            answer = ""
            let msg = error.localizedDescription
            if ble.state == .connected { _ = await ble.sendAnswer(question: q, text: "Lỗi: " + msg) }
            status = msg
        }
    }

    private func sendLocation(quiet: Bool) async {
        guard let loc = await locator.current() else {
            if !quiet { status = "Chưa lấy được vị trí. Cho phép app dùng Vị trí trong Cài đặt iPhone." }
            return
        }
        if await ble.sendLocation(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                  accuracy: loc.horizontalAccuracy), !quiet {
            status = "Đã gửi vị trí."
        }
    }

    private func sendMap() async {
        guard let loc = await locator.current() else {
            status = "Chưa lấy được vị trí. Cho phép app dùng Vị trí trong Cài đặt iPhone."
            return
        }
        do {
            guard let jpeg = try await WatchMedia.mapSnapshot(center: loc.coordinate, spanMeters: mapSpan) else { return }
            _ = await ble.sendLocation(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                       accuracy: loc.horizontalAccuracy)
            if await ble.sendImage(jpeg, save: false) { status = "Đã gửi bản đồ." }
        } catch {
            status = "Không tạo được bản đồ: \(error.localizedDescription)"
        }
    }
}

/// Chọn một ảnh từ thư viện (PHPicker, chạy được từ iOS 14).
struct ImagePicker: UIViewControllerRepresentable {
    var done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let done: (UIImage?) -> Void
        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else {
                done(nil); return
            }
            provider.loadObject(ofClass: UIImage.self) { obj, _ in
                let img = obj as? UIImage
                DispatchQueue.main.async { self.done(img) }
            }
        }
    }
}
