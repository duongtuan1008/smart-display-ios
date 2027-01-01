import Foundation

func check(_ ok: Bool, _ what: String) { if !ok { print("LỖI:", what); exit(1) } }

// Trạng thái thật lấy từ bản giả lập Nova OS, chia gói như firmware.
let json = #"{"t":"st","v":"0.3.0","bright":80,"vol":100,"bat":84,"sd":2,"wifi":false,"notify":true,"frame":false,"screen":true,"hide":64,"wall":"","page":"home","m":{"on":true,"p":true,"n":"Bài hát mẫu.mp3","pc":34},"ph":{"link":1,"media":false,"p":true,"n":"Bài hát mẫu số một","by":"Ca sĩ mẫu"},"th":"Đêm","ths":[["Đêm","0E1318","3ECF9B"],["Hổ phách","17110B","F5A524"],["Biển","0A1424","5AA9FF"],["Sáng","F1F4F3","0C7F58"],["Giấy cũ","F4ECDC","9A3B1E"],["Hoa đào","1A1015","FF8FB1"],["Hoàng hôn","171126","FF9E64"],["Rừng thông","0F1610","A3D65C"]]}"#
let bytes = Data(json.utf8)
var p = NovaPackets()
check(p.add(Data([1, 65])) == nil, "gói cuối không có gói đầu")
for size in [19, 100, 243, 5000] {
    var out: Data?, at = 0
    while at < bytes.count {
        let end = min(at + size, bytes.count)
        let flags: UInt8 = (end == bytes.count ? 1 : 0) | (at == 0 ? 2 : 0)
        out = p.add(Data([flags]) + bytes[at..<end])
        at = end
    }
    check(out == bytes, "ghép gói \(size) byte")
}
let s = try JSONDecoder().decode(NovaState.self, from: bytes)
check(s.v == "0.3.0" && s.ths.count >= 4 && s.ths[0].count == 3 && s.hide == 64, "đọc trạng thái")
check(s.cam == nil, "bản cũ không có máy ảnh")
let newer = json.replacingOccurrences(of: #""th":"Đêm""#, with: #""cam":{"ok":true,"st":2,"c":2,"n":"anh-0001.jpg","err":""},"th":"Đêm""#)
let s5 = try JSONDecoder().decode(NovaState.self, from: Data(newer.utf8))
check(s5.cam?.c == 2 && s5.cam?.n == "anh-0001.jpg", "đọc máy ảnh")
check(s5.house == nil, "bản 0.5 không có máy chủ nhà")
let home = newer.replacingOccurrences(of: #""th":"Đêm""#, with: #""net":{"on":true,"st":3,"id":"Nhà","ip":"192.168.1.8","scan":false,"err":"","aps":[["Nhà",3]]},"house":{"st":0,"url":"https://a.b","u":"Tuấn","code":true,"err":"Sai"},"th":"Đêm""#)
let s6 = try JSONDecoder().decode(NovaState.self, from: Data(home.utf8))
check(s6.house?.u == "Tuấn" && s6.house?.code == true && s6.net?.st == 3, "đọc máy chủ nhà")
let picture = Data((0..<10_000).map { UInt8($0 % 251) })
var file = NovaFile(name: "a.jpg", size: picture.count), pos = 0, finished = false
while pos < picture.count {
    let end = min(pos + 240, picture.count)
    let flags: UInt8 = 4 | (end == picture.count ? 1 : 0) | (pos == 0 ? 2 : 0)
    finished = file.add(Data([flags]) + picture[pos..<end])
    check(finished == (end == picture.count), "kết thúc tệp")
    pos = end
}
check(file.data == picture, "ghép tệp ảnh")
check(s6.far == nil && s6.ph.seek == nil, "bản cũ không có điều khiển từ xa")

// Điều khiển từ xa: nói chuyện với máy chủ thật do Tests/nova/may_chu.py mở, có một bo giả.
for (text, want) in [("Admin.Ten.ts.net/", "https://admin.ten.ts.net"), ("192.168.1.5:8080", "http://192.168.1.5:8080"), ("http://8.8.8.8", nil),
                     ("http://a.ts.net", nil), ("http://192.168.1.5.evil.com", nil), ("", nil)] as [(String, String?)] {
    check(NovaFarAPI.address(text) == want, "địa chỉ \(text)")
}
func farTest(_ base: String) async throws {
    var api = NovaFarAPI(base: base)
    do { try await api.login("Tuấn", "sai mat khau", ""); check(false, "nhận mật khẩu sai") } catch let e as NovaFarError {
        check(e.status == 401 && e.text == "Tên hoặc mật khẩu không đúng.", "câu báo sai mật khẩu: \(e.text)")
    }
    try await api.login("Tuấn", "mat khau \"dung\" 1", "")
    let boards = try await api.boards()
    check(boards.count == 1 && boards[0].online && boards[0].id == "NovaOS-3F2A", "danh sách bo")
    try await api.send(boards[0], ["t": "vol", "v": 35])
    try await Task.sleep(nanoseconds: 1_500_000_000)
    let seen = try await api.look(boards[0])
    let far = try JSONDecoder().decode(NovaState.self, from: seen.state ?? Data())
    check(seen.online && far.vol == 35 && far.ph.n == "Bài hát mẫu số một", "bo nhận lệnh từ xa")
    try await api.send(boards[0], ["t": "ls", "dir": "music", "at": 0])
    try await Task.sleep(nanoseconds: 1_500_000_000)
    let again = try await api.look(boards[0])
    let songs = try JSONDecoder().decode(NovaList.self, from: again.reply ?? Data())
    check(again.replySeq == seen.replySeq + 1 && songs.names == ["Bài.mp3"], "danh sách nhạc từ xa")
    do { try await api.send(boards[0], ["t": "net", "a": "forget"]); check(false, "cho đổi Wi-Fi từ xa") } catch let e as NovaFarError { check(e.status == 400, "từ chối đổi Wi-Fi") }
    _ = try await api.call("logout", [:])
    do { _ = try await api.boards(); check(false, "còn dùng được sau khi đăng xuất") } catch let e as NovaFarError { check(e.status == 401, "đăng xuất") }
}
check(CommandLine.arguments.count == 2, "thiếu địa chỉ máy chủ thử")
try await farTest(CommandLine.arguments[1])
print("Nova OS: đạt")
