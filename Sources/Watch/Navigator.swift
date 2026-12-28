import CoreLocation
import MapKit
import UIKit

/// Chỉ đường kiểu Apple Watch: iPhone tìm đường, theo dõi GPS và gửi chỉ dẫn rẽ sang đồng hồ qua Bluetooth.
/// Tuyến đường lấy từ OSRM trên dữ liệu OpenStreetMap (routing.openstreetmap.de), không cần khóa API.
final class Navigator: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Mode: String, CaseIterable, Identifiable {
        case car, bike, foot
        var id: String { rawValue }
        var title: String {
            switch self {
            case .car: return "Xe máy / ô tô"
            case .bike: return "Xe đạp"
            case .foot: return "Đi bộ"
            }
        }
        var symbol: String {
            switch self {
            case .car: return "car.fill"
            case .bike: return "bicycle"
            case .foot: return "figure.walk"
            }
        }
    }

    struct Place: Identifiable, Equatable {
        let id = UUID()
        let name: String
        let detail: String
        let coordinate: CLLocationCoordinate2D
        static func == (a: Place, b: Place) -> Bool { a.id == b.id }
    }

    struct Step {
        let turn: String          // mã mũi tên cho đồng hồ
        let text: String          // câu chỉ dẫn tiếng Việt
        let street: String
        let location: CLLocationCoordinate2D
        let distance: Double      // độ dài đoạn sau chỗ rẽ (m)
        let duration: Double
    }

    @Published var mode: Mode = .car
    @Published private(set) var results: [Place] = []
    @Published private(set) var destination: Place?
    @Published private(set) var active = false
    @Published private(set) var routing = false
    @Published private(set) var turn = "straight"
    @Published private(set) var instruction = ""
    @Published private(set) var distanceToTurn: Double = 0
    @Published private(set) var remaining: Double = 0
    @Published private(set) var eta: Double = 0
    @Published private(set) var preview: UIImage?
    @Published var message: String?
    /// Gửi kèm ảnh bản đồ có tuyến đường (cho đồng hồ chưa có bản đồ trên thẻ). Chậm hơn.
    @Published var sendImages = false
    /// Định vị trực tiếp: đồng hồ mở bản đồ và theo vị trí iPhone như một máy định vị riêng.
    @Published private(set) var following = false
    @Published private(set) var speedKmh: Double = 0

    weak var ble: WatchBLE?

    private let manager = CLLocationManager()
    private var steps: [Step] = []
    private var route: [CLLocationCoordinate2D] = []
    private var next = 1
    private var lastLocation: CLLocation?
    private var lastSent = Date.distantPast
    private var lastImage = Date.distantPast
    private var lastSentTurn = -1
    private var offRouteCount = 0
    private var lastReroute = Date.distantPast
    private var sendingImage = false
    private var lastLiveSent = Date.distantPast
    private var lastLiveLoc: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 3
        manager.activityType = .automotiveNavigation
    }

    // MARK: tìm điểm đến

    @MainActor func search(_ text: String) async {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        message = nil
        results = []
        if PlaceLink.containsMapsLink(q) {
            await usePlaceLink(q)
            return
        }
        let found = await findPlaces(q)
        if found.isEmpty {
            message = "Không tìm thấy \"\(q)\". Thử bớt số nhà, ghi rõ phường/quận, hoặc dán link chia sẻ từ Google Maps."
        } else if found.count == 1 {
            results = found
            await choose(found[0])
        } else {
            results = found
        }
    }

    /// Tìm địa chỉ/tên: Apple Maps trước, rồi bộ đọc địa chỉ của iPhone, rồi OpenStreetMap (tốt hơn cho địa chỉ Việt Nam).
    @MainActor private func findPlaces(_ q: String) async -> [Place] {
        let here = manager.location ?? lastLocation
        let req = MKLocalSearch.Request()
        req.naturalLanguageQuery = q
        if let here {
            req.region = MKCoordinateRegion(center: here.coordinate, latitudinalMeters: 200_000, longitudinalMeters: 200_000)
        }
        if let res = try? await MKLocalSearch(request: req).start(), !res.mapItems.isEmpty {
            return res.mapItems.prefix(8).map {
                Place(name: $0.name ?? q, detail: $0.placemark.title ?? "", coordinate: $0.placemark.coordinate)
            }
        }
        if let marks = try? await CLGeocoder().geocodeAddressString(q), !marks.isEmpty {
            let places = marks.compactMap { m -> Place? in
                guard let c = m.location?.coordinate else { return nil }
                let detail = [m.thoroughfare, m.subLocality, m.locality, m.administrativeArea].compactMap { $0 }.joined(separator: ", ")
                return Place(name: m.name ?? q, detail: detail, coordinate: c)
            }
            if !places.isEmpty { return places }
        }
        return await Self.osmSearch(q, near: here?.coordinate)
    }

    /// Tìm trên OpenStreetMap (Nominatim), không cần khóa.
    private static func osmSearch(_ q: String, near: CLLocationCoordinate2D?) async -> [Place] {
        var comps = URLComponents(string: "https://nominatim.openstreetmap.org/search")!
        comps.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "format", value: "jsonv2"),
            URLQueryItem(name: "limit", value: "8"),
            URLQueryItem(name: "countrycodes", value: "vn"),
            URLQueryItem(name: "accept-language", value: "vi"),
        ]
        if let c = near {
            comps.queryItems?.append(URLQueryItem(name: "viewbox", value: String(format: "%.3f,%.3f,%.3f,%.3f", c.longitude - 1, c.latitude + 1, c.longitude + 1, c.latitude - 1)))
        }
        guard let url = comps.url else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.setValue("SmartWatchApp/1.0 (iOS)", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let lat = Double(o["lat"] as? String ?? ""), let lon = Double(o["lon"] as? String ?? "") else { return nil }
            let full = o["display_name"] as? String ?? q
            let name = (o["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? full.components(separatedBy: ",").first ?? q
            return Place(name: name, detail: full, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }

    /// Nhận link / đoạn chia sẻ từ Google Maps (maps.app.goo.gl/..., google.com/maps/...).
    /// Link rút gọn được mở ra; nếu link không có tọa độ thì tìm theo tên/địa chỉ trong link.
    @MainActor func usePlaceLink(_ text: String) async {
        guard let url = PlaceLink.firstURL(in: text) else { message = "Không đọc được link."; return }
        var finalURL = url.absoluteString
        var body = ""
        var req = URLRequest(url: url, timeoutInterval: 15)
        // Giả làm Safari trên iPhone để Google trả về trang có tọa độ thay vì trang mở app.
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 15_8 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.6 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        req.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        if let (data, resp) = try? await URLSession.shared.data(for: req) {
            if let u = resp.url { finalURL = u.absoluteString }
            body = String(decoding: data.prefix(600_000), as: UTF8.self)
        }
        let name = PlaceLink.placeText(in: finalURL) ?? PlaceLink.placeText(in: url.absoluteString)
        let pasted = PlaceLink.textOutsideLink(text)
        if let c = PlaceLink.coordinate(in: finalURL) ?? PlaceLink.coordinate(in: url.absoluteString) ?? PlaceLink.coordinate(in: body) {
            let title = name ?? (pasted.isEmpty ? "Điểm trong Google Maps" : pasted)
            let p = Place(name: title, detail: String(format: "%.5f, %.5f", c.lat, c.lon),
                          coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon))
            results = [p]
            await choose(p)
            return
        }
        // Không có tọa độ: tìm theo tên trong link hoặc chữ dán kèm.
        for q in [name, pasted.isEmpty ? nil : pasted].compactMap({ $0 }) {
            let found = await findPlaces(q)
            if let first = found.first {
                results = found
                if found.count == 1 { await choose(first) }
                return
            }
        }
        message = body.isEmpty
            ? "Không mở được link (mạng?). Thử lại, hoặc gõ tên địa điểm."
            : "Link không có tọa độ. Trong Google Maps, chọn địa điểm, bấm Chia sẻ rồi Sao chép liên kết, hoặc gõ tên địa điểm."
    }

    static func coordinate(inGoogleURL s: String) -> CLLocationCoordinate2D? {
        PlaceLink.coordinate(in: s).map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
    }

    @MainActor func choose(_ place: Place) async {
        destination = place
        results = []
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        manager.startUpdatingLocation()
        // Chờ có vị trí đầu tiên để tính tuyến.
        for _ in 0..<20 where (manager.location ?? lastLocation) == nil {
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        await computeRoute()
        if !active && !following { manager.stopUpdatingLocation() }
    }

    // MARK: tuyến đường

    @MainActor private func computeRoute() async {
        guard let dest = destination else { return }
        guard let here = manager.location ?? lastLocation else {
            message = "Chưa có vị trí GPS. Cho phép app dùng Vị trí."
            return
        }
        routing = true
        defer { routing = false }
        let profile = mode == .car ? "routed-car" : mode == .bike ? "routed-bike" : "routed-foot"
        let coords = String(format: "%.6f,%.6f;%.6f,%.6f", here.coordinate.longitude, here.coordinate.latitude,
                            dest.coordinate.longitude, dest.coordinate.latitude)
        guard let url = URL(string: "https://routing.openstreetmap.de/\(profile)/route/v1/driving/\(coords)?overview=full&geometries=polyline&steps=true")
        else { return }
        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 20
            let (data, _) = try await URLSession.shared.data(for: req)
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let r = (obj["routes"] as? [[String: Any]])?.first,
                  let geometry = r["geometry"] as? String,
                  let legs = r["legs"] as? [[String: Any]] else {
                message = "Không tìm được đường đi tới \(dest.name)."
                return
            }
            route = Polyline.decode(geometry)
            steps = legs.flatMap { ($0["steps"] as? [[String: Any]]) ?? [] }.compactMap(Self.parseStep)
            next = min(1, max(steps.count - 1, 0))
            remaining = r["distance"] as? Double ?? 0
            eta = r["duration"] as? Double ?? 0
            updateBanner(from: here)
            preview = await snapshot(center: here.coordinate, heading: 0)
            if active { await sendRoute() }
        } catch {
            message = "Không tải được tuyến đường: \(error.localizedDescription)"
        }
    }

    private static func parseStep(_ s: [String: Any]) -> Step? {
        guard let m = s["maneuver"] as? [String: Any], let loc = m["location"] as? [Double], loc.count == 2 else { return nil }
        let type = m["type"] as? String ?? ""
        let mod = m["modifier"] as? String ?? ""
        let name = s["name"] as? String ?? ""
        let exit = m["exit"] as? Int
        var turn = "straight"
        var verb = "Đi tiếp"
        let side: String = mod.contains("left") ? "trái" : mod.contains("right") ? "phải" : ""
        switch type {
        case "depart": turn = "depart"; verb = "Xuất phát"
        case "arrive": turn = "arrive"; verb = "Đến nơi"
        case "roundabout", "rotary", "roundabout turn":
            turn = "roundabout"; verb = exit.map { "Vào vòng xuyến, ra lối thứ \($0)" } ?? "Vào vòng xuyến"
        case "fork": turn = side == "trái" ? "slight_left" : "slight_right"; verb = "Đi theo nhánh \(side)"
        case "merge": turn = side == "trái" ? "slight_left" : "slight_right"; verb = "Nhập làn"
        case "end of road": turn = side == "trái" ? "left" : "right"; verb = "Cuối đường rẽ \(side)"
        default:
            switch mod {
            case "left": turn = "left"; verb = "Rẽ trái"
            case "right": turn = "right"; verb = "Rẽ phải"
            case "slight left": turn = "slight_left"; verb = "Chếch trái"
            case "slight right": turn = "slight_right"; verb = "Chếch phải"
            case "sharp left": turn = "sharp_left"; verb = "Rẽ gắt trái"
            case "sharp right": turn = "sharp_right"; verb = "Rẽ gắt phải"
            case "uturn": turn = "uturn"; verb = "Quay đầu"
            default: turn = "straight"; verb = "Đi thẳng"
            }
        }
        let text = name.isEmpty || type == "arrive" ? verb : "\(verb) vào \(name)"
        return Step(turn: turn, text: text, street: name, location: CLLocationCoordinate2D(latitude: loc[1], longitude: loc[0]),
                    distance: s["distance"] as? Double ?? 0, duration: s["duration"] as? Double ?? 0)
    }

    // MARK: bắt đầu, kết thúc

    @MainActor func start() async {
        guard destination != nil else { message = "Chọn điểm đến trước."; return }
        guard ble?.state == .connected else { message = "Nối đồng hồ trước khi chỉ đường."; return }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        active = true
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        manager.activityType = mode == .foot ? .fitness : .automotiveNavigation
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
        lastSentTurn = -1
        if route.isEmpty { await computeRoute() } else { await sendRoute() }
    }

    // MARK: định vị trực tiếp

    /// Bật định vị: đồng hồ tự mở bản đồ, vị trí và hướng đi cập nhật khoảng 1 giây một lần.
    @MainActor func startFollowing() async {
        guard ble?.state == .connected else { message = "Nối đồng hồ trước khi định vị."; return }
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        if manager.authorizationStatus == .denied || manager.authorizationStatus == .restricted {
            message = "App cần quyền Vị trí. Vào Cài đặt iPhone > SmartWatch > Vị trí."
            return
        }
        following = true
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        manager.startUpdatingHeading()
        lastLiveSent = .distantPast
        _ = await ble?.sendJSON(["t": "map", "open": true, "follow": true])
        if let here = manager.location ?? lastLocation { await sendLive(here, force: true) }
    }

    @MainActor func stopFollowing() async {
        following = false
        if !active {
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
            manager.allowsBackgroundLocationUpdates = false
        }
        if let ble, ble.state == .connected { _ = await ble.sendJSON(["t": "map", "follow": false]) }
    }

    /// Gửi vị trí trực tiếp: tối đa 1 lần/giây, hoặc ngay khi đi được hơn 8 m.
    @MainActor private func sendLive(_ loc: CLLocation, force: Bool) async {
        guard let ble, ble.state == .connected else { return }
        let moved = lastLiveLoc.map { loc.distance(from: $0) } ?? .infinity
        let elapsed = Date().timeIntervalSince(lastLiveSent)
        guard force || elapsed >= 2 || (elapsed >= 1 && moved >= 8) else { return }
        lastLiveSent = Date()
        lastLiveLoc = loc
        let heading = loc.course >= 0 ? loc.course : (manager.heading?.trueHeading ?? -1)
        speedKmh = max(0, loc.speed) * 3.6
        var obj: [String: Any] = ["t": "loc", "lat": loc.coordinate.latitude, "lon": loc.coordinate.longitude,
                                  "acc": Int(loc.horizontalAccuracy), "spd": Int(speedKmh.rounded()), "live": true]
        if heading >= 0 { obj["hdg"] = Int(heading.rounded()) }
        if loc.verticalAccuracy >= 0 { obj["alt"] = Int(loc.altitude.rounded()) }
        _ = await ble.sendJSON(obj)
    }

    @MainActor func stop() async {
        active = false
        if !following {
            manager.stopUpdatingLocation()
            manager.stopUpdatingHeading()
            manager.allowsBackgroundLocationUpdates = false
        }
        if let ble, ble.state == .connected { _ = await ble.sendJSON(["t": "nav_end"]) }
    }

    /// Gửi tuyến đường một lần (polyline đã rút gọn, chia nhỏ dưới 512 byte mỗi lệnh).
    @MainActor private func sendRoute() async {
        guard let ble, ble.state == .connected, !route.isEmpty else { return }
        let simple = Polyline.simplify(route, tolerance: 0.00008, maxPoints: 400)
        let encoded = Polyline.encode(simple)
        let chunks = stride(from: 0, to: encoded.count, by: 380).map { i -> String in
            let a = encoded.index(encoded.startIndex, offsetBy: i)
            let b = encoded.index(a, offsetBy: min(380, encoded.count - i))
            return String(encoded[a..<b])
        }
        for (i, c) in chunks.enumerated() {
            var obj: [String: Any] = ["t": "route", "i": i, "n": chunks.count, "p": c]
            if i == 0 {
                obj["name"] = String((destination?.name ?? "").utf8Prefix(60))
                if let d = destination { obj["dlat"] = d.coordinate.latitude; obj["dlon"] = d.coordinate.longitude }
            }
            guard await ble.sendJSON(obj) else { return }
        }
        if let here = manager.location ?? lastLocation { await sendNav(here, force: true) }
    }

    // MARK: theo dõi vị trí

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy < 80 else { return }
        lastLocation = loc
        if following && !active { Task { @MainActor in await sendLive(loc, force: false) } }
        guard active, !steps.isEmpty else { return }
        updateBanner(from: loc)
        Task { @MainActor in
            await checkOffRoute(loc)
            await sendNav(loc, force: false)
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        if manager.authorizationStatus == .denied { message = "App cần quyền Vị trí để chỉ đường." }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    private func updateBanner(from loc: CLLocation) {
        guard !steps.isEmpty else { return }
        // Đã tới gần chỗ rẽ thì chuyển sang chỗ rẽ kế tiếp.
        while next < steps.count - 1,
              loc.distance(from: CLLocation(latitude: steps[next].location.latitude, longitude: steps[next].location.longitude)) < 18 {
            next += 1
        }
        let s = steps[min(next, steps.count - 1)]
        distanceToTurn = loc.distance(from: CLLocation(latitude: s.location.latitude, longitude: s.location.longitude))
        let after = steps.suffix(from: min(next, steps.count - 1))
        remaining = distanceToTurn + after.dropFirst().reduce(0) { $0 + $1.distance }
        let speed = mode == .car ? 8.0 : mode == .bike ? 4.5 : 1.3
        eta = remaining / max(loc.speed > 1 ? loc.speed : speed, 0.5)
        turn = s.turn
        instruction = s.text
        if s.turn == "arrive", distanceToTurn < 25 { instruction = "Đã đến \(destination?.name ?? "nơi")" }
    }

    @MainActor private func checkOffRoute(_ loc: CLLocation) async {
        guard route.count > 1 else { return }
        let d = Polyline.distance(from: loc.coordinate, to: route)
        offRouteCount = d > 60 ? offRouteCount + 1 : 0
        if offRouteCount >= 3, Date().timeIntervalSince(lastReroute) > 20 {
            offRouteCount = 0
            lastReroute = Date()
            await computeRoute()
        }
    }

    @MainActor private func sendNav(_ loc: CLLocation, force: Bool) async {
        guard let ble, ble.state == .connected, !ble.busy else { return }
        let now = Date()
        let changed = next != lastSentTurn
        guard force || changed || now.timeIntervalSince(lastSent) >= 1.0 else { return }
        lastSent = now
        lastSentTurn = next
        let heading = loc.course >= 0 ? loc.course : (manager.heading?.trueHeading ?? 0)
        let s = steps[min(next, steps.count - 1)]
        let obj: [String: Any] = [
            "t": "nav",
            "lat": (loc.coordinate.latitude * 1e6).rounded() / 1e6,
            "lon": (loc.coordinate.longitude * 1e6).rounded() / 1e6,
            "hdg": Int(heading),
            "spd": Int(max(loc.speed, 0) * 3.6),
            "turn": s.turn,
            "dist": Int(distanceToTurn),
            "text": String(instruction.utf8Prefix(90)),
            "street": String(s.street.utf8Prefix(50)),
            "remain": Int(remaining),
            "eta": Int(eta)
        ]
        _ = await ble.sendJSON(obj)
        if sendImages, !sendingImage, now.timeIntervalSince(lastImage) > 8 {
            sendingImage = true
            lastImage = now
            if let img = await snapshot(center: loc.coordinate, heading: heading), let jpeg = WatchMedia.screenJPEG(from: img, fill: true) {
                preview = img
                _ = await ble.sendImage(jpeg, save: false)
            }
            sendingImage = false
        }
    }

    // MARK: ảnh bản đồ có tuyến (xem trước, hoặc gửi khi đồng hồ chưa có bản đồ trên thẻ)

    @MainActor func snapshot(center: CLLocationCoordinate2D, heading: Double) async -> UIImage? {
        let size = WatchMedia.size
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, latitudinalMeters: 450, longitudinalMeters: 600)
        if route.count > 1, !active {
            let rect = route.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: MKMapPoint($1), size: MKMapSize(width: 1, height: 1))) }
            options.mapRect = rect.insetBy(dx: -rect.width * 0.15 - 300, dy: -rect.height * 0.15 - 300)
        }
        options.size = size
        options.scale = 1
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        guard let snap = try? await MKMapSnapshotter(options: options).start() else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let pts = route.map { snap.point(for: $0) }
        let me = snap.point(for: center)
        let dest = destination.map { snap.point(for: $0.coordinate) }
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            snap.image.draw(at: .zero)
            let cg = ctx.cgContext
            if pts.count > 1 {
                cg.setLineCap(.round); cg.setLineJoin(.round)
                cg.setStrokeColor(UIColor.white.withAlphaComponent(0.9).cgColor); cg.setLineWidth(9)
                cg.addLines(between: pts); cg.strokePath()
                cg.setStrokeColor(UIColor.systemBlue.cgColor); cg.setLineWidth(6)
                cg.addLines(between: pts); cg.strokePath()
            }
            if let d = dest {
                UIColor.systemRed.setFill()
                cg.fillEllipse(in: CGRect(x: d.x - 7, y: d.y - 7, width: 14, height: 14))
            }
            // Mũi tên vị trí theo hướng đi.
            cg.saveGState()
            cg.translateBy(x: me.x, y: me.y)
            cg.rotate(by: CGFloat(heading * .pi / 180))
            let arrow = UIBezierPath()
            arrow.move(to: CGPoint(x: 0, y: -12)); arrow.addLine(to: CGPoint(x: 9, y: 10))
            arrow.addLine(to: CGPoint(x: 0, y: 5)); arrow.addLine(to: CGPoint(x: -9, y: 10)); arrow.close()
            UIColor.white.setStroke(); arrow.lineWidth = 3; arrow.stroke()
            UIColor.systemBlue.setFill(); arrow.fill()
            cg.restoreGState()
        }
    }
}

