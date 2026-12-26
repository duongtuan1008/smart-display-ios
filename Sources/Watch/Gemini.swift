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
        guard let key = Keychain.get(keyAccount), !key.isEmpty else {
            throw Failure(text: "Chưa có khóa Gemini. Vào tab Đồng hồ, mục Gemini để nhập khóa.")
        }
        let name = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? defaultModel
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 40
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": "Bạn là trợ lý trên đồng hồ thông minh. Trả lời ngắn gọn, tối đa 5 câu, bằng ngôn ngữ của câu hỏi, không dùng Markdown."]]],
            "contents": [["role": "user", "parts": [["text": question]]]],
            "generationConfig": ["maxOutputTokens": 400, "temperature": 0.6]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard status == 200 else {
            let msg = (obj?["error"] as? [String: Any])?["message"] as? String ?? "HTTP \(status)"
            switch status {
            case 400, 403: throw Failure(text: "Khóa Gemini sai hoặc chưa bật API: \(msg)")
            case 404: throw Failure(text: "Không có model \"\(model)\". Đổi tên model trong mục Gemini.")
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
