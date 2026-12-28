# Giao thức mạch ESP và máy chủ nhà

Máy chủ: `may-chu-nha/esp.py`. Firmware mẫu: `esp-nha/esp-nha.ino`.

## Nhận diện
- **id**: `<loại>-<12 hex viết thường của MAC gốc>`. Loại: `sw` đồng hồ, `cam` camera, `sen` cảm biến, `rl` công tắc, `fan` quạt, `sd` Smart Display. id không phải bí mật.
- **key**: 32 byte ngẫu nhiên, tạo trên mạch ở lần bật đầu, lưu trong NVS. Dạng chữ: base64url không có `=`, 43 ký tự. Không suy ra từ MAC, không nằm trong mã nguồn.
- **name**: UTF-8, tối đa 24 byte.
- **Link ghép / QR**: `smarthome://pair?id=<id>&key=<key>&name=<tên mã hóa URL>&type=<loại>`. App luôn hỏi chủ nhà trước khi thêm. Ai thấy link này là có khóa, nên chỉ hiện khi người dùng yêu cầu.

Ghép lại cùng id với khóa mới sẽ thay khóa cũ và giữ quyền đã cấp. Gỡ mạch trong app là khóa hết tác dụng.

## Ghép qua Bluetooth
Cách chính, dùng cho mọi mạch. Mạch chỉ bật dịch vụ này khi chưa cài đặt hoặc khi người dùng chủ động vào chế độ ghép, tối đa 10 phút, và tắt sau 3 lần nhập sai mã. Ghép xong thì tắt.

- Dịch vụ `7A0B1001-3C4D-4E5F-8A9B-5357415443A1`, app ghi (write có phản hồi) vào `7A0B1002-…`, mạch báo (notify) qua `7A0B1003-…`. Không dùng bonding của hệ thống.
- Tên quảng bá: `Nha-<loại>-<4 hex cuối của id>`.
- Mỗi gói: `[loại][1 nếu là gói cuối, 0 nếu còn][tối đa 160 byte]`. Ghép các gói lại thành một tin.

| Loại | Chiều | Nội dung |
|---|---|---|
| 1 | app → mạch | khóa công khai P-256 của app, 65 byte không nén |
| 2 | mạch → app | khóa công khai P-256 của mạch, 65 byte. Mạch bắt đầu nháy hoặc hiện mã 3 chữ số ngẫu nhiên, mỗi số 1 đến 5, mỗi lần nối một mã mới |
| 3 | app → mạch | HMAC(K, `"p"` + mã + nP) |
| 4 | mạch → app | HMAC(K, `"e"` + mã + nE) |
| 5 | app → mạch | nP, 16 byte ngẫu nhiên. Mạch kiểm tra tin 3; sai thì gửi 15 và ngắt |
| 6 | mạch → app | nE, 16 byte. App kiểm tra tin 4; sai thì ngắt |
| 7 | hai chiều | JSON mã hóa, chỉ nhận sau bước 6 |
| 15 | mạch → app | lỗi: 1 = sai mã, 2 = lỗi khác |

- K = SHA256(`"nha-ble-v1"` + bí mật ECDH 32 byte + khóa công khai app + khóa công khai mạch). HMAC là HMAC-SHA256.
- Tin 7: AES-256-GCM, bản mã + tag 16 byte. Khóa chiều app → mạch là HMAC(K, `"phone"`), chiều mạch → app là HMAC(K, `"esp"`). Nonce 12 byte = bộ đếm big-endian, mỗi chiều đếm riêng từ 0.
- Dữ liệu kiểm thử: `Tests/ble/vectors.txt`. Code mẫu: `esp-nha/nha_crypto.h`, `Sources/Nha/NhaBleCrypto.swift`.

Lệnh JSON, mạch trả lời kèm lại `c`:
1. `{"c":"info"}` → `{"c":"info","id","key","name","fw","nets":["WiFi nhà",…]}`
2. `{"c":"wifi","ssid","pass","server":"http://192.168.1.20:8080"}` → `{"c":"wifi","wifi":true,"server":true}` sau khi thử nối thật (tối đa 40 giây)
3. App thêm mạch vào máy chủ, rồi gửi `{"c":"save"}` → `{"c":"save","ok":true}`. Mạch lưu và khởi động lại.

