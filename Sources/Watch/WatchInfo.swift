import CoreLocation
import CoreMotion
import Foundation
import UIKit

/// Thông tin cho mặt đồng hồ: thời tiết (Open-Meteo, không cần khóa), số bước (iPhone đếm), pin iPhone.
/// Gửi lệnh {"t":"info",...}; trường nào không lấy được thì bỏ qua.
enum WatchInfo {
    private static let pedometer = CMPedometer()

    @MainActor static func collect(location: CLLocation?) async -> [String: Any] {
        // Giờ hiện tại để đồng hồ chỉnh giờ và báo nhắc việc đúng lúc.
        var info: [String: Any] = ["t": "info", "epoch": Int(Date().timeIntervalSince1970),
                                   "tz": TimeZone.current.secondsFromGMT()]
        UIDevice.current.isBatteryMonitoringEnabled = true
        let level = UIDevice.current.batteryLevel
        if level >= 0 { info["batt"] = Int((level * 100).rounded()) }
        if let steps = await stepsToday() { info["steps"] = steps }
        if let loc = location {
            if let w = try? await weather(loc.coordinate) {
                for (k, v) in w { info[k] = v }
            }
            if let city = await cityName(loc) { info["city"] = String(city.prefix(24)) }
        }
        return info
    }

    private static func stepsToday() async -> Int? {
        guard CMPedometer.isStepCountingAvailable() else { return nil }
        let start = Calendar.current.startOfDay(for: Date())
        return await withCheckedContinuation { cont in
            pedometer.queryPedometerData(from: start, to: Date()) { data, _ in
                cont.resume(returning: data?.numberOfSteps.intValue)
            }
        }
    }

    private static func cityName(_ loc: CLLocation) async -> String? {
        let marks = try? await CLGeocoder().reverseGeocodeLocation(loc, preferredLocale: Locale(identifier: "vi_VN"))
        guard let m = marks?.first else { return nil }
        return m.locality ?? m.subAdministrativeArea ?? m.administrativeArea
    }

    private static func weather(_ c: CLLocationCoordinate2D) async throws -> [String: Any] {
        var comps = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        comps.queryItems = [
            URLQueryItem(name: "latitude", value: String(format: "%.3f", c.latitude)),
            URLQueryItem(name: "longitude", value: String(format: "%.3f", c.longitude)),
            URLQueryItem(name: "current", value: "temperature_2m,weather_code"),
            URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min"),
            URLQueryItem(name: "forecast_days", value: "1"),
            URLQueryItem(name: "timezone", value: "auto")
        ]
        var req = URLRequest(url: comps.url!)
        req.timeoutInterval = 15
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        var out: [String: Any] = [:]
        if let cur = obj["current"] as? [String: Any] {
            if let t = cur["temperature_2m"] as? Double { out["temp"] = Int(t.rounded()) }
            if let code = cur["weather_code"] as? Int { out["cond"] = condition(code) }
        }
        if let d = obj["daily"] as? [String: Any] {
            if let hi = (d["temperature_2m_max"] as? [Double])?.first { out["hi"] = Int(hi.rounded()) }
            if let lo = (d["temperature_2m_min"] as? [Double])?.first { out["lo"] = Int(lo.rounded()) }
        }
        return out
    }

    /// Mã thời tiết WMO sang chữ ngắn.
    static func condition(_ code: Int) -> String {
        switch code {
        case 0: return "Nắng"
        case 1, 2: return "Ít mây"
        case 3: return "Nhiều mây"
        case 45, 48: return "Sương mù"
        case 51...57: return "Mưa phùn"
        case 61...67, 80...82: return "Mưa"
        case 71...77, 85, 86: return "Tuyết"
        case 95...99: return "Dông"
        default: return "--"
        }
    }
}
