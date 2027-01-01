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

/// Toàn bộ app: bốn trang điều khiển khi đã nối, trang nối máy khi chưa.
struct NovaView: View {
    @StateObject private var ble = NovaBLE()
    /// 0 Điều khiển, 1 Máy ảnh, 2 Giao diện, 3 Thêm.
    @State private var tab = 0
    @State private var bright = 80.0
    @State private var vol = 50.0
    @State private var dragging = false
    @State private var background = Color(red: 0.05, green: 0.07, blue: 0.1)
    @State private var accent = Color.orange
    @State private var note = ""
    @State private var picking: String?
    @State private var signing = false
    @Environment(\.scenePhase) private var phase

    /// Số bit trong `hide` và tên ô; bit 8 là Cài đặt, luôn hiện.
    private static let tiles = [(0, "Ứng dụng"), (9, "Máy ảnh"), (1, "Ảnh"), (2, "Video"), (3, "Nhạc"), (4, "Tệp"), (5, "Wi-Fi"), (6, "Khung ảnh"), (7, "iPhone"), (10, "Nhà")]
    /// Trang chỉ có từ Nova OS 0.5.
    private static let newPages = [("camera", "Máy ảnh", "camera"), ("clock", "Đồng hồ", "timer"), ("calc", "Máy tính", "plusminus"),
                                   ("draw", "Vẽ", "paintbrush"), ("game", "2048", "gamecontroller")]
    private static let pages = [("home", "Màn chính", "house"), ("apps", "Ứng dụng", "square.grid.2x2"), ("photos", "Ảnh", "photo"),
                                ("videos", "Video", "film"), ("music", "Nhạc", "music.note"), ("frame", "Khung ảnh", "photo.on.rectangle"),
                                ("phone", "iPhone", "iphone"), ("settings", "Cài đặt", "gearshape")]

    var body: some View {
        Group {
            if let s = ble.state {
                TabView(selection: $tab) {
                    page("Điều khiển", s) {
                        cardMusic(s)
                        if s.ph.media { phoneMusic(s) }
                        screen(s)
                    }
                    .tabItem { Label("Điều khiển", systemImage: "slider.horizontal.3") }.tag(0)
                    page("Máy ảnh", s) {
                        if let cam = s.cam, cam.ok { camera(cam) } else { noCamera(s) }
                    }
                    .tabItem { Label("Máy ảnh", systemImage: "camera") }.tag(1)
                    page("Giao diện", s) {
                        look(s)
                        homeTiles(s)
                    }
                    .tabItem { Label("Giao diện", systemImage: "paintpalette") }.tag(2)
                    page("Thêm", s) {
                        if !ble.far { NovaHouse(ble: ble, s: s) }
                        openPage(s)
                        sendNote
                        farCard(s)
                        about(s)
                    }
                    .tabItem { Label("Thêm", systemImage: "ellipsis.circle") }.tag(3)
                }
            } else { connect }
        }
        .onAppear {
            #if DEBUG
            if let demo = ProcessInfo.processInfo.environment["NOVA_PAGE"] {
                tab = ["control", "camera", "look", "more"].firstIndex(of: demo) ?? 0
                if demo != "connect" { ble.loadDemo() }
                return
            }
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
        .onChange(of: phase) { p in
            if p == .background { ble.farPause(true) } else if p == .active { ble.farPause(false) }
        }
        .background(Color.clear.sheet(isPresented: $signing) { NovaSignIn(ble: ble, url: ble.state?.house?.url ?? "", name: ble.state?.house?.u ?? "") })
        .background(Color.clear.sheet(item: $ble.photo) { NovaPhotoView(photo: $0) })
        .alert("Nova OS", isPresented: Binding(get: { ble.message != nil }, set: { if !$0 { ble.message = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: { Text(ble.message ?? "") }
    }

    private func page<Content: View>(_ title: String, _ s: NovaState, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.title.bold()).foregroundColor(Nova.text).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 6) {
                        Circle().fill(ble.link == .ready ? Nova.accent : Nova.dim).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(s.bat >= 0 ? "\(status), pin \(s.bat)%" : status).font(.subheadline).foregroundColor(Nova.dim).lineLimit(1)
                    }
                }
                Spacer()
                Button { ble.send(["t": "set", "k": "screen", "v": !s.screen]) } label: {
                    Image(systemName: s.screen ? "lightbulb.fill" : "lightbulb.slash").font(.headline).foregroundColor(Nova.accent)
                        .frame(width: 44, height: 44).background(Nova.soft, in: Circle())
                }
                .accessibilityLabel(s.screen ? "Tắt màn hình của máy" : "Bật màn hình của máy")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            ScrollView {
                VStack(spacing: 14) { content() }.padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 20)
            }
        }
        .background(Nova.page.ignoresSafeArea())
    }

