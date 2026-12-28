import CoreBluetooth
import SwiftUI

/// Ghép mạch ESP mới qua Bluetooth. Dùng CBCentralManager riêng, không đụng tới phần nối đồng hồ.
@MainActor
final class NhaBle: NSObject, ObservableObject {
    struct Found: Identifiable, Equatable {
        var id: UUID
        var name: String
        var rssi: Int
        /// "Nha-cam-4f2a" -> "Camera 4f2a"
        var title: String {
            let p = name.split(separator: "-").map(String.init)
            return p.count == 3 ? NhaEsp.typeName(p[1] + "-") + " " + p[2] : name
        }
    }
    struct Info: Decodable {
        var id: String
        var key: String
        var name: String
        var nets: [String]?
        /// Đồng hồ chỉ dùng Bluetooth nên không nhận WiFi.
        /// Đồng hồ có camera phát qua WiFi thì tự báo cam = true.
        var cam: Bool?
        var needsWifi: Bool { !id.hasPrefix("sw-") || cam == true }
    }
    private struct Joined: Decodable { var wifi: Bool; var server: Bool }
    private struct Saved: Decodable { var ok: Bool }

    enum Step: Equatable { case scan, connecting, pin, checking, details, sending(String), done }

    @Published var step: Step = .scan
    @Published var found: [Found] = []
    @Published var bluetooth: String?
    @Published var error: String?
    @Published private(set) var info: Info?

    private static let service = CBUUID(string: "7A0B1001-3C4D-4E5F-8A9B-5357415443A1")
    private static let writeID = CBUUID(string: "7A0B1002-3C4D-4E5F-8A9B-5357415443A1")
    private static let notifyID = CBUUID(string: "7A0B1003-3C4D-4E5F-8A9B-5357415443A1")
    private static let screenServices = [CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"), CBUUID(string: "1812")]
    private static let noPairing = "Mạch này đang nối với iPhone nhưng chưa mở phần ghép. Hãy vào Cài đặt iPhone, Bluetooth, bấm chữ i cạnh tên mạch, chọn Quên thiết bị này, rồi rút, cắm lại nguồn mạch và tìm lại. Nếu vẫn vậy thì mạch cần nạp bản phần mềm mới."
    private enum Msg: UInt8 { case phonePub = 1, espPub, phoneCommit, espCommit, phoneNonce, espNonce, sealed, fail = 15 }

    private static let refused = "Mạch từ chối ghép. Nếu là mạch màn hình: rút, cắm lại nguồn; mạch đã ghép rồi thì rút, cắm nguồn 5 lần liên tiếp. Nếu là đồng hồ: vào Cài đặt, Thiết bị, bấm Ghép lại, thử lại trong app rồi bấm Cho phép trên đồng hồ."

    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var link: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var session = NhaBleSession()
    private var inbox = Data()
    private var waiter: (type: Msg, done: CheckedContinuation<Data, Error>)?
    private var timer: Task<Void, Never>?

    func start() {
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { scan() }
    }

    private func scan() {
        guard central?.state == .poweredOn, step == .scan else { return }
        found = []
        central?.scanForPeripherals(withServices: [Self.service])
        // Đồng hồ đang nối sẵn với iPhone thường không quảng bá nữa, nên lấy thêm từ danh sách đang nối.
        for p in central?.retrieveConnectedPeripherals(withServices: [Self.service]) ?? [] {
            peripherals[p.identifier] = p
            found.append(Found(id: p.identifier, name: p.name ?? "Đồng hồ đang nối", rssi: -50))
        }
        // Mạch màn hình đang nối sẵn để nhận thông báo: iOS có thể còn nhớ danh sách dịch vụ cũ, nên tìm thêm theo dịch vụ khác và tên.
        for p in central?.retrieveConnectedPeripherals(withServices: Self.screenServices) ?? []
        where !found.contains(where: { $0.id == p.identifier }) {
            guard let n = p.name, n.hasPrefix("Smart Display") || n.hasPrefix("Nha-") else { continue }
            peripherals[p.identifier] = p
            found.append(Found(id: p.identifier, name: n, rssi: -50))
        }
    }

    func stop() {
        central?.stopScan()
        drop(nil)
    }

    func connect(_ f: Found) {
        guard let p = peripherals[f.id] else { return }
        central?.stopScan()
        error = nil
        step = .connecting
        session = NhaBleSession()
        inbox = Data()
        link = p
        p.delegate = self
        central?.connect(p)
        limit(15, "Không nối được với mạch. Đưa iPhone lại gần rồi thử lại.")
    }

    /// Ngắt kết nối và về lại danh sách.
    private func drop(_ text: String?) {
        timer?.cancel()
        if let w = waiter { waiter = nil; w.done.resume(throwing: NhaError(text: text ?? "Đã hủy.")) }
        if let p = link { link = nil; central?.cancelPeripheralConnection(p) }
        writeChar = nil
        if step != .done {
            step = .scan
            info = nil
            if let text = text { error = text; scan() }
        }
    }

    private func limit(_ seconds: UInt64, _ text: String) {
        timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            if !Task.isCancelled { self?.drop(text) }
        }
    }

