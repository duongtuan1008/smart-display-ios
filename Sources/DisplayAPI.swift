import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Dữ liệu mạch trả về

struct Weather: Decodable, Equatable {
    var temperature: Double?
    var humidity: Double?
    var code: Int
}

struct ClockInfo: Decodable, Equatable {
    var epoch: Int
    var valid: Bool
}

struct Gallery: Decodable, Equatable {
    var images: [Int]
    var active: Int
    var currentSlide: Int
    var slideshowEnabled: Bool
    var interval: Int
    var max: Int

    var shownIndex: Int { slideshowEnabled ? currentSlide : active }
}

struct WifiStatus: Decodable, Equatable {
    var ssid: String
    var connected: Bool
    var ip: String
    var rssi: Int
    var state: String
    var message: String
}

struct WifiNetwork: Decodable, Equatable, Identifiable {
    var ssid: String
    var rssi: Int
    var secure: Bool
    var id: String { ssid }
}

struct SleepSettings: Decodable, Equatable {
    var enabled: Bool
    var timeoutMinutes: Int
    var clock: Bool
    var sleeping: Bool
}

struct GifStatus: Decodable, Equatable {
    var enabled: Bool
}

enum DisplayError: LocalizedError {
    case badAddress
    case notReachable
    case rejected(status: Int, message: String)
    case badAnswer

    var errorDescription: String? {
        switch self {
        case .badAddress:
            return "Địa chỉ mạch không hợp lệ."
        case .notReachable:
            return "Không kết nối được với mạch. Hãy kiểm tra iPhone đang ở WiFi \"Smart Display\" hoặc cùng WiFi nhà với mạch."
        case .rejected(409, _):
            return "Mạch đã đủ ảnh. Hãy xóa bớt ảnh rồi thử lại."
        case .rejected(413, _):
            return "File quá lớn hoặc mạch đang thiếu RAM. Hãy thử lại sau vài giây."
        case .rejected(507, _):
            return "Bộ nhớ của mạch đã đầy. Hãy xóa bớt ảnh."
        case .rejected(let status, _):
            return "Mạch báo lỗi \(status). Hãy thử lại."
        case .badAnswer:
            return "Mạch trả lời không đúng định dạng."
        }
    }
}

// MARK: - Gọi mạch

