import SwiftUI

// Cài đặt màn hình Smart Display: ảnh nền, trình chiếu, bố cục chữ, vị trí thời tiết, tự tắt.
// Mọi thứ đi qua máy chủ nhà, app không nối thẳng tới mạch.

struct NhaScreenItem: Codable, Identifiable, Equatable {
    var id: String
    var type: String
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var size: Int
    var color: String
    var visible: Bool
    var blink: Bool
    var text: String

    var title: String {
        switch type {
        case "clock": return "Giờ"
        case "clocksec": return "Giờ có giây"
        case "date": return "Ngày"
        case "day": return "Thứ"
        case "temperature": return "Nhiệt độ"
        case "humidity": return "Độ ẩm"
        case "location": return "Vị trí"
        default: return text.isEmpty ? "Chữ" : text
        }
    }

    /// Cỡ chữ mạch dùng cho từng nấc (điểm ảnh trên màn hình 240x240).
    var points: CGFloat {
        if type == "clock" && size >= 6 { return 72 }
        if (type == "clock" || type == "clocksec") && size >= 5 { return 48 }
        return [14, 14, 16, 24, 32][min(4, max(0, size))] + (size >= 5 ? 16 : 0)
    }
    var maxSize: Int { type == "clock" ? 6 : 5 }

    var json: [String: Any] {
        ["id": id, "type": type, "x": x, "y": y, "w": w, "h": h, "size": size, "color": color, "visible": visible, "blink": blink, "text": text]
    }

    /// Bố cục có sẵn trên mạch.
    static let standard: [NhaScreenItem] = [
        ("clock", 0, 136, 240, 60, 6), ("date", 122, 202, 96, 26, 2), ("day", 22, 202, 96, 26, 2),
        ("temperature", 62, 34, 70, 24, 2), ("humidity", 62, 58, 70, 24, 2), ("location", 14, 8, 140, 24, 2),
    ].map { NhaScreenItem(id: $0.0, type: $0.0, x: $0.1, y: $0.2, w: $0.3, h: $0.4, size: $0.5, color: "#FFFFFF", visible: true, blink: false, text: "") }
}

struct NhaScreenState: Codable, Equatable {
    struct Photo: Codable, Equatable, Identifiable {
        var slot: Int
        var size: Int
        var id: String { "\(slot)-\(size)" }
    }
    var photos: [Photo]
    var max: Int
    var active: Int
    var show: Bool
    var every: Int
    var sleep: Bool
    var minutes: Int
    var clock: Bool
    var gif: Bool
    var place: String
    var wifi: String
    var layout: [NhaScreenItem]
}

struct NhaPlace: Decodable, Identifiable {
    var id: Int
    var name: String
    var latitude: Double
    var longitude: Double
    var admin1: String?
    var country: String?
    var detail: String { [admin1, country].compactMap { $0 }.filter { $0 != name }.joined(separator: ", ") }

    static func search(_ text: String) async throws -> [NhaPlace] {
        struct Reply: Decodable { var results: [NhaPlace]? }
        var c = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
        c.queryItems = [.init(name: "name", value: text), .init(name: "count", value: "8"), .init(name: "language", value: "vi")]
        let (data, _) = try await URLSession.shared.data(from: c.url!)
        return try JSONDecoder().decode(Reply.self, from: data).results ?? []
    }
}

@MainActor
final class NhaScreenModel: ObservableObject {
    @Published var state: NhaScreenState?
    @Published var layout: [NhaScreenItem] = []
    @Published var pictures: [String: UIImage] = [:]
    @Published var error: String?
    /// Việc đang chờ màn hình làm, rỗng nếu không có.
    @Published var doing = ""
    private let path: String
    private let store: NhaStore

    init(_ device: NhaDevice, _ store: NhaStore) {
        path = "devices/\(device.id)/screen"
        self.store = store
    }

    var changed: Bool { state.map { $0.layout != layout } ?? false }

    private func take(_ s: NhaScreenState, keepLayout: Bool) {
        state = s
        if !keepLayout { layout = s.layout }
    }

    private func fail(_ e: Error) async {
        guard !(e is CancellationError), (e as? URLError)?.code != .cancelled else { return }
        if (e as? NhaError)?.status == 401 { await store.handle(e) }
        error = e.localizedDescription
    }

    func load() async {
        guard let api = store.api, doing.isEmpty else { return }
        do {
            let s: NhaScreenState = try await api.get(path)
            guard doing.isEmpty else { return }
            take(s, keepLayout: changed)
            error = nil
        } catch let e { if state == nil { await fail(e) } }
    }