    private func send(_ type: Msg, _ data: Data) {
        guard let p = link, let c = writeChar else { return }
        let size = min(160, p.maximumWriteValueLength(for: .withResponse) - 2)
        var rest = data
        repeat {
            let part = rest.prefix(size)
            rest = Data(rest.dropFirst(size))
            p.writeValue(Data([type.rawValue, rest.isEmpty ? 1 : 0]) + part, for: c, type: .withResponse)
        } while !rest.isEmpty
    }

    private func ask(_ type: Msg, _ data: Data, expect: Msg, seconds: UInt64 = 10, late: String = "Mạch không trả lời khi xác nhận mã. Đứng gần mạch hơn rồi thử lại.") async throws -> Data {
        guard link != nil, waiter == nil else { throw NhaError(text: "Mạch đã ngắt kết nối.") }
        limit(seconds, late)
        let r: Data = try await withCheckedThrowingContinuation { c in
            waiter = (expect, c)
            send(type, data)
        }
        timer?.cancel()
        return r
    }

    private func command<T: Decodable>(_ body: [String: String], seconds: UInt64, late: String) async throws -> T {
        let sealed = try session.seal(JSONSerialization.data(withJSONObject: body))
        let reply = try await ask(.sealed, sealed, expect: .sealed, seconds: seconds, late: late)
        return try JSONDecoder().decode(T.self, from: session.open(reply))
    }

    private func hello() async {
        do {
            let pub = try await ask(.phonePub, session.publicKey, expect: .espPub, seconds: 60, late: "Mạch không trả lời lúc bắt đầu ghép. Nếu là đồng hồ: vào Cài đặt, Thiết bị, Ghép lại rồi bấm Cho phép trên đồng hồ. Mạch khác: rút, cắm lại nguồn.")
            try session.agree(pub)
            step = .pin
        } catch { fail(error) }
    }

    private func fail(_ e: Error) {
        guard link != nil else { return }   // drop() đã báo lỗi
        drop((e as? NhaError)?.text ?? "Mạch trả lời không đúng. Thử lại.")
    }

    /// Hai bên cùng chứng minh biết mã nháy đèn, không gửi mã đi.
    func enter(pin: String) async {
        step = .checking
        do {
            let nonce = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let espCommit = try await ask(.phoneCommit, session.commit("p", pin: pin, nonce: nonce), expect: .espCommit)
            let espNonce = try await ask(.phoneNonce, nonce, expect: .espNonce)
            guard espNonce.count == 16, session.verify(espCommit, "e", pin: pin, nonce: espNonce) else {
                throw NhaError(text: "Không xác nhận được mạch này. Hãy thử lại gần mạch hơn.")
            }
            info = try await command(["c": "info"], seconds: 25, late: "Mạch không trả lời khi tìm WiFi. Rút, cắm lại nguồn mạch rồi thử lại.")
            step = .details
        } catch { fail(error) }
    }

    /// Gửi WiFi sang mạch, thêm mạch vào máy chủ, rồi mới cho mạch lưu lại.
    func finish(name: String, room: String, ssid: String, pass: String, store: NhaStore) async {
        guard let i = info, let api = store.api else { return }
        error = nil
        do {
            if i.needsWifi {
                step = .sending("Mạch đang nối WiFi…")
                // App có thể đang vào qua địa chỉ https từ xa; mạch thì luôn dùng địa chỉ trong nhà.
                var server = api.base.absoluteString
                var remote = ""
                if api.base.scheme == "https" {
                    let s: NhaStore.Status = try await api.get("status")
                    guard let lan = s.lan else { step = .details; error = "Máy chủ chưa cho biết địa chỉ trong nhà. Cập nhật máy chủ rồi thử lại."; return }
                    // Mạch mang ra mạng khác thì gọi về nhà bằng địa chỉ này.
                    (server, remote) = (lan, server)
                }
                let j: Joined = try await command(["c": "wifi", "ssid": ssid, "pass": pass, "server": server, "remote": remote], seconds: 40, late: "Mạch không trả lời khi đang nối WiFi. Kiểm tra nguồn 5V của mạch có đủ khỏe, để mạch gần bộ phát WiFi rồi thử lại.")
                guard j.wifi else { step = .details; error = "Mạch không vào được WiFi. Kiểm tra mật khẩu, và chọn WiFi 2.4 GHz."; return }
                guard j.server else { step = .details; error = "Mạch vào được WiFi nhưng không thấy máy chủ \(server)."; return }
            }
            step = .sending("Đang thêm vào nhà…")
            _ = try await api.raw("esps", ["id": i.id, "key": i.key, "name": name, "room": room])
            let s: Saved = try await command(["c": "save"], seconds: 10, late: "Mạch không báo đã lưu cài đặt. Hãy ghép lại mạch này.")
            guard s.ok else { throw NhaError(text: "Mạch chưa lưu được cài đặt. Thử lại.") }
            step = .done
            drop(nil)
            try? await store.loadDevices()
        } catch let e as NhaError where link != nil && e.status != 0 {
            step = .details
            error = e.text
        } catch { fail(error) }
    }
}