/// Mạch chỉ xử lý được một yêu cầu mỗi lúc, nên các lệnh được xếp hàng lần lượt.
actor DisplayAPI {
    static let accessPointHost = "192.168.4.1"
    static let maxFileSize = 64 * 1024

    private var host: String
    private let session: URLSession
    private var lastRequest: Task<Void, Never>?

    init(host: String) {
        self.host = host
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 1
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    func setHost(_ newHost: String) { host = newHost }

    func weather() async throws -> Weather { try await json("weather") }
    func clock() async throws -> ClockInfo { try await json("time", timeout: 5) }
    func gallery() async throws -> Gallery { try await json("list") }
    func wifi() async throws -> WifiStatus { try await json("wifi") }
    func sleep() async throws -> SleepSettings { try await json("sleep") }
    func gif() async throws -> GifStatus { try await json("gif/status") }
    func gifData() async throws -> Data { try await send("gif1.gif") }

    func thumbnail(_ index: Int) async throws -> Data {
        try await send("thumb", query: ["index": String(index)])
    }

    func scanWifi() async throws -> [WifiNetwork] {
        struct Answer: Decodable { var networks: [WifiNetwork] }
        let answer: Answer = try await json("wifi/scan", timeout: 25)
        var best: [String: WifiNetwork] = [:]   // một tên có thể có nhiều bộ phát
        for network in answer.networks where !network.ssid.isEmpty {
            if network.rssi > best[network.ssid]?.rssi ?? Int.min { best[network.ssid] = network }
        }
        return best.values.sorted { $0.rssi > $1.rssi }
    }

    func setTime(_ date: Date) async throws {
        try await send("time", form: ["epoch": String(Int(date.timeIntervalSince1970))])
    }

    func joinWifi(ssid: String, password: String) async throws {
        try await send("wifi", form: ["ssid": ssid, "password": password])
    }

    func setSleep(enabled: Bool, minutes: Int, clock: Bool) async throws {
        try await send("sleep", form: [
            "enabled": enabled ? "1" : "0",
            "timeoutMinutes": String(minutes),
            "clock": clock ? "1" : "0"
        ])
    }

    func select(_ index: Int) async throws { try await send("select", form: ["index": String(index)]) }
    func delete(_ index: Int) async throws { try await send("delete", form: ["index": String(index)]) }

    func setSlideshow(enabled: Bool, seconds: Int) async throws {
        try await send("slideshow", form: ["enable": enabled ? "1" : "0", "interval": String(seconds * 1000)])
    }

    func uploadPhoto(_ jpeg: Data) async throws { try await upload("upload", jpeg) }
    func uploadGif(_ gif: Data) async throws { try await upload("gif/upload", gif) }
    func deleteGif() async throws { try await send("gif/delete", form: [:]) }
    func setGif(enabled: Bool) async throws { try await send("gif/status", form: ["enabled": enabled ? "1" : "0"]) }

    // MARK: Phần chung

    private func upload(_ path: String, _ data: Data) async throws {
        guard data.count <= Self.maxFileSize else { throw DisplayError.rejected(status: 413, message: "") }
        try await send(path, body: data, contentType: "application/octet-stream", timeout: 40)
    }

    private func json<T: Decodable>(_ path: String, timeout: TimeInterval = 10) async throws -> T {
        let data = try await send(path, timeout: timeout)
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw DisplayError.badAnswer }
    }

    @discardableResult
    private func send(_ path: String, query: [String: String] = [:], form: [String: String]? = nil,
                      body: Data? = nil, contentType: String? = nil, timeout: TimeInterval = 10) async throws -> Data {
        let address = "http://\(host)/\(path)" + (query.isEmpty ? "" : "?" + Self.encode(query))
        guard let url = URL(string: address), url.host != nil else { throw DisplayError.badAddress }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        if let form {
            request.httpMethod = "POST"
            request.httpBody = Data(Self.encode(form).utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        } else if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let previous = lastRequest
        let session = session
        let ready = request
        let work = Task { () async throws -> (Data, URLResponse) in
            await previous?.value
            return try await session.data(for: ready)
        }
        lastRequest = Task { _ = try? await work.value }

        let data: Data, response: URLResponse
        do { (data, response) = try await work.value } catch { throw DisplayError.notReachable }
        guard let http = response as? HTTPURLResponse else { throw DisplayError.badAnswer }
        guard (200..<300).contains(http.statusCode) else {
            throw DisplayError.rejected(status: http.statusCode, message: String(decoding: data, as: UTF8.self))
        }
        return data
    }

    static func encode(_ values: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return values.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
    }
}

// MARK: - Mô tả thời tiết (mã WMO của Open-Meteo)

struct WeatherLook {
    var text: String
    var symbol: String

    init(code: Int, night: Bool) {
        switch code {
        case 0: (text, symbol) = night ? ("Trời quang", "moon.stars.fill") : ("Trời nắng", "sun.max.fill")
        case 1: (text, symbol) = ("Ít mây", night ? "cloud.moon.fill" : "cloud.sun.fill")
        case 2: (text, symbol) = ("Có mây", "cloud.fill")
        case 3: (text, symbol) = ("U ám", "smoke.fill")
        case 45, 48: (text, symbol) = ("Sương mù", "cloud.fog.fill")
        case 51...57: (text, symbol) = ("Mưa phùn", "cloud.drizzle.fill")
        case 61, 66, 80: (text, symbol) = ("Mưa nhỏ", "cloud.rain.fill")
        case 63, 81: (text, symbol) = ("Có mưa", "cloud.rain.fill")
        case 65, 67, 82: (text, symbol) = ("Mưa to", "cloud.heavyrain.fill")
        case 71...77, 85, 86: (text, symbol) = ("Có tuyết", "cloud.snow.fill")
        case 95...99: (text, symbol) = ("Mưa dông", "cloud.bolt.rain.fill")
        default: (text, symbol) = ("Chưa có thời tiết", "cloud.fill")
        }
    }
}
