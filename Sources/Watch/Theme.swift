import SwiftUI

/// Giao diện kiểu công nghệ (HUD neon) cho phần đồng hồ.
enum Tech {
    static let cyan = Color(red: 0.0, green: 0.90, blue: 1.0)
    static let violet = Color(red: 0.49, green: 0.30, blue: 1.0)
    static let lime = Color(red: 0.35, green: 1.0, blue: 0.62)
    static let glass = Color(red: 0.05, green: 0.09, blue: 0.16).opacity(0.78)
    static let line = Color(red: 0.3, green: 0.8, blue: 1.0)
    static let accent = LinearGradient(colors: [cyan, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
    static func mono(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Nền: navy đậm, lưới mảnh và quầng sáng.
struct TechBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.02, green: 0.05, blue: 0.11), .black],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [Tech.cyan.opacity(0.18), .clear], center: .topTrailing, startRadius: 10, endRadius: 420)
            RadialGradient(colors: [Tech.violet.opacity(0.16), .clear], center: .bottomLeading, startRadius: 10, endRadius: 460)
            GeometryReader { geo in
                Path { p in
                    let step: CGFloat = 28
                    var x: CGFloat = 0
                    while x < geo.size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: geo.size.height)); x += step }
                    var y: CGFloat = 0
                    while y < geo.size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: geo.size.width, y: y)); y += step }
                }
                .stroke(Tech.line.opacity(0.05), lineWidth: 0.5)
            }
        }
        .ignoresSafeArea()
    }
}

/// Khung kính có viền gradient phát sáng nhẹ.
struct GlassPanel: ViewModifier {
    var radius: CGFloat = 20
    var glow: Color = Tech.cyan
    func body(content: Content) -> some View {
        content
            .background(Tech.glass, in: RoundedRectangle(cornerRadius: radius))
            .overlay(
                RoundedRectangle(cornerRadius: radius)
                    .stroke(LinearGradient(colors: [glow.opacity(0.55), Tech.violet.opacity(0.15), glow.opacity(0.05)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
            )
            .shadow(color: glow.opacity(0.10), radius: 12)
    }
}

extension View {
    func glassPanel(radius: CGFloat = 20, glow: Color = Tech.cyan) -> some View {
        modifier(GlassPanel(radius: radius, glow: glow))
    }
}

/// Nhãn nhỏ chữ in hoa kiểu HUD.
struct HUDChip: View {
    var text: String
    var symbol: String
    var color: Color = Tech.cyan
    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text(text.uppercased()).font(Tech.mono(9, .bold))
        }
        .foregroundColor(color)
        .padding(.horizontal, 7).padding(.vertical, 4)
        .background(color.opacity(0.12), in: Capsule())
        .overlay(Capsule().stroke(color.opacity(0.35), lineWidth: 0.5))
    }
}

/// Vòng radar quanh mặt đồng hồ: quay khi đang tìm hoặc đang nối.
struct RadarRing: View {
    var spinning: Bool
    var connected: Bool
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !spinning)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            ZStack {
                Circle().stroke(Tech.line.opacity(0.15), lineWidth: 1)
                Circle()
                    .trim(from: 0, to: connected ? 1 : 0.28)
                    .stroke(Tech.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(spinning ? t * 160 : -90))
                Circle()
                    .trim(from: 0, to: 0.12)
                    .stroke(Tech.cyan.opacity(0.6), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .padding(8)
                    .rotationEffect(.degrees(spinning ? -t * 220 : 90))
                ForEach(0..<12) { i in
                    Rectangle().fill(Tech.line.opacity(i % 3 == 0 ? 0.5 : 0.2))
                        .frame(width: 1.5, height: i % 3 == 0 ? 6 : 3)
                        .offset(y: -38)
                        .rotationEffect(.degrees(Double(i) * 30))
                }
            }
        }
    }
}