    private var status: String {
        switch ble.link {
        case .off: return "Bluetooth đang tắt"
        case .idle: return "Chưa nối"
        case .searching: return "Đang tìm…"
        case .connecting: return "Đang nối \(ble.name)…"
        case .ready: return ble.far ? "Từ xa, \(ble.name)" : "Đã nối \(ble.name)"
        }
    }

    private var connect: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image("Logo").resizable().scaledToFit().frame(width: 112, height: 112).accessibilityHidden(true)
                Text("Nova OS").font(.largeTitle.bold()).foregroundColor(Nova.text)
                if ble.far {
                    ProgressView()
                    Text(ble.farNote).foregroundColor(Nova.text).multilineTextAlignment(.center)
                    Button("Dùng Bluetooth") { ble.farStop() }.frame(minHeight: 44)
                } else { nearby }
            }
            .padding(.horizontal, 28)
            .padding(.top, 72)
            .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity)
        .background(Nova.page.ignoresSafeArea())
    }

    @ViewBuilder private var nearby: some View {
                Text("Mở ô iPhone trên màn Nova OS và để điện thoại gần máy. Lần đầu, iPhone sẽ hỏi mã 6 số đang hiện trên màn của máy.")
                    .foregroundColor(Nova.dim).multilineTextAlignment(.center)
                if ble.link == .off {
                    Text("Hãy bật Bluetooth và cho phép app dùng Bluetooth trong Cài đặt của iPhone.").foregroundColor(Nova.text).multilineTextAlignment(.center)
                } else if ble.link == .idle {
                    NovaButton("Tìm máy", symbol: "magnifyingglass") { ble.open() }
                } else {
                    HStack(spacing: 10) { ProgressView(); Text(status).foregroundColor(Nova.text) }.frame(minHeight: 50)
                }
                Button("Điều khiển từ xa qua máy chủ nhà") { if ble.signedIn { ble.farStart() } else { signing = true } }.frame(minHeight: 44)
    }

    private func farCard(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Điều khiển từ xa").font(.headline).foregroundColor(Nova.text)
            if ble.far {
                Text("Đang điều khiển qua máy chủ nhà. Đổi Wi-Fi, đăng nhập và tải ảnh cần Bluetooth khi ở gần.").font(.subheadline).foregroundColor(Nova.dim)
                HStack {
                    Button("Dùng Bluetooth") { ble.farStop() }.frame(minHeight: 44)
                    Spacer()
                    Button("Đăng xuất") { ble.farLogout() }.frame(minHeight: 44)
                }
            } else if let far = s.far {
                toggle("Cho phép điều khiển từ xa", far != 0) { ble.send(["t": "set", "k": "far", "v": $0]) }
                Text(["Đang tắt trên máy.", "Máy cần đăng nhập máy chủ nhà ở mục trên.", "Máy đang nối máy chủ nhà…",
                      "Máy đã sẵn sàng, bật nguồn là tự nối lại.", "Máy chủ nhà cần cập nhật."][min(max(far, 0), 4)])
                    .font(.subheadline).foregroundColor(Nova.dim)
                if ble.signedIn {
                    HStack {
                        Button("Thử điều khiển qua mạng") { ble.farStart() }.frame(minHeight: 44)
                        Spacer()
                        Button("Đăng xuất") { ble.farLogout() }.frame(minHeight: 44)
                    }
                } else {
                    Button("Đăng nhập trên iPhone này") { signing = true }.frame(minHeight: 44)
                }
            } else {
                Text("Máy đang chạy Nova OS \(s.v). Mục này cần từ bản 0.7 trở lên.").font(.subheadline).foregroundColor(Nova.dim)
            }
        }
        .novaCard()
    }

    private func noCamera(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(s.cam == nil ? "Máy cần bản mới hơn" : "Máy này không có camera").font(.headline).foregroundColor(Nova.text)
            if s.cam == nil { Text("Máy đang chạy Nova OS \(s.v). Chụp ảnh cần từ bản 0.5 trở lên.").foregroundColor(Nova.dim) }
        }
        .novaCard()
    }

    private func about(_ s: NovaState) -> some View {
        HStack { Text("Phiên bản trên máy"); Spacer(); Text(s.v).foregroundColor(Nova.dim) }
            .foregroundColor(Nova.text)
            .novaCard()
    }

    // MARK: máy ảnh

    private func camera(_ c: NovaState.Camera) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let p = ble.progress {
                ProgressView(value: min(max(p, 0), 1)) { Text("Đang tải ảnh về điện thoại, \(Int(p * 100))%").font(.subheadline) }
                Button("Dừng tải") { ble.cancelPull() }.frame(minHeight: 44)
            } else if ble.shooting {
                HStack(spacing: 10) { ProgressView(); Text(c.st == 1 ? "Đang mở camera…" : "Giữ yên máy, đang chụp…").foregroundColor(Nova.dim) }.frame(minHeight: 48)
            } else {
                Text(ble.far ? "Ảnh lưu vào thẻ nhớ của máy. Tải về khi nối Bluetooth." : "Ảnh lưu vào thẻ nhớ của máy rồi tự tải về đây.").font(.subheadline).foregroundColor(Nova.dim)
                NovaButton("Chụp ảnh", symbol: "camera.fill") { ble.shoot() }
                if !ble.far { HStack {
                    if !c.n.isEmpty { Button("Tải ảnh mới nhất") { ble.pull(c.n) }.frame(minHeight: 44) }
                    Spacer()
                    Button("Ảnh trên thẻ") { picking = "pull" }.frame(minHeight: 44)
                } }
            }
        }
        .foregroundColor(Nova.text)
        .novaCard()
    }

    // MARK: nhạc

    private func round(_ symbol: String, _ label: String, main: Bool = false, _ command: [String: Any]) -> some View {
        Button { ble.send(command) } label: {
            Image(systemName: symbol).font(main ? .title2 : .headline)
                .foregroundColor(main ? Nova.onAccent : Nova.accent)
                .frame(width: main ? 60 : 48, height: main ? 60 : 48)
                .background(main ? Nova.accent : Nova.soft, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func song(_ title: String, _ by: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title3.bold()).foregroundColor(Nova.text).lineLimit(1)
            if !by.isEmpty { Text(by).font(.subheadline).foregroundColor(Nova.dim).lineLimit(1) }
        }
    }

    private func cardMusic(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Nhạc trên thẻ nhớ", systemImage: "sdcard").font(.subheadline.weight(.semibold)).foregroundColor(Nova.dim)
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
        .novaCard()
    }

    private func phoneMusic(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Nhạc trên iPhone", systemImage: "iphone").font(.subheadline.weight(.semibold)).foregroundColor(Nova.dim)
            song(s.ph.n.isEmpty ? "Chưa phát bài nào" : s.ph.n, s.ph.by)
            HStack {
                if s.ph.seek == true {
                    round("gobackward", "Tua lùi", ["t": "phone", "a": "back"])
                    Spacer()
                }
                round("backward.fill", "Bài trước", ["t": "phone", "a": "prev"])
                Spacer()
                round(s.ph.p ? "pause.fill" : "play.fill", s.ph.p ? "Tạm dừng" : "Phát", main: true, ["t": "phone", "a": "toggle"])
                Spacer()
                round("forward.fill", "Bài sau", ["t": "phone", "a": "next"])
                if s.ph.seek == true {
                    Spacer()
                    round("goforward", "Tua nhanh", ["t": "phone", "a": "fwd"])
                }
            }
        }
        .novaCard()
    }

    // MARK: màn hình và giao diện

    private func slider(_ symbol: String, _ label: String, _ value: Binding<Double>, _ range: ClosedRange<Double>, _ command: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundColor(Nova.accent).frame(width: 26).accessibilityHidden(true)
            Slider(value: value, in: range, step: 5) { editing in
                dragging = editing
                if !editing { ble.send(["t": command, "v": Int(value.wrappedValue)]) }
            }
            .accessibilityLabel(label)
            Text("\(Int(value.wrappedValue))%").font(.subheadline.monospacedDigit()).foregroundColor(Nova.dim).frame(width: 48, alignment: .trailing)
        }
        .frame(minHeight: 44)
    }

    private func toggle(_ title: String, _ on: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { on }, set: set)).foregroundColor(Nova.text).frame(minHeight: 44)
    }

    private func screen(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Màn hình và tính năng").font(.headline).foregroundColor(Nova.text)
            slider("sun.max.fill", "Độ sáng màn hình", $bright, 5...100, "bright")
            toggle("Hiện thông báo điện thoại", s.notify) { ble.send(["t": "set", "k": "notify", "v": $0]) }
            toggle("Tự bật khung ảnh khi để yên", s.frame) { ble.send(["t": "set", "k": "frame", "v": $0]) }
            if !ble.far { toggle("Phát Wi-Fi để chép tệp", s.wifi) { ble.send(["t": "set", "k": "wifi", "v": $0]) } }
        }
        .novaCard()
    }

    private func look(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Giao diện").font(.headline).foregroundColor(Nova.text)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 10)], spacing: 10) {
                ForEach(s.ths.filter { $0.count == 3 }, id: \.self) { t in
                    Button { ble.send(["t": "theme", "name": t[0]]) } label: {
                        VStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 10).fill(NovaColors.color(t[1])).frame(height: 44)
                                .overlay(Circle().fill(NovaColors.color(t[2])).frame(width: 20, height: 20))
                                .overlay(RoundedRectangle(cornerRadius: 10).stroke(t[0] == s.th ? Nova.accent : Nova.dim.opacity(0.3), lineWidth: t[0] == s.th ? 3 : 1))
                            Text(t[0]).font(.footnote.weight(t[0] == s.th ? .bold : .regular)).foregroundColor(Nova.text).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(t[0] == s.th ? .isSelected : [])
                }
            }
            Divider()
            ColorPicker("Màu nền", selection: $background, supportsOpacity: false).frame(minHeight: 44)
            ColorPicker("Màu nhấn", selection: $accent, supportsOpacity: false).frame(minHeight: 44)
            NovaButton("Dùng màu tự chọn", symbol: "paintpalette") { ble.send(NovaColors.command(background: background, accent: accent)) }
            Divider()
            HStack {
                VStack(alignment: .leading) {
                    Text("Hình nền")
                    Text(s.wall.isEmpty ? "Không dùng" : s.wall).font(.footnote).foregroundColor(Nova.dim).lineLimit(1)
                }
                Spacer()
                if !s.wall.isEmpty { Button("Bỏ") { ble.send(["t": "wall", "name": ""]) }.frame(minWidth: 44, minHeight: 44) }
                Button("Chọn ảnh") { picking = "photos" }.frame(minHeight: 44)
            }
        }
        .foregroundColor(Nova.text)
        .novaCard()
    }

    private func homeTiles(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ô trên màn hình chính").font(.headline).foregroundColor(Nova.text)
            ForEach(Self.tiles.filter { ($0.0 != 9 || s.cam?.ok == true) && ($0.0 != 10 || s.house != nil) }, id: \.0) { i, name in
                toggle(name, s.hide >> i & 1 == 0) { on in
                    let hide = on ? s.hide & ~(1 << i) : s.hide | 1 << i
                    ble.state?.hide = hide
                    ble.send(["t": "tiles", "hide": hide])
                }
            }
        }
        .novaCard()
    }

    private func openPage(_ s: NovaState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mở trang trên máy").font(.headline).foregroundColor(Nova.text)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                ForEach(Self.pages + (s.cam == nil ? [] : Self.newPages.filter { $0.0 != "camera" || s.cam?.ok == true }) + (s.house == nil ? [] : [("house", "Nhà", "house")]) + (s.ph.seek == nil ? [] : [("media", "Nhạc iPhone", "music.note.list")]), id: \.0) { p in
                    Button { ble.send(["t": "page", "p": p.0]) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: p.2).font(.title3).foregroundColor(s.page == p.0 ? Nova.onAccent : Nova.accent)
                            Text(p.1).font(.caption).foregroundColor(s.page == p.0 ? Nova.onAccent : Nova.text).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 64)
                        .background(s.page == p.0 ? Nova.accent : Nova.soft, in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .novaCard()
    }

    private var sendNote: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Gửi lời nhắn lên màn").font(.headline).foregroundColor(Nova.text)
            TextField("Nội dung", text: $note)
                .foregroundColor(Nova.text)
                .padding(.horizontal, 12)
                .frame(minHeight: 48)
                .background(Nova.soft, in: RoundedRectangle(cornerRadius: 12))
            NovaButton("Gửi", symbol: "paperplane.fill") {
                var text = note.trimmingCharacters(in: .whitespacesAndNewlines)
                while text.utf8.count > 240 { text.removeLast() }
                guard !text.isEmpty else { return }
                ble.send(["t": "note", "title": "", "body": text])
                note = ""
            }
        }
        .novaCard()
    }
}

