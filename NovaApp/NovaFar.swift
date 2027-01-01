import Foundation
import Security

struct NovaFarError: Error { var text: String; var status = 0; var needCode = false }

/// Gọi máy chủ nhà để điều khiển máy Nova OS khi ở xa. Chỉ dùng Foundation để kiểm thử được trên máy tính.
struct NovaFarAPI {
    struct Board: Decodable, Equatable { var user: Int; var id: String; var online: Bool; var v: String }
    struct Look { var online: Bool; var state: Data?; var replySeq: Int; var reply: Data? }

    var base: String
    var token = ""

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 12
        return URLSession(configuration: c)
    }()

    /// Ngoài mạng nhà thì bắt buộc https, để mật khẩu không đi trần.
    static func address(_ text: String) -> String? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while s.hasSuffix("/") { s.removeLast() }
        let bare = s.components(separatedBy: "://").last ?? s
        let host = bare.split(separator: ":").first.map(String.init) ?? ""
        let n = host.split(separator: ".").compactMap { UInt8($0) }
        let home = host == "localhost" || host.hasSuffix(".local")
            || n.count == 4 && host.split(separator: ".").count == 4
            && (n[0] == 10 || n[0] == 127 || n[0] == 192 && n[1] == 168 || n[0] == 172 && (16...31).contains(n[1]))
        if !s.contains("://") { s = (home ? "http://" : "https://") + s }
        guard let u = URL(string: s), u.host != nil, u.path.isEmpty, u.user == nil,
              u.scheme == "https" || u.scheme == "http" && home else { return nil }
        return s
    }

    func call(_ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        guard let url = URL(string: base + "/api/" + path) else { throw NovaFarError(text: "Địa chỉ máy chủ không đúng.") }
        var r = URLRequest(url: url)
        if !token.isEmpty { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body = body {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body, options: .withoutEscapingSlashes)
        }
        let data: Data, res: URLResponse
        do { (data, res) = try await Self.session.data(for: r) } catch { throw NovaFarError(text: "Không nối được với máy chủ nhà.") }
        let out = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (res as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let ok = out else {
            throw NovaFarError(text: out?["error"] as? String ?? "Máy chủ trả lời không đúng.", status: status, needCode: out?["need_code"] as? Bool ?? false)
        }
        return ok
    }

    mutating func login(_ name: String, _ password: String, _ code: String) async throws {
        token = ""
        let out = try await call("login", ["name": name, "password": password, "code": code])
        guard let t = out["token"] as? String else { throw NovaFarError(text: "Máy chủ trả lời không đúng.") }
        token = t
    }

    func boards() async throws -> [Board] {
        do {
            let list = try await call("nova")["boards"] ?? []
            return try JSONDecoder().decode([Board].self, from: JSONSerialization.data(withJSONObject: list))
        } catch let e as NovaFarError where e.status == 404 {
            throw NovaFarError(text: "Máy chủ nhà cần cập nhật để điều khiển từ xa.", status: 404)
        }
    }

    private func path(_ b: Board) -> String { "nova/\(b.user)/\(b.id)" }
    func look(_ b: Board) async throws -> Look {
        let o = try await call(path(b))
        func data(_ key: String) -> Data? { (o[key] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) } }
        return Look(online: o["online"] as? Bool ?? false, state: data("st"), replySeq: o["rseq"] as? Int ?? 0, reply: data("re"))
    }
    func send(_ b: Board, _ command: [String: Any]) async throws { _ = try await call(path(b), command) }
}

/// Phiên đăng nhập của app nằm trong Keychain; mật khẩu không được lưu.
enum NovaSession {
    private static let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "nova-far", kSecAttrAccount as String: "phien"]

    static func load() -> NovaFarAPI? {
        var q = base
        q[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
              let p = try? JSONDecoder().decode([String].self, from: d), p.count == 2 else { return nil }
        return NovaFarAPI(base: p[0], token: p[1])
    }
    static func save(_ api: NovaFarAPI?) {
        SecItemDelete(base as CFDictionary)
        guard let api = api, let d = try? JSONEncoder().encode([api.base, api.token]) else { return }
        var q = base
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
