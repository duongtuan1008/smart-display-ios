import CoreBluetooth
import Foundation

/// Nối Bluetooth (BLE) với đồng hồ SmartWatch ESP32-S3. Giao thức: docs/watch-ble-protocol.md
final class WatchBLE: NSObject, ObservableObject {
    enum State: Equatable { case off, idle, scanning, connecting, connected }
    /// Dùng chung để Trang chủ cũng hiện được đồng hồ đang nối hay không.
    static let shared = WatchBLE()

    static let service = CBUUID(string: "7A0B0001-3C4D-4E5F-8A9B-5357415443A1")
    static let ctrlID = CBUUID(string: "7A0B0002-3C4D-4E5F-8A9B-5357415443A1")
    static let dataID = CBUUID(string: "7A0B0003-3C4D-4E5F-8A9B-5357415443A1")
    static let statID = CBUUID(string: "7A0B0004-3C4D-4E5F-8A9B-5357415443A1")
    static let audioID = CBUUID(string: "7A0B0005-3C4D-4E5F-8A9B-5357415443A1")

    @Published private(set) var state: State = .off
    @Published private(set) var found: [CBPeripheral] = []
    @Published private(set) var watchName = ""
    /// Thông tin nhận diện đồng hồ (lệnh dev_info): mã cố định sw-..., tên đặt được, phiên bản firmware.
    struct DeviceInfo: Equatable { var id: String; var name: String; var type: String; var fw: String }
    @Published private(set) var device: DeviceInfo?
    /// Lỗi lệnh set_name / set_server gần nhất ("name" hoặc "url").
    @Published private(set) var deviceError: String?
    @Published private(set) var progress: Double?
    @Published var message: String?
    /// Câu hỏi người dùng gõ trên đồng hồ, chờ điện thoại hỏi Gemini.
    @Published var pendingQuestion: String?
    /// Đồng hồ xin vị trí mới cho app Bản đồ.
    @Published var locationRequested = false
    /// Câu hỏi nói vào mic đồng hồ, đã giải mã thành PCM 16 kHz mono, chờ gửi Gemini.
    @Published var pendingVoice: [Int16]?
    /// Đồng hồ báo xong một việc (id, done), hoặc xin lại danh sách việc.
    var onTaskDone: ((String, Bool) -> Void)?
    var onNeedTasks: (() -> Void)?
    /// Đồng hồ đang thu âm.
    @Published private(set) var listening = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var ctrl: CBCharacteristic?
    private var dataChar: CBCharacteristic?
    private var stat: CBCharacteristic?
    private var audio: CBCharacteristic?
    private var voicePackets: [UInt16: Data] = [:]

    private var ackedOffset = 0
    private var generation = 0
    private var ackWaiter: CheckedContinuation<Void, Never>?
    private var readyWaiter: CheckedContinuation<Bool, Never>?
    private var doneWaiter: CheckedContinuation<(Bool, String), Never>?
    private var writeWaiter: CheckedContinuation<Error?, Never>?
    private var canSendWaiter: CheckedContinuation<Void, Never>?

    private static let lastKey = "watch.lastPeripheral"
    private var userDisconnected = false
    private var paused = false

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var busy: Bool { progress != nil }

