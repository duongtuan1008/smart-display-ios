import SwiftUI

struct NhaSensorStats: Decodable, Identifiable {
    var id: Int
    var name: String
    var room: String
    var value: Double
    var unit: String
    var online: Bool
    /// [giây Unix, trung bình trong khoảng đó]
    var points: [[Double]]
    var low: Double?
    var high: Double?
}

func nhaNumber(_ v: Double) -> String { String(format: abs(v) >= 100 || v == v.rounded() ? "%.0f" : "%.1f", v) }

/// Tab Thống kê: biểu đồ số đo của từng cảm biến.
struct NhaStatsView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var range = 1
    @State private var sensors: [NhaSensorStats]?
    @State private var error: String?
    @State private var limits: NhaDevice?

    private let days = [1, 7, 30]
    private struct Reply: Decodable { var sensors: [NhaSensorStats] }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    NhaSegments(titles: ["24 giờ", "7 ngày", "30 ngày"], index: $range)
                    if let list = sensors {
                        ForEach(list) { s in
                            NhaChartCard(stats: s, days: days[range], device: store.devices.first { $0.id == s.id },
                                         edit: store.me?.isOwner == true ? { limits = store.devices.first { $0.id == s.id } } : nil)
                        }
                        if list.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Chưa có số đo").font(.headline).foregroundColor(Nha.text)
                                Text("Liên kết mạch ESP có cảm biến, biểu đồ sẽ hiện ở đây.").foregroundColor(Nha.dim)
                            }
                            .nhaCard()
                        }
                    } else if error == nil {
                        ProgressView().padding(.top, 60)
                    }
                    NhaErrorText(error)
                }
                .padding(16)
            }
            .background(Nha.page.ignoresSafeArea())
            .navigationTitle("Thống kê dữ liệu")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .sheet(item: $limits) { NhaLimitsView(store: store, device: $0) }
        .task(id: "\(range) \(scenePhase == .active)") {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                do {
                    let r: Reply? = try await store.api?.get("stats/\(days[range])")
                    (sensors, error) = (r?.sensors ?? [], nil)
                } catch let e as NhaError {
                    if Task.isCancelled { return }
                    error = store.serverVersion < 2 ? "Cập nhật máy chủ trên Raspberry Pi để xem thống kê." : e.text
                    await store.handle(e, quiet: true)
                } catch { return }
                try? await Task.sleep(nanoseconds: 60_000_000_000)
            }
        }
    }
}

private struct NhaChartCard: View {
    var stats: NhaSensorStats
    var days: Int
    var device: NhaDevice?
    var edit: (() -> Void)?

    var body: some View {
        let icon = NhaIcon(kind: "sensor", look: "", name: stats.name, unit: stats.unit)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon.symbol).font(.system(size: 30)).foregroundColor(icon.color).frame(width: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stats.name + (stats.unit.isEmpty ? "" : " (\(stats.unit))")).font(.subheadline.weight(.semibold)).foregroundColor(Nha.text)
                    Text(stats.online ? "\(nhaNumber(stats.value)) \(stats.unit)" : "Mất kết nối").font(.title2.bold()).foregroundColor(Nha.text)
                    if stats.online, let first = stats.points.first?.last, stats.points.count > 1 {
                        let d = stats.value - first
                        Text("\(d >= 0 ? "↑ +" : "↓ ")\(nhaNumber(d)) so với đầu kỳ").font(.footnote).foregroundColor(Nha.dim)
                    }
                }
                Spacer()
                if let edit = edit {
                    Button(action: edit) { Image(systemName: "bell.badge").frame(width: 44, height: 44) }
                        .accessibilityLabel("Đặt ngưỡng cảnh báo cho \(stats.name)")
                }
            }
            if stats.points.count > 1 {
                NhaChart(points: stats.points, days: days)
                if let a = stats.low, let b = stats.high {
                    Text("Thấp nhất \(nhaNumber(a)) · Cao nhất \(nhaNumber(b))").font(.footnote).foregroundColor(Nha.dim)
                }
            } else {
                Text("Đang gom số đo, biểu đồ sẽ hiện sau khoảng một giờ.").font(.footnote).foregroundColor(Nha.dim)
            }
        }
        .nhaCard()
    }
}

