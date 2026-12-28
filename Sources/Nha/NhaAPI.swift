import SwiftUI

// Nối app với máy chủ nhà (thư mục may-chu-nha). App không bao giờ nối thẳng tới camera.

struct NhaUser: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var role: String
    var totp: Bool
    var expires: Double?
    var disabled: Bool?
    /// Mã thiết bị -> được điều khiển hay chỉ xem.
    var grants: [String: Bool]?

    var isOwner: Bool { role == "owner" }
    var roleName: String { role == "owner" ? "Chủ nhà" : role == "guest" ? "Khách" : "Người nhà" }
}

/// Một lần bật, tắt hoặc đổi chế độ.
struct NhaEvent: Codable, Equatable {
    var at: Double
    var who: String
    var on: Bool
    /// Chỉ có khi lần đó đổi mức hoặc chế độ.
    var level: Int?
}

struct NhaDevice: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var kind: String
    var room: String
    var state: String
    var control: Bool
    var sim: Bool
    var esp: Bool
    var online: Bool
    /// Tắt có chủ ý (ví dụ camera trên đồng hồ chưa bật phát), không phải hỏng hay mất mạng.
    var resting: Bool?
    var lost: Bool { !online && resting != true }
    /// Kiểu do mạch tự báo: light, fan, pump…
    var look: String?
    /// Mức 1–100 nếu mạch chỉnh được, và số nấc nếu chỉ có vài nấc.
    var level: Int?
    var steps: Int?
    /// Tên từng nấc do mạch tự báo, ví dụ Nhẹ, Vừa, Mạnh.
    var labels: [String]?
    func stepNames(_ n: Int) -> [String] {
        if let l = labels, l.count == n { return l }
        if n == 3 { return ["Thấp", "Trung bình", "Cao"] }
        return (1...n).map { String($0) }
    }
    /// Ngưỡng cảnh báo của cảm biến.
    var low: Double?
    var high: Double?

    /// Lần bật tắt gần nhất, và số thiết bị nằm chung một mạch (tính cả thiết bị này).
    var last: NhaEvent?
    var mates: Int?
    /// Màn hình chỉnh được ảnh, bố cục và vị trí ngay trong app.
    var setup: Bool?

    private func stepName(_ level: Int) -> String? {
        guard let n = steps, n > 1 else { return nil }
        return stepNames(n)[min(n, max(1, Int((Double(level * n) / 100).rounded()))) - 1]
    }
    func describe(_ e: NhaEvent) -> String {
        if kind == "lock" { return e.on ? "khóa" : "mở khóa" }
        guard e.on else { return "tắt" }
        guard let l = e.level else { return "bật" }
        return stepName(l).map { "chuyển sang " + $0 } ?? "chỉnh mức \(l)%"
    }

    var isOn: Bool { state == "on" }
    var canSwitch: Bool { kind == "switch" || kind == "lock" }
    var stateText: String {
        if !online { return lost ? "Mất kết nối" : "Đang tắt" }
        switch kind {
        case "lock": return isOn ? "Đang khóa" : "Đang mở"
        case "switch": return isOn ? "Đang bật" + (level.flatMap(stepName).map { " · " + $0 } ?? "") : "Đang tắt"
        default: return state
        }
    }
    /// "24.5 °C" -> 24.5
    var number: Double? {
        let head = state.split(separator: " ").first.map(String.init) ?? ""
        return Double(head.replacingOccurrences(of: ",", with: "."))
    }
    var unit: String { state.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? "" }
    var outOfRange: Bool {
        guard online, kind == "sensor", let n = number else { return false }
        return n < (low ?? -.infinity) || n > (high ?? .infinity)
    }
    var icon: NhaIcon { NhaIcon(kind: kind, look: look ?? "", name: name, unit: kind == "sensor" ? unit : "", on: isOn) }
}

/// Hình và màu theo chức năng mạch tự báo; mạch không báo kiểu thì đoán theo tên.
struct NhaIcon {
    var symbol: String
    var color: Color

