import SwiftUI

/// Chưa đăng nhập: màn hình chào, nối máy chủ, đăng nhập.
struct NhaGate: View {
    @ObservedObject var store: NhaStore
    var pairWaiting: Bool
    var openNova: () -> Void
    var openWatch: () -> Void
    @State private var started = ProcessInfo.processInfo.environment["NHA_PAGE"] == "login"
    @State private var guide = false

    var body: some View {
        Group {
            if !started && (store.phase == .address || store.phase == .login) {
                welcome
            } else {
                ScrollView {
                    VStack(spacing: 18) {
                        NhaLogo(size: 84).foregroundColor(Nha.blue).padding(.top, 36)
                        content
                        Button(action: openWatch) { Label("Dùng đồng hồ", systemImage: "applewatch").frame(minHeight: 44) }
                        Button(action: openNova) { Label("Điều khiển Nova OS", systemImage: "display").frame(minHeight: 44) }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
                }
                .background(Nha.page.ignoresSafeArea())
            }
        }
        .sheet(isPresented: $guide) { NhaGuideView() }
    }

    private var welcome: some View {
        VStack(spacing: 14) {
            NhaLogo(size: 104).padding(.top, 48)
            Text("IoT Smart Home").font(.largeTitle.bold())
            Text("Cuộc sống thông minh hơn\nbắt đầu từ đây").font(.body).multilineTextAlignment(.center)
            Spacer()
            Button { started = true } label: {
                Text(store.phase == .login ? "Đăng nhập" : "Bắt đầu").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Nha.button, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
            }
            Button { guide = true } label: {
                Text("Xem hướng dẫn").font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color.white.opacity(0.2), in: Capsule())
            }
            Button(action: openWatch) { Label("Dùng đồng hồ", systemImage: "applewatch").font(.headline).frame(minHeight: 44) }
            Button(action: openNova) { Label("Điều khiển Nova OS", systemImage: "display").font(.headline).frame(minHeight: 44) }
        }
        .buttonStyle(.plain)
        .foregroundColor(.white)
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Image("NhaChao").resizable().scaledToFill().ignoresSafeArea().accessibilityHidden(true))
    }

    @ViewBuilder private var content: some View {
        if pairWaiting {
            Label("Nối máy chủ và đăng nhập để thêm mạch ESP vừa mở.", systemImage: "cpu").foregroundColor(Nha.text).nhaCard()
        }
        switch store.phase {
        case .address: NhaAddressForm(store: store) { guide = true }
        case .setup: NhaLoginForm(store: store, setup: true)
        case .login: NhaLoginForm(store: store, setup: false)
        case .offline(let text):
            Text("Không nối được").font(.title.bold()).foregroundColor(Nha.text)
            Text(text + " Kiểm tra máy chủ đang bật. Nếu bạn đang ở ngoài, hãy dùng địa chỉ https:// thay cho địa chỉ trong nhà.")
                .foregroundColor(Nha.dim).multilineTextAlignment(.center)
            NhaButton("Thử lại") { await store.open() }
            Button("Đổi địa chỉ máy chủ") { store.changeAddress() }.frame(minHeight: 44)
        case .loading, .ready: ProgressView("Đang nối máy chủ nhà…").padding(.top, 40)
        }
    }
}

struct NhaAddressForm: View {
    @ObservedObject var store: NhaStore
    var guide: () -> Void
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Text("Nối máy chủ nhà").font(.title.bold()).foregroundColor(Nha.text)
            Text("Nhập địa chỉ hiện trên Raspberry Pi. Địa chỉ https:// dùng được cả khi ở ngoài.")
                .foregroundColor(Nha.dim).multilineTextAlignment(.center)
            NhaField("https://… hoặc 192.168.1.20:8080", "network", $text, keyboard: .URL)
            NhaErrorText(error)
            NhaButton("Nối") {
                do { try await store.connect(text); error = nil } catch let e { error = e.localizedDescription }
            }
            Button("Hướng dẫn kết nối", action: guide).frame(minHeight: 44)
        }
        .onAppear { text = store.addressText }
    }
}

struct NhaLoginForm: View {
    @ObservedObject var store: NhaStore
    var setup: Bool
    @State private var name = ""
    @State private var password = ""
    @State private var code = ""
    @State private var askCode = false
    @State private var error: String?
    @State private var forgot = false

