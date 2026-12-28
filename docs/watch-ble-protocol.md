# Đồng hồ SmartWatch S3: giao thức Bluetooth (BLE)

Đồng hồ ESP32-S3 là thiết bị ngoại vi BLE (NimBLE). Tên quảng bá bắt đầu bằng `SmartWatch`.
Tất cả số nhiều byte đều là little-endian.

| Đặc tính | UUID | Thuộc tính | Dùng để |
|---|---|---|---|
| Dịch vụ | `7A0B0001-3C4D-4E5F-8A9B-5357415443A1` | | |
| CTRL | `7A0B0002-3C4D-4E5F-8A9B-5357415443A1` | write (có phản hồi) | Lệnh JSON UTF-8, tối đa 512 byte |
| DATA | `7A0B0003-3C4D-4E5F-8A9B-5357415443A1` | write without response | Khối dữ liệu ảnh |
| STAT | `7A0B0004-3C4D-4E5F-8A9B-5357415443A1` | notify | Trạng thái JSON từ đồng hồ |
| AUDIO | `7A0B0005-3C4D-4E5F-8A9B-5357415443A1` | notify | Tiếng nói từ mic đồng hồ (nhị phân) |

## Lệnh trên CTRL (điện thoại → đồng hồ)
- `{"t":"img","size":N,"fmt":"jpeg","w":320,"h":240,"save":false}`: bắt đầu gửi ảnh. N tối đa 200000 byte.
- `{"t":"end","crc":C}`: kết thúc gửi ảnh. C là CRC32 (IEEE, giống zlib) của toàn bộ ảnh, dạng số không dấu.
- `{"t":"abort"}`: hủy lần gửi đang chạy.
- `{"t":"loc","lat":10.77,"lon":106.70,"acc":15}`: vị trí GPS cho app Bản đồ.
- `{"t":"map","open":true,"follow":true}`: mở app Bản đồ ở chế độ định vị trực tiếp, giống máy định vị riêng. Bản đồ lấy từ thẻ nhớ, tâm đặt ở vị trí mới nhất, có mũi tên xoay theo hdg và đường tròn sai số acc. `{"t":"map","follow":false}` tắt chế độ theo vị trí, nhưng giữ màn bản đồ.
- `{"t":"loc","lat":..,"lon":..,"acc":8,"hdg":45,"spd":32,"alt":12,"live":true}`: vị trí trực tiếp, gửi khoảng mỗi giây (tối đa 1 lần/giây, chậm nhất 2 giây) khi đang định vị. hdg là độ, 0 là hướng Bắc, có thể không có. spd là km/h.
- `{"t":"note","title":"...","body":"..."}`: hiện thông báo trên đồng hồ.
- `{"t":"ans","q":"...","text":"..."}`: câu trả lời Gemini để app Gemini trên đồng hồ hiển thị. Nếu text dài quá 480 byte thì chia thành nhiều lệnh. Thêm `"part":i,"last":true|false`, i bắt đầu từ 0.

- `{"t":"info","temp":31,"cond":"Nắng","hi":34,"lo":26,"city":"Hà Nội","steps":5230,"batt":82}`: thông tin cho mặt đồng hồ, gửi khi vừa nối và mỗi 15 phút. batt là pin iPhone. Trường nào cũng có thể thiếu; đồng hồ hiện "--".

  Thêm `"epoch"` (giây Unix) và `"tz"` (giây lệch so với UTC, ví dụ 25200) để đồng hồ chỉnh giờ.

### Việc cần làm (Notion, Lời nhắc, Lịch iPhone, việc thêm trong app)
- `{"t":"tasks_begin","n":N,"day":"2026-12-27"}`, sau đó N lệnh `{"t":"task","i":0,"id":"1a2b3c4d","title":"...","due":"09:00","src":"notion|reminder|calendar|app","done":false}`, rồi `{"t":"tasks_end","n":N,"day":"..."}`. Gửi khi vừa nối, mỗi 15 phút và khi danh sách đổi.
  - Đồng hồ chỉ thay danh sách khi nhận đủ đến tasks_end, rồi lưu vào vùng flash riêng để vẫn còn sau khi khởi động lại.
  - due rỗng nghĩa là cả ngày. Đến giờ due thì đồng hồ báo nhắc: rung hoặc bíp và hiện thẻ thông báo.
  - Tối đa 30 việc, title tối đa 150 byte.
- Đồng hồ → điện thoại (STAT): `{"t":"task_done","id":"1a2b3c4d","done":true}` khi chạm đánh dấu xong. Điện thoại cập nhật Notion và Lời nhắc, rồi gửi lại danh sách.
- `{"t":"need_tasks"}`: đồng hồ xin danh sách mới, khi mở mục Công việc hoặc khi sang ngày mới. Sau task_done, điện thoại cũng gửi lại cả danh sách.

