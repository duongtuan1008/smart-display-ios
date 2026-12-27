# Giao thức mạch ESP và máy chủ nhà

Máy chủ: `may-chu-nha/esp.py`. Firmware mẫu: `esp-nha/esp-nha.ino`.

## Nhận diện
- **id**: `<loại>-<12 hex viết thường của MAC gốc>`. Loại: `sw` đồng hồ, `cam` camera, `sen` cảm biến, `rl` công tắc, `sd` Smart Display. id không phải bí mật.
- **key**: 32 byte ngẫu nhiên, tạo trên mạch ở lần bật đầu, lưu trong NVS. Dạng chữ: base64url không có `=`, 43 ký tự. Không suy ra từ MAC, không nằm trong mã nguồn.
- **name**: UTF-8, tối đa 24 byte.
- **Link ghép / QR**: `smarthome://pair?id=<id>&key=<key>&name=<tên mã hóa URL>&type=<loại>`. App luôn hỏi chủ nhà trước khi thêm. Ai thấy link này là có khóa, nên chỉ hiện khi người dùng yêu cầu.

Ghép lại cùng id với khóa mới sẽ thay khóa cũ và giữ quyền đã cấp. Gỡ mạch trong app là khóa hết tác dụng.

## `POST /esp/sync`
Mạch luôn là bên gọi, nên không cần mở cổng nào trên router.

| Header | Giá trị |
|---|---|
| `X-Nha-Id` | id |
| `X-Nha-Time` | mili giây Unix (13 chữ số), lần sau phải lớn hơn lần trước, lệch tối đa 120 giây |
| `X-Nha-Sign` | hex HMAC-SHA256(key 32 byte, `id\|time\|sha256hex(body)`) |

```json
{"fw":"1.0","wait":true,"ch":[
  {"id":"r1","kind":"switch","name":"Đèn sân","state":"off"},
  {"id":"cam","kind":"camera","state":"","port":81,"path":"/stream"}]}
```

- `ch` tối đa 16 kênh, `id` gồm chữ thường, số và `_`, tối đa 16 ký tự. `kind`: `switch`, `lock` (state `on` hoặc `off`; với khóa cửa, `on` là đang khóa), `sensor` (state là chữ hiện ra), `camera`. Mạch không có gì để điều khiển thì gửi `"ch":[]`.
- `wait: true`: máy chủ giữ yêu cầu tối đa 20 giây để chờ lệnh. Đặt thời gian chờ phía mạch lớn hơn 25 giây.
- Quá 45 giây không gọi thì app hiện "Mất kết nối".

Trả lời 200, kèm header `X-Nha-Sign` = hex HMAC-SHA256(key, `r|<X-Nha-Time của yêu cầu>|sha256hex(body trả lời)`):

```json
{"time":1798000000000,"set":{"r1":true},"name":"Tủ điện","cam":"<mã xem camera>"}
```

- **Phải kiểm tra chữ ký trước khi làm theo `set`.** Sai chữ ký thì bỏ qua.
- Làm xong lệnh thì gọi lại ngay với `state` mới. Máy chủ chờ tối đa 6 giây rồi báo app là mạch không phản hồi, và lệnh bị hủy chứ không chạy muộn.
- `cam`: luồng MJPEG chỉ phục vụ yêu cầu có `?t=<cam>`.

Trả lời 401 có `{"time":<mili giây của máy chủ>}`: chỉnh giờ theo đó rồi thử lại sau vài giây. Mạch chưa được thêm vào app cũng nhận 401.