    var body: some View {
        VStack(spacing: 16) {
            Text(setup ? "Tạo tài khoản chủ nhà" : "Đăng nhập").font(.title.bold()).foregroundColor(Nha.text)
            Text(setup ? "Mã cài đặt nằm trên cửa sổ máy chủ." : "Chào mừng trở lại!").foregroundColor(Nha.dim)
            if setup { NhaField("Mã cài đặt", "number", $code, keyboard: .numberPad) }
            NhaField("Tên đăng nhập", "person.fill", $name, content: .username)
            NhaField(setup ? "Mật khẩu, ít nhất 10 ký tự" : "Mật khẩu", "lock.fill", $password, secure: true, content: setup ? .newPassword : .password)
            if askCode { NhaField("Mã 6 số", "key.fill", $code, keyboard: .numberPad, content: .oneTimeCode) }
            if !setup {
                HStack {
                    Spacer()
                    Button("Quên mật khẩu?") { forgot = true }.font(.subheadline).frame(minHeight: 44)
                }
            }
            NhaErrorText(error)
            NhaButton(setup ? "Tạo tài khoản" : "Đăng nhập") {
                do {
                    try await store.signIn(setup ? "setup" : "login", ["name": name, "password": password, "code": code])
                } catch let e {
                    if (e as? NhaError)?.needCode == true { askCode = true }
                    error = e.localizedDescription
                }
            }
            if !setup {
                Text("Chưa có tài khoản? Nhờ chủ nhà tạo cho bạn.").font(.subheadline).foregroundColor(Nha.dim)
            }
            Button("Đổi địa chỉ máy chủ") { store.changeAddress() }.font(.subheadline).frame(minHeight: 44)
        }
        .alert("Quên mật khẩu", isPresented: $forgot) {
            Button("Đóng", role: .cancel) {}
        } message: { Text("Nhờ chủ nhà mở Cài đặt, Mọi người và quyền, chọn tên bạn rồi đặt lại mật khẩu.") }
    }
}

// MARK: - Trang chủ

struct NhaHomeView: View {
    @ObservedObject var store: NhaStore
    @Binding var tab: Int
    /// Đang mở trang đồng hồ che phía trước.
    var hidden: Bool
    var openWatch: () -> Void
    var add: () -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var fullscreen: NhaDevice?
    @State private var control = ["control", "screen"].contains(ProcessInfo.processInfo.environment["NHA_PAGE"])
    @State private var editing = ProcessInfo.processInfo.environment["NHA_PAGE"] == "edit"
    @State private var remove: NhaDevice?
    @AppStorage(Nha.hideWatchKey) private var hideWatch = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    NhaStatusCard(store: store)
                    if store.serverVersion < 2 && store.me?.isOwner == true {
                        Label("Máy chủ trên Raspberry Pi là bản cũ. Cập nhật để có thống kê, thông báo và chỉnh mức.", systemImage: "arrow.down.circle.fill")
                            .font(.subheadline).foregroundColor(Nha.orange).nhaCard()
                    }
                    content
                }
                .padding(16)
                .background(alignment: .top) { Nha.header.frame(height: 70) }
            }
            .background(Nha.page.ignoresSafeArea())
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .navigationBarHidden(true)
            .background(NavigationLink(isActive: $control) { NhaControlView(store: store) } label: { EmptyView() }.hidden())
        }
        .navigationViewStyle(.stack)
        .fullScreenCover(item: $fullscreen) { NhaFullscreen(device: $0, store: store) }
        .nhaRemove($remove, store)
        #if DEBUG
        .task {
            if ProcessInfo.processInfo.environment["NHA_PAGE"] == "camera" { fullscreen = store.devices.first { $0.kind == "camera" } }
        }
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.fill").font(.system(size: 40)).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Xin chào,").font(.subheadline)
                Text(store.me?.name ?? "").font(.headline).lineLimit(1)
            }
            Spacer()
            Button { tab = 2 } label: {
                Image(systemName: "bell.fill").font(.title3).frame(width: 44, height: 44)
                    .overlay(alignment: .topTrailing) {
                        if store.unread > 0 {
                            Text(store.unread > 99 ? "99+" : "\(store.unread)").font(.caption2.bold())
                                .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
                                .background(Color(red: 0.85, green: 0.12, blue: 0.1), in: Capsule())
                        }
                    }
            }
            .accessibilityLabel("Thông báo, \(store.unread) chưa đọc")
        }
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Nha.button.ignoresSafeArea(edges: .top))
    }

    @ViewBuilder private var content: some View {
        let sensors = store.devices.filter { $0.kind == "sensor" }
        let switches = store.devices.filter { $0.canSwitch }
        let cameras = store.devices.filter { $0.kind == "camera" }
        if store.devices.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("Chưa có thiết bị nào").font(.headline).foregroundColor(Nha.text)
                Text(store.me?.isOwner == true ? "Liên kết mạch ESP đầu tiên. App tự nhận mạch có chức năng gì." : "Nhờ chủ nhà cấp quyền cho bạn.")
                    .foregroundColor(Nha.dim)
                if store.me?.isOwner == true { NhaButton("Thêm thiết bị", symbol: "plus") { add() } }
            }
            .nhaCard()
        }
        if !sensors.isEmpty {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(sensors) { d in
                    Button { tab = 1 } label: { NhaSensorTile(device: d) }.buttonStyle(.plain)
                        .nhaMinus(editing, d.name) { remove = d }
                }
            }
        }
        HStack {
            Text("Thiết bị của bạn").font(.title3.bold()).foregroundColor(Nha.text)
            Spacer()
            if store.me?.isOwner == true {
                Button(editing ? "Xong" : "Sửa") { withAnimation { editing.toggle() } }
                    .font(.subheadline.weight(editing ? .semibold : .regular)).frame(minWidth: 44, minHeight: 44)
            }
            if !switches.isEmpty && !editing {
                Button { control = true } label: {
                    HStack(spacing: 4) { Text("Xem tất cả"); Image(systemName: "chevron.right").font(.caption.bold()) }
                        .font(.subheadline).frame(minHeight: 44)
                }
            }
        }
        .padding(.bottom, -10)
        LazyVGrid(columns: columns, spacing: 12) {
            if !hideWatch {
                NhaWatchTile(open: openWatch).nhaMinus(editing, "Đồng hồ S3") { withAnimation { hideWatch = true } }
            }
            ForEach(editing ? switches[...] : switches.prefix(7)) { d in
                NhaSwitchTile(device: d, store: store) { control = true }.nhaMinus(editing, d.name) { remove = d }
            }
        }
        if !cameras.isEmpty {
            Label("Camera an ninh", systemImage: "camera.fill").font(.title3.bold()).foregroundColor(Nha.text)
            ForEach(cameras) { d in
                // Khi mở toàn màn hình thì dừng hình nhỏ để đỡ tốn 4G.
                NhaCameraCard(device: d, store: store, paused: hidden || fullscreen != nil || scenePhase != .active) { fullscreen = d }
                    .nhaMinus(editing, d.name) { remove = d }
            }
        }
        if store.me?.isOwner == true && !store.devices.isEmpty {
            Button(action: add) {
                Label("Thêm thiết bị", systemImage: "plus").font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                    .background(Nha.soft, in: Capsule())
            }
        }
    }
}