### Chỉ đường (kiểu Apple Watch)
- `{"t":"route","i":0,"n":N,"p":"...","name":"Hồ Gươm","dlat":21.02,"dlon":105.85}`: tuyến đường dạng Google encoded polyline (5 chữ số), chia thành N phần. Đồng hồ ghép p theo i rồi giải mã. Chỉ phần i=0 có name, dlat và dlon. Tuyến tối đa 400 điểm và được gửi lại khi tính lại đường.
- `{"t":"nav","lat":..,"lon":..,"hdg":90,"spd":25,"turn":"left","dist":120,"text":"Rẽ trái vào Tràng Tiền","street":"Tràng Tiền","remain":2400,"eta":540}`: gửi khoảng mỗi giây, và gửi ngay khi đổi chỗ rẽ. Đơn vị: hdg là độ (0 = Bắc), spd là km/h, dist và remain là mét, eta là giây.
  - Giá trị turn: `straight`, `left`, `right`, `slight_left`, `slight_right`, `sharp_left`, `sharp_right`, `uturn`, `roundabout`, `depart`, `arrive`.
  - Đồng hồ vẽ bản đồ nền từ thẻ nhớ (ô OSM z/x/y). Trên nền đó vẽ tuyến màu xanh, mũi tên vị trí xoay theo hdg, và một băng chỉ dẫn ở trên (mũi tên rẽ, khoảng cách, tên đường). Bản đồ cuộn theo vị trí.
- `{"t":"nav_end"}`: kết thúc chỉ đường.
- Nếu người dùng bật "Gửi kèm ảnh bản đồ", iPhone gửi thêm ảnh 320x240 có vẽ tuyến khoảng mỗi 8 giây, theo đường `img` như bình thường.

### Hỏi Gemini bằng giọng nói
- Đồng hồ → điện thoại (STAT): `{"t":"voice","rate":16000,"fmt":"adpcm"}` khi bắt đầu thu, `{"t":"voice_end","n":<số gói>}` khi thả nút hoặc hết 15 giây, `{"t":"voice_cancel"}` khi hủy.
- Dữ liệu tiếng nói đi qua AUDIO. Mỗi gói: `[u16 seq][4 byte trạng thái][IMA ADPCM 4 bit]`, mono 16 kHz, tối đa MTU-3 byte. Trạng thái gồm i16 predictor, u8 step index và u8 0, là giá trị trước nibble đầu. Nibble thấp của mỗi byte là mẫu trước. Vì mỗi gói tự mang trạng thái nên mất gói không làm hỏng gói sau.
- Điện thoại → đồng hồ: `{"t":"thinking"}` khi đang hỏi Gemini, sau đó `ans` như trên. Ở `ans`, trường q là câu Gemini nghe được.
- Nếu bật "Đọc câu trả lời", điện thoại gửi `{"t":"tts","size":N,"fmt":"adpcm","rate":16000}`. Dữ liệu đi qua DATA giống ảnh: đồng hồ báo ready, ack từng phần, rồi điện thoại gửi end kèm crc. Dữ liệu là các khối 256 byte, mỗi khối có 4 byte trạng thái như trên. Đồng hồ phát qua loa và dừng khi chạm màn hình.

## DATA
Mỗi lần ghi gồm: `offset` (uint32) + dữ liệu (tối đa MTU-3-4 byte).
Đồng hồ ghi vào bộ đệm PSRAM tại offset, nên gói đến lệch thứ tự hay gửi lại đều được.

## Thông báo trên STAT (đồng hồ → điện thoại)
- `{"t":"ready","mtu":247}`: đã sẵn sàng nhận ảnh, gửi ngay sau lệnh `img`.
- `{"t":"ack","off":N}`: đã nhận liên tục đến byte N, gửi mỗi 4096 byte. Điện thoại không gửi vượt quá 16 KB so với ack gần nhất.
- `{"t":"done","ok":true}` hoặc `{"t":"done","ok":false,"msg":"crc"}`: kết quả sau lệnh `end`.
- `{"t":"err","msg":"..."}`: lỗi như hết bộ nhớ, ảnh quá lớn hay sai định dạng.
- `{"t":"ask","q":"..."}`: người dùng gõ câu hỏi trên đồng hồ. Điện thoại hỏi Gemini rồi trả lời bằng lệnh `ans`.
- `{"t":"need_loc"}`: app Bản đồ trên đồng hồ cần vị trí mới.

Ảnh hiển thị vừa khít 320x240, giữ tỉ lệ. Nếu `save` là true, đồng hồ lưu ảnh vào `/sdcard/BLE/IMG_xxxx.jpg`.

## Nhận diện thiết bị (firmware 3.1+)

App → đồng hồ (CTRL):
- `{"t":"dev_info"}`: đồng hồ trả qua STAT `{"t":"dev","id":"sw-<12 hex MAC>","name":"...","type":"sw","fw":"..."}`. App gửi lệnh này mỗi lần nối.
- `{"t":"set_name","name":"..."}`: tối đa 24 byte UTF-8, đồng hồ cắt đúng ranh giới chữ, lưu NVS, trả lại `{"t":"dev",...}`. Tên mới cũng là tên Bluetooth.
- `{"t":"set_server","url":"http://IP:cổng"}`: lưu địa chỉ máy chủ nhà. Đúng thì không trả lời.

Lỗi: `{"t":"err","msg":"name"}` hoặc `{"t":"err","msg":"url"}`.
Khóa không bao giờ đi qua các lệnh này; ghép và khóa xem docs/esp-protocol.md.
