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

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var ctrl: CBCharacteristic?
    private var packets = NovaPackets()
    private var attempt = 0
    private var stopped = false

    /// Chỉ xin quyền Bluetooth khi người dùng mở trang này.
    func open() {
        stopped = false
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
        guard let p = peripheral, let c = ctrl, let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        guard data.count <= 512 else { message = "Nội dung quá dài."; return }
        p.writeValue(data, for: c, type: .withResponse)
    }

    func loadFiles(_ dir: String) {
        files[dir] = nil
        send(["t": "ls", "dir": dir, "at": 0])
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
        state = NovaState(v: "0.3.0", bright: 80, vol: 55, bat: 84, sd: 2, wifi: false, notify: true, frame: false, screen: true,
                          hide: 64, wall: "ban-ngay.jpg", page: "home", m: .init(on: true, p: true, n: "Bài hát mẫu 1.mp3", pc: 34),
                          ph: .init(link: 3, media: true, p: false, n: "Bài hát trên iPhone", by: "Ca sĩ mẫu"), th: "Đêm",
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
        p.discoverServices([Self.service])
    }

    func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        peripheral = nil
        link = .idle
        message = "Không nối được với Nova OS. Hãy thử lại khi đứng gần máy."
    }

    func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        peripheral = nil
        ctrl = nil
        state = nil
        link = c.state == .poweredOn ? .idle : .off
        if !stopped, link == .idle { connect(p, c) }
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
