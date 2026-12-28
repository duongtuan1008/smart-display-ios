import SwiftUI

/// Màu của phần nhà thông minh, có bản sáng và bản tối.
enum Nha {
    private static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        func ui(_ v: UInt32) -> UIColor {
            UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        }
        return Color(UIColor { $0.userInterfaceStyle == .dark ? ui(dark) : ui(light) })
    }

    static let blue = pair(0x0B5CFF, 0x4C8BFF)
    static let deep = pair(0x0B4FE0, 0x1238A0)
    static let page = pair(0xF1F5FE, 0x0B1220)
    static let card = pair(0xFFFFFF, 0x172136)
    static let soft = pair(0xE3EBFC, 0x243150)
    static let text = pair(0x101828, 0xF2F5FB)
    static let dim = pair(0x5B6780, 0xA3AFC7)
    static let green = pair(0x0C8A43, 0x4ADE80)
    static let orange = pair(0xB85C00, 0xFFB454)
    /// Vàng đèn, chỉ dùng cho hình, không dùng cho chữ.
    static let amber = pair(0xF59E0B, 0xFFB454)
    static let red = pair(0xD92D20, 0xFF7A70)
    /// Nút chính luôn đủ đậm để chữ trắng đọc rõ ở cả hai giao diện.
    static let button = Color(red: 0.043, green: 0.36, blue: 1)
    static let header = LinearGradient(colors: [button, deep], startPoint: .top, endPoint: .bottom)

    static let darkKey = "nha.dark"
    static let hideWatchKey = "nha.hideWatch"
}

private struct NhaScheme: ViewModifier {
    @AppStorage(Nha.darkKey) private var dark = false
    func body(content: Content) -> some View {
        content.preferredColorScheme(dark ? .dark : .light).accentColor(Nha.blue).tint(Nha.blue)
    }
}

extension View {
    /// Sáng hay tối theo công tắc trong tab Cài đặt.
    func nhaScheme() -> some View { modifier(NhaScheme()) }

    func nhaCard(_ padding: CGFloat = 16) -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(Nha.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: Color.black.opacity(0.06), radius: 8, y: 3)
    }
}

/// Đầu trang màu xanh có nút quay lại.
struct NhaHeader: View {
    var title: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack {
            Text(title).font(.headline)
            HStack {
                Button { dismiss() } label: { Image(systemName: "arrow.left").font(.headline).frame(width: 44, height: 44) }
                    .accessibilityLabel("Quay lại")
                Spacer()
            }
        }
        .foregroundColor(.white)
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .background(Nha.button.ignoresSafeArea(edges: .top))
    }
}

/// Dãy nút chọn một, kiểu viên thuốc.
struct NhaSegments: View {
    var titles: [String]
    @Binding var index: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(titles.indices, id: \.self) { i in
                Button { index = i } label: {
                    Text(titles[i])
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .foregroundColor(i == index ? .white : Nha.dim)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .background(i == index ? Nha.button : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == index ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Nha.soft, in: Capsule())
    }
}

/// Biểu tượng nhà có sóng WiFi, tự vẽ vì hình nhà có sẵn của hệ thống có cửa che mất sóng.
struct NhaLogo: View {
    var size: CGFloat

    private var house: Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * size, y: y * size) }
        var g = Path()
        g.move(to: p(0.04, 0.48))
        g.addLine(to: p(0.5, 0.08))
        g.addLine(to: p(0.96, 0.48))
        g.move(to: p(0.17, 0.4))
        g.addLine(to: p(0.17, 0.94))
        g.addLine(to: p(0.83, 0.94))
        g.addLine(to: p(0.83, 0.4))
        g.move(to: p(0.72, 0.24))
        g.addLine(to: p(0.72, 0.1))
        g.addLine(to: p(0.84, 0.1))
        g.addLine(to: p(0.84, 0.36))
        return g
    }

    var body: some View {
        ZStack {
            house.stroke(style: StrokeStyle(lineWidth: size * 0.065, lineCap: .round, lineJoin: .round))
            Image(systemName: "wifi").font(.system(size: size * 0.36, weight: .semibold)).offset(y: size * 0.14)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct NhaField: View {
    var title: String
    var symbol: String
    @Binding var text: String
    var secure = false
    var keyboard = UIKeyboardType.default
    var content: UITextContentType?
    @State private var show = false

    init(_ title: String, _ symbol: String, _ text: Binding<String>, secure: Bool = false, keyboard: UIKeyboardType = .default, content: UITextContentType? = nil) {
        self.title = title
        self.symbol = symbol
        _text = text
        self.secure = secure
        self.keyboard = keyboard
        self.content = content
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundColor(Nha.blue).frame(width: 22).accessibilityHidden(true)
            Group {
                if secure && !show { SecureField(title, text: $text) } else { TextField(title, text: $text) }
            }
            .foregroundColor(Nha.text)
            .textContentType(content)
            .keyboardType(keyboard)
            .textInputAutocapitalization(.never)
            .disableAutocorrection(true)
            if secure {
                Button { show.toggle() } label: {
                    Image(systemName: show ? "eye.slash" : "eye").foregroundColor(Nha.dim).frame(width: 44, height: 44)
                }
                .accessibilityLabel(show ? "Ẩn mật khẩu" : "Hiện mật khẩu")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, secure ? 4 : 16)
        .frame(minHeight: 52)
        .background(Nha.card, in: Capsule())
        .overlay(Capsule().stroke(Nha.dim.opacity(0.35), lineWidth: 1))
    }
}

/// Nút chính: hiện vòng quay và khóa nút trong lúc chờ.
struct NhaButton: View {
    var title: String
    var symbol: String?
    var action: () async -> Void
    @State private var busy = false

    init(_ title: String, symbol: String? = nil, action: @escaping () async -> Void) {
        self.title = title
        self.symbol = symbol
        self.action = action
    }

    var body: some View {
        Button {
            busy = true
            Task { await action(); busy = false }
        } label: {
            ZStack {
                HStack(spacing: 8) {
                    if let s = symbol { Image(systemName: s) }
                    Text(title)
                }
                .font(.headline)
                .opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(.white) }
            }
            .foregroundColor(.white)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(Nha.button, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}

struct NhaErrorText: View {
    var text: String?
    init(_ text: String?) { self.text = text }
    var body: some View {
        if let text = text { Text(text).font(.subheadline.weight(.semibold)).foregroundColor(Nha.red) }
    }
}

/// Vẫn vuốt từ mép trái để quay lại được khi ẩn thanh tiêu đề của hệ thống.
extension UINavigationController: UIGestureRecognizerDelegate {
    override open func viewDidLoad() {
        super.viewDidLoad()
        interactivePopGestureRecognizer?.delegate = self
    }

    public func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool { viewControllers.count > 1 }
}
