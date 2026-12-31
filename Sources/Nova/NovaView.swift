import Photos
import SwiftUI

/// Màu tự chọn: từ nền và màu nhấn suy ra đủ bộ màu, chữ luôn tương phản với nền.
enum NovaColors {
    typealias RGB = (Double, Double, Double)

    static func rgb(_ hex: String) -> RGB {
        let v = UInt32(hex, radix: 16) ?? 0
        return (Double(v >> 16 & 255), Double(v >> 8 & 255), Double(v & 255))
    }
    static func rgb(_ color: Color) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ x: CGFloat) -> Double { Double(min(max(x, 0), 1)) * 255 }
        return (byte(r), byte(g), byte(b))
    }
    static func color(_ hex: String) -> Color {
        let c = rgb(hex)
        return Color(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255)
    }
    private static func hex(_ c: RGB) -> String {
        String(format: "#%02X%02X%02X", Int(c.0.rounded()), Int(c.1.rounded()), Int(c.2.rounded()))
    }
    private static func light(_ c: RGB) -> Bool { 0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2 > 140 }

    static func command(background: Color, accent: Color) -> [String: Any] {
        let bg = rgb(background), ac = rgb(accent)
        let ink: RGB = light(bg) ? (17, 17, 17) : (255, 255, 255)
        func mix(_ k: Double) -> String {
            hex((bg.0 + (ink.0 - bg.0) * k, bg.1 + (ink.1 - bg.1) * k, bg.2 + (ink.2 - bg.2) * k))
        }
        return ["t": "colors", "bg": hex(bg), "card": mix(0.08), "line": mix(0.2), "text": mix(0.94), "muted": mix(0.62),
                "accent": hex(ac), "on_accent": light(ac) ? "#111111" : "#FFFFFF"]
    }
}

/// Trang điều khiển máy Nova OS: nhạc, giao diện, bật tắt tính năng.
struct NovaView: View {
    @StateObject private var ble = NovaBLE()
    var close: (() -> Void)?
    @State private var bright = 80.0
    @State private var vol = 50.0
    @State private var dragging = false
    @State private var background = Color(red: 0.05, green: 0.07, blue: 0.1)
    @State private var accent = Color.orange
    @State private var note = ""
    @State private var picking: String?
    private let demo = ProcessInfo.processInfo.environment["NHA_PAGE"]?.hasPrefix("nova") == true

    /// Số bit trong `hide` và tên ô; bit 8 là Cài đặt, luôn hiện.
    private static let tiles = [(0, "Ứng dụng"), (9, "Máy ảnh"), (1, "Ảnh"), (2, "Video"), (3, "Nhạc"), (4, "Tệp"), (5, "Wi-Fi"), (6, "Khung ảnh"), (7, "iPhone")]
    /// Trang chỉ có từ Nova OS 0.5.
    private static let newPages = [("camera", "Máy ảnh", "camera"), ("clock", "Đồng hồ", "timer"), ("calc", "Máy tính", "plusminus"),
                                   ("draw", "Vẽ", "paintbrush"), ("game", "2048", "gamecontroller")]
    private static let pages = [("home", "Màn chính", "house"), ("apps", "Ứng dụng", "square.grid.2x2"), ("photos", "Ảnh", "photo"),
                                ("videos", "Video", "film"), ("music", "Nhạc", "music.note"), ("frame", "Khung ảnh", "photo.on.rectangle"),
                                ("phone", "iPhone", "iphone"), ("settings", "Cài đặt", "gearshape")]

