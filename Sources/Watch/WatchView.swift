import CoreLocation
import PhotosUI
import SwiftUI

/// Màn hình điều khiển đồng hồ SmartWatch ESP32-S3 qua Bluetooth: ảnh, bản đồ, lời nhắn, Gemini.
struct WatchView: View {
    @StateObject private var ble = WatchBLE.shared
    @StateObject private var nav = Navigator()
    @StateObject private var taskStore = TaskStore()
    @State private var newTask = ""
    @State private var newTaskTime = Date()
    @State private var newTaskHasTime = false
    @State private var notionToken = ""
    @State private var notionDB = ""
    @State private var navQuery = ""
    @State private var showPicker = false
    @State private var image: UIImage?
    @State private var fill = false
    @State private var saveToCard = false
    @State private var zoom = 15
    @State private var provider = MapProvider.google
    @State private var mapPreview: UIImage?
    @State private var mapBusy = false
    @State private var noteTitle = ""
    @State private var noteBody = ""
    @State private var question = ""
    @State private var lastQuestion = ""
    @State private var answer = ""
    @State private var asking = false
    @State private var geminiKey = ""
    @State private var geminiModel = ""
    @State private var mapsKey = ""
    @State private var showSettings = false
    @State private var deviceName = ""
    @AppStorage("home.server") private var homeServer = ""
    @State private var status: String?
    @State private var locator = OneShotLocation()
    @State private var infoLocator = OneShotLocation()
    @State private var speech = SpeechMaker()
    /// Đọc câu trả lời Gemini qua loa đồng hồ.
    @AppStorage("watch.speakAnswers") private var speakAnswers = true
    /// Tự bật định vị trực tiếp mỗi khi nối đồng hồ.
    @AppStorage("watch.autoFollow") private var autoFollow = true