extension NhaBle: CBCentralManagerDelegate, CBPeripheralDelegate {
    // CBCentralManager chạy trên hàng đợi chính, nên các hàm dưới đây luôn ở luồng chính.
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        Task { @MainActor in
            switch c.state {
            case .poweredOn: bluetooth = nil; scan()
            case .poweredOff: bluetooth = "Hãy bật Bluetooth trên iPhone."
            case .unauthorized: bluetooth = "Hãy cho app dùng Bluetooth trong Cài đặt iPhone."
            case .unsupported: bluetooth = "Máy này không có Bluetooth."
            default: break
            }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData ad: [String: Any], rssi: NSNumber) {
        let name = ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? "Mạch ESP"
        let power = rssi.intValue
        Task { @MainActor in
            peripherals[p.identifier] = p
            let f = Found(id: p.identifier, name: name, rssi: power)
            if let i = found.firstIndex(where: { $0.id == f.id }) { found[i] = f } else { found.append(f) }
            found.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didConnect p: CBPeripheral) {
        p.discoverServices([CBUUID(string: "7A0B1001-3C4D-4E5F-8A9B-5357415443A1")])
    }

    /// Nói rõ lý do iPhone đưa ra. Mã 14: mạch đã quên lần ghép đôi cũ mà iPhone vẫn nhớ.
    nonisolated private static func reason(_ error: Error?, _ text: String) -> String {
        guard let e = error as NSError? else { return text }
        if e.domain == CBErrorDomain && e.code == 14 {
            return "iPhone còn nhớ lần ghép cũ với mạch này. Vào Cài đặt, Bluetooth, bấm chữ i cạnh tên mạch, chọn Quên thiết bị này rồi thử lại."
        }
        return "\(text) (\(e.localizedDescription) Mã \(e.code))"
    }

    nonisolated func centralManager(_ c: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        let text = Self.reason(error, "Không nối được với mạch.")
        Task { @MainActor in if link === p { drop(text) } }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        let text = Self.reason(error, "Mạch đã ngắt kết nối. Thử lại.")
        Task { @MainActor in if link === p { drop(text) } }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        let mine = (p.services ?? []).filter { $0.uuid == CBUUID(string: "7A0B1001-3C4D-4E5F-8A9B-5357415443A1") }
        if mine.isEmpty { Task { @MainActor in if link === p { drop(Self.noPairing) } } }
        mine.forEach { p.discoverCharacteristics(nil, for: $0) }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        Task { @MainActor in
            guard link === p else { return }
            writeChar = s.characteristics?.first { $0.uuid == Self.writeID }
            if let n = s.characteristics?.first(where: { $0.uuid == Self.notifyID }), writeChar != nil { p.setNotifyValue(true, for: n) }
        }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        let on = c.isNotifying
        Task { @MainActor in
            guard link === p else { return }
            if on { await hello() } else { drop("Mạch không mở được kênh ghép. Tắt rồi bật lại Bluetooth trên iPhone và thử lại.") }
        }
    }

    /// Mạch từ chối tin vừa gửi thì báo ngay, không chờ hết giờ.
    nonisolated func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard error != nil else { return }
        Task { @MainActor in if link === p { drop(Self.refused) } }
    }

    nonisolated func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard let d = c.value, d.count >= 2 else { return }
        Task { @MainActor in
            guard link === p else { return }
            let bytes = [UInt8](d)
            inbox.append(contentsOf: bytes[2...])
            guard bytes[1] == 1, inbox.count < 4096 else { return }
            let whole = inbox
            inbox = Data()
            if bytes[0] == Msg.fail.rawValue {
                drop(whole.first == 1 ? "Mã không đúng. Chọn lại mạch và đếm lần nữa. Sai 3 lần thì phải rút và cắm lại nguồn mạch." : Self.refused)
            } else if let w = waiter, w.type.rawValue == bytes[0] {
                waiter = nil
                w.done.resume(returning: whole)
            }
        }
    }
}

