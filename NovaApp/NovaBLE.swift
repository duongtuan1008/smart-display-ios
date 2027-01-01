import CoreBluetooth
import SwiftUI

/// Trạng thái Nova OS gửi về mỗi khi có thay đổi (main/ui/ui_remote.c trong firmware).
struct NovaState: Decodable, Equatable {
    struct Music: Decodable, Equatable { var on: Bool; var p: Bool; var n: String; var pc: Int }
    struct Phone: Decodable, Equatable { var link: Int; var media: Bool; var p: Bool; var n: String; var by: String }
    var v: String
    var bright: Int
    var vol: Int
    var bat: Int
    var sd: Int
    var wifi: Bool
    var notify: Bool
    var frame: Bool
    var screen: Bool
    /// Mỗi bit là một ô đang ẩn trên màn hình chính.
    var hide: Int
    var wall: String
    var page: String?
    var m: Music
    var ph: Phone
    /// Nova OS 0.5 trở lên. st: 0 tắt, 1 đang mở, 2 sẵn sàng, 3 đang chụp, 4 lỗi; c: số ảnh đã chụp; n: ảnh mới nhất.
    struct Camera: Decodable, Equatable { var ok: Bool; var st: Int; var c: Int; var n: String; var err: String }
    var cam: Camera?
    /// Nova OS 0.6 trở lên, máy chủ nhà. st: 0 chưa đăng nhập, 1 đang đăng nhập, 2 đã đăng nhập; code: cần mã 6 số.
    struct House: Decodable, Equatable { var st: Int; var url: String; var u: String; var code: Bool; var err: String }
    var house: House?
    /// Wi-Fi của máy. st: 3 là đã nối.
    struct Net: Decodable, Equatable { var on: Bool; var st: Int; var id: String }
    var net: Net?
    var th: String
    /// [tên, màu nền, màu nhấn]
    var ths: [[String]]
}

struct NovaList: Decodable { var dir: String; var at: Int; var n: Int; var names: [String] }

/// Ghép các gói STAT: byte đầu là cờ (bit 0 = gói cuối, bit 1 = gói đầu), sau đó là một đoạn JSON.
struct NovaPackets {
    private var buffer: Data?

    mutating func add(_ packet: Data) -> Data? {
        guard let flags = packet.first else { return nil }
        if flags & 2 != 0 { buffer = Data() }
        guard buffer != nil else { return nil }
        buffer?.append(packet.dropFirst())
        guard flags & 1 != 0, let whole = buffer else {
            if (buffer?.count ?? 0) > 16384 { buffer = nil }
            return nil
        }
        buffer = nil
        return whole
    }
}

/// Ghép tệp ảnh: gói có cờ bit 2, tên và kích thước tới trước trong gói JSON {"t":"file"}.
struct NovaFile {
    let name: String
    let size: Int
    private(set) var data = Data()

    init(name: String, size: Int) {
        self.name = name
        self.size = size
        data.reserveCapacity(size)
    }
    /// true khi đã nhận gói cuối.
    mutating func add(_ packet: Data) -> Bool {
        guard let flags = packet.first else { return false }
        if flags & 2 != 0 { data.removeAll(keepingCapacity: true) }
        data.append(packet.dropFirst())
        return flags & 1 != 0 || data.count > size
    }
}

struct NovaPhoto: Identifiable, Equatable { var id: String; var data: Data }

/// Nối Bluetooth với máy chạy Nova OS để điều khiển.
final class NovaBLE: NSObject, ObservableObject {
    enum Link: Equatable { case off, idle, searching, connecting, ready }

    static let service = CBUUID(string: "7A0B2001-3C4D-4E5F-8A9B-5357415443A1")
    static let ctrlID = CBUUID(string: "7A0B2002-3C4D-4E5F-8A9B-5357415443A1")
    static let statID = CBUUID(string: "7A0B2004-3C4D-4E5F-8A9B-5357415443A1")
    private static let lastKey = "nova.lastPeripheral"

    @Published private(set) var link: Link = .off
    @Published private(set) var name = ""
    @Published var state: NovaState?
    /// Tên tệp trên thẻ, theo thư mục "music", "photos", "videos".
    @Published private(set) var files: [String: [String]] = [:]
    @Published var message: String?
    /// Ảnh đang tải từ thẻ nhớ (0...1), nil khi không tải.
    @Published private(set) var progress: Double?
    @Published var photo: NovaPhoto?
    /// Đang chờ ảnh vừa bấm chụp từ app.
    @Published private(set) var shooting = false

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var ctrl: CBCharacteristic?
    private var packets = NovaPackets()
    private var attempt = 0
    private var stopped = false
    private var file: NovaFile?
    private var shotsBefore = 0
    private var job = 0
    /// Số lần nối rồi rớt ngay liên tiếp: iPhone đang dùng khóa ghép đã hỏng.
    private var drops = 0
    private var linkedAt = Date.distantPast