    /// Tải ảnh nhỏ lần lượt, vì mạch chỉ gửi được từng ảnh một.
    func loadPictures() async {
        guard let api = store.api, let photos = state?.photos else { return }
        for p in photos where pictures[p.id] == nil {
            guard !Task.isCancelled else { return }
            if let (data, _) = try? await api.raw("\(path)/photo/\(p.slot)", timeout: 40), let img = UIImage(data: data) { pictures[p.id] = img }
        }
    }

    @discardableResult
    func send(_ what: String, at sub: String = "", _ body: [String: Any]) async -> Bool {
        guard let api = store.api, doing.isEmpty else { return false }
        doing = what
        defer { doing = "" }
        do {
            let s: NhaScreenState = try await api.get(path + sub, body, timeout: 60)
            take(s, keepLayout: body["layout"] == nil && changed)
            error = nil
            return true
        } catch let e {
            await fail(e)
            return false
        }
    }

    func add(_ image: UIImage) async {
        guard let data = Self.jpeg(image) else { error = "Không đọc được ảnh này."; return }
        let before = Set(state?.photos.map(\.slot) ?? [])
        guard await send("Đang gửi ảnh lên màn hình…", at: "/photo", ["jpeg": data.base64EncodedString()]) else { return }
        if let p = state?.photos.first(where: { !before.contains($0.slot) }) { pictures[p.id] = UIImage(data: data) }
    }

    func drop(_ p: NhaScreenState.Photo) async {
        if await send("Đang xóa ảnh…", at: "/photo/\(p.slot)/delete", [:]) { pictures[p.id] = nil }
    }

    /// Cắt giữa thành 240x240, tối đa 48 KB cho vừa bộ nhớ của mạch.
    private static func jpeg(_ image: UIImage) -> Data? {
        guard image.size.width > 0, image.size.height > 0 else { return nil }
        let side: CGFloat = 240
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            let r = side / min(image.size.width, image.size.height)
            let w = image.size.width * r, h = image.size.height * r
            image.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        for q in [0.9, 0.8, 0.65, 0.5, 0.3] {
            if let d = square.jpegData(compressionQuality: q), d.count <= 48 * 1024 { return d }
        }
        return nil
    }
}

struct NhaScreenView: View {
    var device: NhaDevice
    @StateObject private var model: NhaScreenModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var picked: String?
    @State private var picking = false
    @State private var tapped: NhaScreenState.Photo?
    @State private var search = ""
    @State private var places: [NhaPlace] = []
    @State private var searchNote = ""

