import SwiftUI

/// App riêng điều khiển máy Nova OS qua Bluetooth, chạy từ iOS 15.
@main
struct NovaApp: App {
    var body: some Scene {
        WindowGroup { NovaView().accentColor(Nova.accent).tint(Nova.accent) }
    }
}

/// Màu của app, sáng hay tối theo iPhone.
enum Nova {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }

    static let page = pair(0xF1F4F3, 0x0E1318)
    static let card = pair(0xFFFFFF, 0x192127)
    static let soft = pair(0xDDEBE5, 0x24332F)
    static let text = pair(0x101A17, 0xF0F5F3)
    static let dim = pair(0x52635D, 0x9DB0A9)
    static let accent = pair(0x0C7F58, 0x3ECF9B)
    static let onAccent = pair(0xFFFFFF, 0x07231A)
}

extension View {
    func novaCard() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Nova.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct NovaButton: View {
    var title: String
    var symbol: String
    var action: () -> Void

    init(_ title: String, symbol: String, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundColor(Nova.onAccent)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(Nova.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
