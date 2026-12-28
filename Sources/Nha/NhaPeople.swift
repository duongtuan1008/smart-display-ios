import SwiftUI

private let durations: [(Int, String)] = [(4, "4 giờ"), (24, "1 ngày"), (72, "3 ngày"), (168, "7 ngày"), (720, "30 ngày")]

func nhaTime(_ t: Double) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "vi_VN")
    f.dateFormat = "HH:mm dd/MM"
    return f.string(from: Date(timeIntervalSince1970: t))
}

/// Trang của chủ nhà: ai được xem hoặc điều khiển thiết bị nào.
struct NhaPeopleView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.dismiss) private var dismiss
    @State private var users: [NhaUser] = []
    @State private var adding = false

    private struct Users: Decodable { var users: [NhaUser] }

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(users) { u in
                        if u.isOwner {
                            line(u)
                        } else {
                            NavigationLink { NhaPersonView(store: store, user: u, reload: load) } label: { line(u) }
                        }
                    }
                } footer: { Text("Bấm vào một người để chọn thiết bị họ được thấy.") }
                Section {
                    Button { adding = true } label: { Label("Thêm người", systemImage: "person.badge.plus") }
                    NavigationLink { NhaLogView(store: store) } label: { Label("Nhật ký", systemImage: "list.bullet.rectangle") }
                }
            }
            .navigationTitle("Mọi người")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
            .sheet(isPresented: $adding) { NhaAddPersonView(store: store, done: load) }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .task { await load() }
    }

    private func line(_ u: NhaUser) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(u.name).font(.headline)
            Text(detail(u)).font(.footnote).foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func detail(_ u: NhaUser) -> String {
        if u.isOwner { return "Chủ nhà · thấy và điều khiển tất cả" }
        var s = "\(u.roleName) · \(u.grants?.count ?? 0) thiết bị"
        if let e = u.expires { s += (e < Date().timeIntervalSince1970 ? " · đã hết hạn " : " · đến ") + nhaTime(e) }
        if u.disabled == true { s += " · đang khóa" }
        return s
    }

    private func load() async {
        do {
            let r: Users? = try await store.api?.get("users")
            users = r?.users ?? []
        } catch { await store.handle(error) }
    }
}

struct NhaPersonView: View {
    @ObservedObject var store: NhaStore
    var user: NhaUser
    var reload: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var levels: [Int: String] = [:]
    @State private var password = ""
    @State private var askDelete = false

    var body: some View {
        List {
            Section("Quyền theo thiết bị") {
                ForEach(store.devices) { d in
                    Picker(selection: Binding(get: { level(d) }, set: { set(d, $0) })) {
                        Text("Không thấy").tag("none")
                        Text("Chỉ xem").tag("view")
                        if d.canSwitch { Text("Điều khiển").tag("control") }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(d.name)
                            Text(d.room).font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
            }
            if user.role == "guest" {
                Section("Đặt lại thời hạn, tính từ bây giờ") {
                    ForEach(durations, id: \.0) { h, title in
                        Button(title) { run("users/\(user.id)", ["hours": h]) }
                    }
                }
            }
            Section("Đặt lại mật khẩu") {
                SecureField("Mật khẩu mới, ít nhất 10 ký tự", text: $password).textContentType(.newPassword)
                Button("Đặt lại và đăng xuất người này") { run("users/\(user.id)", ["password": password]) }.disabled(password.count < 10)
            }
            Section {
                Button(user.disabled == true ? "Mở lại tài khoản" : "Khóa tài khoản ngay") {
                    run("users/\(user.id)", ["disabled": user.disabled != true])
                }
                Button("Xóa tài khoản", role: .destructive) { askDelete = true }
            }
        }
        .navigationTitle(user.name)
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Xóa tài khoản \(user.name)?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Xóa", role: .destructive) { run("users/\(user.id)/delete", [:]) }
            Button("Hủy", role: .cancel) {}
        }
    }

    private func level(_ d: NhaDevice) -> String {
        if let l = levels[d.id] { return l }
        guard let control = user.grants?[String(d.id)] else { return "none" }
        return control && d.canSwitch ? "control" : "view"
    }

    private func set(_ d: NhaDevice, _ value: String) {
        let old = level(d)
        levels[d.id] = value
        Task {
            if await store.send("users/\(user.id)/grant", ["device": d.id, "level": value]) { await reload() }
            else { levels[d.id] = old }
        }
    }

    private func run(_ path: String, _ body: [String: Any]) {
        Task {
            if await store.send(path, body) { await reload(); dismiss() }
        }
    }
}

struct NhaAddPersonView: View {
    @ObservedObject var store: NhaStore
    var done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var password = ""
    @State private var role = "member"
    @State private var hours = 24
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Tên đăng nhập", text: $name).textInputAutocapitalization(.never).disableAutocorrection(true)
                    SecureField("Mật khẩu, ít nhất 10 ký tự", text: $password).textContentType(.newPassword)
                }
                Section {
                    Picker("Vai trò", selection: $role) {
                        Text("Người nhà").tag("member")
                        Text("Khách").tag("guest")
                    }
                    .pickerStyle(.segmented)
                    if role == "guest" {
                        Picker("Thời hạn", selection: $hours) { ForEach(durations, id: \.0) { Text($0.1).tag($0.0) } }
                    }
                } footer: { Text("Người mới chưa thấy thiết bị nào cho tới khi bạn cấp quyền.") }
                NhaErrorText(error)
            }
            .navigationTitle("Thêm người")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) { Button("Thêm") { add() } }
            }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
    }

    private func add() {
        Task {
            do {
                _ = try await store.api?.raw("users", ["name": name, "password": password, "role": role, "hours": hours])
                await done()
                dismiss()
            } catch let e { error = e.localizedDescription }
        }
    }
}