/// Đăng nhập máy chủ nhà cho máy. Tên và mật khẩu gửi qua Bluetooth đã mã hóa, app không lưu lại.
private struct NovaHouse: View {
    @ObservedObject var ble: NovaBLE
    var s: NovaState
    @State private var url = ""
    @State private var name = ""
    @State private var pass = ""
    @State private var code = ""
    @State private var show = false

    private var ready: Bool {
        !trim(url).isEmpty && !trim(name).isEmpty && !pass.isEmpty && s.house?.st != 1
    }
    private func trim(_ t: String) -> String { t.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var login: String { trim(name).precomposedStringWithCanonicalMapping }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Máy chủ nhà").font(.headline).foregroundColor(Nova.text)
            if let h = s.house {
                if h.st == 2 {
                    Text("Máy đã đăng nhập bằng tài khoản \(h.u). Mở ô Nhà trên màn để điều khiển.").foregroundColor(Nova.dim)
                    if !h.err.isEmpty { Text(h.err).font(.subheadline.weight(.semibold)).foregroundColor(Nova.text) }
                    HStack {
                        Button("Mở trang Nhà") { ble.send(["t": "page", "p": "house"]) }.frame(minHeight: 44)
                        Spacer()
                        Button("Đăng xuất") { ble.send(["t": "house", "a": "logout"]) }.frame(minHeight: 44)
                    }
                } else { form(h) }
            } else {
                Text("Máy đang chạy Nova OS \(s.v). Mục này cần từ bản 0.6 trở lên.").foregroundColor(Nova.dim)
            }
        }
        .novaCard()
        .onAppear {
            if url.isEmpty { url = s.house?.url ?? "" }
            if name.isEmpty { name = s.house?.u ?? "" }
        }
        .onChange(of: s.house?.st) { st in
            guard st == 2 else { return }
            // Đăng nhập luôn cho app để điều khiển từ xa. Mã 6 số chỉ dùng được một lần nên trường hợp đó phải đăng nhập riêng.
            if !ble.signedIn, !pass.isEmpty, code.isEmpty {
                let (u, n, p) = (url, login, pass)
                Task { try? await ble.farLogin(u, n, p, "") }
            }
            pass = ""
            code = ""
            show = false
        }
    }

    @ViewBuilder private func form(_ h: NovaState.House) -> some View {
        Text("Dùng đúng tên ở app SmartWatch, tab Nhà, Cài đặt. Tên có dấu thì gõ đủ dấu.").font(.subheadline).foregroundColor(Nova.dim)
        if let n = s.net, n.st != 3 {
            Text("Máy chưa nối Wi-Fi. Mở ô Wi-Fi trên màn của máy để nối trước.").font(.subheadline.weight(.semibold)).foregroundColor(Nova.text)
        }
        box { TextField("Địa chỉ máy chủ", text: $url).keyboardType(.URL).textContentType(.URL) }
        box { TextField("Tên đăng nhập", text: $name).textContentType(.username) }
        box {
            HStack {
                Group {
                    if show { TextField("Mật khẩu", text: $pass) } else { SecureField("Mật khẩu", text: $pass).textContentType(.password) }
                }
                Button { show.toggle() } label: {
                    Image(systemName: show ? "eye.slash" : "eye").foregroundColor(Nova.accent).frame(width: 44, height: 44)
                }
                .accessibilityLabel(show ? "Ẩn mật khẩu" : "Hiện mật khẩu")
            }
        }
        if h.code { box { TextField("Mã 6 số", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) } }
        if h.st == 1 {
            HStack(spacing: 10) { ProgressView(); Text("Đang đăng nhập…").foregroundColor(Nova.dim) }.frame(minHeight: 50)
        } else {
            if !h.err.isEmpty { Text(h.err).font(.subheadline.weight(.semibold)).foregroundColor(Nova.text) }
            NovaButton("Đăng nhập", symbol: "house") {
                ble.send(["t": "house", "a": "login", "url": trim(url), "name": login,
                          "pass": pass, "code": trim(code)])
            }
            .disabled(!ready)
            .opacity(ready ? 1 : 0.5)
        }
    }

    private func box<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .autocapitalization(.none)
            .disableAutocorrection(true)
            .foregroundColor(Nova.text)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .background(Nova.soft, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Đăng nhập máy chủ nhà cho chính app, để điều khiển máy khi ở xa.
private struct NovaSignIn: View {
    @ObservedObject var ble: NovaBLE
    @State var url: String
    @State var name: String
    @State private var pass = ""
    @State private var code = ""
    @State private var needCode = false
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Địa chỉ máy chủ, https://…", text: $url).keyboardType(.URL).textContentType(.URL)
                    TextField("Tên đăng nhập", text: $name).textContentType(.username)
                    SecureField("Mật khẩu", text: $pass).textContentType(.password)
                    if needCode { TextField("Mã 6 số", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode) }
                } footer: {
                    Text("Dùng cùng tài khoản mà máy Nova OS đang đăng nhập, hoặc tài khoản chủ nhà.")
                }
                .autocapitalization(.none)
                .disableAutocorrection(true)
                if let e = error { Text(e).font(.subheadline.weight(.semibold)) }
                Button(busy ? "Đang đăng nhập…" : "Đăng nhập") { go() }
                    .disabled(busy || url.isEmpty || name.isEmpty || pass.isEmpty)
            }
            .navigationTitle("Điều khiển từ xa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Đóng") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }

    private func go() {
        busy = true
        error = nil
        Task { @MainActor in
            do {
                try await ble.farLogin(url, name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping, pass,
                                       code.trimmingCharacters(in: .whitespaces))
                pass = ""
                dismiss()
                if ble.state == nil { ble.farStart() }
            } catch {
                let e = error as? NovaFarError
                if e?.needCode == true { needCode = true }
                self.error = e?.text ?? "Không đăng nhập được."
            }
            busy = false
        }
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
                            .foregroundColor(Nova.dim).multilineTextAlignment(.center).padding(32)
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
                        .font(.footnote).foregroundColor(Nova.dim)
                } else {
                    Text("Ảnh bị hỏng.").foregroundColor(Nova.dim).frame(maxHeight: .infinity)
                }
                if let e = error { Text(e).font(.subheadline).foregroundColor(.red).multilineTextAlignment(.center) }
                if saved { Label("Đã lưu vào ứng dụng Ảnh", systemImage: "checkmark.circle.fill").foregroundColor(Nova.text).frame(minHeight: 48) } else {
                    NovaButton("Lưu vào Ảnh", symbol: "square.and.arrow.down") { save() }
                }
            }
            .padding(16)
            .background(Nova.page.ignoresSafeArea())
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
