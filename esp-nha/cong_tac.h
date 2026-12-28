// Đọc công tắc ngoài nối giữa một chân GPIO và GND. Không cần khai báo loại, mạch tự nhận:
//   nút nhấn nhả  : chỉ tính lúc nhấn. Chân nối GND quá 5 giây thì hiểu ra đây là công tắc gạt.
//   công tắc gạt  : tính mỗi lần gạt. Gạt xuống rồi nhả ngay trong 0,7 giây thì hiểu ra đây là nút nhấn.
#pragma once
#include <stdint.h>

struct WallSwitch {
  bool toggle = false;   // đang hiểu là công tắc gạt
  bool learned = false;  // vừa đổi cách hiểu, cần lưu lại
  bool ready = false, down = false, raw = false;
  int64_t rawAt = 0, downAt = 0;

  // Gọi đều đặn. `low`: chân đang nối GND. Trả về true khi người dùng vừa bấm hoặc gạt.
  bool update(bool low, int64_t now) {
    if (low != raw || !ready) {
      if (!ready) down = low;  // lúc mới bật nguồn chỉ ghi nhận, không đổi quạt
      if (!ready) downAt = now;
      ready = true;
      raw = low;
      rawAt = now;
      return false;
    }
    if (!toggle && down && low && now - downAt > 5000) toggle = learned = true;
    if (low == down || now - rawAt < 50) return false;  // phải đứng yên 50 ms mới tính, để khỏi dội phím
    down = low;
    if (low) {
      downAt = rawAt;
      return true;
    }
    if (toggle && rawAt - downAt < 700) {
      toggle = false;
      learned = true;
      return false;
    }
    return toggle;
  }
};