    /// Chỉ xin quyền Bluetooth khi người dùng mở trang này.
    func open() {
        stopped = false
        drops = 0
        guard let c = central else {
            central = CBCentralManager(delegate: self, queue: .main)
            return
        }
        guard c.state == .poweredOn, peripheral == nil else { return }
        find(c)
    }

    func close() {
        stopped = true
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) } else if link != .off { link = .idle }
    }

    func send(_ object: [String: Any]) {
        guard let p = peripheral, let c = ctrl, let data = try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes) else { return }
        guard data.count <= 512 else { message = "Nội dung quá dài."; return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    func loadFiles(_ dir: String) {
        files[dir] = nil
        send(["t": "ls", "dir": dir, "at": 0])
    }

    /// Chụp trên máy rồi tự tải ảnh về.
    func shoot() {
        guard let cam = state?.cam, !shooting, progress == nil else { return }
        shotsBefore = cam.c
        shooting = true
        send(["t": "cam", "a": "shoot"])
        job += 1
        let mine = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self = self, self.job == mine, self.shooting else { return }
            self.shooting = false
            self.message = "Máy chưa chụp được ảnh. Hãy xem thông báo trên màn của máy rồi thử lại."
        }
    }

    func pull(_ name: String) {
        guard link == .ready else { return }
        job += 1
        file = nil
        progress = 0
        send(["t": "pull", "name": name])
        watch(job, 0)
    }

    func cancelPull() {
        job += 1
        file = nil
        progress = nil
    }

    /// Không thêm byte nào trong 10 giây thì bỏ.
    private func watch(_ mine: Int, _ had: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.job == mine, self.progress != nil else { return }
            let now = self.file?.data.count ?? 0
            if now > had { self.watch(mine, now) } else {
                self.cancelPull()
                self.message = "Tải ảnh bị ngắt. Hãy để điện thoại gần máy rồi thử lại."
            }
        }
    }

    private func receive(part: Data) {
        guard var f = file else { return }
        file = nil                                  // tránh sao chép cả vùng dữ liệu mỗi gói
        let done = f.add(part)
        guard done else {
            let p = Double(f.data.count) / Double(max(f.size, 1))
            if p - (progress ?? 0) >= 0.02 { progress = p }
            file = f
            return
        }
        job += 1
        progress = nil
        if f.data.count == f.size { photo = NovaPhoto(id: f.name, data: f.data) } else { message = "Ảnh tải về bị thiếu. Hãy thử lại." }
    }

    private func find(_ c: CBCentralManager) {
        // Máy đã nối với iPhone để nhận thông báo thì không quảng bá nữa, nên hỏi iOS trước khi quét.
        if let p = c.retrieveConnectedPeripherals(withServices: [Self.service]).first { connect(p, c); return }
        link = .searching
        c.scanForPeripherals(withServices: [Self.service])
        attempt += 1
        let mine = attempt
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self = self, self.attempt == mine, self.link == .searching else { return }
            c.stopScan()
            // Ngoài tầm: iOS giữ yêu cầu và tự nối khi máy đã ghép quay lại.
            if let s = UserDefaults.standard.string(forKey: Self.lastKey), let id = UUID(uuidString: s),
               let p = c.retrievePeripherals(withIdentifiers: [id]).first { self.connect(p, c) } else { self.link = .idle }
        }
    }

    private func connect(_ p: CBPeripheral, _ c: CBCentralManager) {
        c.stopScan()
        peripheral = p
        p.delegate = self
        name = p.name ?? "Nova OS"
        link = .connecting
        c.connect(p)
    }

    private func receive(_ data: Data) {
        struct Kind: Decodable { var t: String }
        let d = JSONDecoder()
        switch (try? d.decode(Kind.self, from: data))?.t {
        case "st":
            guard let s = try? d.decode(NovaState.self, from: data) else {
                message = "App và Nova OS khác phiên bản. Hãy cập nhật cả hai."
                return
            }
            if s != state { state = s }
            link = .ready
            drops = 0
            if shooting, let cam = s.cam {
                if cam.c != shotsBefore {
                    shooting = false
                    pull(cam.n)
                } else if cam.st == 4 {
                    shooting = false
                    message = cam.err
                }
            }
        case "file":
            struct Head: Decodable { var name: String; var n: Int }
            guard progress != nil, let h = try? d.decode(Head.self, from: data) else { return }
            if h.n > 0, h.n <= 4 << 20 { file = NovaFile(name: h.name, size: h.n) } else {
                cancelPull()
                message = "Máy không đọc được ảnh này."
            }
        case "ls":
            guard let l = try? d.decode(NovaList.self, from: data) else { return }
            let all = (l.at == 0 ? [] : files[l.dir] ?? []) + l.names
            files[l.dir] = all
            if !l.names.isEmpty, all.count < l.n { send(["t": "ls", "dir": l.dir, "at": all.count]) }
        default: break
        }
    }

    /// Lần đầu, iPhone hỏi mã 6 số nên câu trả lời có thể tới sau: xin lại cho đến khi có trạng thái.
    private func askState(_ p: CBPeripheral) {
        guard peripheral === p, ctrl != nil, link == .connecting else { return }
        send(["t": "get"])
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.askState(p) }
    }

    #if DEBUG
    func loadDemo() {
        name = "NovaOS-3F2A"
        link = .ready
        files = ["photos": ["ban-ngay.jpg", "binh-minh.jpg"], "music": ["Bài hát mẫu 1.mp3", "Bài hát mẫu 2.mp3"]]
        state = NovaState(v: "0.6.0", bright: 80, vol: 55, bat: 84, sd: 2, wifi: false, notify: true, frame: false, screen: true,
                          hide: 64, wall: "ban-ngay.jpg", page: "home", m: .init(on: true, p: true, n: "Bài hát mẫu 1.mp3", pc: 34),
                          ph: .init(link: 3, media: true, p: false, n: "Bài hát trên iPhone", by: "Ca sĩ mẫu"), cam: .init(ok: true, st: 2, c: 1, n: "anh-20261231-201500.jpg", err: ""),
                          house: .init(st: 0, url: "https://nha.example", u: "", code: false, err: "Tên hoặc mật khẩu không đúng."),
                          net: .init(on: true, st: 3, id: "Wi-Fi nhà"), th: "Đêm",
                          ths: [["Đêm", "0E1318", "3ECF9B"], ["Hổ phách", "17110B", "F5A524"], ["Biển", "0A1424", "5AA9FF"],
                                ["Sáng", "F1F4F3", "0C7F58"], ["Hoa đào", "1A1015", "FF8FB1"], ["Hoàng hôn", "171126", "FF9E64"]])
    }
    #endif
}