struct NhaStatusCard: View {
    @ObservedObject var store: NhaStore

    private func problems(_ lost: Int, _ high: [NhaDevice]) -> String {
        var out: [String] = []
        if !high.isEmpty { out.append(high.map(\.name).joined(separator: ", ") + " vượt ngưỡng") }
        if lost > 0 { out.append("\(lost) thiết bị mất kết nối") }
        return out.joined(separator: " · ")
    }

    var body: some View {
        let lost = store.devices.filter(\.lost).count
        let high = store.devices.filter(\.outOfRange)
        let good = lost == 0 && high.isEmpty
        HStack(spacing: 14) {
            Image(systemName: good ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                .font(.system(size: 38)).foregroundColor(good ? Nha.green : Nha.orange).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(good ? "Hệ thống hoạt động tốt" : "Cần chú ý").font(.headline).foregroundColor(Nha.text)
                Text(good ? "Tất cả thiết bị đều bình thường" : problems(lost, high))
                    .font(.subheadline).foregroundColor(Nha.dim)
            }
        }
        .nhaCard()
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).fill((good ? Nha.green : Nha.orange).opacity(0.1)).allowsHitTesting(false))
    }
}

struct NhaSensorTile: View {
    var device: NhaDevice

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: device.icon.symbol).font(.system(size: 28)).foregroundColor(device.icon.color).frame(height: 34)
            Text(device.online ? device.state : "--").font(.title3.bold())
                .foregroundColor(device.outOfRange ? Nha.red : Nha.text).lineLimit(1).minimumScaleFactor(0.6)
            Text(device.name).font(.subheadline).foregroundColor(Nha.dim).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .nhaCard(12)
        .accessibilityElement(children: .combine)
    }
}

