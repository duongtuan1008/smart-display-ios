import Foundation
import Security

/// Lưu khóa API trong Keychain của iPhone, không nằm trong mã nguồn hay app.
enum Keychain {
    private static let service = "com.smartdisplay.remote.keys"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ account: String, _ value: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                   kSecAttrService as String: service,
                                   kSecAttrAccount as String: account]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// Gọi Gemini API (generateContent) bằng khóa người dùng tự nhập.
enum Gemini {
    static let keyAccount = "gemini.apiKey"
    static let modelKey = "gemini.model"
    static let defaultModel = "gemini-flash-latest"

    static var model: String {
        let m = UserDefaults.standard.string(forKey: modelKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return m.isEmpty ? defaultModel : m
    }

    struct Failure: LocalizedError {
        let text: String
        var errorDescription: String? { text }
    }

    static func ask(_ question: String) async throws -> String {
        try await generate(parts: [["text": question]], json: false)
    }

    /// Câu hỏi nói vào mic đồng hồ: Gemini nghe file WAV, trả về câu nghe được và câu trả lời.
    static func ask(audioWAV: Data) async throws -> (question: String, answer: String) {
        let prompt = "Đây là câu hỏi người dùng nói vào đồng hồ. Trả về JSON {\"q\": câu hỏi đã nghe được, đúng nguyên văn, \"a\": câu trả lời}. Nếu không nghe rõ thì để q rỗng và a là lời nhờ nói lại."
        let raw = try await generate(parts: [["inline_data": ["mime_type": "audio/wav", "data": audioWAV.base64EncodedString()]],
                                             ["text": prompt]], json: true)
        guard let obj = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
            return ("", raw)
        }
        let q = (obj["q"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let a = (obj["a"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { throw Failure(text: "Gemini không trả lời câu này.") }
        return (q, a)
    }

    /// Ngôn ngữ đọc câu trả lời: tiếng Việt nếu có dấu tiếng Việt, còn lại tiếng Anh.
    static func speechLanguage(for text: String) -> String {
        let vi = "ăâđêôơưàáảãạằắẳẵặầấẩẫậèéẻẽẹềếểễệìíỉĩịòóỏõọồốổỗộờớởỡợùúủũụừứửữựỳýỷỹỵ"
        return text.lowercased().contains(where: { vi.contains($0) }) ? "vi-VN" : "en-US"
    }

    /// Model dự phòng khi model chính đang quá tải (HTTP 503).
    static let fallbackModel = "gemini-flash-lite-latest"

    /// Thử model chính 2 lần, quá tải thì chuyển sang model nhẹ hơn.
    private static func generate(parts: [[String: Any]], json: Bool) async throws -> String {
        let plan = [model, model, fallbackModel]
        var lastError: Error = Failure(text: "Gemini lỗi.")
        for (i, m) in plan.enumerated() {
            do {
                return try await generate(parts: parts, json: json, model: m)
            } catch let e as Busy {
                lastError = Failure(text: e.text)
                if i < plan.count - 1 { try? await Task.sleep(nanoseconds: UInt64(1_500_000_000 * (i + 1))) }
            }
        }
        throw lastError
    }

    private struct Busy: Error { let text: String }

    private static func generate(parts: [[String: Any]], json: Bool, model: String) async throws -> String {
        guard let key = Keychain.get(keyAccount), !key.isEmpty else {
            throw Failure(text: "Chưa có khóa Gemini. Vào tab Đồng hồ, mục Gemini để nhập khóa.")
        }
        let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? defaultModel
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!)
        req.httpMethod = "POST"
        req.timeoutInterval = json ? 40 : 25
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        // Model mới có "suy nghĩ" tính vào maxOutputTokens, nên để rộng; độ dài câu trả lời do lời dặn quyết định.
        var config: [String: Any] = ["maxOutputTokens": 2048, "temperature": 0.6]
        if json { config["responseMimeType"] = "application/json" }
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": "Bạn là trợ lý trên đồng hồ thông minh. Trả lời ngắn gọn, tối đa 5 câu, bằng ngôn ngữ của câu hỏi, không dùng Markdown."]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": config
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        // Mỗi câu hỏi dùng một phiên mới: phiên dùng chung có thể giữ kết nối cũ (hoặc chuyển sang HTTP/3) đã bị mạng chặn,
        // khi đó câu đầu chạy còn các câu sau chờ đến hết giờ.
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let e as URLError where [.timedOut, .networkConnectionLost].contains(e.code) {
            throw Busy(text: "Gemini trả lời quá lâu. Kiểm tra mạng rồi hỏi lại.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard status == 200 else {
            let msg = (obj?["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            switch status {
            case 400, 403: throw Failure(text: "Khóa Gemini sai hoặc chưa bật API: \(msg)")
            case 404: throw Failure(text: "Không có model \"\(model)\". Đổi tên model trong mục Gemini.")
            case 500, 502, 503, 504: throw Busy(text: "Gemini đang quá tải, thử lại sau ít phút.")
            case 429: throw Failure(text: "Hết lượt dùng miễn phí của Gemini, thử lại sau ít phút.")
            default: throw Failure(text: "Gemini lỗi: \(msg)")
            }
        }
        let parts = ((obj?["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
        let text = parts?.compactMap { $0["text"] as? String }.joined() ?? ""
        guard !text.isEmpty else { throw Failure(text: "Gemini không trả lời câu này.") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
