import SwiftUI

/// Tab "Nhà": camera trực tiếp, thiết bị và phân quyền, đi qua máy chủ nhà.
struct NhaView: View {
    /// Link ghép mạch ESP vừa mở từ Camera hoặc Safari, chờ chủ nhà xác nhận.
    @Binding var pair: NhaPair?
    @StateObject private var store = NhaStore()
    @Environment(\.scenePhase) private var scenePhase
    @State private var fullscreen: NhaDevice?
    @State private var unlock: NhaDevice?
    @State private var showAccount = false
    @State private var showPeople = false
    @State private var showAdd = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) { content }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
            }
            .background(TechBackground())
            .navigationTitle("Nhà")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if store.phase == .ready {
                        if store.me?.isOwner == true {
                            Button { showAdd = true } label: { Image(systemName: "cpu") }.accessibilityLabel("Mạch ESP")
                            Button { showPeople = true } label: { Image(systemName: "person.2.fill") }.accessibilityLabel("Mọi người và quyền")
                        }
                        Button { showAccount = true } label: { Image(systemName: "person.crop.circle") }.accessibilityLabel("Tài khoản")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            #if DEBUG
            await demoLogin()
            #endif
            if store.phase != .setup && store.phase != .login { await store.open() }
            await store.poll()
        }
        .alert("Nhà", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: { Text(store.message ?? "") }
        .confirmationDialog("Mở \(unlock?.name ?? "")?", isPresented: Binding(get: { unlock != nil }, set: { if !$0 { unlock = nil } }), titleVisibility: .visible) {
            Button("Mở khóa", role: .destructive) {
                if let d = unlock { Task { await store.toggle(d) } }
            }
            Button("Hủy", role: .cancel) {}
        }
        .fullScreenCover(item: $fullscreen) { NhaFullscreen(device: $0, store: store) }
        .sheet(isPresented: $showAccount) { NhaAccountView(store: store) }
        .sheet(isPresented: $showPeople) { NhaPeopleView(store: store) }
        .sheet(isPresented: $showAdd) { NhaEspListView(store: store) }
        .sheet(isPresented: Binding(get: { pair != nil && store.phase == .ready }, set: { if !$0 { pair = nil } })) {
            if let p = pair { NhaPairView(store: store, pair: p) }
        }
        .onChange(of: store.phase) { p in
            if p != .ready { fullscreen = nil; showAccount = false; showPeople = false; showAdd = false }
        }
    }

    @ViewBuilder private var content: some View {
        if pair != nil && store.phase != .ready {
            Label("Nối máy chủ và đăng nhập để thêm mạch ESP vừa mở.", systemImage: "cpu").nhaCard()
        }
        switch store.phase {
        case .address: NhaAddressCard(store: store)
        case .loading: ProgressView("Đang nối máy chủ nhà…").frame(maxWidth: .infinity).padding(.top, 80)
        case .setup: NhaLoginCard(store: store, setup: true)
        case .login: NhaLoginCard(store: store, setup: false)
        case .offline(let text):
            VStack(alignment: .leading, spacing: 12) {
                Label("Không nối được", systemImage: "wifi.exclamationmark").font(.headline)
                Text(text + " Kiểm tra máy chủ đang bật và iPhone dùng cùng WiFi.").foregroundColor(.secondary)
                NhaButton("Thử lại") { await store.open() }
                Button("Đổi địa chỉ máy chủ") { store.changeAddress() }.frame(minHeight: 44)
            }
            .nhaCard()
        case .ready: home
        }
    }

    @ViewBuilder private var home: some View {
        let cameras = store.devices.filter { $0.kind == "camera" }
        let others = store.devices.filter { $0.kind != "camera" }
        if store.devices.isEmpty && store.me?.isOwner == true {
            VStack(alignment: .leading, spacing: 12) {
                Text("Chưa có thiết bị nào").font(.headline)
                Text("Thêm mạch ESP đầu tiên bằng khóa của mạch.").foregroundColor(.secondary)
                NhaButton("Thêm mạch ESP") { showAdd = true }
            }
            .nhaCard()
        } else if store.devices.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Chưa có thiết bị nào").font(.headline)
                Text("Nhờ chủ nhà cấp quyền cho bạn.").foregroundColor(.secondary)
            }
            .nhaCard()
        }
        ForEach(cameras) { d in
            // Khi mở toàn màn hình thì dừng hình nhỏ để đỡ tốn 4G.
            NhaCameraCard(device: d, store: store, paused: fullscreen != nil || scenePhase != .active) { fullscreen = d }
        }
        if !others.isEmpty {
            VStack(spacing: 0) {
                ForEach(others) { d in
                    row(d)
                    if d.id != others.last?.id { Divider().background(Tech.line.opacity(0.3)) }
                }
            }
            .padding(.horizontal, 16)
            .glassPanel()
        }
    }

    private func row(_ d: NhaDevice) -> some View {
        HStack(spacing: 14) {
            Image(systemName: d.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundColor(d.online && (d.kind == "sensor" || d.isOn) ? Tech.cyan : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(d.name).font(.body.weight(.semibold))
                Text([d.room, d.kind == "sensor" && d.online ? "" : d.stateText, d.control || d.kind == "sensor" ? "" : "chỉ xem"]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.footnote).foregroundColor(.secondary)
            }
            Spacer()
            if d.kind == "sensor" {
                Text(d.online ? d.state : "--").font(.title3.weight(.semibold)).foregroundColor(Tech.cyan)
            } else if d.canSwitch {
                Toggle(d.name, isOn: Binding(get: { d.isOn }, set: { on in
                    if d.kind == "lock" && !on { unlock = d } else { Task { await store.toggle(d) } }
                }))
                .labelsHidden()
                .tint(Tech.cyan)
                .disabled(!d.control || !d.online)
            }
        }
        .frame(minHeight: 62)
    }

    #if DEBUG
    /// Chỉ có trong bản Debug: máy ảo tự đăng nhập để chụp ảnh giao diện khi kiểm thử.
    private func demoLogin() async {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["NHA_URL"], store.phase == .address else { return }
        try? await store.connect(url)
        if store.phase == .login {
            try? await store.signIn("login", ["name": env["NHA_USER"] ?? "", "password": env["NHA_PASS"] ?? ""])
        }
        if env["NHA_PAGE"] == "esp" { showAdd = true }
        if env["NHA_PAGE"] == "people" { showPeople = true }
        if env["NHA_PAGE"] == "camera" { fullscreen = store.devices.first { $0.kind == "camera" } }
    }
    #endif
}