    init(kind: String, look: String, name: String, unit: String, on: Bool = true) {
        let n = name.lowercased()
        switch kind {
        case "camera": (symbol, color) = ("video.fill", Nha.blue)
        case "lock": (symbol, color) = (on ? "lock.fill" : "lock.open.fill", Nha.blue)
        case "sensor":
            if unit.contains("°") { (symbol, color) = ("thermometer", Nha.red) }
            else if unit.hasPrefix("%") { (symbol, color) = ("drop.fill", Nha.blue) }
            else if unit.lowercased().hasPrefix("lux") { (symbol, color) = ("sun.max.fill", Nha.amber) }
            else if unit.lowercased().hasPrefix("pp") { (symbol, color) = ("cloud.fill", Nha.blue) }
            else { (symbol, color) = ("gauge", Nha.blue) }
        default:
            if look == "light" || (look.isEmpty && n.contains("đèn")) { (symbol, color) = ("lightbulb.fill", Nha.amber) }
            else if look == "fan" || (look.isEmpty && n.contains("quạt")) { (symbol, color) = ("fanblades.fill", Nha.blue) }
            else if look == "screen" { (symbol, color) = ("display", Nha.blue) }
            else if look == "pump" || (look.isEmpty && n.contains("bơm")) { (symbol, color) = ("drop.fill", Nha.blue) }
            else { (symbol, color) = ("powerplug.fill", Nha.blue) }
        }
    }
}

/// Một mạch ESP đã ghép. Khóa nằm trên mạch và máy chủ, không bao giờ gửi lại cho app.
struct NhaEsp: Codable, Identifiable {
    var id: String
    var name: String
    var room: String
    var fw: String
    var seen: Double?
    var online: Bool
    var ip: String?
    var devices: [String]
    var features: [NhaFeature]?

    /// Cập nhật firmware từ xa.
    struct Update: Codable, Equatable {
        var can: Bool
        var latest: String?
        var new: Bool
        var state: String?
        var percent: Int
        var text: String

        var busy: Bool { ["tai", "cho", "giao", "gui", "khoi-dong"].contains(state ?? "") }
        var stateText: String {
            switch state {
            case "tai": return "Máy chủ đang tải bản mới…"
            case "cho", "giao": return "Đang chờ mạch bắt đầu…"
            case "gui": return "Mạch đang tải \(percent)%"
            case "khoi-dong": return "Mạch đang khởi động lại…"
            case "xong": return "Đã cập nhật xong."
            default: return text
            }
        }
    }
    var update: Update?

    static func typeName(_ id: String) -> String {
        switch id.split(separator: "-").first {
        case "sw": return "Đồng hồ"
        case "cam": return "Camera"
        case "sen": return "Cảm biến"
        case "rl": return "Công tắc"
        case "fan": return "Quạt"
        case "sd": return "Smart Display"
        default: return "Mạch ESP"
        }
    }
}

/// Một chức năng mạch tự báo khi liên kết. Chủ nhà thêm hoặc bỏ khỏi app tùy ý.
struct NhaFeature: Codable, Identifiable, Equatable {
    var id: Int
    var name: String
    var room: String
    var kind: String
    var look: String
    var state: String
    var shown: Bool

    var kindName: String {
        switch kind {
        case "camera": return "Camera"
        case "lock": return "Khóa cửa"
        case "sensor": return "Cảm biến · " + state
        default: return ["light": "Đèn", "fan": "Quạt", "pump": "Máy bơm", "plug": "Ổ cắm", "screen": "Màn hình"][look] ?? "Công tắc"
        }
    }
    var icon: NhaIcon {
        NhaIcon(kind: kind, look: look, name: name, unit: state.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? "")
    }
}

/// Nội dung link ghép: smarthome://pair?id=...&key=...&name=...&type=...
struct NhaPair: Identifiable, Equatable {
    var id: String
    var key: String
    var name: String

    init?(_ text: String) {
        guard let c = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              c.scheme == "smarthome", c.host == "pair" else { return nil }
        func value(_ n: String) -> String { c.queryItems?.first { $0.name == n }?.value ?? "" }
        id = value("id")
        key = value("key")
        name = value("name")
        guard id.range(of: "^[a-z]{2,4}-[0-9a-f]{12}$", options: .regularExpression) != nil,
              key.range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression) != nil else { return nil }
    }
}

struct NhaLogLine: Codable, Identifiable {
    var id = UUID()
    var at: Double
    var who: String
    var what: String
    private enum CodingKeys: String, CodingKey { case at, who, what }
}

struct NhaError: LocalizedError {
    var status = 0
    var text: String
    var needCode = false
    var errorDescription: String? { text }
}

/// Gọi API của máy chủ. Mã phiên nằm trong Keychain, không nằm trong app.
final class NhaAPI {
    static let tokenAccount = "nha.token"
    let base: URL
    var token: String

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 15
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    init(base: URL, token: String) {
        self.base = base
        self.token = token
    }

    /// "192.168.1.20:8080" -> http, tên miền -> https.
    static func address(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty else { return nil }
        if !s.contains("://") {
            let host = s.split(separator: ":").first.map(String.init) ?? s
            let isLocal = host.allSatisfy { $0.isNumber || $0 == "." } || host.hasSuffix(".local") || host == "localhost"
            s = (isLocal ? "http://" : "https://") + s
        }
        guard let url = URL(string: s), url.host != nil, ["http", "https"].contains(url.scheme ?? "") else { return nil }
        return url
    }