extension NovaBLE: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ c: CBCentralManager) {
        guard c.state == .poweredOn else {
            peripheral = nil
            ctrl = nil
            state = nil
            link = .off
            return
        }
        link = .idle
        if !stopped { find(c) }
    }

    func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        if peripheral == nil { connect(p, c) }
    }

    func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.lastKey)
        packets = NovaPackets()
        linkedAt = Date()
        p.discoverServices([Self.service])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        peripheral = nil
        link = .idle
        if (error as? CBError)?.code == .peerRemovedPairingInformation {
            UserDefaults.standard.removeObject(forKey: Self.lastKey)
            message = "iPhone còn nhớ lần ghép cũ. Vào Cài đặt > Bluetooth, bấm chữ i cạnh \(p.name ?? "NovaOS"), chọn Quên thiết bị này, rồi quay lại bấm Tìm máy."
            return
        }
        message = "Không nối được với Nova OS. Hãy thử lại khi đứng gần máy."
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        peripheral = nil
        ctrl = nil
        state = nil
        shooting = false
        cancelPull()
        link = c.state == .poweredOn ? .idle : .off
        guard !stopped, link == .idle else { return }
        drops = Date().timeIntervalSince(linkedAt) < 5 ? drops + 1 : 0
        let removed = (error as? CBError)?.code == .peerRemovedPairingInformation
        if removed || drops >= 5 {
            // Nối lại mãi bằng khóa cũ chỉ làm máy bận, người khác cũng không ghép được.
            stopped = true
            UserDefaults.standard.removeObject(forKey: Self.lastKey)
            message = "Lần ghép cũ với \(name) không còn dùng được. Vào Cài đặt > Bluetooth của iPhone, bấm chữ i cạnh \(name), chọn Quên thiết bị này, rồi quay lại bấm Tìm máy."
            return
        }
        connect(p, c)
    }
}

extension NovaBLE: CBPeripheralDelegate {
    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = p.services?.first(where: { $0.uuid == Self.service }) else {
            message = "Máy này không có Nova OS 0.3 trở lên."
            close()
            return
        }
        p.discoverCharacteristics([Self.ctrlID, Self.statID], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            if c.uuid == Self.ctrlID { ctrl = c }
            if c.uuid == Self.statID { p.setNotifyValue(true, for: c) }
        }
        askState(p)
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        if let v = c.value, let flags = v.first, flags & 4 != 0 { receive(part: v); return }
        if let v = c.value, let whole = packets.add(v) { receive(whole) }
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        // Trong lúc ghép đôi, lệnh đầu tiên bị từ chối là bình thường.
        if error != nil, link == .ready { message = "Nova OS chưa nhận được lệnh. Hãy thử lại." }
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidated: [CBService]) {
        guard invalidated.contains(where: { $0.uuid == Self.service }) else { return }
        ctrl = nil
        link = .connecting
        p.discoverServices([Self.service])
    }
}