// MARK: - Camera

struct NhaCameraCard: View {
    var device: NhaDevice
    @ObservedObject var store: NhaStore
    var paused: Bool
    var onOpen: () -> Void
    @StateObject private var cam = NhaCamera()
    @State private var visible = false

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 0) {
                NhaPicture(cam: cam).aspectRatio(4 / 3, contentMode: .fit)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).font(.headline)
                        Text(device.room + (device.sim ? " · giả lập" : "")).font(.footnote).foregroundColor(.secondary)
                    }
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right").foregroundColor(Tech.cyan)
                }
                .padding(14)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .glassPanel()
        .accessibilityLabel("Camera \(device.name), mở toàn màn hình")
        .onAppear { visible = true }
        .onDisappear { visible = false }
        .task(id: visible && !paused) {
            if visible && !paused { await cam.run(device.id, store) }
        }
    }
}

struct NhaPicture: View {
    @ObservedObject var cam: NhaCamera

    var body: some View {
        ZStack {
            Color.black
            if let img = cam.image {
                Image(uiImage: img).resizable().scaledToFit()
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "video.slash").font(.title2)
                    Text(cam.note).font(.callout).multilineTextAlignment(.center)
                }
                .foregroundColor(.secondary)
                .padding()
            }
        }
        .overlay(alignment: .topLeading) {
            if cam.image != nil {
                Text(cam.fps > 0 ? "Trực tiếp · \(cam.fps) hình/giây" : "Trực tiếp")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(Color.black.opacity(0.6), in: Capsule())
                    .padding(10)
            }
        }
    }
}

