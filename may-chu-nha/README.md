# Máy chủ nhà (bản thử)

Máy chủ nhỏ đứng giữa app iPhone (tab **Nhà**) và các camera ESP32-CAM trong nhà. Chỉ cần Python 3.8 trở lên, không phải cài thêm thư viện.

## Chạy thử trên Windows
1. Cài Python từ python.org nếu chưa có.
2. Bấm đúp `chay-windows.cmd`. Nếu Windows hỏi tường lửa, chọn **Mạng riêng (Private)**.
3. Cửa sổ hiện địa chỉ, ví dụ `192.168.1.20:8080`, và **mã cài đặt** 8 số.
4. Trên iPhone cùng WiFi, mở app SmartWatch, tab **Nhà**, nhập địa chỉ rồi nhập mã để tạo tài khoản chủ nhà.

## Chạy trên Raspberry Pi
Chép thư mục này sang Pi rồi chạy `sh cai-raspberry-pi.sh`. Máy chủ sẽ tự chạy lại mỗi khi Pi khởi động. Xem lại mã cài đặt: `journalctl -u nha -o cat`.

## Thêm mạch ESP thật
1. Mở `esp-nha/esp-nha.ino` bằng Arduino IDE (gói esp32 bản 3.x, thư viện ArduinoJson bản 7). Sửa dòng `#define BOARD`: 1 = công tắc rơ-le, 2 = ESP32-CAM AI Thinker, 3 = ESP32-S3 CAM. Nạp vào mạch.
2. Trên iPhone, nối WiFi `ESP-Nha-XXXX` (mật khẩu `12345678`), mở `http://192.168.4.1` bằng **Safari**.
3. Bấm **Thêm vào app SmartWatch**, rồi quay lại Safari nhập WiFi nhà và địa chỉ máy chủ, bấm Lưu.
4. Nối iPhone về WiFi nhà, trong app đặt tên cho mạch và bấm **Thêm vào nhà**.

Mỗi mạch tự tạo khóa riêng ở lần bật đầu. Muốn khóa mới: rút, cắm nguồn 5 lần liên tiếp, mỗi lần để bật khoảng 2 giây, rồi làm lại từ bước 2. Tên và quyền đã cấp vẫn còn. Trong router, nên đặt IP cố định cho máy chủ.

## Quyền
| Vai trò | Thấy gì |
|---|---|
| Chủ nhà | Tất cả, thêm người, cấp quyền, xem nhật ký |
| Người nhà | Chỉ thiết bị được cấp, mức "chỉ xem" hoặc "điều khiển" |
| Khách | Như người nhà, tài khoản tự hết hạn |

Quyền được kiểm tra ở mỗi khung hình, nên bỏ quyền là mất hình ngay.

## Bản thử chưa có
- Firmware ESP chưa chạy thử trên mạch thật.
- Chưa ghi hình.
- Chỉ dùng trong WiFi nhà. **Không mở cổng router tới máy chủ hay camera.** Trong WiFi nhà, dữ liệu đi bằng HTTP; khi xem từ ngoài sẽ dùng HTTPS.

Dữ liệu nằm trong `du_lieu/nha.db`; đừng gửi tệp này cho ai. Kiểm thử: `python kiem_thu.py`.