struct NhaSwitchTile: View {
    var device: NhaDevice
    @ObservedObject var store: NhaStore
    var open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(spacing: 6) {
                Image(systemName: device.icon.symbol).font(.system(size: 28))
                    .foregroundColor(device.online && device.isOn ? device.icon.color : Nha.dim).frame(height: 34)
                Text(device.name).font(.subheadline.weight(.semibold)).foregroundColor(Nha.text).lineLimit(1).minimumScaleFactor(0.8)
                Text(device.stateText).font(.footnote).foregroundColor(device.online && device.isOn ? Nha.green : Nha.dim)
            }
            .frame(maxWidth: .infinity)
            .nhaCard(12)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            // Khóa cửa thì chỉ mở trong trang điều khiển, vì cần hỏi lại.
            if device.kind == "switch" && device.control && device.online {
                Button { Task { await store.toggle(device) } } label: {
                    Image(systemName: "power").font(.subheadline.bold())
                        .foregroundColor(device.isOn ? .white : Nha.dim)
                        .frame(width: 32, height: 32).background(device.isOn ? Nha.button : Nha.soft, in: Circle())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel((device.isOn ? "Tắt " : "Bật ") + device.name)
            }
        }
    }
}

/// Đồng hồ S3 nối thẳng với iPhone qua Bluetooth, nên trạng thái lấy từ Bluetooth chứ không từ máy chủ.
struct NhaWatchTile: View {
    var open: () -> Void
    @ObservedObject private var ble = WatchBLE.shared

    var body: some View {
        let on = ble.state == .connected
        Button(action: open) {
            VStack(spacing: 6) {
                Image(systemName: "applewatch").font(.system(size: 28)).foregroundColor(on ? Nha.blue : Nha.dim).frame(height: 34)
                Text(on && !ble.watchName.isEmpty ? ble.watchName : "Đồng hồ S3")
                    .font(.subheadline.weight(.semibold)).foregroundColor(Nha.text).lineLimit(1).minimumScaleFactor(0.8)
                Text(on ? "Đã nối Bluetooth" : ble.state == .off ? "Bluetooth đang tắt" : ble.state == .idle ? "Chưa nối" : "Đang tìm…")
                    .font(.footnote).foregroundColor(on ? Nha.green : Nha.dim)
            }
            .frame(maxWidth: .infinity)
            .nhaCard(12)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Điều khiển

struct NhaControlView: View {
    @ObservedObject var store: NhaStore
    @State private var unlock: NhaDevice?
    @State private var remove: NhaDevice?
    @State private var history: NhaDevice?
    @State private var setup: NhaDevice?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ForEach(store.devices.filter { $0.canSwitch }) { d in
                    NhaControlCard(device: d, store: store, askUnlock: { unlock = d }, askRemove: { remove = d }, showLog: { history = d }, showSetup: { setup = d })
                }
            }
            .padding(16)
        }
        .background(Nha.page.ignoresSafeArea())
        .safeAreaInset(edge: .top, spacing: 0) { NhaHeader(title: "Điều khiển thiết bị") }
        .navigationBarHidden(true)
        .nhaRemove($remove, store)
        .sheet(item: $history) { NhaDeviceLogView(store: store, device: $0) }
        .background(NavigationLink(isActive: Binding(get: { setup != nil }, set: { if !$0 { setup = nil } })) {
            if let d = setup { NhaScreenView(device: d, store: store) }
        } label: { EmptyView() }.hidden())
        #if DEBUG
        .task {
            guard ProcessInfo.processInfo.environment["NHA_PAGE"] == "screen" else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            setup = store.devices.first { $0.setup == true }
        }
        #endif
        .confirmationDialog("Mở \(unlock?.name ?? "")?", isPresented: Binding(get: { unlock != nil }, set: { if !$0 { unlock = nil } }), titleVisibility: .visible) {
            Button("Mở khóa", role: .destructive) {
                if let d = unlock { Task { await store.toggle(d) } }
            }
            Button("Hủy", role: .cancel) {}
        }
    }
}

struct NhaControlCard: View {
    var device: NhaDevice
    @ObservedObject var store: NhaStore
    var askUnlock: () -> Void
    var askRemove: () -> Void
    var showLog: () -> Void
    var showSetup: () -> Void
    @State private var level = 100.0
    @State private var sliding = false
    @State private var busy = false