    func raw(_ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval = 15) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: base.absoluteString + "/api/" + path) else { throw NhaError(text: "Địa chỉ không đúng.") }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        if !token.isEmpty { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body = body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, res: URLResponse
        do {
            (data, res) = try await Self.session.data(for: req)
        } catch let e as URLError where e.code != .cancelled {
            throw NhaError(text: "Không nối được với máy chủ nhà.")
        }
        guard let http = res as? HTTPURLResponse else { throw NhaError(text: "Máy chủ trả lời không đúng.") }
        guard http.statusCode == 200 else {
            struct Fail: Decodable { var error: String; var need_code: Bool? }
            let fail = try? JSONDecoder().decode(Fail.self, from: data)
            throw NhaError(status: http.statusCode, text: fail?.error ?? "Máy chủ báo lỗi \(http.statusCode).",
                           needCode: fail?.need_code ?? false)
        }
        return (data, http)
    }

    func get<T: Decodable>(_ path: String, _ body: [String: Any]? = nil, timeout: TimeInterval = 15) async throws -> T {
        let (data, _) = try await raw(path, body, timeout: timeout)
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw NhaError(text: "Địa chỉ này không phải máy chủ nhà.") }
    }
}

@MainActor
final class NhaStore: ObservableObject {
    enum Phase: Equatable { case address, loading, setup, login, ready, offline(String) }

    @Published var phase: Phase = .address
    @Published var me: NhaUser?
    @Published var devices: [NhaDevice] = []
    @Published var unread = 0
    /// Máy chủ bản 2 trở lên mới có thống kê, thông báo và chỉnh mức.
    @Published var serverVersion = 2
    @Published var message: String?
    @Published var addressText = UserDefaults.standard.string(forKey: "home.server") ?? ""
    private(set) var api: NhaAPI?

    struct Status: Decodable { var setup: Bool; var user: NhaUser?; var lan: String?; var v: Int? }
    struct Token: Decodable { var token: String }
    private struct Devices: Decodable { var devices: [NhaDevice]; var unread: Int? }

    func open() async {
        guard let url = NhaAPI.address(addressText) else { phase = .address; return }
        // Dùng tiếp mã phiên đang có, để đăng nhập vẫn chạy cả khi Keychain không ghi được.
        let current = self.api?.base == url ? self.api?.token ?? "" : ""
        let api = NhaAPI(base: url, token: current.isEmpty ? Keychain.get(NhaAPI.tokenAccount) ?? "" : current)
        self.api = api
        if phase != .ready { phase = .loading }
        do {
            let s: Status = try await api.get("status")
            me = s.user
            serverVersion = s.v ?? 1
            if s.user != nil {
                try await loadDevices()
                phase = .ready
            } else {
                phase = s.setup ? .setup : .login
            }
        } catch is CancellationError {
        } catch let e as NhaError {
            if phase != .ready { phase = .offline(e.text) }
        } catch { }
    }

    func connect(_ text: String) async throws {
        guard let url = NhaAPI.address(text) else { throw NhaError(text: "Nhập địa chỉ dạng 192.168.1.20:8080.") }
        // Không gửi mã phiên của máy chủ cũ sang địa chỉ mới.
        let _: Status = try await NhaAPI(base: url, token: "").get("status")
        if url.absoluteString != NhaAPI.address(addressText)?.absoluteString { Keychain.set(NhaAPI.tokenAccount, "") }
        addressText = url.absoluteString
        UserDefaults.standard.set(url.absoluteString, forKey: "home.server")
        phase = .loading
        await open()
    }

    func signIn(_ path: String, _ body: [String: Any]) async throws {
        guard let api = api else { return }
        let t: Token = try await api.get(path, body)
        api.token = t.token
        Keychain.set(NhaAPI.tokenAccount, t.token)
        await open()
    }

    func signOut(tellServer: Bool = true) async {
        if tellServer { _ = try? await api?.raw("logout", [:]) }
        api?.token = ""
        Keychain.set(NhaAPI.tokenAccount, "")
        me = nil
        devices = []
        unread = 0
        phase = .login
    }

    func changeAddress() { phase = .address }

    func loadDevices() async throws {
        guard let api = api else { return }
        let d: Devices = try await api.get("devices")
        if d.devices != devices { devices = d.devices }
        if unread != d.unread ?? 0 { unread = d.unread ?? 0 }
    }