    /// Chạy app với tham số -demo để chụp ảnh giao diện khi chưa có đồng hồ.
    private let demo = ProcessInfo.processInfo.arguments.contains("-demo")
    private var connected: Bool { demo || ble.state == .connected }
    private let demoPage = Int(ProcessInfo.processInfo.environment["DEMO_PAGE"] ?? "") ?? 0

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    header
                    if demoPage == 1 {
                        navCard
                        mapCard
                    } else {
                        if !connected { devicesCard }
                        liveCard
                        actionGrid
                        navCard
                        photoCard
                        mapCard
                        tasksCard
                        noteCard
                        geminiCard
                    }
                    Text("SMARTWATCH LINK · BLE · KHÔNG CẦN WIFI")
                        .font(Tech.mono(10, .bold))
                        .foregroundColor(Tech.cyan.opacity(0.55))
                        .padding(.vertical, 10)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(TechBackground())
            .navigationTitle("Đồng hồ")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                }
            }
            .overlay(alignment: .top) {
                if let p = ble.progress {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Đang gửi \(Int(p * 100))%").font(.subheadline.bold())
                        ProgressView(value: p).tint(Tech.cyan)
                    }
                    .padding(14)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                    .padding(.horizontal, 24)
                }
            }
            .alert("Đồng hồ", isPresented: Binding(get: { ble.message != nil || status != nil },
                                                   set: { if !$0 { ble.message = nil; status = nil } })) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(ble.message ?? status ?? "")
            }
            .sheet(isPresented: $showPicker) {
                ImagePicker { picked in image = picked ?? image }
            }
            .sheet(isPresented: $showSettings) { settingsSheet }
            .onAppear {
                geminiKey = Keychain.get(Gemini.keyAccount) ?? ""
                geminiModel = UserDefaults.standard.string(forKey: Gemini.modelKey) ?? ""
                mapsKey = Keychain.get(GoogleMaps.keyAccount) ?? ""
                if mapsKey.isEmpty && !demo { provider = .apple }
                nav.ble = ble
                taskStore.ble = ble
                ble.onTaskDone = { id, done in Task { await taskStore.markDone(id: id, done: done); await taskStore.sendToWatch() } }
                ble.onNeedTasks = { Task { await taskStore.sendToWatch() } }
                notionToken = Keychain.get(TaskStore.notionTokenAccount) ?? ""
                notionDB = UserDefaults.standard.string(forKey: TaskStore.notionDBKey) ?? ""
                // Hỏi quyền vị trí ngay khi mở app để gửi vị trí sang đồng hồ.
                if !demo { Task { _ = await infoLocator.current(); await taskStore.refresh(send: false) } }
                if demo { loadDemo() }
            }
            .alert("Chỉ đường", isPresented: Binding(get: { nav.message != nil }, set: { if !$0 { nav.message = nil } })) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(nav.message ?? "")
            }
            .onChange(of: ble.pendingQuestion) { q in
                guard let q, !asking else { return }
                ble.pendingQuestion = nil
                question = q
                Task { await ask(q) }
            }
            .onChange(of: ble.pendingVoice) { pcm in
                guard let pcm, !asking else { return }
                ble.pendingVoice = nil
                Task { await askVoice(pcm) }
            }
            .onChange(of: ble.state) { st in
                if st == .connected {
                    Task {
                        await ble.requestDeviceInfo()
                        await sendInfo()
                        if autoFollow && !nav.following { await nav.startFollowing() }
                        await taskStore.refresh()
                    }
                }
            }
            // Cập nhật thời tiết, bước chân, pin trên mặt đồng hồ mỗi 15 phút.
            .onReceive(Timer.publish(every: 900, on: .main, in: .common).autoconnect()) { _ in
                if ble.state == .connected {
                    Task {
                        await sendInfo()
                        await taskStore.refresh()
                    }
                }
            }
            .onChange(of: ble.locationRequested) { requested in
                guard requested else { return }
                ble.locationRequested = false
                Task { await sendLocation(quiet: true) }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: đầu trang

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                ZStack {
                    RadarRing(spinning: ble.state == .scanning || ble.state == .connecting, connected: connected)
                    Circle().fill(Color.black).padding(12)
                    VStack(spacing: 1) {
                        Text(Date(), style: .time).font(Tech.mono(13, .bold)).foregroundColor(.white)
                        Text("S3").font(Tech.mono(9, .bold)).foregroundColor(Tech.cyan)
                    }
                }
                .frame(width: 86, height: 86)
                VStack(alignment: .leading, spacing: 6) {
                    Text("THIẾT BỊ").font(Tech.mono(10, .bold)).foregroundColor(Tech.cyan.opacity(0.8))
                    Text(connected ? (demo ? "SmartWatch-1EA6" : ble.watchName) : "SmartWatch S3")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .lineLimit(1).minimumScaleFactor(0.7)
                    HStack(spacing: 6) {
                        Circle().fill(statusColor).frame(width: 8, height: 8)
                            .shadow(color: statusColor, radius: 4)
                        Text(statusText).font(.footnote).foregroundColor(.white.opacity(0.75))
                    }
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                HUDChip(text: "Bluetooth LE", symbol: "dot.radiowaves.left.and.right")
                HUDChip(text: "Không cần WiFi", symbol: "wifi.slash", color: Tech.lime)
                Spacer(minLength: 0)
                if connected {
                    Button { ble.disconnect() } label: {
                        Text("NGẮT").font(Tech.mono(11, .bold))
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .overlay(Capsule().stroke(Color.white.opacity(0.3), lineWidth: 1))
                            .foregroundColor(.white.opacity(0.8))
                    }
                } else {
                    Button { ble.scan() } label: {
                        Text(ble.state == .scanning ? "ĐANG QUÉT" : "QUÉT")
                            .font(Tech.mono(11, .bold))
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(Tech.accent, in: Capsule())
                            .foregroundColor(.black)
                            .shadow(color: Tech.cyan.opacity(0.5), radius: 8)
                    }
                    .disabled(ble.state == .scanning || ble.state == .off)
                }
            }
        }
        .padding(16)
        .glassPanel(radius: 24)
    }

    private var statusColor: Color {
        if connected { return Tech.lime }
        switch ble.state {
        case .off: return .red
        case .scanning, .connecting: return .orange
        default: return .gray
        }
    }

    private var statusText: String {
        if connected { return "Đã nối Bluetooth" }
        switch ble.state {
        case .off: return "Bluetooth iPhone đang tắt"
        case .scanning: return "Đang tìm đồng hồ..."
        case .connecting: return "Đang nối..."
        default: return "Chưa nối"
        }
    }

    private var devicesCard: some View {
        Card(title: "Đồng hồ tìm thấy", symbol: "dot.radiowaves.left.and.right", tint: Tech.cyan) {
            if ble.found.isEmpty {
                Text("Trên đồng hồ mở app Bluetooth, rồi bấm Tìm. Lần sau app tự nối lại.")
                    .font(.subheadline).foregroundColor(.secondary)
            }
            ForEach(ble.found, id: \.identifier) { p in
                Button { ble.connect(p) } label: {
                    HStack {
                        Image(systemName: "applewatch").foregroundColor(Tech.cyan)
                        Text(p.name ?? "SmartWatch").foregroundColor(.white)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    /// Định vị trực tiếp: đồng hồ thành máy định vị riêng, bản đồ đọc từ thẻ nhớ.
    private var liveCard: some View {
        let on = nav.following || demo
        return Card(title: "Định vị trên đồng hồ", symbol: "location.north.circle.fill", tint: Tech.cyan) {
            HStack(spacing: 14) {
                ZStack {
                    Circle().stroke(Tech.cyan.opacity(0.25), lineWidth: 1)
                    Circle().fill(on ? Tech.cyan.opacity(0.18) : Color.clear).padding(8)
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundColor(on ? Tech.cyan : .gray)
                        .shadow(color: Tech.cyan.opacity(on ? 0.8 : 0), radius: 8)
                }
                .frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(on ? "ĐANG ĐỊNH VỊ" : "ĐANG TẮT")
                        .font(Tech.mono(12, .bold)).foregroundColor(on ? Tech.lime : .secondary)
                    Text(on ? "Đồng hồ hiện bản đồ và vị trí của bạn, cập nhật mỗi giây."
                            : "Bật để đồng hồ hiện bản đồ và theo vị trí như máy định vị.")
                        .font(.footnote).foregroundColor(.white.opacity(0.75))
                }
                Spacer(minLength: 0)
                if on {
                    VStack(spacing: 0) {
                        Text("\(Int(nav.speedKmh.rounded()))").font(Tech.mono(22, .bold)).foregroundColor(.white)
                        Text("KM/H").font(Tech.mono(9, .bold)).foregroundColor(Tech.cyan)
                    }
                }
            }
            if nav.following {
                SecondaryButton(title: "Tắt định vị", symbol: "location.slash") { Task { await nav.stopFollowing() } }
            } else {
                PrimaryButton(title: "Mở bản đồ định vị trên đồng hồ", symbol: "location.fill") {
                    Task { await nav.startFollowing() }
                }
                .disabled(!connected)
            }
            Toggle("Tự bật khi nối đồng hồ", isOn: $autoFollow).font(.footnote)
        }
    }

    private var actionGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            QuickTile(title: "Gửi ảnh", symbol: "photo.fill", color: .pink) { showPicker = true }
            QuickTile(title: "Bản đồ quanh tôi", symbol: "map.fill", color: .green) { Task { await sendMap() } }
            QuickTile(title: "Chỉ đường", symbol: "arrow.triangle.turn.up.right.diamond.fill", color: .blue) {
                Task { await nav.search(UIPasteboard.general.string ?? "") }
            }
            QuickTile(title: "Hỏi Gemini", symbol: "sparkles", color: .purple) { Task { await ask(question) } }
        }
        .disabled(!connected || ble.busy)
        .opacity(connected ? 1 : 0.45)
    }

    // MARK: thẻ chức năng

    private var navCard: some View {
        Card(title: "Chỉ đường", symbol: "arrow.triangle.turn.up.right.diamond.fill", tint: .blue) {
            if nav.active || (demo && demoPage == 1) {
                HStack(spacing: 14) {
                    Image(systemName: TurnIcon.symbol(nav.active ? nav.turn : "right"))
                        .font(.system(size: 34, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 64, height: 64)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 16))
                    VStack(alignment: .leading, spacing: 4) {
                        Text(TurnIcon.distance(nav.active ? nav.distanceToTurn : 120)).font(.title.bold())
                        Text(nav.active ? nav.instruction : "Rẽ phải vào Tràng Tiền").font(.subheadline)
                    }
                }
                HStack {
                    Label(TurnIcon.distance(nav.active ? nav.remaining : 2400), systemImage: "flag.checkered")
                    Spacer()
                    Label(TurnIcon.minutes(nav.active ? nav.eta : 540), systemImage: "clock")
                }
                .font(.subheadline).foregroundColor(.secondary)
                Toggle("Gửi kèm ảnh bản đồ (đồng hồ chưa có bản đồ trên thẻ)", isOn: $nav.sendImages).font(.footnote)
                SecondaryButton(title: "Kết thúc chỉ đường", symbol: "xmark") { Task { await nav.stop() } }
            } else {
                Picker("Phương tiện", selection: $nav.mode) {
                    ForEach(Navigator.Mode.allCases) { Image(systemName: $0.symbol).tag($0) }
                }
                .pickerStyle(.segmented)
                HStack {
                    TextField("Tìm tên, địa chỉ hoặc dán link Google Maps", text: $navQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { Task { await nav.search(navQuery) } }
                    Button { Task { await nav.search(navQuery) } } label: {
                        Image(systemName: "magnifyingglass.circle.fill").font(.title)
                    }
                }
                Button {
                    Task { await nav.search(UIPasteboard.general.string ?? "") }
                } label: {
                    Label("Dán link hoặc địa chỉ từ Google Maps", systemImage: "doc.on.clipboard")
                        .font(.footnote)
                }
                ForEach(nav.results) { place in
                    Button { Task { await nav.choose(place) } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name).foregroundColor(.white)
                            if !place.detail.isEmpty { Text(place.detail).font(.caption).foregroundColor(.secondary) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                    }
                }
                if let d = nav.destination {
                    ScreenPreview(image: nav.preview, fill: true, placeholder: nav.routing ? "Đang tìm đường..." : "Chưa có tuyến")
                        .overlay { if nav.routing { ProgressView() } }
                    HStack {
                        VStack(alignment: .leading) {
                            Text(d.name).font(.subheadline.bold())
                            Text("\(TurnIcon.distance(nav.remaining)) · \(TurnIcon.minutes(nav.eta))")
                                .font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                    }
                    PrimaryButton(title: "Bắt đầu chỉ đường trên đồng hồ", symbol: "location.north.line.fill") {
                        Task { await nav.start() }
                    }
                    .disabled(!connected || nav.routing)
                }
            }
        }
    }

    private var photoCard: some View {
        Card(title: "Ảnh lên màn hình", symbol: "photo.on.rectangle.angled", tint: .pink) {
            ScreenPreview(image: image, fill: fill, placeholder: "Chọn ảnh để xem trước trên màn 320×240")
                .onTapGesture { showPicker = true }
            Toggle("Lấp đầy màn hình", isOn: $fill)
            Toggle("Lưu vào thẻ nhớ đồng hồ", isOn: $saveToCard)
            HStack(spacing: 10) {
                SecondaryButton(title: "Chọn ảnh", symbol: "photo") { showPicker = true }
                PrimaryButton(title: "Gửi ảnh", symbol: "paperplane.fill") {
                    Task {
                        guard let image, let jpeg = WatchMedia.screenJPEG(from: image, fill: fill) else {
                            status = "Chọn một ảnh trước."
                            return
                        }
                        if await ble.sendImage(jpeg, save: saveToCard) { status = "Đã gửi ảnh (\(jpeg.count / 1024) KB)." }
                    }
                }
                .disabled(image == nil || !connected || ble.busy)
            }
        }
    }

    private var mapCard: some View {
        Card(title: "Bản đồ", symbol: "map.fill", tint: .green) {
            Picker("Nguồn", selection: $provider) {
                ForEach(MapProvider.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            if provider == .google && mapsKey.isEmpty && !demo {
                Label("Cần khóa Google Maps Static API (nút bánh răng ở góc trên).", systemImage: "key.fill")
                    .font(.footnote).foregroundColor(.orange)
            }
            ScreenPreview(image: mapPreview, fill: true, placeholder: "Bấm Xem trước để tải bản đồ quanh bạn")
                .overlay { if mapBusy { ProgressView() } }
            Stepper("Thu phóng: \(zoom)", value: $zoom, in: 10...19)
                .font(.subheadline)
            HStack(spacing: 10) {
                SecondaryButton(title: "Xem trước", symbol: "eye") { Task { _ = await buildMap() } }
                PrimaryButton(title: "Gửi bản đồ", symbol: "paperplane.fill") { Task { await sendMap() } }
                    .disabled(!connected || ble.busy || mapBusy)
            }
        }
    }

    private var tasksCard: some View {
        Card(title: "Việc hôm nay", symbol: "checklist", tint: Tech.lime) {
            if demo && taskStore.tasks.isEmpty {
                taskRow(WatchTask(id: "1", sourceID: "", source: .notion, title: "Gửi báo cáo tuần", due: "09:00", done: false))
                taskRow(WatchTask(id: "2", sourceID: "", source: .calendar, title: "Họp nhóm dự án", due: "14:30", done: false))
                taskRow(WatchTask(id: "3", sourceID: "", source: .reminder, title: "Mua sữa", due: "", done: true))
            } else if taskStore.tasks.isEmpty {
                Text("Chưa có việc nào hôm nay. Thêm việc ở dưới, hoặc nối Notion trong Cài đặt. Lời nhắc và Lịch của iPhone (gồm lịch Google đã thêm vào iPhone) được lấy tự động.")
                    .font(.footnote).foregroundColor(.secondary)
            }
            ForEach(taskStore.tasks) { t in taskRow(t) }
            HStack {
                TextField("Thêm việc cần làm...", text: $newTask)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { addTask() }
                Button { addTask() } label: { Image(systemName: "plus.circle.fill").font(.title) }
                    .disabled(newTask.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Toggle("Giờ nhắc", isOn: $newTaskHasTime).fixedSize()
                if newTaskHasTime {
                    DatePicker("", selection: $newTaskTime, displayedComponents: .hourAndMinute).labelsHidden()
                }
                Spacer()
            }
            .font(.footnote)
            HStack(spacing: 6) {
                HUDChip(text: "Notion", symbol: "n.square", color: taskStore.useNotion && !notionToken.isEmpty ? Tech.lime : .gray)
                HUDChip(text: "Lời nhắc", symbol: "list.bullet", color: taskStore.useReminders ? Tech.lime : .gray)
                HUDChip(text: "Lịch", symbol: "calendar", color: taskStore.useCalendar ? Tech.lime : .gray)
                Spacer()
            }
            SecondaryButton(title: taskStore.syncing ? "Đang đồng bộ..." : "Đồng bộ sang đồng hồ",
                            symbol: "arrow.triangle.2.circlepath") {
                Task { await taskStore.refresh() }
            }
            .disabled(taskStore.syncing)
            if let m = taskStore.message { Text(m).font(.footnote).foregroundColor(.orange) }
            Text("Đồng hồ lưu danh sách vào bộ nhớ nên vẫn còn sau khi khởi động lại, và báo nhắc khi đến giờ. Đánh dấu xong trên đồng hồ thì Notion và Lời nhắc cũng được cập nhật.")
                .font(.footnote).foregroundColor(.secondary)
        }
    }

    private func taskRow(_ t: WatchTask) -> some View {
        HStack(spacing: 10) {
            Button { Task { await taskStore.toggle(t) } } label: {
                Image(systemName: t.done ? "checkmark.circle.fill" : "circle")
                    .font(.title3).foregroundColor(t.done ? Tech.lime : .white.opacity(0.6))
            }
            .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).strikethrough(t.done).foregroundColor(t.done ? .secondary : .white)
                Text(t.sourceName.uppercased()).font(Tech.mono(9, .bold)).foregroundColor(Tech.cyan.opacity(0.7))
            }
            Spacer()
            if !t.due.isEmpty { Text(t.due).font(Tech.mono(13, .bold)).foregroundColor(Tech.cyan) }
            if t.source == .app {
                Button { taskStore.remove(t) } label: { Image(systemName: "trash").foregroundColor(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }

    private func addTask() {
        taskStore.add(title: newTask, due: newTaskHasTime ? newTaskTime : nil)
        newTask = ""
        Task { await taskStore.sendToWatch() }
    }

    private var noteCard: some View {
        Card(title: "Lời nhắn", symbol: "text.bubble.fill", tint: .orange) {
            TextField("Tiêu đề", text: $noteTitle).textFieldStyle(.roundedBorder)
            TextField("Nội dung", text: $noteBody).textFieldStyle(.roundedBorder)
            PrimaryButton(title: "Gửi lên đồng hồ", symbol: "paperplane.fill") {
                Task { if await ble.sendNote(title: noteTitle, body: noteBody) { status = "Đã gửi lời nhắn." } }
            }
            .disabled(!connected || (noteBody.isEmpty && noteTitle.isEmpty))
        }
    }

    private var geminiCard: some View {
        Card(title: "Gemini", symbol: "sparkles", tint: .purple) {
            if !lastQuestion.isEmpty {
                Bubble(text: lastQuestion, mine: true)
            }
            if asking {
                HStack { ProgressView(); Text("Gemini đang trả lời...").foregroundColor(.secondary) }
            } else if !answer.isEmpty {
                Bubble(text: answer, mine: false)
            }
            HStack {
                TextField("Hỏi Gemini...", text: $question).textFieldStyle(.roundedBorder)
                Button { Task { await ask(question) } } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .disabled(asking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if ble.listening {
                HStack { Image(systemName: "waveform").foregroundColor(.purple); Text("Đồng hồ đang nghe...").foregroundColor(.secondary) }
            }
            Toggle("Đọc câu trả lời qua loa đồng hồ", isOn: $speakAnswers)
            Text("Giữ nút mic trên đồng hồ để hỏi bằng giọng nói. iPhone gửi tiếng nói cho Gemini, rồi gửi câu trả lời về đồng hồ. Câu hỏi gõ trên đồng hồ cũng vậy.")
                .font(.footnote).foregroundColor(.secondary)
        }
    }

    private var settingsSheet: some View {
        NavigationView {
            Form {
                Section {
                    SecureField("Khóa Google Maps Static API", text: $mapsKey)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                } header: {
                    Text("Google Maps")
                } footer: {
                    Text("Tạo khóa ở console.cloud.google.com và bật Maps Static API. Google yêu cầu tài khoản có bật thanh toán; mức miễn phí hằng tháng đủ cho dùng cá nhân. Khóa chỉ lưu trong Keychain của iPhone.")
                }
                Section {
                    SecureField("Khóa Gemini (aistudio.google.com)", text: $geminiKey)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    TextField("Model (mặc định \(Gemini.defaultModel))", text: $geminiModel)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                } header: {
                    Text("Gemini")
                }
                Section {
                    SecureField("Notion integration token (secret_... / ntn_...)", text: $notionToken)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    TextField("Link hoặc mã database việc cần làm", text: $notionDB)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                    Toggle("Lấy việc từ Notion", isOn: $taskStore.useNotion)
                    Toggle("Lấy Lời nhắc của iPhone", isOn: $taskStore.useReminders)
                    Toggle("Lấy Lịch của iPhone (gồm Google)", isOn: $taskStore.useCalendar)
                } header: {
                    Text("Việc cần làm")
                } footer: {
                    Text("Notion: vào app.notion.com/developers/connections, bấm New connection, chọn API token, mở tab Configuration và chép token. Mở trang hoặc database việc cần làm, bấm ••• > Connections, thêm kết nối đó, rồi dán link vào đây. App lấy việc chưa xong có ngày hôm nay hoặc quá hạn. Lịch Google: thêm tài khoản Google vào Cài đặt iPhone > Lịch > Tài khoản.")
                }
                Section {
                    if let d = ble.device {
                        HStack { Text("Mã"); Spacer(); Text(d.id).font(.system(.footnote, design: .monospaced)).foregroundColor(.secondary).textSelection(.enabled) }
                        if !d.fw.isEmpty { HStack { Text("Firmware"); Spacer(); Text(d.fw).foregroundColor(.secondary) } }
                        HStack {
                            TextField("Tên đồng hồ", text: $deviceName)
                            Button("Đổi tên") { Task { _ = await ble.setDeviceName(deviceName) } }
                                .disabled(deviceName.trimmingCharacters(in: .whitespaces).isEmpty || deviceName == d.name)
                        }
                        if deviceName.utf8.count > 24 {
                            Text("Tên dài hơn 24 byte sẽ bị cắt bớt.").font(.footnote).foregroundColor(.orange)
                        }
                    } else if ble.state == .connected {
                        Text("Đồng hồ chưa gửi mã nhận diện (cần firmware 3.1 trở lên).").foregroundColor(.secondary)
                    } else {
                        Text("Nối đồng hồ để xem mã và đổi tên.").foregroundColor(.secondary)
                    }
                    TextField("Máy chủ nhà, ví dụ http://192.168.1.10:8080", text: $homeServer)
                        .keyboardType(.URL).textInputAutocapitalization(.never).disableAutocorrection(true)
                    if ble.deviceError == "name" { Text("Đồng hồ không nhận tên này.").font(.footnote).foregroundColor(.red) }
                    if ble.deviceError == "url" { Text("Địa chỉ máy chủ không hợp lệ, cần bắt đầu bằng http://").font(.footnote).foregroundColor(.red) }
                } header: {
                    Text("Thiết bị")
                } footer: {
                    Text("Mỗi đồng hồ có mã riêng không đổi. Tên mới cũng là tên Bluetooth. Đồng hồ chỉ đồng bộ với máy chủ nhà khi Wi-Fi trên đồng hồ đang bật và đã ghép trong tab Nhà.")
                }
                .onAppear { deviceName = ble.device?.name ?? "" }
                .onChange(of: ble.device) { d in if let d { deviceName = d.name } }
            }
            .navigationTitle("Cài đặt")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        Keychain.set(GoogleMaps.keyAccount, mapsKey.trimmingCharacters(in: .whitespacesAndNewlines))
                        Keychain.set(Gemini.keyAccount, geminiKey.trimmingCharacters(in: .whitespacesAndNewlines))
                        UserDefaults.standard.set(geminiModel.trimmingCharacters(in: .whitespaces), forKey: Gemini.modelKey)
                        Keychain.set(TaskStore.notionTokenAccount, notionToken.trimmingCharacters(in: .whitespacesAndNewlines))
                        UserDefaults.standard.set(Notion.databaseID(from: notionDB), forKey: TaskStore.notionDBKey)
                        Task { await taskStore.refresh() }
                        if ble.state == .connected && !homeServer.trimmingCharacters(in: .whitespaces).isEmpty {
                            Task { _ = await ble.setHomeServer(homeServer) }
                        }
                        if !mapsKey.isEmpty { provider = .google }
                        showSettings = false
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { showSettings = false }
                }
            }
        }
    }

    // MARK: hành động

    private func ask(_ q: String) async {
        let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        asking = true
        lastQuestion = q
        question = ""
        defer { asking = false }
        if ble.state == .connected { _ = await ble.sendJSON(["t": "thinking"]) }
        do {
            let text = try await Gemini.ask(q)
            answer = text
            await deliver(question: q, answer: text)
        } catch {
            answer = ""
            let msg = error.localizedDescription
            if ble.state == .connected { _ = await ble.sendAnswer(question: q, text: "Lỗi: " + msg) }
            status = msg
        }
    }

    /// Gửi vị trí, giờ, thời tiết, bước chân, pin iPhone sang đồng hồ.
    private func sendInfo() async {
        let loc = await infoLocator.current()
        let info = await WatchInfo.collect(location: loc)
        guard ble.state == .connected else { return }
        _ = await ble.sendJSON(info)
        if let loc {
            _ = await ble.sendLocation(lat: loc.coordinate.latitude, lon: loc.coordinate.longitude,
                                       accuracy: loc.horizontalAccuracy)
        }
    }

    /// Câu hỏi nói vào mic đồng hồ.
    private func askVoice(_ pcm: [Int16]) async {
        asking = true
        lastQuestion = "🎤 Đang nghe câu hỏi..."
        answer = ""
        defer { asking = false }
        if ble.state == .connected { _ = await ble.sendJSON(["t": "thinking"]) }
        do {
            let (q, a) = try await Gemini.ask(audioWAV: ADPCM.wav(pcm))
            lastQuestion = q.isEmpty ? "🎤 (không nghe rõ)" : q
            answer = a
            await deliver(question: q.isEmpty ? "🎤" : q, answer: a)
        } catch {
            let msg = error.localizedDescription
            lastQuestion = "🎤"
            if ble.state == .connected { _ = await ble.sendAnswer(question: "🎤", text: "Lỗi: " + msg) }
            status = msg
        }
    }

    /// Gửi chữ trả lời về đồng hồ, rồi đọc thành tiếng nếu bật.
    private func deliver(question: String, answer text: String) async {
        guard ble.state == .connected else { return }
        _ = await ble.sendAnswer(question: question, text: text)
        guard speakAnswers else { return }
        let pcm = await speech.pcm(for: text, language: Gemini.speechLanguage(for: text))
        if !pcm.isEmpty { _ = await ble.sendSpeech(pcm) }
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

    /// Tải bản đồ 320x240 quanh vị trí hiện tại, trả về JPEG và vị trí.
    private func buildMap() async -> MapShot? {
        guard let loc = await locator.current() else {
            status = "Chưa lấy được vị trí. Cho phép app dùng Vị trí trong Cài đặt iPhone."
            return nil
        }
        mapBusy = true
        defer { mapBusy = false }
        do {
            let jpeg: Data?
            switch provider {
            case .google:
                jpeg = try await GoogleMaps.staticMap(center: loc.coordinate, zoom: zoom)
            case .apple:
                jpeg = try await WatchMedia.mapSnapshot(
                    center: loc.coordinate,
                    spanMeters: WatchMedia.spanMeters(zoom: zoom, latitude: loc.coordinate.latitude))
            }
            guard let jpeg, let img = UIImage(data: jpeg) else { status = "Không tạo được bản đồ."; return nil }
            mapPreview = img
            return MapShot(jpeg: jpeg, location: loc)
        } catch {
            status = error.localizedDescription
            return nil
        }
    }

    private func sendMap() async {
        guard let shot = await buildMap() else { return }
        _ = await ble.sendLocation(lat: shot.location.coordinate.latitude, lon: shot.location.coordinate.longitude,
                                   accuracy: shot.location.horizontalAccuracy)
        if await ble.sendImage(shot.jpeg, save: false) { status = "Đã gửi bản đồ \(provider.title)." }
    }

    private func loadDemo() {
        let size = CGSize(width: 320, height: 240)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let colors = [UIColor.systemTeal.cgColor, UIColor.systemIndigo.cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: nil) {
                ctx.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 240), options: [])
            }
            UIColor.systemYellow.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: 230, y: 40, width: 44, height: 44))
            UIColor(red: 0.1, green: 0.3, blue: 0.2, alpha: 1).setFill()
            let path = UIBezierPath()
            path.move(to: CGPoint(x: 0, y: 240)); path.addLine(to: CGPoint(x: 110, y: 110))
            path.addLine(to: CGPoint(x: 190, y: 190)); path.addLine(to: CGPoint(x: 250, y: 140))
            path.addLine(to: CGPoint(x: 320, y: 240)); path.close(); path.fill()
        }
        lastQuestion = "Chiều nay ở TP.HCM có mưa không?"
        answer = "Chiều nay TP.HCM có thể mưa rào lúc 16–18 giờ, nhiệt độ khoảng 31°C. Bạn nên mang ô."
        noteTitle = "Nhắc việc"
        noteBody = "Họp lúc 9 giờ sáng mai"
        if demoPage == 1 {
            provider = .apple
            Task {
                let hcm = CLLocationCoordinate2D(latitude: 10.7769, longitude: 106.7009)
                if let d = try? await WatchMedia.mapSnapshot(center: hcm, spanMeters: WatchMedia.spanMeters(zoom: 15, latitude: hcm.latitude)) {
                    mapPreview = UIImage(data: d)
                }
            }
        }
    }
}

struct MapShot {
    let jpeg: Data
    let location: CLLocation
}

enum MapProvider: String, CaseIterable, Identifiable {
    case google, apple
    var id: String { rawValue }
    var title: String { self == .google ? "Google Maps" : "Apple Maps" }
}

// MARK: thành phần giao diện

struct Card<Content: View>: View {
    var title: String
    var symbol: String
    var tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(tint.opacity(0.5), lineWidth: 1))
                    .shadow(color: tint.opacity(0.5), radius: 6)
                Text(title.uppercased()).font(Tech.mono(13, .bold)).foregroundColor(.white)
                Spacer()
                Rectangle().fill(tint.opacity(0.6)).frame(width: 18, height: 2)
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel(radius: 20, glow: tint)
    }
}

struct QuickTile: View {
    var title: String
    var symbol: String
    var color: Color
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 42, height: 42)
                    .background(
                        LinearGradient(colors: [color, color.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .shadow(color: color.opacity(0.6), radius: 8)
                Text(title).font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundColor(.white)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(radius: 18, glow: color)
        }
        .buttonStyle(.plain)
    }
}

struct ScreenPreview: View {
    var image: UIImage?
    var fill: Bool
    var placeholder: String

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: fill ? .fill : .fit)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "rectangle.dashed").font(.largeTitle).foregroundColor(.secondary)
                    Text(placeholder).font(.footnote).foregroundColor(.secondary).multilineTextAlignment(.center)
                }
                .padding()
            }
        }
        .aspectRatio(4.0 / 3.0, contentMode: .fit)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Tech.cyan.opacity(0.35), lineWidth: 1))
        .overlay(alignment: .topLeading) {
            Text("320×240").font(Tech.mono(9, .bold)).foregroundColor(Tech.cyan.opacity(0.8))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color.black.opacity(0.6), in: Capsule())
                .padding(8)
        }
    }
}

