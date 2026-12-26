# App iPhone Smart Display

App điều khiển màn hình Smart Display (firmware bản 48) qua WiFi. Cần iOS 15 trở lên (iPhone 6s, iPhone 7 dùng được).

## Có gì trong app

- **Màn hình:** đồng hồ, thời tiết, WiFi và chế độ ngủ của mạch.
- **Ảnh nền:** thêm, chọn, xóa ảnh và tự chuyển ảnh. App tự cắt ảnh về 240x240.
- **GIF:** đổi GIF trên trang ảnh nền. App tự thu nhỏ cho vừa mạch.
- **Cài đặt:** chế độ ngủ, WiFi nhà và địa chỉ mạch.

Thông báo iPhone hiện lên mạch là qua Bluetooth, không đi qua app này.

## Cài vào iPhone khi có máy Mac

1. Cài Xcode từ App Store, rồi mở `SmartDisplay.xcodeproj`.
2. Chọn mục SmartDisplay, mở **Signing & Capabilities**, chọn Team là Apple ID của bạn.
   Nếu báo trùng tên, đổi Bundle Identifier, ví dụ `com.tenban.smartdisplay`.
3. Cắm iPhone, chọn iPhone ở thanh trên và bấm Run.

## Cài vào iPhone khi chỉ có Windows

1. Đưa thư mục này lên một kho GitHub riêng tư (cả thư mục `.github`).
2. Mở tab **Actions**, chọn **Build iPhone app**, bấm **Run workflow**. Máy Mac của GitHub sẽ biên dịch.
3. Tải file `SmartDisplay-ipa` về và giải nén để lấy `SmartDisplay.ipa`.
4. Cài [Sideloadly](https://sideloadly.io) trên Windows, cùng iTunes bản tải từ trang web Apple
   (không dùng bản Microsoft Store).
5. Cắm iPhone, kéo file `.ipa` vào Sideloadly, nhập Apple ID rồi bấm Start.

## Lần mở đầu tiên

1. Chỉ với iOS 16 trở lên: **Cài đặt > Quyền riêng tư & Bảo mật > Chế độ nhà phát triển**, bật lên rồi khởi động lại máy. iOS 15 không có mục này, bỏ qua.
2. **Cài đặt > Cài đặt chung > Quản lý VPN & Thiết bị**, chọn Apple ID của bạn và bấm Tin cậy.
3. Cho iPhone vào WiFi "Smart Display" (mật khẩu 12345678), hoặc cùng WiFi nhà với mạch.
4. Mở app và bấm **Cho phép** khi được hỏi quyền dùng mạng nội bộ.

Với Apple ID miễn phí, app hết hạn sau 7 ngày và phải cài lại. Tài khoản Apple Developer trả phí thì dùng được tới 1 năm.

`project.yml` là cấu hình để tạo lại file `.xcodeproj` bằng XcodeGen, bình thường không cần dùng.
