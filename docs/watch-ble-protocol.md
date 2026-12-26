# Đồng hồ SmartWatch S3: giao thức Bluetooth (BLE)

Đồng hồ ESP32-S3 là thiết bị ngoại vi BLE (NimBLE). Tên quảng bá bắt đầu bằng `SmartWatch`.
Tất cả số nhiều byte đều là little-endian.

| Đặc tính | UUID | Thuộc tính | Dùng để |
|---|---|---|---|
| Dịch vụ | `7A0B0001-3C4D-4E5F-8A9B-5357415443A1` | | |
| CTRL | `7A0B0002-3C4D-4E5F-8A9B-5357415443A1` | write (có phản hồi) | Lệnh JSON UTF-8, tối đa 512 byte |
| DATA | `7A0B0003-3C4D-4E5F-8A9B-5357415443A1` | write without response | Khối dữ liệu ảnh |
| STAT | `7A0B0004-3C4D-4E5F-8A9B-5357415443A1` | notify | Trạng thái JSON từ đồng hồ |

## Lệnh trên CTRL (điện thoại → đồng hồ)
- `{"t":"img","size":N,"fmt":"jpeg","w":320,"h":240,"save":false}`: bắt đầu gửi ảnh. N tối đa 200000 byte.
- `{"t":"end","crc":C}`: kết thúc gửi ảnh. C là CRC32 (IEEE, giống zlib) của toàn bộ ảnh, dạng số không dấu.
- `{"t":"abort"}`: hủy lần gửi đang chạy.
- `{"t":"loc","lat":10.77,"lon":106.70,"acc":15}`: vị trí GPS cho app Bản đồ.
- `{"t":"note","title":"...","body":"..."}`: hiện thông báo trên đồng hồ.
- `{"t":"ans","q":"...","text":"..."}`: câu trả lời Gemini để app Gemini trên đồng hồ hiển thị. Nếu text dài quá 480 byte thì chia thành nhiều lệnh. Thêm `"part":i,"last":true|false`, i bắt đầu từ 0.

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