/// Các bước thêm mạch qua Bluetooth, nằm trong màn hình Thêm thiết bị.
struct NhaBleForm: View {
    @ObservedObject var store: NhaStore
    @ObservedObject var ble: NhaBle
    var done: (String) -> Void
    @State private var pin = [1, 1, 1]
    @State private var name = ""
    @State private var room = ""
    @State private var ssid = ""
    @State private var other = ""
    @State private var pass = ""

    var body: some View {
        Form {
            NhaErrorText(ble.error)
            content
        }
        .onAppear { ble.start() }
        .onChange(of: ble.step) { s in
            if s == .pin { pin = [1, 1, 1] }
            if s == .details, let i = ble.info, name.isEmpty { name = i.name; ssid = i.nets?.first ?? "" }
        }
    }

    @ViewBuilder private var content: some View {
        switch ble.step {
        case .scan:
            Section {
                if let b = ble.bluetooth {
                    Label(b, systemImage: "antenna.radiowaves.left.and.right.slash")
                } else if ble.found.isEmpty {
                    HStack(spacing: 12) { ProgressView(); Text("Đang tìm mạch ở gần…") }
                }
                ForEach(ble.found) { f in
                    Button { ble.connect(f) } label: {
                        HStack {
                            Label(f.title, systemImage: "cpu")
                            Spacer()
                            Text(f.rssi > -60 ? "rất gần" : f.rssi > -80 ? "gần" : "xa").font(.footnote).foregroundColor(.secondary)
                        }
                    }
                }
            } header: { Text("Mạch mới ở gần") } footer: {
                Text("Cắm nguồn cho mạch. Mạch mới chớp đèn nhẹ mỗi 2 giây và chờ ghép trong 10 phút. Mạch đã dùng rồi: giữ nút BOOT 8 giây để cài lại, riêng ESP32-CAM và mạch màn hình thì rút, cắm nguồn 5 lần liên tiếp. Không thấy mạch màn hình: vào Cài đặt iPhone, Bluetooth, quên \"Smart Display\" rồi cắm lại nguồn mạch.")
            }
        case .connecting: wait("Đang nối với mạch. Nếu mạch có màn hình, hãy bấm đồng ý trên đó…")
        case .checking: wait("Đang xác nhận mạch…")
        case .pin:
            Section {
                ForEach(0..<3) { i in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Nhóm nháy thứ \(i + 1)")
                        Picker("Nhóm nháy thứ \(i + 1)", selection: $pin[i]) { ForEach(1..<6) { Text("\($0)").tag($0) } }.pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)
                }
                Button("Tiếp tục") { Task { await ble.enter(pin: pin.map(String.init).joined()) } }
            } header: { Text("Đếm đèn nháy trên mạch") } footer: {
                Text("Đèn nháy 3 nhóm, nghỉ ngắn giữa các nhóm, nghỉ dài rồi lặp lại từ đầu. Mạch có màn hình thì nhập 3 số hiện trên màn hình. Bước này để chắc bạn đang nối đúng mạch của mình.")
            }
        case .details:
            Section("Đặt tên") {
                TextField("Tên, ví dụ Đèn sân", text: $name)
                TextField("Phòng", text: $room)
            }
            if ble.info?.needsWifi != false {
              Section {
                Picker("WiFi", selection: $ssid) {
                    ForEach(ble.info?.nets ?? [], id: \.self) { Text($0).tag($0) }
                    Text("Mạng khác…").tag("")
                }
                if ssid.isEmpty { TextField("Tên WiFi", text: $other).textInputAutocapitalization(.never).disableAutocorrection(true) }
                SecureField("Mật khẩu WiFi", text: $pass)
            } header: { Text("WiFi nhà") } footer: { Text("Mật khẩu được mã hóa, gửi thẳng sang mạch. App không lưu lại.") }
            }
            Section {
                Button("Thêm vào nhà") {
                    Task {
                        await ble.finish(name: name, room: room, ssid: ssid.isEmpty ? other : ssid, pass: pass, store: store)
                        if ble.step == .done, let id = ble.info?.id { pass = ""; done(id) }
                    }
                }
                .disabled(name.isEmpty || (ble.info?.needsWifi != false && ssid.isEmpty && other.isEmpty))
            }
        case .sending(let text): wait(text)
        case .done: wait("Đã thêm \(name)")
        }
    }

    private func wait(_ text: String) -> some View {
        HStack(spacing: 12) { ProgressView(); Text(text) }.padding(.vertical, 8)
    }
}