    private var live: Bool { device.online && device.control }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: device.icon.symbol).font(.system(size: 34))
                    .foregroundColor(device.isOn && device.online ? device.icon.color : Nha.dim).frame(width: 48)
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.name).font(.headline).foregroundColor(Nha.text)
                    if !device.room.isEmpty { Text(device.room).font(.footnote).foregroundColor(Nha.dim) }
                    HStack(spacing: 6) {
                        Circle().fill(device.online && device.isOn ? Nha.green : Nha.dim).frame(width: 9, height: 9)
                        Text(device.stateText + (device.control ? "" : " · chỉ xem")).font(.subheadline)
                            .foregroundColor(device.online && device.isOn ? Nha.green : Nha.dim)
                    }
                }
                Spacer()
                Menu {
                    Button(action: showLog) { Label("Lịch sử bật tắt", systemImage: "clock") }
                    if store.me?.isOwner == true {
                        Button(role: .destructive, action: askRemove) { Label("Xóa khỏi màn hình", systemImage: "trash") }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3).foregroundColor(Nha.dim).frame(width: 36, height: 44)
                }
                .accessibilityLabel("Thêm lựa chọn cho \(device.name)")
            }
            controls.disabled(!live).opacity(live ? 1 : 0.6)
            if device.setup == true && live {
                Button(action: showSetup) {
                    Label("Ảnh, bố cục, vị trí", systemImage: "slider.horizontal.3").font(.headline)
                        .foregroundColor(Nha.blue).frame(maxWidth: .infinity, minHeight: 48).background(Nha.soft, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            Button(action: showLog) {
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                    Text(device.last.map { "\(nhaTime($0.at)) · \($0.who) \(device.describe($0))" } ?? "Lịch sử bật tắt").lineLimit(1).minimumScaleFactor(0.8)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption)
                }
                .font(.footnote).foregroundColor(Nha.dim).frame(minHeight: 36).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .nhaCard()
    }

    @ViewBuilder private var controls: some View {
        VStack(spacing: 16) {
            if device.kind == "lock" {
                NhaButton(device.isOn ? "Mở khóa" : "Khóa cửa", symbol: device.isOn ? "lock.open.fill" : "lock.fill") {
                    if device.isOn { askUnlock() } else { await store.toggle(device) }
                }
            } else {
                Button {
                    busy = true
                    Task { await store.toggle(device); busy = false }
                } label: {
                    ZStack {
                        Circle().fill(device.isOn ? Nha.button : Nha.soft)
                        if busy { ProgressView().tint(device.isOn ? .white : Nha.dim) }
                        else { Image(systemName: "power").font(.system(size: 34, weight: .semibold)).foregroundColor(device.isOn ? .white : Nha.dim) }
                    }
                    .frame(width: 84, height: 84)
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel((device.isOn ? "Tắt " : "Bật ") + device.name)
                if let now = device.level { adjust(now) }
            }
        }
    }

    @ViewBuilder private func adjust(_ now: Int) -> some View {
        if let n = device.steps, n > 1 {
            let current = device.isOn ? max(1, Int((Double(now * n) / 100).rounded())) : 0
            let names = device.stepNames(n)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: min(n, 4)), spacing: 8) {
                ForEach(1..<(n + 1), id: \.self) { i in
                    Button {
                        Task { await store.setLevel(device, Int((Double(100 * i) / Double(n)).rounded())) }
                    } label: {
                        Text(names[i - 1])
                            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundColor(i == current ? .white : Nha.text)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(i == current ? Nha.button : Nha.soft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(i == current ? .isSelected : [])
                }
            }
        } else {
            HStack(spacing: 12) {
                Image(systemName: "sun.min").foregroundColor(Nha.dim).accessibilityHidden(true)
                Slider(value: $level, in: 1...100, step: 1) { editing in
                    sliding = editing
                    if !editing { Task { await store.setLevel(device, Int(level)) } }
                }
                .tint(Nha.blue)
                .accessibilityLabel("Mức của \(device.name)")
                Text("\(Int(level))%").font(.subheadline.monospacedDigit()).foregroundColor(Nha.dim).frame(width: 46, alignment: .trailing)
            }
            .onAppear { level = Double(max(1, now)) }
            .onChange(of: now) { v in if !sliding { level = Double(max(1, v)) } }
        }
    }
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
                        Text(device.name).font(.headline).foregroundColor(Nha.text)
                        Text(device.room + (device.sim ? " · giả lập" : "")).font(.footnote).foregroundColor(Nha.dim)
                    }
                    Spacer()
                    Circle().fill(device.online ? Nha.green : Nha.dim).frame(width: 8, height: 8)
                    Text(device.online ? "Trực tuyến" : device.stateText).font(.footnote).foregroundColor(device.online ? Nha.green : Nha.dim)
                }
                .padding(14)
            }
            .background(Nha.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: Color.black.opacity(0.06), radius: 8, y: 3)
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
                .foregroundColor(Color.white.opacity(0.75))
                .padding()
            }
        }
        .overlay(alignment: .topLeading) {
            if cam.image != nil {
                Text(cam.late ? "Camera chậm, đang chờ hình mới" : cam.fps > 0 ? "Trực tiếp · \(cam.fps) hình/giây" : "Trực tiếp")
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