/// Biểu đồ đường tự vẽ, vì thư viện Charts của Apple cần iOS 16.
private struct NhaChart: View {
    var points: [[Double]]
    var days: Int

    /// Khung thời gian và khoảng giá trị của biểu đồ.
    private struct Frame {
        var start: Double
        var end: Double
        var step: Double
        var low: Double
        var high: Double

        init(_ points: [[Double]], _ days: Int) {
            end = Date().timeIntervalSince1970
            start = end - Double(days) * 86400
            step = days == 1 ? 1800 : days == 7 ? 10800 : 43200
            low = points.map { $0[1] }.min() ?? 0
            high = points.map { $0[1] }.max() ?? 1
        }

        func spot(_ p: [Double], _ size: CGSize) -> Spot {
            let pad: Double = max((high - low) * 0.15, 0.5)
            let across: Double = (p[0] + step / 2 - start) / (end - start)
            let up: Double = (p[1] - low + pad) / (high - low + 2 * pad)
            let x: Double = min(max(across, 0), 1)
            return Spot(t: p[0], at: CGPoint(x: size.width * CGFloat(x), y: size.height * CGFloat(1 - up)))
        }
    }

    private struct Spot {
        var t: Double
        var at: CGPoint
    }

    var body: some View {
        let frame = Frame(points, days)
        VStack(spacing: 6) {
            GeometryReader { geo in plot(frame, geo.size) }.frame(height: 120)
            HStack {
                ForEach(labels(frame.start, frame.end), id: \.self) { t in
                    Text(t).font(.caption2).foregroundColor(Nha.dim).frame(maxWidth: .infinity)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Biểu đồ từ \(nhaNumber(frame.low)) đến \(nhaNumber(frame.high))")
    }

    private func plot(_ frame: Frame, _ size: CGSize) -> some View {
        let spots: [Spot] = points.map { frame.spot($0, size) }
        let parts: [[CGPoint]] = runs(spots, frame.step)
        return ZStack {
            grid(size).stroke(Nha.dim.opacity(0.2), lineWidth: 1)
            ForEach(parts.indices, id: \.self) { i in
                area(parts[i], size.height)
                    .fill(LinearGradient(colors: [Nha.blue.opacity(0.28), Nha.blue.opacity(0.03)], startPoint: .top, endPoint: .bottom))
                Path { g in g.addLines(parts[i]) }
                    .stroke(Nha.blue, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let last = spots.last { Circle().fill(Nha.blue).frame(width: 9, height: 9).position(last.at) }
        }
    }

    private func grid(_ size: CGSize) -> Path {
        var g = Path()
        for i in 0...4 {
            let y: CGFloat = size.height * CGFloat(i) / 4
            g.move(to: CGPoint(x: 0, y: y))
            g.addLine(to: CGPoint(x: size.width, y: y))
        }
        return g
    }

    private func area(_ run: [CGPoint], _ bottom: CGFloat) -> Path {
        var g = Path()
        guard let a = run.first, let b = run.last else { return g }
        g.move(to: CGPoint(x: a.x, y: bottom))
        for p in run { g.addLine(to: p) }
        g.addLine(to: CGPoint(x: b.x, y: bottom))
        return g
    }

    /// Tách đường ở chỗ mạch mất kết nối lâu, để không vẽ số đo không có thật.
    private func runs(_ spots: [Spot], _ step: Double) -> [[CGPoint]] {
        var out: [[CGPoint]] = []
        var before = -Double.infinity
        for s in spots {
            if s.t - before > step * 3 { out.append([]) }
            out[out.count - 1].append(s.at)
            before = s.t
        }
        return out
    }

    private func labels(_ start: Double, _ end: Double) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "vi_VN")
        f.dateFormat = days == 1 ? "HH:mm" : "dd/MM"
        let n = days == 7 ? 7 : 6
        return (0..<n).map { i in
            let d = Date(timeIntervalSince1970: start + (end - start) * (Double(i) + 0.5) / Double(n))
            if days == 7 {
                let w = Calendar.current.component(.weekday, from: d)
                return w == 1 ? "CN" : "T\(w)"
            }
            return f.string(from: d)
        }
    }
}

/// Đặt ngưỡng: số đo ra ngoài khoảng này thì có thông báo.
struct NhaLimitsView: View {
    @ObservedObject var store: NhaStore
    var device: NhaDevice
    @Environment(\.dismiss) private var dismiss
    @State private var low = ""
    @State private var high = ""
    @State private var error: String?

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("Không đặt", text: $low).keyboardType(.numbersAndPunctuation)
                } header: { Text("Báo khi thấp hơn (\(device.unit))") }
                Section {
                    TextField("Không đặt", text: $high).keyboardType(.numbersAndPunctuation)
                } header: { Text("Báo khi cao hơn (\(device.unit))") } footer: { Text("Để trống nếu không cần. Cảnh báo hiện trong tab Thông báo.") }
                NhaErrorText(error)
            }
            .navigationTitle("Ngưỡng \(device.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) { Button("Hủy") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) { Button("Lưu") { save() } }
            }
        }
        .navigationViewStyle(.stack)
        .nhaScheme()
        .onAppear {
            low = device.low.map(nhaNumber) ?? ""
            high = device.high.map(nhaNumber) ?? ""
        }
    }

    private func save() {
        var body: [String: Any] = [:]
        for (key, text) in [("low", low), ("high", high)] {
            let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if t.isEmpty { continue }
            guard let v = Double(t), v.isFinite else { error = "Ngưỡng phải là một số."; return }
            body[key] = v
        }
        Task {
            do {
                _ = try await store.api?.raw("devices/\(device.id)/limits", body)
                try? await store.loadDevices()
                dismiss()
            } catch let e { error = e.localizedDescription }
        }
    }
}

