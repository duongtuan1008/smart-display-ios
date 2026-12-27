import SwiftUI

extension Color {
    static let accentCyan = Color(red: 0.21, green: 0.84, blue: 0.95)
    static let panel = Color(red: 0.055, green: 0.10, blue: 0.15)
    static let backdrop = Color(red: 0.012, green: 0.027, blue: 0.043)
}

/// App riêng cho đồng hồ SmartWatch ESP32-S3, chạy được từ iOS 15 (chỉ dùng Bluetooth).
@main
struct SmartWatchApp: App {
    var body: some Scene {
        WindowGroup {
            WatchTabs()
        }
    }
}

/// Trang chủ, Thống kê, Thông báo, Đồng hồ, Cài đặt. Chưa đăng nhập nhà thì chỉ có Nhà và Đồng hồ.
struct WatchTabs: View {
    @StateObject private var store = NhaStore()
    @AppStorage(Nha.darkKey) private var dark = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var pair: NhaPair?
    @State private var adding = false
    @State private var tab = WatchTabs.firstTab

    private static let watchTab = 3
    /// Bản chụp ảnh tự động (-demo) mở thẳng phần đồng hồ, trừ khi đang chụp phần nhà.
    private static var firstTab: Int {
        let p = ProcessInfo.processInfo
        return p.arguments.contains("-demo") && p.environment["NHA_PAGE"] == nil ? watchTab : 0
    }

    var body: some View {
        TabView(selection: $tab) {
            if store.phase == .ready {
                NhaHomeView(store: store, tab: $tab) { adding = true }.tabItem { Label("Trang chủ", systemImage: "house.fill") }.tag(0)
                NhaStatsView(store: store).tabItem { Label("Thống kê", systemImage: "chart.bar.fill") }.tag(1)
                NhaNoticesView(store: store).tabItem { Label("Thông báo", systemImage: "bell.fill") }.badge(store.unread).tag(2)
            } else {
                NhaGate(store: store, pairWaiting: pair != nil).tabItem { Label("Nhà", systemImage: "house.fill") }.tag(0)
            }
            WatchView().tabItem { Label("Đồng hồ", systemImage: "applewatch") }.tag(Self.watchTab)
            if store.phase == .ready {
                NhaSettingsView(store: store) { adding = true }.tabItem { Label("Cài đặt", systemImage: "gearshape.fill") }.tag(4)
            }
        }
        .accentColor(tab == Self.watchTab ? Tech.cyan : Nha.blue)
        .preferredColorScheme(tab == Self.watchTab || dark ? .dark : .light)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            #if DEBUG
            await demo()
            #endif
            if store.phase != .setup && store.phase != .login { await store.open() }
            await store.poll()
        }
        .onChange(of: store.phase) { p in
            if p != .ready {
                adding = false
                if tab != Self.watchTab { tab = 0 }
            }
        }
        .alert("Nhà", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: { Text(store.message ?? "") }
        .sheet(isPresented: $adding) { NhaAddView(store: store, pair: nil) }
        .background(
            // Link ghép mở từ app Camera hoặc Safari, chờ chủ nhà xác nhận.
            Color.clear.sheet(isPresented: Binding(get: { pair != nil && store.phase == .ready }, set: { if !$0 { pair = nil } })) {
                NhaAddView(store: store, pair: pair)
            }
        )
        .onOpenURL { url in
            guard let p = NhaPair(url.absoluteString) else { return }
            pair = p
            tab = 0
        }
    }

    #if DEBUG
    /// Chỉ có trong bản Debug: máy ảo tự đăng nhập để chụp ảnh giao diện khi kiểm thử.
    private func demo() async {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["NHA_URL"], store.phase == .address, let page = env["NHA_PAGE"], page != "welcome" else { return }
        UserDefaults.standard.set(page == "dark", forKey: Nha.darkKey)
        try? await store.connect(url)
        if page == "login" { return }
        if store.phase == .login {
            try? await store.signIn("login", ["name": env["NHA_USER"] ?? "", "password": env["NHA_PASS"] ?? ""])
        }
        switch page {
        case "stats": tab = 1
        case "notices": tab = 2
        case "settings", "people", "devices": tab = 4
        case "add": adding = true
        default: break
        }
    }
    #endif
}