    func scan() {
        guard central.state == .poweredOn else {
            message = "Bluetooth của iPhone đang tắt hoặc app chưa được cấp quyền Bluetooth."
            return
        }
        found = []
        // Đồng hồ đã nối với iPhone ở mức hệ thống (thông báo, pin) thì thường ngừng quảng bá,
        // nên quét sẽ không thấy: lấy luôn các thiết bị đang nối sẵn có dịch vụ của đồng hồ.
        let already = central.retrieveConnectedPeripherals(withServices: [Self.service])
        found = already
        if already.count == 1, let p = already.first { connect(p); return }
        state = .scanning
        // Quét tất cả rồi lọc theo UUID dịch vụ hoặc tên "SmartWatch".
        central.scanForPeripherals(withServices: nil)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            if state == .scanning { central.stopScan(); state = .idle }
        }
    }

    func connect(_ p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting
        watchName = p.name ?? "SmartWatch"
        central.connect(p)
    }

    func disconnect() {
        userDisconnected = true
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    /// Nhả đồng hồ ra trong lúc ghép ở màn hình Thêm thiết bị. Hai kết nối cùng lúc từ một iPhone chỉ là
    /// một đường Bluetooth thật, nên không nhả thì đồng hồ không biết có phiên ghép mới bắt đầu.
    func pauseForPairing() {
        paused = true
        guard central.state == .poweredOn else { return }
        central.stopScan()
        if let p = peripheral { central.cancelPeripheralConnection(p) }
    }

    func resumeAfterPairing() {
        paused = false
        guard central.state == .poweredOn, state != .connected, !userDisconnected else { return }
        let last = UserDefaults.standard.string(forKey: Self.lastKey).flatMap(UUID.init(uuidString:))
        if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first
            ?? last.flatMap({ central.retrievePeripherals(withIdentifiers: [$0]).first }) { connect(p) }
    }

    // MARK: lệnh

    @MainActor func sendJSON(_ object: [String: Any]) async -> Bool {
        guard let p = peripheral, let c = ctrl, state == .connected,
              let data = try? JSONSerialization.data(withJSONObject: object) else {
            message = "Chưa nối với đồng hồ."
            return false
        }
        guard data.count <= 512 else { message = "Lệnh quá dài."; return false }
        let error: Error? = await withCheckedContinuation { cont in
            writeWaiter = cont
            p.writeValue(data, for: c, type: .withResponse)
        }
        if let error { message = "Đồng hồ không nhận lệnh: \(error.localizedDescription)"; return false }
        return true
    }

    /// Hỏi mã, tên, phiên bản của đồng hồ. Firmware cũ không trả lời thì device vẫn là nil.
    @MainActor func requestDeviceInfo() async {
        _ = await sendJSON(["t": "dev_info"])
    }

    /// Đặt tên đồng hồ (tối đa 24 byte UTF-8, đồng hồ tự cắt). Tên mới cũng là tên Bluetooth.
    @MainActor func setDeviceName(_ name: String) async -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return false }
        deviceError = nil
        return await sendJSON(["t": "set_name", "name": String(n.utf8Prefix(24))])
    }

    /// Địa chỉ máy chủ nhà (http://IP:cổng). Đồng hồ chỉ đồng bộ khi Wi-Fi đang bật và đã ghép.
    @MainActor func setHomeServer(_ url: String) async -> Bool {
        let u = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard u.hasPrefix("http://") || u.hasPrefix("https://") else { deviceError = "url"; return false }
        deviceError = nil
        return await sendJSON(["t": "set_server", "url": u])
    }

    @MainActor func sendLocation(lat: Double, lon: Double, accuracy: Double) async -> Bool {
        await sendJSON(["t": "loc", "lat": lat, "lon": lon, "acc": Int(accuracy)])
    }

    @MainActor func sendNote(title: String, body: String) async -> Bool {
        await sendJSON(["t": "note", "title": String(title.prefix(60)), "body": String(body.utf8Prefix(380))])
    }

    /// Gửi câu trả lời Gemini, chia nhỏ để mỗi lệnh dưới 512 byte.
    @MainActor func sendAnswer(question: String, text: String) async -> Bool {
        let parts = text.utf8Chunks(maxBytes: 360)
        for (i, part) in parts.enumerated() {
            var obj: [String: Any] = ["t": "ans", "text": part, "part": i, "last": i == parts.count - 1]
            if i == 0 { obj["q"] = String(question.utf8Prefix(80)) }
            guard await sendJSON(obj) else { return false }
        }
        return true
    }

    /// Gửi ảnh JPEG đã thu nhỏ lên màn hình đồng hồ.
    @MainActor func sendImage(_ jpeg: Data, save: Bool) async -> Bool {
        await sendBlob(jpeg, start: ["t": "img", "size": jpeg.count, "fmt": "jpeg", "w": 320, "h": 240, "save": save], what: "ảnh")
    }

    /// Gửi tiếng nói (PCM 16 kHz mono) để đồng hồ phát qua loa.
    @MainActor func sendSpeech(_ pcm: [Int16]) async -> Bool {
        let adpcm = ADPCM.encode(pcm)
        guard !adpcm.isEmpty else { return false }
        return await sendBlob(adpcm, start: ["t": "tts", "size": adpcm.count, "fmt": "adpcm", "rate": 16000], what: "tiếng nói")
    }

    /// Gửi một khối dữ liệu qua DATA: lệnh bắt đầu, chờ ready, gửi theo ack, rồi end kèm CRC32.
    @MainActor private func sendBlob(_ jpeg: Data, start: [String: Any], what: String) async -> Bool {
        guard let p = peripheral, let d = dataChar, state == .connected else {
            message = "Chưa nối với đồng hồ."
            return false
        }
        progress = 0
        defer { progress = nil }
        ackedOffset = 0
        generation += 1
        let gen = generation
        let ready: Bool = await withCheckedContinuation { cont in
            readyWaiter = cont
            Task {
                guard await sendJSON(start) else { resumeReady(false); return }
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if gen == generation { resumeReady(false) }
            }
        }
        guard ready else {
            if message == nil { message = "Đồng hồ chưa sẵn sàng nhận \(what). Thử lại sau giây lát." }
            return false
        }
        let chunk = max(20, p.maximumWriteValueLength(for: .withoutResponse) - 4)
        var offset = 0
        while offset < jpeg.count {
            if state != .connected { message = "Mất kết nối khi đang gửi."; return false }
            // Không gửi quá 16 KB so với lần đồng hồ báo đã nhận.
            while offset - ackedOffset > 16 * 1024 {
                let before = ackedOffset
                await withCheckedContinuation { cont in
                    ackWaiter = cont
                    let mark = before
                    Task {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if gen == generation, ackedOffset == mark { resumeAck() }
                    }
                }
                if ackedOffset == before {
                    // Đồng hồ không báo: gửi lại từ chỗ đã nhận.
                    offset = ackedOffset
                    break
                }
            }
            if !p.canSendWriteWithoutResponse {
                await withCheckedContinuation { cont in canSendWaiter = cont }
            }
            let end = min(offset + chunk, jpeg.count)
            var packet = Data()
            var off = UInt32(offset).littleEndian
            withUnsafeBytes(of: &off) { packet.append(contentsOf: $0) }
            packet.append(jpeg.subdata(in: offset..<end))
            p.writeValue(packet, for: d, type: .withoutResponse)
            offset = end
            progress = Double(offset) / Double(jpeg.count)
        }
        let crc = UInt(CRC32.checksum(jpeg))
        let (ok, msg): (Bool, String) = await withCheckedContinuation { cont in
            doneWaiter = cont
            Task {
                guard await sendJSON(["t": "end", "crc": crc]) else { resumeDone(false, "Không gửi được lệnh kết thúc."); return }
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                if gen == generation { resumeDone(false, "Đồng hồ không trả lời.") }
            }
        }
        if !ok { message = "Gửi \(what) lỗi: \(msg)" }
        return ok
    }

    // MARK: tiện ích

    private func resumeReady(_ v: Bool) { if let w = readyWaiter { readyWaiter = nil; w.resume(returning: v) } }
    private func resumeAck() { if let w = ackWaiter { ackWaiter = nil; w.resume() } }
    private func resumeDone(_ ok: Bool, _ msg: String) { if let w = doneWaiter { doneWaiter = nil; w.resume(returning: (ok, msg)) } }

    private func handleStatus(_ data: Data) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let t = obj["t"] as? String else { return }
        switch t {
        case "ready": resumeReady(true)
        case "ack":
            if let off = obj["off"] as? Int { ackedOffset = max(ackedOffset, off) }
            resumeAck()
        case "done":
            resumeDone(obj["ok"] as? Bool ?? false, obj["msg"] as? String ?? "")
        case "dev":
            let info = DeviceInfo(id: obj["id"] as? String ?? "", name: obj["name"] as? String ?? "",
                                  type: obj["type"] as? String ?? "sw", fw: obj["fw"] as? String ?? "")
            device = info
            if !info.name.isEmpty { watchName = info.name }
        case "err" where (obj["msg"] as? String) == "name" || (obj["msg"] as? String) == "url":
            deviceError = obj["msg"] as? String
        case "err":
            let msg = obj["msg"] as? String ?? "lỗi"
            resumeReady(false)
            resumeDone(false, msg)
            message = "Đồng hồ báo lỗi: \(msg)"
        case "ask":
            if let q = obj["q"] as? String, !q.isEmpty { pendingQuestion = q }
        case "need_loc":
            locationRequested = true
        case "task_done":
            if let id = obj["id"] as? String { onTaskDone?(id, obj["done"] as? Bool ?? true) }
        case "need_tasks":
            onNeedTasks?()
        case "voice":
            voicePackets = [:]
            listening = true
        case "voice_cancel":
            voicePackets = [:]
            listening = false
        case "voice_end":
            listening = false
            let pcm = ADPCM.decodePackets(voicePackets)
            voicePackets = [:]
            // Bỏ qua lần bấm nhầm (dưới khoảng 0,4 giây).
            if pcm.count > 6400 { pendingVoice = pcm }
        default: break
        }
    }

    private func reset() {
        device = nil
        ctrl = nil; dataChar = nil; stat = nil; audio = nil
        voicePackets = [:]; listening = false
        resumeReady(false); resumeAck(); resumeDone(false, "Mất kết nối.")
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: CBError(.peripheralDisconnected)) }
        if let w = canSendWaiter { canSendWaiter = nil; w.resume() }
    }
}

