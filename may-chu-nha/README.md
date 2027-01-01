# Máy chủ nhà (bản thử)

Máy chủ nhỏ đứng giữa app iPhone (tab **Nhà**) và các camera ESP32-CAM trong nhà. Chỉ cần Python 3.8 trở lên, không phải cài thêm thư viện.

## Chạy thử trên Windows
1. Cài Python từ python.org nếu chưa có.
2. Bấm đúp `chay-windows.cmd`. Nếu Windows hỏi tường lửa, chọn **Mạng riêng (Private)**.
3. Cửa sổ hiện địa chỉ, ví dụ `192.168.1.20:8080`, và **mã cài đặt** 8 số.
4. Trên iPhone cùng WiFi, mở app SmartWatch, tab **Nhà**, nhập địa chỉ rồi nhập mã để tạo tài khoản chủ nhà.

## Chạy trên Raspberry Pi
Chép thư mục này sang Pi rồi chạy `sh cai-raspberry-pi.sh`. Máy chủ sẽ tự chạy lại mỗi khi Pi khởi động. Xem lại mã cài đặt: `journalctl -u nha -o cat`.

Quên tên hoặc mật khẩu: chạy `sh dat-mat-khau.sh` trên Pi để xem tên tài khoản và đặt mật khẩu mới.

## Xem từ mạng khác (4G, WiFi nơi khác)
**Không mở cổng router tới máy chủ hay camera.** Tạo tài khoản chủ nhà trước, rồi chạy `sh mo-tu-xa.sh` trên Pi. Lệnh này cài Tailscale và bật Funnel: app vào nhà qua một địa chỉ HTTPS dạng `https://ten-may.ten-mang.ts.net`, iPhone không phải cài thêm gì. Ai biết địa chỉ cũng thấy được trang đăng nhập, nên hãy đặt mật khẩu dài và bật mã 6 số. Tắt: `sudo tailscale funnel reset`.

## Điều khiển bo Nova OS từ xa
Bo Nova OS 0.7 trở lên, sau khi đăng nhập máy chủ này, tự nối lại mỗi khi bật nguồn. App Nova OS đăng nhập cùng tài khoản (hoặc tài khoản chủ nhà) thì điều khiển được bo từ bất cứ đâu. Wi-Fi và tài khoản của bo chỉ đổi được khi ở gần bo.

## Ghi dữ liệu sang MariaDB/MySQL
Trên Pi đã có cơ sở dữ liệu với các bảng `users, areas, devices, permissions, commands, sensors, readings, alerts`, chạy `sh noi-sql.sh`. Mỗi lần bật tắt là một dòng trong `readings`: 0 là tắt, đang bật thì là mức 1 đến 100, hoặc 1 nếu thiết bị không chỉnh mức được. Bảng `commands` ghi ai đã bấm.
- Máy chủ ghi sang SQL: người dùng, khu vực, thiết bị, quyền, lệnh bật tắt, số đo và cảnh báo. Mật khẩu và khóa của mạch không được ghi sang.
- Sửa thiết bị, người, quyền thì làm trong app. Sửa thẳng trong SQL không đổi được quyền trong app và sẽ bị ghi đè.
- Riêng ngưỡng `min_limit`, `max_limit` trong bảng `sensors` thì sửa trong SQL. Số đo vượt ngưỡng sẽ thêm một dòng vào `alerts`. Mặc định là ±1000000, tức chưa đặt ngưỡng.
- Dòng có sẵn trong các bảng được giữ nguyên. Thiết bị mẫu không được ghi sang.
- Kiểm thử: `kiem_thu_sql.py` (cần một cơ sở dữ liệu trống).

## Thêm mạch ESP thật
1. Mở `esp-nha/esp-nha.ino` bằng Arduino IDE (gói esp32 bản **3.3.13**, thư viện ArduinoJson bản 7). Sửa dòng `#define BOARD`: 1 = công tắc rơ-le, 2 = ESP32-CAM AI Thinker, 3 = ESP32-S3 CAM. Chọn **Partition Scheme: Huge APP**. Nạp vào mạch.
2. Cắm nguồn, đèn trên mạch chớp nhẹ mỗi 2 giây.
3. Trong app: tab **Nhà**, biểu tượng con chip, **Thêm mạch ESP**. Chọn mạch vừa thấy.
4. Đèn nháy 3 nhóm. Nhập số lần nháy của từng nhóm, đặt tên, chọn WiFi 2.4 GHz và nhập mật khẩu.

Mỗi mạch tự tạo khóa riêng ở lần bật đầu. Muốn cài lại với khóa mới: giữ nút BOOT 8 giây (ESP32-CAM: rút, cắm nguồn 5 lần liên tiếp, mỗi lần để bật khoảng 2 giây), rồi thêm lại trong app. Quyền đã cấp vẫn còn. Trong router, nên đặt IP cố định cho máy chủ.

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
- Trong WiFi nhà, dữ liệu đi bằng HTTP.

Dữ liệu nằm trong `du_lieu/nha.db`; đừng gửi tệp này cho ai. Kiểm thử: `python kiem_thu.py`.