struct NhaLogView: View {
    @ObservedObject var store: NhaStore
    @State private var lines: [NhaLogLine] = []
    private struct Log: Decodable { var log: [NhaLogLine] }

    var body: some View {
        List(lines) { l in
            HStack(alignment: .firstTextBaseline) {
                Text("**\(l.who)** \(l.what)")
                Spacer()
                Text(nhaTime(l.at)).font(.footnote).foregroundColor(.secondary)
            }
        }
        .navigationTitle("Nhật ký")
        .task {
            do {
                let r: Log? = try await store.api?.get("log")
                lines = r?.log ?? []
            } catch { await store.handle(error) }
        }
    }
}

/// Lịch sử bật, tắt, đổi chế độ của một thiết bị. Mở sẵn thì tự cập nhật.
struct NhaDeviceLogView: View {
    @ObservedObject var store: NhaStore
    var device: NhaDevice
    @Environment(\.dismiss) private var dismiss
    @State private var lines: [NhaEvent] = []
    @State private var note = "Đang tải…"
    private struct Log: Decodable { var log: [NhaEvent] }

    var body: some View {
        NavigationView {
            List {
                if lines.isEmpty { Text(note).foregroundColor(.secondary) }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, e in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Circle().fill(e.on ? Nha.green : Nha.dim).frame(width: 9, height: 9).accessibilityHidden(true)
                        Text("**\(e.who)** \(device.describe(e))")
                        Spacer()
                        Text(nhaTime(e.at)).font(.footnote).foregroundColor(.secondary)
                    }
                }
            }
            .navigationTitle(device.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .task {
            while !Task.isCancelled {
                do {
                    let r: Log? = try await store.api?.get("devices/\(device.id)/log")
                    lines = r?.log ?? []
                    note = "Chưa có lần bật tắt nào."
                } catch let e {
                    note = (e as? NhaError)?.status == 404 ? "Máy chủ trên Raspberry Pi là bản cũ. Cập nhật máy chủ để xem lịch sử." : e.localizedDescription
                }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }
}

/// Hỏi rồi ẩn hoặc gỡ hẳn một thiết bị khỏi app.
private struct NhaRemoveDialog: ViewModifier {
    @ObservedObject var store: NhaStore
    @Binding var device: NhaDevice?

    func body(content: Content) -> some View {
        content.confirmationDialog("Xóa \(device?.name ?? "") khỏi màn hình?", isPresented: Binding(get: { device != nil }, set: { if !$0 { device = nil } }),
                                   titleVisibility: .visible, presenting: device) { d in
            if d.esp {
                Button("Chỉ ẩn khỏi màn hình") { run("devices/\(d.id)/show", ["on": false]) }
                Button((d.mates ?? 1) > 1 ? "Gỡ hẳn cả mạch (\(d.mates ?? 1) thiết bị)" : "Gỡ hẳn thiết bị", role: .destructive) {
                    run("devices/\(d.id)/delete", ["board": true])
                }
            } else {
                Button("Xóa thiết bị", role: .destructive) { run("devices/\(d.id)/delete", [:]) }
            }
            Button("Hủy", role: .cancel) {}
        } message: { d in
            Text(d.esp ? "Thiết bị đã ẩn thì hiện lại được trong Cài đặt, Quản lý thiết bị. Gỡ hẳn thì xóa cả lịch sử và quyền đã cấp, muốn dùng lại phải ghép lại từ đầu."
                 : "Quyền đã cấp cho thiết bị này cũng bị xóa.")
        }
    }

    private func run(_ path: String, _ body: [String: Any]) {
        Task {
            await store.send(path, body)
            try? await store.loadDevices()
        }
    }
}

extension View {
    func nhaRemove(_ device: Binding<NhaDevice?>, _ store: NhaStore) -> some View { modifier(NhaRemoveDialog(store: store, device: device)) }

    /// Nút dấu trừ ở góc khi đang sửa màn hình.
    func nhaMinus(_ show: Bool, _ name: String, _ action: @escaping () -> Void) -> some View {
        overlay(alignment: .topLeading) {
            if show {
                Button(action: action) {
                    Image(systemName: "minus.circle.fill").font(.title2).symbolRenderingMode(.palette).foregroundStyle(.white, Nha.red)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Xóa \(name) khỏi màn hình")
            }
        }
    }
}

struct NhaAccountView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.dismiss) private var dismiss
    @State private var old = ""
    @State private var new = ""
    @State private var secret: Secret?
    @State private var code = ""
    @State private var password = ""
    @State private var note: String?

    private struct Secret: Decodable { var secret: String; var link: String }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    HStack { Text(store.me?.name ?? ""); Spacer(); Text(store.me?.roleName ?? "").foregroundColor(.secondary) }
                    HStack { Text("Máy chủ"); Spacer(); Text(store.addressText).foregroundColor(.secondary) }
                    if let e = store.me?.expires { HStack { Text("Hết hạn"); Spacer(); Text(nhaTime(e)).foregroundColor(.secondary) } }
                }
                if let note = note { Text(note).font(.subheadline.weight(.semibold)) }
                twoStep
                Section("Đổi mật khẩu") {
                    SecureField("Mật khẩu hiện tại", text: $old).textContentType(.password)
                    SecureField("Mật khẩu mới, ít nhất 10 ký tự", text: $new).textContentType(.newPassword)
                    Button("Đổi mật khẩu") {
                        run("me/password", ["old": old, "password": new], "Đã đổi. Các máy khác đã bị đăng xuất.") { old = ""; new = "" }
                    }
                    .disabled(old.isEmpty || new.count < 10)
                }
                Section { Button("Đăng xuất", role: .destructive) { Task { await store.signOut(); dismiss() } } }
            }
            .navigationTitle("Tài khoản")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
    }

    @ViewBuilder private var twoStep: some View {
        Section {
            if store.me?.totp == true {
                SecureField("Mật khẩu", text: $password).textContentType(.password)
                Button("Tắt xác thực 2 bước", role: .destructive) {
                    run("me/totp", ["off": true, "password": password], "Đã tắt xác thực 2 bước.") { password = ""; secret = nil }
                }
            } else if let s = secret {
                if let link = URL(string: s.link) { Link("Thêm vào Mật khẩu của iPhone", destination: link) }
                Text(s.secret).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                TextField("Mã 6 số", text: $code).keyboardType(.numberPad)
                SecureField("Mật khẩu", text: $password).textContentType(.password)
                Button("Bật") {
                    run("me/totp", ["secret": s.secret, "code": code, "password": password], "Đã bật xác thực 2 bước.") { password = ""; code = ""; secret = nil }
                }
            } else {
                Button("Bật xác thực 2 bước") {
                    Task {
                        do { secret = try await store.api?.get("me/totp/new", [:]) } catch let e { note = e.localizedDescription }
                    }
                }
            }
        } header: { Text("Xác thực 2 bước") } footer: {
            Text(store.me?.totp == true ? "Đang bật. Mỗi lần đăng nhập cần thêm mã 6 số."
                 : secret != nil ? "Mở liên kết, hoặc nhập khóa trên vào Google Authenticator." : "Hãy bật trước khi cho phép xem từ ngoài nhà.")
        }
    }

    private func run(_ path: String, _ body: [String: Any], _ ok: String, _ then: @escaping () -> Void) {
        Task {
            do {
                _ = try await store.api?.raw(path, body)
                then()
                note = ok
                await store.open()
            } catch let e { note = e.localizedDescription }
        }
    }
}