/// Mã hóa đường đi kiểu Google polyline (5 chữ số thập phân) để gửi Bluetooth gọn.
enum Polyline {
    static func decode(_ s: String) -> [CLLocationCoordinate2D] {
        var out: [CLLocationCoordinate2D] = []
        let bytes = Array(s.utf8)
        var i = 0, lat = 0, lon = 0
        func next() -> Int? {
            var result = 0, shift = 0
            while i < bytes.count {
                let b = Int(bytes[i]) - 63
                i += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { return (result & 1) != 0 ? ~(result >> 1) : (result >> 1) }
            }
            return nil
        }
        while i < bytes.count {
            guard let dlat = next(), let dlon = next() else { break }
            lat += dlat; lon += dlon
            out.append(CLLocationCoordinate2D(latitude: Double(lat) / 1e5, longitude: Double(lon) / 1e5))
        }
        return out
    }

    static func encode(_ pts: [CLLocationCoordinate2D]) -> String {
        var out = ""
        var plat = 0, plon = 0
        func put(_ v: Int) {
            var v = v < 0 ? ~(v << 1) : (v << 1)
            while v >= 0x20 {
                out.unicodeScalars.append(UnicodeScalar(UInt8((0x20 | (v & 0x1F)) + 63)))
                v >>= 5
            }
            out.unicodeScalars.append(UnicodeScalar(UInt8(v + 63)))
        }
        for p in pts {
            let lat = Int((p.latitude * 1e5).rounded()), lon = Int((p.longitude * 1e5).rounded())
            put(lat - plat); put(lon - plon)
            plat = lat; plon = lon
        }
        return out
    }

