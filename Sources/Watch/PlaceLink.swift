import Foundation

/// Đọc tọa độ hoặc tên địa điểm từ link / đoạn chia sẻ của Google Maps.
/// Chỉ dùng Foundation để kiểm tra được bằng swiftc trong CI.
enum PlaceLink {
    struct Coord: Equatable { let lat: Double; let lon: Double }

    /// Đoạn chia sẻ có link Google Maps không (maps.app.goo.gl, goo.gl/maps, google.com/maps, maps.google.com).
    static func containsMapsLink(_ text: String) -> Bool {
        firstURL(in: text) != nil
    }

    /// Link đầu tiên trong đoạn văn (người dùng hay dán cả "Tên\nĐịa chỉ\nhttps://...").
    static func firstURL(in text: String) -> URL? {
        guard let re = try? NSRegularExpression(pattern: #"https?://[^\s<>"]+"#) else { return nil }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var s = ns.substring(with: m.range)
            while let last = s.last, ".,;)]".contains(last) { s.removeLast() }
            let low = s.lowercased()
            if low.contains("goo.gl") || low.contains("google.") || low.contains("g.co/") {
                return URL(string: s) ?? URL(string: s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? s)
            }
        }
        return nil
    }

    /// Phần chữ người dùng dán kèm ngoài link (thường là tên và địa chỉ).
    static func textOutsideLink(_ text: String) -> String {
        let noURL = text.replacingOccurrences(of: #"https?://[^\s]+"#, with: " ", options: .regularExpression)
        return noURL.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    /// Giải mã nhiều lớp %xx (link qua trang consent của Google bị mã hóa 2 lần).
    static func decoded(_ s: String) -> String {
        var cur = s
        for _ in 0..<3 {
            guard let d = cur.removingPercentEncoding, d != cur else { break }
            cur = d
        }
        return cur
    }

    /// Tìm tọa độ trong link hoặc trong nội dung trang Google Maps.
    static func coordinate(in raw: String) -> Coord? {
        let s = decoded(raw)
        let patterns = [
            #"!3d(-?\d{1,2}\.\d+)!4d(-?\d{1,3}\.\d+)"#,
            #"[?&](?:q|ll|sll|query|destination|daddr|center|markers)=(?:loc:)?(-?\d{1,2}\.\d+)\s*,\s*(-?\d{1,3}\.\d+)"#,
            #"/maps/(?:search|place|dir)/[^@]*?(-?\d{1,2}\.\d{3,})\s*,\s*\+?(-?\d{1,3}\.\d{3,})"#,
            #"@(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)"#,
            #"center=(-?\d{1,2}\.\d+)(?:%2C|,)(-?\d{1,3}\.\d+)"#,
            #"\[null,null,(-?\d{1,2}\.\d+),(-?\d{1,3}\.\d+)\]"#,
        ]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p) else { continue }
            let ns = s as NSString
            for m in re.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
                guard let lat = Double(ns.substring(with: m.range(at: 1))),
                      let lon = Double(ns.substring(with: m.range(at: 2))),
                      abs(lat) <= 90, abs(lon) <= 180, !(lat == 0 && lon == 0) else { continue }
                return Coord(lat: lat, lon: lon)
            }
        }
        return nil
    }

    /// Tên hoặc địa chỉ trong link (q=..., /place/Tên/, /search/Tên/), để tìm khi link không có tọa độ.
    static func placeText(in raw: String) -> String? {
        let s = decoded(raw)
        let patterns = [#"/maps/place/([^/@?]+)"#, #"/maps/search/([^/@?]+)"#, #"[?&](?:q|query|daddr|destination)=([^&]+)"#]
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p),
                  let m = re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) else { continue }
            let t = (s as NSString).substring(with: m.range(at: 1))
                .replacingOccurrences(of: "+", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, coordinate(in: "?q=" + t) == nil { return t }
        }
        return nil
    }
}