struct NhaFullscreen: View {
    var device: NhaDevice
    @ObservedObject var store: NhaStore
    @StateObject private var cam = NhaCamera()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var turned = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black.ignoresSafeArea()
                NhaPicture(cam: cam)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .frame(width: turned ? geo.size.height : geo.size.width, height: turned ? geo.size.width : geo.size.height)
                    .rotationEffect(.degrees(turned ? 90 : 0))
                    .frame(width: geo.size.width, height: geo.size.height)
                VStack {
                    HStack {
                        control("xmark", "Đóng") { dismiss() }
                        Spacer()
                        Text(device.name).font(.headline).foregroundColor(.white).shadow(radius: 3)
                        Spacer()
                        control("rotate.right", "Xoay ngang") { withAnimation { turned.toggle() } }
                    }
                    Spacer()
                }
                .padding(12)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: scenePhase) {
            if scenePhase == .active { await cam.run(device.id, store) }
        }
    }

    private func control(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.headline).foregroundColor(.white)
                .frame(width: 44, height: 44).background(Color.white.opacity(0.18), in: Circle())
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Nối và đăng nhập

struct NhaAddressCard: View {
    @ObservedObject var store: NhaStore
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Nối máy chủ nhà", systemImage: "house.fill").font(.headline)
            Text("Địa chỉ hiện trên cửa sổ máy chủ khi chạy, trên Raspberry Pi hoặc máy tính.").font(.subheadline).foregroundColor(.secondary)
            NhaField("192.168.1.20:8080", $text, keyboard: .URL)
            NhaErrorText(error)
            NhaButton("Nối") {
                do { try await store.connect(text); error = nil } catch let e { error = e.localizedDescription }
            }
        }
        .nhaCard()
        .onAppear { text = store.addressText }
    }
}

struct NhaLoginCard: View {
    @ObservedObject var store: NhaStore
    var setup: Bool
    @State private var name = ""
    @State private var password = ""
    @State private var code = ""
    @State private var askCode = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(setup ? "Tạo tài khoản chủ nhà" : "Đăng nhập").font(.title3.bold())
            if setup {
                Text("Mã cài đặt nằm trên cửa sổ máy chủ.").font(.subheadline).foregroundColor(.secondary)
                NhaField("Mã cài đặt", $code, keyboard: .numberPad)
            }
            NhaField("Tên đăng nhập", $name, content: .username)
            NhaField(setup ? "Mật khẩu, ít nhất 10 ký tự" : "Mật khẩu", $password, secure: true, content: setup ? .newPassword : .password)
            if askCode { NhaField("Mã 6 số", $code, keyboard: .numberPad, content: .oneTimeCode) }
            NhaErrorText(error)
            NhaButton(setup ? "Tạo tài khoản" : "Đăng nhập") {
                do {
                    try await store.signIn(setup ? "setup" : "login", ["name": name, "password": password, "code": code])
                } catch let e {
                    if (e as? NhaError)?.needCode == true { askCode = true }
                    error = e.localizedDescription
                }
            }
            Button("Đổi địa chỉ máy chủ") { store.changeAddress() }.font(.subheadline).frame(minHeight: 44)
        }
        .nhaCard()
    }
}

// MARK: - Thành phần dùng chung

struct NhaField: View {
    var title: String
    @Binding var text: String
    var secure = false
    var keyboard = UIKeyboardType.default
    var content: UITextContentType?

    init(_ title: String, _ text: Binding<String>, secure: Bool = false, keyboard: UIKeyboardType = .default, content: UITextContentType? = nil) {
        self.title = title
        _text = text
        self.secure = secure
        self.keyboard = keyboard
        self.content = content
    }

    var body: some View {
        Group {
            if secure { SecureField(title, text: $text) } else { TextField(title, text: $text) }
        }
        .textContentType(content)
        .keyboardType(keyboard)
        .textInputAutocapitalization(.never)
        .disableAutocorrection(true)
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Tech.line.opacity(0.35), lineWidth: 1))
    }
}

/// Nút chính: hiện vòng quay và khóa nút trong lúc chờ.
struct NhaButton: View {
    var title: String
    var action: () async -> Void
    @State private var busy = false

    init(_ title: String, action: @escaping () async -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button {
            busy = true
            Task { await action(); busy = false }
        } label: {
            ZStack {
                Text(title).font(.headline).opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(.black) }
            }
            .foregroundColor(.black)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Tech.cyan, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

struct NhaErrorText: View {
    var text: String?
    init(_ text: String?) { self.text = text }
    var body: some View {
        if let text = text {
            Text(text).font(.subheadline.weight(.semibold)).foregroundColor(Color(red: 1, green: 0.52, blue: 0.48))
        }
    }
}

extension View {
    func nhaCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).padding(18).glassPanel()
    }
}
