import SwiftUI

extension Color {
    static let accentCyan = Color(red: 0.21, green: 0.84, blue: 0.95)
    static let panel = Color(red: 0.055, green: 0.10, blue: 0.15)
    static let backdrop = Color(red: 0.012, green: 0.027, blue: 0.043)
}

@main
struct SmartDisplayApp: App {
    @StateObject private var store = DisplayStore()

    init() { clearListBackground() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .tint(.accentCyan)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: DisplayStore
    @Environment(\.scenePhase) private var scenePhase
    /// Mở lại đúng tab dùng lần trước (đồng hồ S3 chỉ cần tab Đồng hồ, không cần WiFi).
    @AppStorage("root.tab") private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            HomeView().tabItem { Label("Màn hình", systemImage: "speedometer") }.tag(0)
            PhotosView().tabItem { Label("Ảnh nền", systemImage: "photo.on.rectangle") }.tag(1)
            GifView().tabItem { Label("GIF", systemImage: "sparkles") }.tag(2)
            WatchView().tabItem { Label("Đồng hồ", systemImage: "applewatch") }.tag(3)
            SettingsView().tabItem { Label("Cài đặt", systemImage: "gearshape") }.tag(4)
        }
        .overlay(alignment: .top) {
            if let busy = store.busy {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(busy).font(.callout)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .padding(.top, 4)
            }
        }
        .alert("Chưa làm được", isPresented: Binding(
            get: { store.errorText != nil },
            set: { if !$0 { store.errorText = nil } }
        )) {
            Button("Đóng", role: .cancel) {}
        } message: {
            Text(store.errorText ?? "")
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            // Mỗi lần gọi, mạch tạm bỏ ảnh nền để lấy RAM, nên khi đã nối thì không hỏi liên tục.
            await store.connect()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if store.connection == .offline, store.busy == nil { await store.connect() }
            }
        }
    }
}

/// Hiện nội dung khi đã nối với mạch, nếu chưa thì hướng dẫn cách nối.
struct ConnectedOnly<Content: View>: View {
    @EnvironmentObject private var store: DisplayStore
    @ViewBuilder var content: Content

    var body: some View {
        switch store.connection {
        case .connected:
            content
        case .searching:
            ProgressView("Đang tìm mạch...")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .offline:
            VStack(spacing: 14) {
                Image(systemName: "wifi.exclamationmark").font(.system(size: 44)).foregroundStyle(Color.accentCyan)
                Text("Chưa thấy mạch").font(.title2.bold())
                Text("Mở Cài đặt iPhone, vào Wi-Fi và chọn \"Smart Display\", mật khẩu 12345678. Nếu mạch đã vào WiFi nhà thì iPhone chỉ cần dùng cùng WiFi đó.")
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                Button("Thử lại") { Task { await store.connect() } }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(.black)
            }
            .padding(28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