    init(device: NhaDevice, store: NhaStore) {
        self.device = device
        _model = StateObject(wrappedValue: NhaScreenModel(device, store))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if let s = model.state {
                    Group {
                        layoutCard(s)
                        photoCard(s)
                        placeCard(s)
                        sleepCard(s)
                    }
                    .disabled(!model.doing.isEmpty)
                } else if model.error == nil {
                    HStack(spacing: 12) { ProgressView(); Text("Đang đọc cài đặt từ màn hình…").foregroundColor(Nha.dim) }.nhaCard()
                } else {
                    NhaButton("Thử lại", symbol: "arrow.clockwise") { model.error = nil; await model.load() }
                }
            }
            .padding(16)
        }
        .background(Nha.page.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { NhaHeader(title: device.name) }
        .safeAreaInset(edge: .bottom, spacing: 0) { status }
        .navigationBarHidden(true)
        .sheet(isPresented: $picking) {
            ImagePicker { img in if let img = img { Task { await model.add(img) } } }.ignoresSafeArea()
        }
        .confirmationDialog("Ảnh trên màn hình", isPresented: Binding(get: { tapped != nil }, set: { if !$0 { tapped = nil } }), titleVisibility: .visible, presenting: tapped) { p in
            Button("Dùng làm ảnh nền") { Task { await model.send("Đang đổi ảnh nền…", ["active": p.slot]) } }
            Button("Xóa ảnh", role: .destructive) { Task { await model.drop(p) } }
            Button("Hủy", role: .cancel) {}
        }
        .task(id: scenePhase) {
            while scenePhase == .active && !Task.isCancelled {
                await model.load()
                await model.loadPictures()
                try? await Task.sleep(nanoseconds: 8_000_000_000)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if !model.doing.isEmpty || model.error != nil {
            HStack(spacing: 10) {
                if !model.doing.isEmpty {
                    ProgressView()
                    Text(model.doing).font(.subheadline).foregroundColor(Nha.text)
                } else {
                    NhaErrorText(model.error)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Nha.card.ignoresSafeArea(edges: .bottom))
            .shadow(color: Color.black.opacity(0.1), radius: 6, y: -2)
        }
    }

    private func title(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol).font(.headline).foregroundColor(Nha.text)
    }

    /// Công tắc gửi lệnh ngay khi gạt.
    private func toggle(_ text: String, _ on: Bool, _ key: String) -> some View {
        Toggle(text, isOn: Binding(get: { on }, set: { v in Task { await model.send("Đang lưu…", [key: v]) } }))
            .foregroundColor(Nha.text)
    }

    private func choice(_ text: String, _ now: Int, _ list: [Int], _ key: String, _ name: @escaping (Int) -> String) -> some View {
        HStack {
            Text(text).foregroundColor(Nha.text)
            Spacer()
            Picker(text, selection: Binding(get: { now }, set: { v in Task { await model.send("Đang lưu…", [key: v]) } })) {
                ForEach(Set(list + [now]).sorted(), id: \.self) { Text(name($0)).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }

    // MARK: Bố cục chữ

    @ViewBuilder private func layoutCard(_ s: NhaScreenState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            title("Bố cục chữ", "textformat")
            Text("Chạm vào chữ để chọn, kéo để đổi chỗ. Màn hình tự chọn chữ trắng hoặc đen cho dễ đọc.")
                .font(.footnote).foregroundColor(Nha.dim)
            NhaScreenPreview(items: $model.layout, picked: $picked, place: s.place,
                             picture: s.photos.first { $0.slot == s.active }.flatMap { model.pictures[$0.id] })
                .frame(maxWidth: 320).frame(maxWidth: .infinity)
            if let i = model.layout.firstIndex(where: { $0.id == picked }) { editor(i) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], spacing: 8) {
                ForEach(model.layout) { e in
                    Button { picked = picked == e.id ? nil : e.id } label: {
                        HStack(spacing: 5) {
                            if !e.visible { Image(systemName: "eye.slash").accessibilityLabel("Đang ẩn") }
                            Text(e.title).lineLimit(1)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(picked == e.id ? .white : e.visible ? Nha.text : Nha.dim)
                        .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 44)
                        .background(picked == e.id ? Nha.button : Nha.soft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(picked == e.id ? .isSelected : [])
                }
            }
            HStack {
                Button { addText() } label: { Label("Thêm chữ", systemImage: "plus").frame(minHeight: 44) }
                    .disabled(model.layout.count >= 8)
                Spacer()
                Button("Về mặc định") { picked = nil; model.layout = NhaScreenItem.standard }.frame(minHeight: 44)
            }
            .font(.subheadline)
            if model.changed {
                NhaButton("Lưu bố cục", symbol: "checkmark") {
                    await model.send("Đang lưu bố cục…", ["layout": model.layout.map(\.json)])
                }
                Button("Bỏ thay đổi") { picked = nil; model.layout = s.layout }
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
            }
        }
        .nhaCard()
    }

    private func editor(_ i: Int) -> some View {
        let e = model.layout[i]
        return VStack(spacing: 10) {
            Toggle("Hiện \(e.title.lowercased())", isOn: $model.layout[i].visible)
            if e.type == "text" {
                TextField("Nội dung", text: Binding(get: { e.text }, set: { v in
                    guard let k = model.layout.firstIndex(where: { $0.id == e.id }) else { return }
                    model.layout[k].text = String(v.filter { $0 != "|" && !$0.isNewline }.prefix(60))
                }))
                .textFieldStyle(.roundedBorder)
            }
            Stepper("Cỡ chữ \(min(e.size, e.maxSize))", value: Binding(get: { min(e.size, e.maxSize) }, set: { v in resize(e.id, v) }), in: 1...e.maxSize)
            Toggle("Nhấp nháy", isOn: $model.layout[i].blink)
            HStack {
                Text("Dời từng chút")
                Spacer()
                nudge("arrow.left", "Sang trái", e.id, -2, 0)
                nudge("arrow.right", "Sang phải", e.id, 2, 0)
                nudge("arrow.up", "Lên trên", e.id, 0, -2)
                nudge("arrow.down", "Xuống dưới", e.id, 0, 2)
            }
            if e.type == "text" {
                Button(role: .destructive) { picked = nil; model.layout.removeAll { $0.id == e.id } } label: {
                    Label("Xóa chữ này", systemImage: "trash").frame(maxWidth: .infinity, minHeight: 44)
                }
            }
        }
        .font(.subheadline)
        .foregroundColor(Nha.text)
        .padding(12)
        .background(Nha.page, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func nudge(_ symbol: String, _ label: String, _ id: String, _ dx: Int, _ dy: Int) -> some View {
        Button {
            guard let k = model.layout.firstIndex(where: { $0.id == id }) else { return }
            model.layout[k].move(to: model.layout[k].x + dx, model.layout[k].y + dy)
        } label: {
            Image(systemName: symbol).frame(width: 44, height: 44).background(Nha.soft, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Đổi cỡ chữ thì khung cũng đổi theo để chữ không bị cắt, tâm khung giữ nguyên chiều ngang.
    private func resize(_ id: String, _ size: Int) {
        guard let k = model.layout.firstIndex(where: { $0.id == id }) else { return }
        var e = model.layout[k]
        e.size = size
        let sample = ["clock": "00:00", "clocksec": "00:00:00", "date": "00/00/0000", "day": "Thứ Năm", "temperature": "-00.0°C", "humidity": "100%"][e.type]
        let wide = Int(CGFloat((sample ?? "").count) * e.points * 0.62) + 8
        let w = sample == nil ? e.w : min(240, wide)
        e.x += (e.w - w) / 2
        e.w = w
        e.h = min(240, Int(e.points * 1.3) + 4)
        e.move(to: e.x, e.y)
        model.layout[k] = e
    }

    private func addText() {
        let id = (1...9).map { "chu\($0)" }.first { n in !model.layout.contains { $0.id == n } } ?? "chu"
        model.layout.append(NhaScreenItem(id: id, type: "text", x: 20, y: 100, w: 200, h: 35, size: 3, color: "#FFFFFF", visible: true, blink: false, text: "Xin chào"))
        picked = id
    }

    // MARK: Ảnh nền

    private func photoCard(_ s: NhaScreenState) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                title("Ảnh nền", "photo.fill")
                Spacer()
                Text("\(s.photos.count)/\(s.max)").font(.subheadline).foregroundColor(Nha.dim)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(s.photos) { p in
                    let on = p.slot == s.active && !s.show
                    Button { tapped = p } label: {
                        ZStack {
                            Nha.soft
                            if let img = model.pictures[p.id] { Image(uiImage: img).resizable().scaledToFill() } else { ProgressView() }
                        }
                        .aspectRatio(1, contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(on ? Nha.blue : Color.clear, lineWidth: 3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Ảnh \(p.slot + 1)" + (on ? ", đang làm nền" : ""))
                }
                if s.photos.count < s.max {
                    Button { picking = true } label: {
                        Image(systemName: "plus").font(.title2).foregroundColor(Nha.blue)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .aspectRatio(1, contentMode: .fit)
                            .background(Nha.soft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Thêm ảnh")
                }
            }
            toggle("Tự đổi ảnh", s.show, "show")
            if s.show {
                choice("Đổi ảnh sau", s.every, [5, 10, 30, 60, 300, 900, 3600], "every") {
                    $0 % 3600 == 0 ? "\($0 / 3600) giờ" : $0 % 60 == 0 ? "\($0 / 60) phút" : "\($0) giây"
                }
            }
            toggle("Hình động thời tiết", s.gif, "gif")
        }
        .nhaCard()
    }

    // MARK: Vị trí

    private func placeCard(_ s: NhaScreenState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Vị trí xem thời tiết", "mappin.and.ellipse")
            Text(s.place.isEmpty ? "Chưa đặt vị trí" : s.place).foregroundColor(Nha.dim)
            HStack(spacing: 8) {
                TextField("Tìm thành phố, quận, huyện", text: $search)
                    .textFieldStyle(.roundedBorder).submitLabel(.search).onSubmit { find() }
                Button { find() } label: { Image(systemName: "magnifyingglass").frame(width: 44, height: 44) }.accessibilityLabel("Tìm")
            }
            if !searchNote.isEmpty { Text(searchNote).font(.footnote).foregroundColor(Nha.dim) }
            ForEach(places) { p in
                Button {
                    Task {
                        let name = String(p.name.filter { $0 != "|" }.prefix(40))
                        if await model.send("Đang đổi vị trí…", ["place": ["name": name, "lat": p.latitude, "lon": p.longitude]]) {
                            (places, search) = ([], "")
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.name).foregroundColor(Nha.text)
                        if !p.detail.isEmpty { Text(p.detail).font(.footnote).foregroundColor(Nha.dim) }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .nhaCard()
    }

    private func find() {
        let text = search.trimmingCharacters(in: .whitespaces)
        guard text.count >= 2 else { return }
        searchNote = "Đang tìm…"
        Task {
            do {
                places = try await NhaPlace.search(text)
                searchNote = places.isEmpty ? "Không tìm thấy. Thử tên ngắn hơn." : ""
            } catch { searchNote = "Không tìm được, kiểm tra mạng của iPhone." }
        }
    }

    // MARK: Tự tắt

    private func sleepCard(_ s: NhaScreenState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Tự tắt màn hình", "moon.fill")
            toggle("Tự tắt khi không dùng", s.sleep, "sleep")
            if s.sleep {
                choice("Tắt sau", s.minutes, [1, 5, 10, 15, 30, 60, 120], "minutes") { $0 % 60 == 0 ? "\($0 / 60) giờ" : "\($0) phút" }
                toggle("Hiện đồng hồ khi tắt", s.clock, "clock")
            }
            if !s.wifi.isEmpty {
                Label("Đang dùng WiFi \(s.wifi)", systemImage: "wifi").font(.footnote).foregroundColor(Nha.dim)
            }
        }
        .nhaCard()
    }
}

extension NhaScreenItem {
    /// Giữ khung nằm trọn trong màn hình 240x240.
    mutating func move(to nx: Int, _ ny: Int) {
        x = min(max(0, nx), max(0, 240 - w))
        y = min(max(0, ny), max(0, 240 - h))
    }
}

/// Màn hình 240x240 thu nhỏ, kéo chữ để đổi chỗ.
struct NhaScreenPreview: View {
    @Binding var items: [NhaScreenItem]
    @Binding var picked: String?
    var place: String
    var picture: UIImage?
    @State private var from: CGPoint?

    var body: some View {
        GeometryReader { geo in
            let k = geo.size.width / 240
            ZStack(alignment: .topLeading) {
                if let p = picture { Image(uiImage: p).resizable() }
                else { LinearGradient(colors: [Color(white: 0.25), Color(white: 0.1)], startPoint: .top, endPoint: .bottom) }
                ForEach(items.filter { $0.visible }) { e in
                    Text(sample(e))
                        .font(.system(size: e.points * k * 0.86, weight: e.type.hasPrefix("clock") ? .semibold : .medium))
                        .lineLimit(1).fixedSize()
                        .foregroundColor(.white).shadow(color: .black.opacity(0.7), radius: 2)
                        .frame(width: CGFloat(e.w) * k, height: CGFloat(e.h) * k, alignment: e.type == "location" ? .topLeading : .top)
                        .clipped()
                        .overlay(Rectangle().stroke(picked == e.id ? Nha.amber : Color.white.opacity(0.25), lineWidth: picked == e.id ? 2 : 0.5))
                        .contentShape(Rectangle())
                        .offset(x: CGFloat(e.x) * k, y: CGFloat(e.y) * k)
                        .onTapGesture { picked = e.id }
                        .highPriorityGesture(drag(e, k))
                        .accessibilityLabel(e.title)
                        .accessibilityAddTraits(.isButton)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func drag(_ e: NhaScreenItem, _ k: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .onChanged { g in
                guard let i = items.firstIndex(where: { $0.id == e.id }) else { return }
                if from == nil { from = CGPoint(x: items[i].x, y: items[i].y); picked = e.id }
                guard let f = from else { return }
                items[i].move(to: Int((f.x + g.translation.width / k).rounded()), Int((f.y + g.translation.height / k).rounded()))
            }
            .onEnded { _ in from = nil }
    }

    private func sample(_ e: NhaScreenItem) -> String {
        func now(_ f: String) -> String {
            let d = DateFormatter()
            d.locale = Locale(identifier: f == "EEEE" ? "vi_VN" : "en_US_POSIX")
            d.dateFormat = f
            return d.string(from: Date())
        }
        switch e.type {
        case "clock": return now("HH:mm")
        case "clocksec": return now("HH:mm:ss")
        case "date": return now("dd/MM/yyyy")
        case "day": return now("EEEE")
        case "temperature": return "28.5°C"
        case "humidity": return "70%"
        case "location": return place.isEmpty ? "Chưa đặt vị trí" : place
        default: return e.text
        }
    }
}
