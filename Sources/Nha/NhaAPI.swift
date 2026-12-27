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

    var isOn: Bool { state == "on" }
    var canSwitch: Bool { kind == "switch" || kind == "lock" }
    var stateText: String {
        if !online { return "Mất kết nối" }
        switch kind {
        case "lock": return isOn ? "Đang khóa" : "Đang mở"
        case "switch": return isOn ? "Đang bật" : "Đang tắt"
        default: return state
        }
    }
    var symbol: String {
        switch kind {
        case "lock": return isOn ? "lock.fill" : "lock.open.fill"
        case "sensor": return "thermometer"
        default: return "power"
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

    static func typeName(_ id: String) -> String {
        switch id.split(separator: "-").first {
        case "sw": return "Đồng hồ"
        case "cam": return "Camera"
        case "sen": return "Cảm biến"
        case "rl": return "Công tắc"
        case "sd": return "Smart Display"
        default: return "Mạch ESP"
        }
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

    func raw(_ path: String, _ body: [String: Any]? = nil) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: base.absoluteString + "/api/" + path) else { throw NhaError(text: "Địa chỉ không đúng.") }
        var req = URLRequest(url: url)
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

    func get<T: Decodable>(_ path: String, _ body: [String: Any]? = nil) async throws -> T {
        let (data, _) = try await raw(path, body)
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
    @Published var message: String?
    @Published var addressText = UserDefaults.standard.string(forKey: "home.server") ?? ""
    private(set) var api: NhaAPI?

    struct Status: Decodable { var setup: Bool; var user: NhaUser?; var lan: String? }
    struct Token: Decodable { var token: String }
    private struct Devices: Decodable { var devices: [NhaDevice] }

    func open() async {
        guard let url = NhaAPI.address(addressText) else { phase = .address; return }
        let api = NhaAPI(base: url, token: Keychain.get(NhaAPI.tokenAccount) ?? "")
        self.api = api
        if phase != .ready { phase = .loading }
        do {
            let s: Status = try await api.get("status")
            me = s.user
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
        phase = .login
    }

    func changeAddress() { phase = .address }

    func loadDevices() async throws {
        guard let api = api else { return }
        let d: Devices = try await api.get("devices")
        if d.devices != devices { devices = d.devices }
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
}

/// Lấy hình trực tiếp: mỗi khung hình là một yêu cầu, máy chủ kiểm tra quyền từng lần.
/// Mạng chậm thì tự giảm số hình mỗi giây, không bị trễ dồn.
@MainActor
final class NhaCamera: ObservableObject {
    @Published var image: UIImage?
    @Published var note = "Đang nối camera…"
    @Published var fps = 0

    func run(_ id: Int, _ store: NhaStore) async {
        guard let api = store.api else { return }
        var seq = "0"
        var count = 0
        var mark = Date()
        while !Task.isCancelled {
            do {
                let (data, res) = try await api.raw("cameras/\(id)/frame?after=\(seq)")
                seq = res.value(forHTTPHeaderField: "X-Seq") ?? "0"
                // Giải nén ngoài luồng giao diện để cuộn vẫn mượt trên iPhone 7.
                let decoded = await Task.detached(priority: .userInitiated) { UIImage(data: data)?.preparingForDisplay() }.value
                guard !Task.isCancelled, let img = decoded else { continue }
                image = img
                count += 1
                let span = Date().timeIntervalSince(mark)
                if span >= 2 {
                    fps = Int((Double(count) / span).rounded())
                    count = 0
                    mark = Date()
                }
            } catch {
                guard !Task.isCancelled else { return }
                image = nil
                fps = 0
                let e = error as? NhaError
                note = e?.text ?? "Mất hình."
                if e?.status == 401 { await store.handle(error); return }
                if e?.status == 404 { note = "Bạn không còn quyền xem camera này."; return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
    }
}