Đồng hồ (`sw`) mặc định chỉ dùng Bluetooth: app bỏ qua lệnh `wifi` và gửi thẳng `save`. Đồng hồ phát được camera qua WiFi thì thêm `"cam":true` và `nets` vào trả lời `info`, khi đó app gửi lệnh `wifi` như mạch khác. Lúc người dùng bật chế độ camera trên đồng hồ, đồng hồ nối WiFi nhà, gọi `/esp/sync` với kênh `camera` và phục vụ MJPEG như mục dưới; tắt chế độ thì tắt WiFi. Với đồng hồ chỉ dùng Bluetooth, `nets` có thể không có. Mạch có màn hình được phép hỏi người dùng đồng ý trước khi gửi tin 2; app chờ tin 2 tối đa 60 giây.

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
- Chức năng thêm, mạch tự báo và app tự hiện đúng nút: `type` là kiểu (`light`, `fan`, `pump`, `plug`, `screen`…, chữ thường, tối đa 12). Kênh `switch` chỉnh được mức thì gửi `level` 0–100 là mức đang đặt; app hiện thanh trượt. Thêm `steps` 2–8 nếu chỉ có vài chế độ; app hiện nút từng chế độ, bấm nút i thì gửi mức `round(100*i/steps)`. Thêm `labels`, ví dụ `["Nhẹ","Vừa","Mạnh"]`, đúng `steps` tên, mỗi tên tối đa 16 ký tự, để app hiện tên thay cho số.
- Người dùng bấm nút ngay trên mạch thì gửi `"by":"button"` (hoặc `"by":"switch"` nếu là công tắc ngoài nối vào mạch) trong kênh đó, tới khi máy chủ trả lời thành công. Máy chủ ghi lịch sử và SQL là "Nút trên mạch" hoặc "Công tắc ngoài". Trạng thái đổi mà không có `by` và không do lệnh từ app (ví dụ mạch khởi động lại) thì ghi là "Mạch tự báo".
- `wait: true`: máy chủ giữ yêu cầu tối đa 20 giây để chờ lệnh. Đặt thời gian chờ phía mạch lớn hơn 25 giây.
- Quá 45 giây không gọi thì app hiện "Mất kết nối".

Trả lời 200, kèm header `X-Nha-Sign` = hex HMAC-SHA256(key, `r|<X-Nha-Time của yêu cầu>|sha256hex(body trả lời)`):

```json
{"time":1798000000000,"set":{"r1":true},"lvl":{"r2":60},"name":"Tủ điện","cam":"<mã xem camera>"}
```

- **Phải kiểm tra chữ ký trước khi làm theo `set`.** Sai chữ ký thì bỏ qua.
- `lvl`: đặt mức 1–100 và bật kênh đó. Báo lại đúng số vừa nhận trong `level`.
- Làm xong lệnh thì gọi lại ngay với `state` mới. Máy chủ chờ tối đa 6 giây rồi báo app là mạch không phản hồi, và lệnh bị hủy chứ không chạy muộn.
- `cam`: luồng MJPEG chỉ phục vụ yêu cầu có `?t=<cam>`.

## Cập nhật firmware từ xa (OTA)
Phía máy chủ: `may-chu-nha/cap_nhat.py`. Mẫu trên mạch: `updateFirmware` và `keepOrRevert` trong `esp-nha.ino`.

1. Mạch có hai vùng chương trình thì gửi `"ota":"<tên bản>"` trong mọi `/esp/sync`, ví dụ `quat-s3-dc` (chữ thường, số, `-`, tối đa 24). `fw` phải có dạng `1.6` hoặc `1.6.2`.
2. Danh sách bản mới là `ota.json` trong bản phát hành `esp-nha-latest`: `{"<tên bản>":{"ver","size","sha256"}}`, file là `<tên bản>-ota.bin` (file chương trình, không phải file gộp).
3. Chủ nhà bấm cập nhật trong app. Máy chủ tải file, kiểm tra SHA-256, rồi trả lời `/esp/sync` có thêm `"ota":{"ver","size","sha"}`. Chỉ mời một lần cho mỗi lần bấm. **Kiểm tra chữ ký trả lời trước khi tin `sha`.**
4. Mạch gọi `GET /esp/ota` với `X-Nha-Id`, `X-Nha-Time` (chung bộ đếm với `/esp/sync`), `X-Nha-Sha` = `sha`, `X-Nha-Sign` = hex HMAC-SHA256(key, `o|id|time|sha`). Trả lời là file, có `Content-Length`.
5. Vừa ghi vừa tính SHA-256. Khác `sha` thì bỏ, không đổi vùng khởi động, và gọi lại `/esp/sync` với `fw` cũ: app sẽ báo lỗi.
6. Đúng thì đổi vùng khởi động và khởi động lại. Chỉ xác nhận giữ bản mới sau lần `/esp/sync` thành công đầu tiên. Quá 5 phút không nối được thì quay về bản cũ (rollback của ESP-IDF).

## Đồng hồ: khi nào được ghép
- Mỗi tin 1 mở một phiên ghép mới, kể cả trên kết nối đang có của iPhone.
- iPhone đã bond với đồng hồ được hỏi "Cho phép ghép?" mà không cần bấm Ghép lại trước. Điện thoại lạ phải chờ bấm Ghép lại (mở 10 phút), nếu chưa bấm thì nhận tin 15 [2].
- Trường hợp nào cũng phải bấm Cho phép trên đồng hồ và nhập đúng mã. Sai 3 lần thì khóa tới khi bấm Ghép lại. Bấm Từ chối thì 60 giây sau mới hỏi lại.

## `POST /esp/frame`: camera ở mạng khác
Mạch ở cùng mạng với máy chủ thì phục vụ MJPEG như trên. Ở mạng khác, máy chủ không gọi tới mạch được, nên mạch tự gửi hình lên.

