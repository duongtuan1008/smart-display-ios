import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: DisplayStore

    var body: some View {
        Screen {
            ConnectedOnly {
                ScrollView {
                    VStack(spacing: 18) {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            ClockDial(date: context.date, weather: store.weather)
                        }
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: 340)
                        .padding(.top, 8)

                        HStack(spacing: 12) {
                            StatusTile(title: "Nhiệt độ", value: store.weather?.temperature.map { String(format: "%.1f°", $0) } ?? "--",
                                       symbol: "thermometer")
                            StatusTile(title: "Độ ẩm", value: store.weather?.humidity.map { String(format: "%.0f%%", $0) } ?? "--",
                                       symbol: "drop.fill")
                        }
                        StatusTile(title: "WiFi của mạch",
                                   value: store.wifi?.connected == true ? (store.wifi?.ssid ?? "") : "Chưa vào WiFi nhà",
                                   symbol: store.wifi?.connected == true ? "wifi" : "wifi.slash")
                        StatusTile(title: "Chế độ ngủ", value: sleepText, symbol: "moon.zzz")
                    }
                    .padding()
                }
                .refreshable { await store.refresh() }
            }
            .background(Color.backdrop)
            .navigationTitle("Smart Display")
            .toolbar {
                // iOS 15 không kéo xuống để làm mới được ở màn hình này.
                Button { Task { await store.refresh() } } label: { Label("Làm mới", systemImage: "arrow.clockwise") }
                    .disabled(store.connection != .connected)
            }
        }
    }

    private var sleepText: String {
        guard let sleep = store.sleep, sleep.enabled else { return "Đang tắt" }
        return "Sau \(sleep.timeoutMinutes) phút" + (sleep.clock ? ", chỉ hiện giờ" : ", tắt màn hình")
    }
}

struct StatusTile: View {
    var title: String
    var value: String
    var symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Color.accentCyan).frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color.panel, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// Mặt đồng hồ giống giao diện trên mạch.
struct ClockDial: View {
    var date: Date
    var weather: Weather?

    var body: some View {
        let parts = Calendar.current.dateComponents([.hour, .second], from: date)
        let second = parts.second ?? 0
        let hour = parts.hour ?? 12
        let look = WeatherLook(code: weather?.code ?? -1, night: hour >= 19 || hour < 6)
        GeometryReader { area in
            let side = min(area.size.width, area.size.height)
            ZStack {
                Canvas { context, size in
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    for tick in 0..<60 {
                        let angle = Double(tick) * .pi / 30 - .pi / 2
                        let major = tick % 5 == 0
                        let inner = side * (tick == second ? 0.40 : major ? 0.425 : 0.44)
                        var line = Path()
                        line.move(to: CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner))
                        line.addLine(to: CGPoint(x: center.x + cos(angle) * side * 0.475, y: center.y + sin(angle) * side * 0.475))
                        let color: Color = tick == second ? .white : tick < second ? .accentCyan : Color.white.opacity(0.18)
                        context.stroke(line, with: .color(color), lineWidth: major ? 4 : 2.5)
                    }
                    let ring = CGRect(x: center.x - side * 0.36, y: center.y - side * 0.36, width: side * 0.72, height: side * 0.72)
                    context.stroke(Path(ellipseIn: ring), with: .color(.white.opacity(0.15)), lineWidth: 1)
                }
                VStack(spacing: side * 0.015) {
                    Image(systemName: look.symbol).font(.system(size: side * 0.11)).symbolRenderingMode(.multicolor)
                    Text(date, format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(Locale(identifier: "vi_VN")))
                        .font(.system(size: side * 0.2, weight: .bold, design: .rounded))
                        .monospacedDigit()
                    Text(date.formatted(.dateTime.weekday(.wide).day().month().locale(Locale(identifier: "vi_VN"))))
                        .font(.system(size: side * 0.05, weight: .medium))
                        .foregroundStyle(Color.accentCyan)
                    Text(look.text).font(.system(size: side * 0.045)).foregroundStyle(.secondary)
                }
                .frame(width: side * 0.68)
            }
            .frame(width: area.size.width, height: area.size.height)
        }
    }
}
