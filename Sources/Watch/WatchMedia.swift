import CoreLocation
import MapKit
import UIKit

/// Ảnh cho màn hình đồng hồ: 320x240, giữ tỉ lệ, nền đen.
enum WatchMedia {
    static let size = CGSize(width: 320, height: 240)

    static func screenJPEG(from image: UIImage, fill: Bool) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let out = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.black.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let sx = size.width / image.size.width, sy = size.height / image.size.height
            let r = fill ? max(sx, sy) : min(sx, sy)
            let w = image.size.width * r, h = image.size.height * r
            image.draw(in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        for q in [0.85, 0.75, 0.6, 0.45] {
            if let d = out.jpegData(compressionQuality: q), d.count <= 60 * 1024 { return d }
        }
        return out.jpegData(compressionQuality: 0.3)
    }

    /// Chụp bản đồ Apple Maps quanh vị trí, có chấm đỏ ở giữa.
    static func mapSnapshot(center: CLLocationCoordinate2D, spanMeters: Double) async throws -> Data? {
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: center, latitudinalMeters: spanMeters * 0.75, longitudinalMeters: spanMeters)
        options.size = size
        options.scale = 1
        options.traitCollection = UITraitCollection(userInterfaceStyle: .dark)
        let snap = try await MKMapSnapshotter(options: options).start()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            snap.image.draw(at: .zero)
            let p = snap.point(for: center)
            UIColor.white.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: p.x - 8, y: p.y - 8, width: 16, height: 16))
            UIColor.systemRed.setFill()
            ctx.cgContext.fillEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
        }
        return img.jpegData(compressionQuality: 0.8)
    }
}

/// Lấy vị trí hiện tại của iPhone một lần.
final class OneShotLocation: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var cont: CheckedContinuation<CLLocation?, Never>?

    @MainActor func current() async -> CLLocation? {
        await withCheckedContinuation { c in
            cont = c
            manager.delegate = self
            manager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
            switch manager.authorizationStatus {
            case .notDetermined: manager.requestWhenInUseAuthorization()
            case .denied, .restricted: finish(nil)
            default: manager.requestLocation()
            }
        }
    }

    private func finish(_ l: CLLocation?) {
        if let c = cont { cont = nil; c.resume(returning: l) }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: if cont != nil { manager.requestLocation() }
        case .denied, .restricted: finish(nil)
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        finish(locations.last)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish(nil)
    }
}