1. Lệnh ghép `wifi` có thêm `"remote":"https://….ts.net"` nếu app đang dùng địa chỉ ngoài. Mạch lưu cả hai. Khi nối WiFi, thử `GET /` ở `server` trước (chờ 3 giây), không được thì dùng `remote`. Trong bước ghép, một trong hai tới được là `"server":true`.
2. Với `https://` phải kiểm tra chứng chỉ (bộ CA có sẵn của ESP-IDF, `esp_crt_bundle`). Không tắt kiểm tra.
3. Gọi `/esp/sync` như thường, kênh camera là `{"id":"cam","kind":"camera","name":"…","state":"","push":true}`, không cần `port` và `path`.
4. `POST /esp/frame`, thân là một ảnh JPEG tối đa 256 KB. Header `X-Nha-Id`, `X-Nha-Time` (tăng dần, đếm riêng với `/esp/sync`), `X-Nha-Ch: cam`, `X-Nha-Sign` = hex HMAC-SHA256(key, `f|id|time|ch|sha256hex(body)`).
5. Trả lời `{"more":true}`: gửi ngay khung tiếp theo. `{"more":false}`: không ai xem, đừng gửi hình; gọi lại với thân rỗng, máy chủ giữ yêu cầu tới 20 giây và trả `more:true` ngay khi có người xem. Trả lời có chữ ký như `/esp/sync`. Có thêm `"sync":true` khi app vừa gửi lệnh cho mạch: gọi `/esp/sync` ngay để nhận.
6. Trả lời 409: máy chủ vừa khởi động lại, gọi `/esp/sync` rồi gửi tiếp.

Mạch có thêm nút điều khiển thì đừng chờ bằng thân rỗng, mà chờ ở `/esp/sync` với `wait:true`. Trả lời có `"view":["cam"]` ngay khi có người xem kênh đó; lúc ấy gửi hình tới khi nhận `more:false` hoặc `sync:true`, rồi quay lại `/esp/sync`.

Đường xa có độ trễ lớn, nên được phép gửi tiếp vài khung (mẫu: 4) trên cùng kết nối trước khi đọc trả lời của khung đầu. Trả lời về đúng thứ tự gửi.

Dùng một kết nối TLS giữ suốt (keep-alive) cho cả `/esp/sync` và `/esp/frame`. Mỗi lần gọi `/esp/frame` cũng tính là mạch còn sống, nên chỉ cần gọi `/esp/sync` lúc bắt đầu, sau 409 và khi tắt phát (`"ch":[]`).

Trả lời 401 có `{"time":<mili giây của máy chủ>}`: chỉnh giờ theo đó rồi thử lại sau vài giây. Mạch chưa được thêm vào app cũng nhận 401.

## Cài đặt màn hình từ app
Dành cho mạch có màn hình 240x240 (Smart Display bản 53). Phía máy chủ: `may-chu-nha/man_hinh.py`. Mẫu trên mạch giả lập: lớp `Screen` trong `esp_gia_lap.py`.

1. Mạch gửi thêm `"scr"` trong mọi `/esp/sync`:
   `{"imgs":[[ô,số byte],…],"max":15,"active":0,"show":false,"every":5,"loc":"Hà Nội","sleep":false,"min":10,"clock":true,"gif":true,"ssid":"…","layout":"…"}`. `every` tính bằng giây, `min` bằng phút. `layout` mỗi phần tử một dòng: `id|loại|x|y|rộng|cao|cỡ chữ|#màu|hiện 0/1|none hoặc blink|chữ`, tối đa 8 dòng.
2. Trả lời có `"scr":{"n":7,"c":"set",…}` là một lệnh. Làm xong thì gọi lại ngay với `"done":{"n":7}`, hỏng thì `"done":{"n":7,"err":"câu báo lỗi"}`, kèm `scr` mới. Máy chủ chờ tối đa 20 giây.
   - `set`: chỉ có các mục cần đổi: `show`, `every`, `pick` (dùng ô này làm nền), `layout`, `loc` + `lat` + `lon`, `sleep`, `min`, `clock`, `gif`.
   - `del`: xóa ảnh ở `slot`.
   - `img`: có ảnh mới, `sha` và `size`. Tải bằng `GET /esp/photo`.
   - `get`: gửi ảnh ở `slot` lên bằng `POST /esp/photo`.
3. `GET /esp/photo`: header `X-Nha-Id`, `X-Nha-Time` (chung bộ đếm với `/esp/sync`), `X-Nha-Sha`, `X-Nha-Sign` = hex HMAC-SHA256(key, `o|id|time|sha`). Chỉ tải được lúc lệnh `img` đang chờ. **Tính lại SHA-256 trước khi lưu.** Ảnh luôn là JPEG baseline 240x240, tối đa 60 KB.
4. `POST /esp/photo`: thân là JPEG, header `X-Nha-Ch: anh<ô>`, `X-Nha-Sign` = hex HMAC-SHA256(key, `f|id|time|anh<ô>|sha256hex(body)`).
