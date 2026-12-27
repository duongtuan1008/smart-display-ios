import Foundation

var fails = 0
func check(_ name: String, _ ok: Bool) { print((ok ? "OK   " : "FAIL ") + name); if !ok { fails += 1 } }
func near(_ c: PlaceLink.Coord?, _ lat: Double, _ lon: Double) -> Bool {
    guard let c else { return false }
    return abs(c.lat - lat) < 1e-4 && abs(c.lon - lon) < 1e-4
}

let share = "Hồ Hoàn Kiếm\nHàng Trống, Hoàn Kiếm, Hà Nội\nhttps://maps.app.goo.gl/AbCdEf12345"
check("tìm link trong đoạn chia sẻ", PlaceLink.firstURL(in: share)?.absoluteString == "https://maps.app.goo.gl/AbCdEf12345")
check("chữ ngoài link", PlaceLink.textOutsideLink(share) == "Hồ Hoàn Kiếm, Hàng Trống, Hoàn Kiếm, Hà Nội")
check("địa chỉ thuần không phải link", !PlaceLink.containsMapsLink("12 Lê Lợi, Hoàn Kiếm, Hà Nội"))

check("!3d!4d", near(PlaceLink.coordinate(in: "https://www.google.com/maps/place/H%E1%BB%93+Ho%C3%A0n+Ki%E1%BA%BFm/@21.0287747,105.8499,17z/data=!3m1!4b1!4m6!3m5!1s0x3135ab!8m2!3d21.0287797!4d105.8523!16s"), 21.0287797, 105.8523))
check("@lat,lon", near(PlaceLink.coordinate(in: "https://www.google.com/maps/@21.0285,105.8542,15z"), 21.0285, 105.8542))
check("q=lat,lon", near(PlaceLink.coordinate(in: "https://maps.google.com/?q=21.0285,105.8542"), 21.0285, 105.8542))
check("search/lat,+lon", near(PlaceLink.coordinate(in: "https://www.google.com/maps/search/21.028511,+105.854167?entry=tts"), 21.028511, 105.854167))
check("api=1 query", near(PlaceLink.coordinate(in: "https://www.google.com/maps/search/?api=1&query=21.03%2C105.85"), 21.03, 105.85))
check("consent mã hóa 2 lần", near(PlaceLink.coordinate(in: "https://consent.google.com/m?continue=https://www.google.com/maps/place/X/data%3D!4m2!3m1!1s0x0%253A0x0!3d20.9%254d105.7%3Fhl%3Dvi"), 20.9, 105.7) || near(PlaceLink.coordinate(in: "https://consent.google.com/m?continue=https%3A%2F%2Fwww.google.com%2Fmaps%2F%4020.9%2C105.7%2C15z"), 20.9, 105.7))
check("trong trang HTML", near(PlaceLink.coordinate(in: "<meta content=\"https://maps.google.com/maps/api/staticmap?center=21.0101%2C105.8202&amp;zoom=15\">"), 21.0101, 105.8202))
check("không có tọa độ", PlaceLink.coordinate(in: "https://maps.google.com/?q=12+L%C3%AA+L%E1%BB%A3i,+H%C3%A0+N%E1%BB%99i&ftid=0x3135ab:0x1") == nil)
check("tên từ q=", PlaceLink.placeText(in: "https://maps.google.com/?q=12+L%C3%AA+L%E1%BB%A3i,+H%C3%A0+N%E1%BB%99i&ftid=0x3135ab:0x1") == "12 Lê Lợi, Hà Nội")
check("tên từ /place/", PlaceLink.placeText(in: "https://www.google.com/maps/place/H%E1%BB%93+Ho%C3%A0n+Ki%E1%BA%BFm/@21.02,105.85,17z") == "Hồ Hoàn Kiếm")
check("q= là tọa độ thì không coi là tên", PlaceLink.placeText(in: "https://maps.google.com/?q=21.0285,105.8542") == nil)

print(fails == 0 ? "Tất cả đạt" : "\(fails) lỗi")
exit(fails == 0 ? 0 : 1)