    /// Rút gọn đường (Douglas-Peucker), tăng sai số tới khi còn tối đa maxPoints điểm.
    static func simplify(_ pts: [CLLocationCoordinate2D], tolerance: Double, maxPoints: Int) -> [CLLocationCoordinate2D] {
        guard pts.count > 2 else { return pts }
        var tol = tolerance
        var result = pts
        repeat {
            result = dp(pts, tol)
            tol *= 1.6
        } while result.count > maxPoints
        return result
    }

    private static func dp(_ pts: [CLLocationCoordinate2D], _ tol: Double) -> [CLLocationCoordinate2D] {
        var keep = [Bool](repeating: false, count: pts.count)
        keep[0] = true; keep[pts.count - 1] = true
        var stack = [(0, pts.count - 1)]
        while let (a, b) = stack.popLast() {
            var maxD = 0.0, idx = -1
            for k in (a + 1)..<b {
                let d = segDist(pts[k], pts[a], pts[b])
                if d > maxD { maxD = d; idx = k }
            }
            if idx >= 0, maxD > tol { keep[idx] = true; stack.append((a, idx)); stack.append((idx, b)) }
        }
        return pts.enumerated().filter { keep[$0.offset] }.map { $0.element }
    }

    private static func segDist(_ p: CLLocationCoordinate2D, _ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let k = cos(p.latitude * .pi / 180)
        let px = p.longitude * k, py = p.latitude, ax = a.longitude * k, ay = a.latitude, bx = b.longitude * k, by = b.latitude
        let dx = bx - ax, dy = by - ay
        let len = dx * dx + dy * dy
        var t = len > 0 ? ((px - ax) * dx + (py - ay) * dy) / len : 0
        t = max(0, min(1, t))
        let cx = ax + t * dx - px, cy = ay + t * dy - py
        return (cx * cx + cy * cy).squareRoot()
    }

    /// Khoảng cách (m) gần đúng từ một điểm tới đường.
    static func distance(from p: CLLocationCoordinate2D, to line: [CLLocationCoordinate2D]) -> Double {
        var best = Double.greatestFiniteMagnitude
        for i in 0..<(line.count - 1) { best = min(best, segDist(p, line[i], line[i + 1])) }
        return best * 111_320
    }
}