    /// Cập nhật trạng thái mỗi 4 giây khi tab đang mở.
    func poll() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            if case .offline = phase { await open(); continue }
            guard phase == .ready else { continue }
            do { try await loadDevices() } catch { await handle(error, quiet: true) }
        }
    }

    func handle(_ error: Error, quiet: Bool = false) async {
        guard let e = error as? NhaError else { return }
        if e.status == 401, phase == .ready {
            await signOut(tellServer: false)
            message = "Phiên đăng nhập đã kết thúc. Hãy đăng nhập lại."
        } else if !quiet {
            message = e.text
        }
    }

    /// Gửi lệnh rồi báo lỗi nếu có. Trả về true khi xong.
    @discardableResult
    func send(_ path: String, _ body: [String: Any] = [:]) async -> Bool {
        do { _ = try await api?.raw(path, body); return true }
        catch { await handle(error); return false }
    }

    func toggle(_ d: NhaDevice) async {
        if await send("devices/\(d.id)/set", ["on": !d.isOn]), let i = devices.firstIndex(where: { $0.id == d.id }) {
            devices[i].state = d.isOn ? "off" : "on"
        }
    }

    func setLevel(_ d: NhaDevice, _ level: Int) async {
        if await send("devices/\(d.id)/set", ["level": level]), let i = devices.firstIndex(where: { $0.id == d.id }) {
            devices[i].state = "on"
            devices[i].level = level
        }
    }
}

/// Lấy hình trực tiếp: mỗi khung hình là một yêu cầu, máy chủ kiểm tra quyền từng lần.
/// Xem từ xa thì đường đi dài, nên hỏi trước vài khung hình cùng lúc để hình vẫn mượt.
/// Mạng chậm thì tự giảm số hình mỗi giây, không bị trễ dồn.
@MainActor
final class NhaCamera: ObservableObject {
    @Published var image: UIImage?
    @Published var note = "Đang nối camera…"
    @Published var fps = 0
    /// Hình đang hiện đã cũ, camera chưa gửi hình mới.
    @Published var late = false
    private var shown = 0
    private var asked = 0
    private var stopped = false
    private var last = Date.distantPast
    private var count = 0
    private var mark = Date()

    func run(_ id: Int, _ store: NhaStore) async {
        guard let api = store.api else { return }
        (shown, asked, stopped, count, mark, last) = (0, 0, false, 0, Date(), .distantPast)
        let lanes = store.serverVersion < 2 ? 1 : api.base.scheme != "https" ? 3 : store.serverVersion < 3 ? 4 : 10
        await withTaskGroup(of: Void.self) { group in
            for n in 0..<lanes { group.addTask { await self.lane(n, id, api, store) } }
        }
    }

    private func checkLate() {
        guard shown > 0, !late, Date().timeIntervalSince(last) > 3 else { return }
        (late, fps, count, mark) = (true, 0, 0, Date())
    }

    private func lane(_ n: Int, _ id: Int, _ api: NhaAPI, _ store: NhaStore) async {
        while !Task.isCancelled && !stopped {
            if shown == 0 && n > 0 {   // một đường mở camera trước, các đường khác chờ
                try? await Task.sleep(nanoseconds: 200_000_000)
                continue
            }
            let after = max(shown, asked)
            asked = after + (shown == 0 ? 0 : 1)
            do {
                let (data, res) = try await api.raw("cameras/\(id)/frame?after=\(after)")
                let seq = Int(res.value(forHTTPHeaderField: "X-Seq") ?? "") ?? 0
                if seq < shown - 8 { (shown, asked) = (0, 0) }   // máy chủ vừa khởi động lại
                guard seq > shown else {
                    checkLate()
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    continue
                }
                // Giải nén ngoài luồng giao diện để cuộn vẫn mượt trên iPhone 7.
                let decoded = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
                guard !Task.isCancelled, seq > shown, let img = decoded else { continue }
                (image, shown, last) = (img, seq, Date())
                if late { late = false }
                count += 1
                let span = Date().timeIntervalSince(mark)
                if span >= 2 {
                    fps = Int((Double(count) / span).rounded())
                    count = 0
                    mark = Date()
                }
            } catch {
                guard !Task.isCancelled, !stopped else { return }
                let e = error as? NhaError
                if e?.status == 401 { stopped = true; await store.handle(error); return }
                if e?.status == 404 { (stopped, image, note) = (true, nil, "Bạn không còn quyền xem camera này."); return }
                asked = shown
                checkLate()
                if Date().timeIntervalSince(last) > 15 {   // camera chậm thì giữ hình cuối, đừng xóa ngay
                    (image, fps, shown, asked, note) = (nil, 0, 0, 0, e?.text ?? "Mất hình.")
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }
}
