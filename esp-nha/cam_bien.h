// Tự nhận cảm biến I2C lúc bật nguồn: cắm vào là có, không phải sửa mã.
// Nhận được: SHT30/31/35 (nhiệt độ, độ ẩm), AHT10/20/21 (nhiệt độ, độ ẩm), BH1750 (ánh sáng).
#pragma once
#include <Wire.h>

struct Sensor { const char *id, *name, *unit; float value; bool ok; };
Sensor temp = {"t", "Nhiệt độ", "°C", 0, false}, humi = {"h", "Độ ẩm", "%", 0, false}, lux = {"l", "Ánh sáng", "lux", 0, false};
uint8_t shtAddr = 0, ahtAddr = 0, luxAddr = 0;

bool i2cSend(uint8_t addr, std::initializer_list<uint8_t> bytes) {
  Wire.beginTransmission(addr);
  for (uint8_t b : bytes) Wire.write(b);
  return Wire.endTransmission() == 0;
}

bool i2cRead(uint8_t addr, uint8_t *d, size_t n) {
  if (Wire.requestFrom(addr, n) != n) return false;
  for (size_t i = 0; i < n; i++) d[i] = Wire.read();
  return true;
}

uint8_t shtCrc(const uint8_t *d) {
  uint8_t c = 0xFF;
  for (int i = 0; i < 2; i++) {
    c ^= d[i];
    for (int b = 0; b < 8; b++) c = c & 0x80 ? (c << 1) ^ 0x31 : c << 1;
  }
  return c;
}

void readSensors() {
  uint8_t d[6];
  if (shtAddr) {
    bool ok = i2cSend(shtAddr, {0x24, 0x00});
    delay(20);
    ok = ok && i2cRead(shtAddr, d, 6) && shtCrc(d) == d[2] && shtCrc(d + 3) == d[5];
    if (ok) {
      temp.value = -45 + 175 * ((d[0] << 8 | d[1]) / 65535.0f);
      humi.value = 100 * ((d[3] << 8 | d[4]) / 65535.0f);
    }
    temp.ok = humi.ok = ok;
  } else if (ahtAddr) {
    bool ok = i2cSend(ahtAddr, {0xAC, 0x33, 0x00});
    delay(90);
    ok = ok && i2cRead(ahtAddr, d, 6) && !(d[0] & 0x80);
    if (ok) {
      humi.value = (((uint32_t)d[1] << 12) | (d[2] << 4) | (d[3] >> 4)) * 100.0f / 1048576;
      temp.value = ((((uint32_t)d[3] & 15) << 16) | (d[4] << 8) | d[5]) * 200.0f / 1048576 - 50;
    }
    temp.ok = humi.ok = ok;
  }
  if (luxAddr) {
    lux.ok = i2cRead(luxAddr, d, 2);
    if (lux.ok) lux.value = (d[0] << 8 | d[1]) / 1.2f;
  }
}

void findSensors() {
  Wire.begin();
  Wire.setTimeOut(50);
  delay(50);
  auto here = [](uint8_t a) { Wire.beginTransmission(a); return Wire.endTransmission() == 0; };
  if (here(0x44)) shtAddr = 0x44; else if (here(0x45)) shtAddr = 0x45;
  if (!shtAddr && here(0x38)) {
    ahtAddr = 0x38;
    // AHT20 dùng lệnh BE, AHT10 dùng lệnh E1; loại kia bỏ qua lệnh lạ.
    i2cSend(ahtAddr, {0xBE, 0x08, 0x00});
    delay(15);
    i2cSend(ahtAddr, {0xE1, 0x08, 0x00});
    delay(15);
  }
  if (here(0x23)) luxAddr = 0x23; else if (here(0x5C)) luxAddr = 0x5C;
  if (luxAddr) { i2cSend(luxAddr, {0x01}); i2cSend(luxAddr, {0x10}); delay(180); }
  readSensors();
  Serial.printf("Cảm biến: nhiệt độ/độ ẩm %s, ánh sáng %s\n", shtAddr ? "SHT3x" : ahtAddr ? "AHT" : "không có", luxAddr ? "BH1750" : "không có");
}
