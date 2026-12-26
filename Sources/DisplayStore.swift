import SwiftUI

/// Trạng thái dùng chung của app.
@MainActor
final class DisplayStore: ObservableObject {
    enum Connection { case searching, connected, offline }

    @Published private(set) var connection = Connection.searching
    @Published private(set) var weather: Weather?
    @Published private(set) var gallery: Gallery?
    @Published private(set) var wifi: WifiStatus?
    @Published private(set) var sleep: SleepSettings?
    @Published private(set) var gifEnabled = false
    @Published private(set) var gifData: Data?
    @Published private(set) var thumbnails: [Int: UIImage] = [:]
    @Published private(set) var busy: String?      // việc đang làm, hiện trên màn hình
    @Published var errorText: String?

    @AppStorage("host") private(set) var host = DisplayAPI.accessPointHost
    private let api: DisplayAPI
    private var connecting = false

    init() {
        api = DisplayAPI(host: UserDefaults.standard.string(forKey: "host") ?? DisplayAPI.accessPointHost)
    }

    // MARK: Kết nối

    /// Thử địa chỉ đã lưu trước, sau đó thử WiFi riêng của mạch.
    func connect() async {
        guard !connecting else { return }
        connecting = true
        defer { connecting = false }
        if connection != .connected { connection = .searching }

        for candidate in host == DisplayAPI.accessPointHost ? [host] : [host, DisplayAPI.accessPointHost] {
            await api.setHost(candidate)
            guard (try? await api.clock()) != nil else { continue }
            connection = .connected
            try? await api.setTime(Date())
            await refresh()
            return
        }
        await api.setHost(host)
        connection = .offline
    }

    func useHost(_ newHost: String) async {
        let clean = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        host = clean.isEmpty ? DisplayAPI.accessPointHost : clean
        connection = .searching
        await connect()
    }

    func refresh() async {
        do {
            weather = try await api.weather()
            sleep = try await api.sleep()
            wifi = try await api.wifi()
            rememberHomeAddress()
            gifEnabled = try await api.gif().enabled
            try await reloadGallery()
        } catch {
            connection = .offline
        }
    }

    /// Mạch đã vào WiFi nhà: nhớ địa chỉ mới để lần sau app tự tìm thấy.
    private func rememberHomeAddress() {
        if let wifi, wifi.connected, !wifi.ip.isEmpty { host = wifi.ip }
    }

    // MARK: Ảnh nền

    private func reloadGallery() async throws {
        let latest = try await api.gallery()
        gallery = latest
        thumbnails = thumbnails.filter { latest.images.contains($0.key) }
        for index in latest.images where thumbnails[index] == nil {
            if let data = try? await api.thumbnail(index) { thumbnails[index] = UIImage(data: data) }
        }
    }

    func addPhoto(_ image: UIImage) async {
        await perform("Đang gửi ảnh...") {
            guard let jpeg = MediaTools.screenJPEG(from: image) else { throw DisplayError.badAnswer }
            try await self.api.uploadPhoto(jpeg)
            try await self.reloadGallery()
        }
    }

    func showPhoto(_ index: Int) async {
        await perform("Đang đổi ảnh...") {
            try await self.api.select(index)
            try await self.reloadGallery()
        }
    }

    func deletePhoto(_ index: Int) async {
        await perform("Đang xóa ảnh...") {
            try await self.api.delete(index)
            self.thumbnails[index] = nil
            try await self.reloadGallery()
        }
    }

    func setSlideshow(enabled: Bool, seconds: Int) async {
        await perform("Đang lưu...") {
            try await self.api.setSlideshow(enabled: enabled, seconds: seconds)
            try await self.reloadGallery()
        }
    }

    // MARK: GIF

    func loadGif() async {
        guard connection == .connected else { return }
        gifData = try? await api.gifData()
    }

    func addGif(_ data: Data) async {
        await perform("Đang gửi GIF...") {
            guard let small = MediaTools.screenGIF(from: data) else { throw DisplayError.badAnswer }
            try await self.api.uploadGif(small)
            self.gifEnabled = true
            self.gifData = small
        }
    }

    func setGif(enabled: Bool) async {
        await perform("Đang lưu...") {
            try await self.api.setGif(enabled: enabled)
            self.gifEnabled = enabled
        }
    }

    /// Xóa GIF của người dùng, quay lại GIF có sẵn của mạch.
    func resetGif() async {
        await perform("Đang xóa GIF...") {
            try await self.api.deleteGif()
            try await self.api.setGif(enabled: true)
            self.gifEnabled = true
            self.gifData = try? await self.api.gifData()
        }
    }

    // MARK: WiFi và chế độ ngủ

    func scanWifi() async -> [WifiNetwork] {
        var found: [WifiNetwork] = []
        await perform("Đang tìm WiFi...") { found = try await self.api.scanWifi() }
        return found
    }

    /// Gửi tên và mật khẩu, rồi chờ mạch báo kết quả.
    func joinWifi(ssid: String, password: String) async -> Bool {
        var joined = false
        await perform("Mạch đang vào \(ssid)...") {
            try await self.api.joinWifi(ssid: ssid, password: password)
            for _ in 0..<15 {
                try await Task.sleep(nanoseconds: 2_000_000_000)
                // Sóng có thể rớt vài giây khi mạch đổi kênh.
                guard let status = try? await self.api.wifi() else { continue }
                self.wifi = status
                if status.connected { joined = true; break }
                if status.state == "failed" { break }
            }
            self.rememberHomeAddress()
        }
        return joined
    }

    func setSleep(enabled: Bool, minutes: Int, clock: Bool) async {
        await perform("Đang lưu...") {
            try await self.api.setSleep(enabled: enabled, minutes: minutes, clock: clock)
            self.sleep = try await self.api.sleep()
        }
    }

    private func perform(_ title: String, _ work: @escaping () async throws -> Void) async {
        guard busy == nil else { return }
        busy = title
        defer { busy = nil }
        do {
            try await work()
        } catch {
            errorText = error.localizedDescription
            if case DisplayError.notReachable = error { connection = .offline }
        }
    }
}
