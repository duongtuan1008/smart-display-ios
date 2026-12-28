import SwiftUI

struct NhaSettingsView: View {
    @ObservedObject var store: NhaStore
    var openWatch: () -> Void
    var add: () -> Void
    @AppStorage(Nha.darkKey) private var dark = false
    @AppStorage(Nha.hideWatchKey) private var hideWatch = false
    @State private var page: Page?
    @State private var askOut = false

    private enum Page: String, Identifiable { case account, devices, people, log, guide; var id: String { rawValue } }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    Button { page = .account } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "person.crop.circle.fill").font(.system(size: 52)).foregroundColor(Nha.blue)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(store.me?.name ?? "").font(.title3.bold()).foregroundColor(Nha.text)
                                Text(store.me?.roleName ?? "").foregroundColor(Nha.dim)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundColor(Nha.dim)
                        }
                        .nhaCard()
                    }
                    .buttonStyle(.plain)
                    VStack(spacing: 0) {
                        if store.me?.isOwner == true {
                            row("Thêm thiết bị", "plus.circle.fill", action: add)
                            row("Quản lý thiết bị", "square.grid.2x2.fill") { page = .devices }
                            row("Mọi người và quyền", "person.2.fill") { page = .people }
                            row("Lịch sử hoạt động", "clock.fill") { page = .log }
                        }
                        row("Đồng hồ S3", "applewatch", action: openWatch)
                        if hideWatch { row("Hiện lại đồng hồ ở Trang chủ", "eye.fill") { hideWatch = false } }
                        row("Mật khẩu và xác thực 2 bước", "lock.fill") { page = .account }
                        Toggle(isOn: $dark) { label("Giao diện tối", dark ? "moon.fill" : "sun.max.fill") }
                            .tint(Nha.blue).frame(minHeight: 54)
                        Divider()
                        row("Hướng dẫn kết nối", "questionmark.circle.fill") { page = .guide }
                        Button { askOut = true } label: {
                            Label("Đăng xuất", systemImage: "rectangle.portrait.and.arrow.right").foregroundColor(Nha.red)
                                .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .nhaCard()
                    Text("Máy chủ: \(store.addressText)").font(.footnote).foregroundColor(Nha.dim).textSelection(.enabled)
                }
                .padding(16)
            }
            .background(Nha.page.ignoresSafeArea())
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .sheet(item: $page) { p in
            switch p {
            case .account: NhaAccountView(store: store)
            case .devices: NhaEspListView(store: store)
            case .people: NhaPeopleView(store: store)
            case .log: NhaLogSheet(store: store)
            case .guide: NhaGuideView()
            }
        }
        .confirmationDialog("Đăng xuất khỏi máy này?", isPresented: $askOut, titleVisibility: .visible) {
            Button("Đăng xuất", role: .destructive) { Task { await store.signOut() } }
            Button("Hủy", role: .cancel) {}
        }
        #if DEBUG
        .onAppear {
            let name = ProcessInfo.processInfo.environment["NHA_PAGE"] ?? ""
            if let p = Page(rawValue: name == "esp" ? "devices" : name) { page = p }
        }
        #endif
    }

    private func label(_ title: String, _ symbol: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).foregroundColor(Nha.blue).frame(width: 24).accessibilityHidden(true)
            Text(title).foregroundColor(Nha.text)
        }
    }

    private func row(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack {
                    label(title, symbol)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundColor(Nha.dim)
                }
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Divider()
        }
    }
}

private struct NhaLogSheet: View {
    @ObservedObject var store: NhaStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            NhaLogView(store: store).navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
    }
}

struct NhaGuideView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationView {
            List {
                Section("1. Nối máy chủ") {
                    Text("Bật Raspberry Pi. Khi ở nhà, nhập địa chỉ dạng 192.168.1.20:8080. Muốn xem cả khi ở ngoài thì nhập địa chỉ https://….ts.net của máy chủ.")
                }
                Section("2. Liên kết mạch ESP") {
                    Text("Cắm nguồn cho mạch, đứng gần rồi vào Thêm thiết bị, Bluetooth. Đếm số lần đèn nháy để xác nhận đúng mạch, sau đó chọn WiFi nhà.")
                    Text("Mạch tự báo nó có đèn, quạt, khóa, cảm biến hay camera. Bạn giữ lại chức năng nào thì chức năng đó hiện trong app.")
                }
                Section("3. Chia sẻ cho người nhà") {
                    Text("Vào Cài đặt, Mọi người và quyền. Tạo tài khoản rồi chọn từng thiết bị họ được xem hoặc điều khiển.")
                }
                Section("Không thấy mạch") {
                    Text("Mạch mới chờ ghép trong 10 phút sau khi cắm nguồn. Mạch đã dùng rồi: giữ nút BOOT 8 giây để cài lại, riêng ESP32-CAM thì rút, cắm nguồn 5 lần liên tiếp.")
                }
            }
            .navigationTitle("Hướng dẫn kết nối")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Xong") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
    }
}