extension WatchBLE: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            if state == .off { state = .idle }
            // Tự nối lại đồng hồ đã dùng lần trước.
            if peripheral == nil, !paused {
                if let p = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
                    connect(p)
                } else if let s = UserDefaults.standard.string(forKey: Self.lastKey), let id = UUID(uuidString: s),
                          let p = central.retrievePeripherals(withIdentifiers: [id]).first {
                    connect(p)
                } else {
                    scan()
                }
            }
        default:
            state = .off
            reset()
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let uuids = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? ""
        guard uuids.contains(Self.service) || name.hasPrefix("SmartWatch") else { return }
        if !found.contains(where: { $0.identifier == peripheral.identifier }) { found.append(peripheral) }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: Self.lastKey)
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        state = .idle
        message = "Không nối được đồng hồ. Mở app Bluetooth trên đồng hồ rồi thử lại."
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        reset()
        self.peripheral = nil
        state = central.state == .poweredOn ? .idle : .off
        // Tự nối lại: iOS giữ lệnh connect chờ đến khi đồng hồ quay lại trong tầm.
        if central.state == .poweredOn, !userDisconnected, !paused {
            self.peripheral = peripheral
            peripheral.delegate = self
            state = .connecting
            central.connect(peripheral)
        }
        userDisconnected = false
    }
}