    init(close: (() -> Void)? = nil) { self.close = close }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 14) {
                        if let s = ble.state {
                            if let cam = s.cam, cam.ok { camera(cam) }
                            cardMusic(s)
                            if s.ph.media { phoneMusic(s) }
                            screen(s)
                            look(s).id("look")
                            homeTiles(s)
                            openPage(s)
                            sendNote
                        } else { connect }
                    }
                    .padding(16)
                }
                .task {
                    if ProcessInfo.processInfo.environment["NHA_PAGE"] == "nova2" {
                        try? await Task.sleep(nanoseconds: 2_000_000_000)
                        proxy.scrollTo("look", anchor: .top)
                    }
                }
            }
        }
        .background(Nha.page.ignoresSafeArea())
        .onAppear {
            #if DEBUG
            if demo { ble.loadDemo(); return }
            #endif
            ble.open()
        }
        .onReceive(ble.$state) { s in
            guard let s = s, !dragging else { return }
            bright = Double(s.bright)
            vol = Double(s.vol)
        }
        .sheet(item: Binding(get: { picking.map(NovaDir.init) }, set: { picking = $0?.id })) { d in
            NovaPicker(ble: ble, dir: d.id == "music" ? "music" : "photos", title: d.id == "music" ? "Chọn bài" : d.id == "pull" ? "Chọn ảnh" : "Chọn hình nền") { name in
                switch d.id {
                case "music": ble.send(["t": "music", "a": "play", "name": name])
                case "pull": ble.pull(name)
                default: ble.send(["t": "wall", "name": name])
                }
            }
        }
        .background(Color.clear.sheet(item: $ble.photo) { NovaPhotoView(photo: $0) })
        .alert("Nova OS", isPresented: Binding(get: { ble.message != nil }, set: { if !$0 { ble.message = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: { Text(ble.message ?? "") }
    }

    private var header: some View {
        HStack(spacing: 8) {
            if let close = close {
                Button(action: close) { Image(systemName: "arrow.left").font(.headline).frame(width: 44, height: 44) }.accessibilityLabel("Quay lại")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Nova OS").font(.title2.bold())
                Text(status).font(.subheadline)
            }
            Spacer()
            if let s = ble.state {
                if s.bat >= 0 { Text("Pin \(s.bat)%").font(.subheadline.weight(.semibold)) }
                Button { ble.send(["t": "set", "k": "screen", "v": !s.screen]) } label: {
                    Image(systemName: s.screen ? "lightbulb.fill" : "lightbulb.slash").font(.headline).frame(width: 44, height: 44)
                }
                .accessibilityLabel(s.screen ? "Tắt màn hình" : "Bật màn hình")
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, close == nil ? 16 : 8)
        .padding(.vertical, 10)
        .background(Nha.button.ignoresSafeArea(edges: .top))
    }

    private var status: String {
        switch ble.link {
        case .off: return "Bluetooth đang tắt"
        case .idle: return "Chưa nối"
        case .searching: return "Đang tìm…"
        case .connecting: return "Đang nối \(ble.name)…"
        case .ready: return "Đã nối \(ble.name)"
        }
    }

    private var connect: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Nối với máy", systemImage: "dot.radiowaves.left.and.right").font(.headline)
            Text("Mở ô iPhone trên màn Nova OS và để điện thoại gần máy. Lần đầu, iPhone sẽ hỏi mã 6 số đang hiện trên màn của máy.")
                .foregroundColor(Nha.dim)
            if ble.link == .off {
                Text("Hãy bật Bluetooth và cho phép app dùng Bluetooth trong Cài đặt của iPhone.").foregroundColor(Nha.dim)
            } else if ble.link == .idle {
                NhaButton("Tìm máy", symbol: "magnifyingglass") { ble.open() }
            } else {
                HStack { ProgressView(); Text(status).foregroundColor(Nha.dim) }
            }
        }
        .foregroundColor(Nha.text)
        .nhaCard()
    }

    // MARK: máy ảnh

    private func camera(_ c: NovaState.Camera) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Máy ảnh", systemImage: "camera").font(.headline).foregroundColor(Nha.text)
            if let p = ble.progress {
                ProgressView(value: min(max(p, 0), 1)) { Text("Đang tải ảnh về điện thoại, \(Int(p * 100))%").font(.subheadline) }
                Button("Dừng tải") { ble.cancelPull() }.frame(minHeight: 44)
            } else if ble.shooting {
                HStack(spacing: 10) { ProgressView(); Text(c.st == 1 ? "Đang mở camera…" : "Giữ yên máy, đang chụp…").foregroundColor(Nha.dim) }.frame(minHeight: 48)
            } else {
                Text("Ảnh lưu vào thẻ nhớ của máy rồi tự tải về đây.").font(.subheadline).foregroundColor(Nha.dim)
                NhaButton("Chụp ảnh", symbol: "camera.fill") { ble.shoot() }
                HStack {
                    if !c.n.isEmpty { Button("Tải ảnh mới nhất") { ble.pull(c.n) }.frame(minHeight: 44) }
                    Spacer()
                    Button("Ảnh trên thẻ") { picking = "pull" }.frame(minHeight: 44)
                }
            }
        }
        .foregroundColor(Nha.text)
        .nhaCard()
    }

    // MARK: nhạc

    private func round(_ symbol: String, _ label: String, main: Bool = false, _ command: [String: Any]) -> some View {
        Button { ble.send(command) } label: {
            Image(systemName: symbol).font(main ? .title2 : .headline)
                .foregroundColor(main ? .white : Nha.blue)
                .frame(width: main ? 60 : 48, height: main ? 60 : 48)
                .background(main ? Nha.button : Nha.soft, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func song(_ title: String, _ by: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.bold()).foregroundColor(Nha.text).lineLimit(1)
            if !by.isEmpty { Text(by).font(.subheadline).foregroundColor(Nha.dim).lineLimit(1) }
        }
    }

    private func cardMusic(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Nhạc trên thẻ nhớ", systemImage: "sdcard").font(.subheadline.weight(.semibold)).foregroundColor(Nha.dim)
                Spacer()
                Button("Chọn bài") { picking = "music" }.frame(minHeight: 44)
            }
            song(s.m.on ? (s.m.n as NSString).deletingPathExtension : "Chưa phát bài nào", "")
            if s.m.on { ProgressView(value: Double(min(max(s.m.pc, 0), 100)), total: 100) }
            HStack {
                round("backward.fill", "Bài trước", ["t": "music", "a": "prev"])
                Spacer()
                round(s.m.p ? "pause.fill" : "play.fill", s.m.p ? "Tạm dừng" : "Phát", main: true, ["t": "music", "a": "toggle"])
                Spacer()
                round("forward.fill", "Bài sau", ["t": "music", "a": "next"])
                Spacer()
                round("stop.fill", "Tắt nhạc", ["t": "music", "a": "stop"])
            }
            slider("speaker.wave.2.fill", "Âm lượng máy", $vol, 0...100, "vol")
        }
        .nhaCard()
    }

    private func phoneMusic(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Nhạc trên iPhone", systemImage: "iphone").font(.subheadline.weight(.semibold)).foregroundColor(Nha.dim)
            song(s.ph.n.isEmpty ? "Chưa phát bài nào" : s.ph.n, s.ph.by)
            HStack {
                round("backward.fill", "Bài trước", ["t": "phone", "a": "prev"])
                Spacer()
                round(s.ph.p ? "pause.fill" : "play.fill", s.ph.p ? "Tạm dừng" : "Phát", main: true, ["t": "phone", "a": "toggle"])
                Spacer()
                round("forward.fill", "Bài sau", ["t": "phone", "a": "next"])
            }
        }
        .nhaCard()
    }

    // MARK: màn hình và giao diện

    private func slider(_ symbol: String, _ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ command: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundColor(Nha.blue).frame(width: 26).accessibilityHidden(true)
            Slider(value: value, in: range, step: 5) { editing in
                dragging = editing
                if !editing { ble.send(["t": command, "v": Int(value.wrappedValue)]) }
            }
            .accessibilityLabel(label)
            Text("\(Int(value.wrappedValue))%").font(.subheadline.monospacedDigit()).foregroundColor(Nha.dim).frame(width: 48, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }

    private func toggle(_ title: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: set)).foregroundColor(Nha.text).frame(minHeight: 44)
    }

    private func screen(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Màn hình và tính năng").font(.headline).foregroundColor(Nha.text)
            slider("sun.max.fill", "Độ sáng màn hình", $bright, 5...100, "bright")
            toggle("Hiện thông báo điện thoại", s.notify) { ble.send(["t": "set", "k": "notify", "v": $0]) }
            toggle("Tự bật khung ảnh khi để yên", s.frame) { ble.send(["t": "set", "k": "frame", "v": $0]) }
            toggle("Phát Wi-Fi để chép tệp", s.wifi) { ble.send(["t": "set", "k": "wifi", "v": $0]) }
        }
        .nhaCard()
    }

    private func look(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Giao diện").font(.headline).foregroundColor(Nha.text)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                ForEach(s.ths.filter { $0.count == 3 }, id: \.self) { t in
                    Button { ble.send(["t": "theme", "name": t[0]]) } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 10).fill(NovaColors.color(t[1])).frame(height: 44)
                                .overlay(Circle().fill(NovaColors.color(t[2])).frame(width: 20, height: 20))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(t[0] == s.th ? Nha.blue : Nha.dim.opacity(0.3), lineWidth: t[0] == s.th ? 3 : 1))
                            Text(t[0]).font(.footnote.weight(t[0] == s.th ? .bold : .regular)).foregroundColor(Nha.text).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(t[0] == s.th ? .isSelected : [])
                }
            }
            Divider()
            ColorPicker("Màu nền", selection: $background, supportsOpacity: false).frame(minHeight: 44)
            ColorPicker("Màu nhấn", selection: $accent, supportsOpacity: false).frame(minHeight: 44)
            NhaButton("Dùng màu tự chọn", symbol: "paintpalette") { ble.send(NovaColors.command(background: background, accent: accent)) }
            Divider()
            HStack {
                VStack(alignment: .leading) {
                    Text("Hình nền")
                    Text(s.wall.isEmpty ? "Không dùng" : s.wall).font(.footnote).foregroundColor(Nha.dim).lineLimit(1)
                }
                Spacer()
                if !s.wall.isEmpty { Button("Bỏ") { ble.send(["t": "wall", "name": ""]) }.frame(minWidth: 44, minHeight: 44) }
                Button("Chọn ảnh") { picking = "photos" }.frame(minHeight: 44)
            }
        }
        .foregroundColor(Nha.text)
        .nhaCard()
    }

    private func homeTiles(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ô trên màn hình chính").font(.headline).foregroundColor(Nha.text)
            ForEach(Self.tiles.filter { $0.0 != 9 || s.cam?.ok == true }, id: \.0) { i, name in
                toggle(name, s.hide >> i & 1 == 0) { on in
                    let hide = on ? s.hide & ~(1 << i) : s.hide | 1 << i
                    ble.state?.hide = hide
                    ble.send(["t": "tiles", "hide": hide])
                }
            }
        }
        .nhaCard()
    }

    private func openPage(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mở trang trên máy").font(.headline).foregroundColor(Nha.text)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Self.pages + (s.cam == nil ? [] : Self.newPages.filter { $0.0 != "camera" || s.cam?.ok == true }), id: \.0) { p in
                    Button { ble.send(["t": "page", "p": p.0]) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: p.2).font(.title3).foregroundColor(s.page == p.0 ? .white : Nha.blue)
                            Text(p.1).font(.caption).foregroundColor(s.page == p.0 ? .white : Nha.text).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(s.page == p.0 ? Nha.button : Nha.soft, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .nhaCard()
    }

    private var sendNote: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gửi lời nhắn lên màn").font(.headline).foregroundColor(Nha.text)
            TextField("Nội dung", text: $note)
                .foregroundColor(Nha.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(Nha.soft, in: RoundedRectangle(cornerRadius: 12))
            NhaButton("Gửi", symbol: "paperplane.fill") {
                var text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                while text.utf8.count > 240 { text.removeLast() }
                guard !text.isEmpty else { return }
                ble.send(["t": "note", "title": "", "body": text])
                note = ""
            }
        }
        .nhaCard()
    }
}