struct PrimaryButton: View {
    var title: String
    var symbol: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Tech.accent, in: RoundedRectangle(cornerRadius: 12))
                .foregroundColor(.black)
                .shadow(color: Tech.cyan.opacity(0.45), radius: 10)
        }
        .buttonStyle(.plain)
    }
}

struct SecondaryButton: View {
    var title: String
    var symbol: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Tech.cyan.opacity(0.35), lineWidth: 1))
                .foregroundColor(.white)
        }
        .buttonStyle(.plain)
    }
}

struct Bubble: View {
    var text: String
    var mine: Bool

    var body: some View {
        HStack {
            if mine { Spacer(minLength: 40) }
            Text(text)
                .font(.callout)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(mine ? AnyShapeStyle(Tech.accent) : AnyShapeStyle(Color.white.opacity(0.08)),
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(mine ? Color.clear : Tech.violet.opacity(0.4), lineWidth: 1))
                .foregroundColor(mine ? .black : .white)
            if !mine { Spacer(minLength: 40) }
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

/// Biểu tượng và chữ cho bảng chỉ đường.
enum TurnIcon {
    static func symbol(_ turn: String) -> String {
        switch turn {
        case "left": return "arrow.turn.up.left"
        case "right": return "arrow.turn.up.right"
        case "slight_left", "sharp_left": return "arrow.up.left"
        case "slight_right", "sharp_right": return "arrow.up.right"
        case "uturn": return "arrow.uturn.down"
        case "roundabout": return "arrow.triangle.2.circlepath"
        case "arrive": return "flag.checkered"
        default: return "arrow.up"
        }
    }

    static func distance(_ m: Double) -> String {
        m >= 1000 ? String(format: "%.1f km", m / 1000) : "\(Int((m / 10).rounded()) * 10) m"
    }

    static func minutes(_ s: Double) -> String {
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60) giờ \(m % 60) phút" : "\(max(m, 1)) phút"
    }
}
