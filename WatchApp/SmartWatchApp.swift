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
            WatchView()
                .preferredColorScheme(.dark)
                .accentColor(.accentCyan)
        }
    }
}