private struct NovaDir: Identifiable { var id: String }

private struct NovaPicker: View {
    @ObservedObject var ble: NovaBLE
    var dir: String
    var title: String
    var choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if let names = ble.files[dir] {
                    if names.isEmpty {
                        Text(dir == "music" ? "Chưa có tệp .mp3 trong thư mục music trên thẻ." : "Chưa có ảnh trong thư mục photos trên thẻ.")
                            .foregroundColor(Nha.dim).multilineTextAlignment(.center).padding(32)
                    } else {
                        List(names, id: \.self) { n in
                            Button { choose(n); dismiss() } label: { Label(n, systemImage: dir == "music" ? "music.note" : "photo") }
                        }
                    }
                } else { ProgressView("Đang đọc thẻ nhớ…") }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .onAppear { ble.loadFiles(dir) }
    }
}

/// Ảnh vừa tải từ máy, có nút lưu vào ứng dụng Ảnh.
private struct NovaPhotoView: View {
    var photo: NovaPhoto
    @State private var saved = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            VStack(spacing: 16) {
                if let image = UIImage(data: photo.data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxHeight: .infinity).accessibilityLabel(photo.id)
                    Text("\(Int(image.size.width * image.scale)) x \(Int(image.size.height * image.scale)), \(photo.data.count / 1024) KB")
                        .font(.footnote).foregroundColor(Nha.dim)
                } else {
                    Text("Ảnh bị hỏng.").foregroundColor(Nha.dim).frame(maxHeight: .infinity)
                }
                if let e = error { Text(e).font(.subheadline).foregroundColor(.red).multilineTextAlignment(.center) }
                if saved { Label("Đã lưu vào ứng dụng Ảnh", systemImage: "checkmark.circle.fill").foregroundColor(Nha.text).frame(minHeight: 48) } else {
                    NhaButton("Lưu vào Ảnh", symbol: "square.and.arrow.down") { save() }
                }
            }
            .padding(16)
            .background(Nha.page.ignoresSafeArea())
            .navigationTitle(photo.id)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }

    private func save() {
        let data = photo.data
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else {
                DispatchQueue.main.async { error = "Hãy cho phép app thêm ảnh trong Cài đặt của iPhone." }
                return
            }
            PHPhotoLibrary.shared().performChanges({
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
            }) { ok, _ in
                DispatchQueue.main.async { if ok { saved = true; error = nil } else { error = "Không lưu được ảnh." } }
            }
        }
    }
}