// MARK: - Thông báo

struct NhaNotice: Decodable, Identifiable {
    var id: Int
    var at: Double
    var kind: String
    var text: String
    var room: String
}

struct NhaNoticesView: View {
    @ObservedObject var store: NhaStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var filter = 0
    @State private var notices: [NhaNotice]?
    @State private var seen = 0
    @State private var error: String?

    private struct Reply: Decodable { var notices: [NhaNotice]; var seen: Int }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 12) {
                    NhaSegments(titles: ["Tất cả", "Cảnh báo", "Hệ thống"], index: $filter)
                    if let list = notices {
                        let shown = list.filter { filter == 0 || ($0.kind == "alert") == (filter == 1) }
                        ForEach(shown) { row($0) }
                        if shown.isEmpty { Text("Chưa có thông báo nào.").foregroundColor(Nha.dim).padding(.top, 60) }
                    } else if error == nil {
                        ProgressView().padding(.top, 60)
                    }
                    NhaErrorText(error)
                }
                .padding(16)
            }
            .background(Nha.page.ignoresSafeArea())
            .navigationTitle("Thông báo")
            .navigationBarTitleDisplayMode(.inline)
        }
        .navigationViewStyle(.stack)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    private func row(_ n: NhaNotice) -> some View {
        let alert = n.kind == "alert"
        return HStack(spacing: 14) {
            Image(systemName: alert ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.title2).foregroundColor(alert ? Nha.red : Nha.green)
                .frame(width: 44, height: 44).background((alert ? Nha.red : Nha.green).opacity(0.13), in: Circle())
                .accessibilityLabel(alert ? "Cảnh báo" : "Hệ thống")
            VStack(alignment: .leading, spacing: 3) {
                Text(n.text).font(.body.weight(.semibold)).foregroundColor(Nha.text)
                Text([nhaTime(n.at), n.room].filter { !$0.isEmpty }.joined(separator: " · ")).font(.footnote).foregroundColor(Nha.dim)
            }
            Spacer(minLength: 0)
            if n.id > seen { Circle().fill(Nha.red).frame(width: 9, height: 9).accessibilityLabel("Chưa đọc") }
        }
        .nhaCard(12)
    }

    private func load() async {
        do {
            guard let r: Reply = try await store.api?.get("notices") else { return }
            // Giữ chấm đỏ của lần mở này; lần mở sau mới tính là đã đọc.
            if notices == nil { seen = r.seen }
            (notices, error) = (r.notices, nil)
            if let top = r.notices.first?.id, top > r.seen, (try? await store.api?.raw("notices/seen", ["id": top])) != nil { store.unread = 0 }
        } catch let e as NhaError {
            error = store.serverVersion < 2 ? "Cập nhật máy chủ trên Raspberry Pi để có thông báo." : e.text
            await store.handle(e, quiet: true)
        } catch { }
    }
}