extension WatchBLE: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let s = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            message = "Thiết bị này không phải đồng hồ SmartWatch."
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.ctrlID, Self.dataID, Self.statID, Self.audioID], for: s)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        for c in service.characteristics ?? [] {
            switch c.uuid {
            case Self.ctrlID: ctrl = c
            case Self.dataID: dataChar = c
            case Self.statID: stat = c; peripheral.setNotifyValue(true, for: c)
            // Firmware cũ chưa có AUDIO: vẫn nối được, chỉ thiếu hỏi bằng giọng nói.
            case Self.audioID: audio = c; peripheral.setNotifyValue(true, for: c)
            default: break
            }
        }
        if ctrl != nil, dataChar != nil, stat != nil {
            state = .connected
        } else {
            message = "Đồng hồ thiếu đặc tính Bluetooth, cần nạp firmware mới."
            central.cancelPeripheralConnection(peripheral)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let v = characteristic.value else { return }
        if characteristic.uuid == Self.statID {
            handleStatus(v)
        } else if characteristic.uuid == Self.audioID, listening, v.count > 6 {
            // [u16 seq][4 byte trạng thái ADPCM][dữ liệu]
            let seq = UInt16(v[v.startIndex]) | UInt16(v[v.startIndex + 1]) << 8
            if voicePackets.count < 4000 { voicePackets[seq] = Data(v.dropFirst(2)) }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let w = writeWaiter { writeWaiter = nil; w.resume(returning: error) }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if let w = canSendWaiter { canSendWaiter = nil; w.resume() }
    }
}

extension String {
    /// Cắt chuỗi không quá maxBytes byte UTF-8, không cắt giữa ký tự.
    func utf8Prefix(_ maxBytes: Int) -> String {
        var out = ""
        var used = 0
        for ch in self {
            let n = String(ch).utf8.count
            if used + n > maxBytes { break }
            out.append(ch); used += n
        }
        return out
    }

    func utf8Chunks(maxBytes: Int) -> [String] {
        var parts: [String] = []
        var cur = ""
        var used = 0
        for ch in self {
            let n = String(ch).utf8.count
            if used + n > maxBytes { parts.append(cur); cur = ""; used = 0 }
            cur.append(ch); used += n
        }
        if !cur.isEmpty || parts.isEmpty { parts.append(cur) }
        return parts
    }
}

/// CRC32 IEEE (giống zlib), để đồng hồ kiểm tra ảnh nhận đủ.
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
