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

/// Trang chủ, Thống kê, Thông báo, Cài đặt. Đồng hồ là một thiết bị, mở từ Trang chủ hoặc từ màn hình chào.
struct WatchTabs: View {
    @StateObject private var store = NhaStore()
    @AppStorage(Nha.darkKey) private var dark = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var pair: NhaPair?
    @State private var adding = false
    @State private var tab = 0
    /// Bản chụp ảnh tự động (-demo) mở thẳng trang đồng hồ, trừ khi đang chụp phần nhà.
    @State private var showWatch = ProcessInfo.processInfo.arguments.contains("-demo") && ProcessInfo.processInfo.environment["NHA_PAGE"] == nil

    @State private var showNova = ProcessInfo.processInfo.environment["NHA_PAGE"]?.hasPrefix("nova") == true

    var body: some View {
        ZStack {
            Group {
                if store.phase == .ready { tabs } else {
                    NhaGate(store: store, pairWaiting: pair != nil, openNova: { showNova = true }) { showWatch = true }
                }
            }
            .accessibilityHidden(showWatch)
            // Trang đồng hồ luôn được giữ lại phía sau, để đóng trang này thì Bluetooth và chỉ đường vẫn chạy.
            VStack(spacing: 0) {
                HStack {
                    Button { showWatch = false } label: {
                        Label("Trang chủ", systemImage: "chevron.left").font(.headline).frame(minHeight: 44)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                WatchView()
            }
            .background(TechBackground().ignoresSafeArea())
            .accentColor(Tech.cyan)
            .opacity(showWatch ? 1 : 0)
            .allowsHitTesting(showWatch)
            .accessibilityHidden(!showWatch)
        }
        .accentColor(Nha.blue)
        .preferredColorScheme(showWatch || dark ? .dark : .light)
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
                tab = 0
            }
        }
        .alert("Nhà", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("Đóng", role: .cancel) {}
        } message: { Text(store.message ?? "") }
        .fullScreenCover(isPresented: $showNova) { NovaView { showNova = false }.nhaScheme() }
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
            showWatch = false
        }
    }

    private var tabs: some View {
        TabView(selection: $tab) {
            NhaHomeView(store: store, tab: $tab, hidden: showWatch, openWatch: { showWatch = true }) { adding = true }.tabItem { Label("Trang chủ", systemImage: "house.fill") }.tag(0)
            NhaStatsView(store: store).tabItem { Label("Thống kê", systemImage: "chart.bar.fill") }.tag(1)
            NhaNoticesView(store: store).tabItem { Label("Thông báo", systemImage: "bell.fill") }.badge(store.unread).tag(2)
            NovaView().tabItem { Label("Nova", systemImage: "display") }.tag(3)
            NhaSettingsView(store: store, openWatch: { showWatch = true }) { adding = true }.tabItem { Label("Cài đặt", systemImage: "gearshape.fill") }.tag(4)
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
        case "settings", "people", "devices", "esp": tab = 4
        case "add": adding = true
        default: break
        }
    }
    #endif
}
