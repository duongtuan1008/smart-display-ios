/*
  Firmware chung cho các mạch ESP trong nhà (ESP32-CAM, ESP32-S3 CAM, công tắc rơ-le).
  - Lần đầu bật: mạch tự tạo khóa riêng 32 byte và chờ ghép qua Bluetooth trong 10 phút, đèn chớp nhẹ mỗi 2 giây.
    Trong app SmartWatch: tab Nhà, Thêm mạch ESP, chọn mạch, đếm số lần đèn nháy rồi chọn WiFi.
  - Ghép xong, mạch tắt hẳn Bluetooth, chỉ nối tới máy chủ nhà và ký mọi yêu cầu bằng khóa của nó.
  - Không thấy máy chủ trong WiFi (mạch ở nhà khác, hoặc máy chủ đổi địa chỉ) thì mạch gọi về qua địa chỉ https của máy chủ.
    Camera khi đó tự gửi hình lên, chỉ lúc có người xem.
  - Cài lại từ đầu với khóa mới: giữ nút BOOT 8 giây. ESP32-CAM không có nút: rút, cắm nguồn 5 lần liên tiếp, mỗi lần để bật khoảng 2 giây.
  Giao thức: docs/esp-protocol.md

  Arduino IDE: gói "esp32" của Espressif bản 3.3.13 (bản 4.0 đổi thư viện Bluetooth, chưa dùng được), thư viện "ArduinoJson" bản 7.
  Lỗi "BLEServer has no member named disconnect": chuyển thư mục ESP32_BLE_Arduino ra khỏi Documents/Arduino/libraries, gói esp32 đã có sẵn Bluetooth.
  Công cụ > Partition Scheme: chọn loại có OTA để cập nhật từ xa trong app. ESP32-S3 N16R8: "16M Flash (3MB APP/9.9MB FATFS)".
  ESP32-CAM: "Huge APP (3MB No OTA)" vẫn chạy nhưng không cập nhật từ xa được, nên dùng file nạp sẵn (chia vùng theo phan-vung-cam.csv).
*/

// ====== CHỌN LOẠI MẠCH ======
// 1 = công tắc rơ-le, 2 = ESP32-CAM AI Thinker, 3 = ESP32-S3 CAM (kiểu Freenove N16R8), 4 = quạt, ESP32-S3 N16R8
#ifndef BOARD
#define BOARD 2
#endif

#include <ArduinoJson.h>
#include <Preferences.h>
#include <WiFi.h>
#include <NetworkClientSecure.h>
#include <esp_mac.h>
#include <esp_ota_ops.h>
#include <esp_random.h>
#include <esp_system.h>
#include <esp_timer.h>
#include <psa/crypto.h>
#include <mbedtls/base64.h>
#if ESP_ARDUINO_VERSION_MAJOR != 3
#error "Cài gói esp32 bản 3.3.13: Công cụ > Board > Boards Manager > esp32 > chọn 3.3.13"
#endif
#include <BLEDevice.h>
#if CONFIG_BLUEDROID_ENABLED && __has_include(<BLE2902.h>)
#include <BLE2902.h>
#define NEED_2902 1  // NimBLE tự thêm mục này
#endif
#include "nha_crypto.h"

// Đèn báo khi ghép. RGB = đèn WS2812 trên mạch. Sửa cho đúng mạch của bạn, vì phải đếm số lần đèn nháy để ghép.
#ifndef LED_PIN
#if BOARD == 4
#define LED_PIN 48
#define LED_PIN2 38  // mạch DevKitC-1 đời v1.1 đặt đèn ở chân 38
#define LED_RGB 1
#endif
#endif
#ifndef LED_PIN
#if BOARD == 2
#define LED_PIN 33
#define LED_LOW 1   // đèn đỏ mặt sau, sáng khi chân ở mức thấp
#elif CONFIG_IDF_TARGET_ESP32
#define LED_PIN 2
#elif CONFIG_IDF_TARGET_ESP32C6
#define LED_PIN 8
#define LED_RGB 1
#else
#define LED_PIN 48
#define LED_RGB 1
#endif
#endif

#define FW_VERSION "1.10"
#if CONFIG_IDF_TARGET_ESP32C6
#define BOOT_PIN 9
#else
#define BOOT_PIN 0
#endif
#if BOARD == 2
#define RESET_HOW "rút, cắm nguồn 5 lần liên tiếp"
#else
#define RESET_HOW "giữ nút BOOT 8 giây"
#endif

// ====== CHỨC NĂNG CỦA MẠCH ======
// Mạch tự báo các dòng dưới đây cho máy chủ, app tự hiện đúng nút cho từng loại. Sửa cho đúng mạch của bạn:
//   mã, loại ("switch" hoặc "lock"), kiểu ("light" đèn, "fan" quạt, "pump" bơm, "plug" ổ cắm), tên, chân GPIO, kích mức thấp?,
//   chỉnh mức: 0 = chỉ bật tắt, 1 = thanh trượt độ sáng, 2 đến 8 = số chế độ (nấc),
//   đang bật?, mức lúc đầu, tên từng chế độ cách nhau bằng dấu phẩy (bỏ trống thì app tự đặt tên).
// Chỉ đặt chỉnh mức khi chân đó nối MOSFET hoặc mạch công suất nhận PWM. Rơ-le thì để 0.
struct Output { const char *id, *kind, *look, *name; int pin; bool activeLow; uint8_t adjust; volatile bool on; volatile uint8_t level; const char *labels = nullptr;
  volatile uint8_t presses = 0; uint8_t sent = 0, told = 0;  // số lần bấm tại chỗ: đã bấm, đang gửi, máy chủ đã nhận
  const char *volatile by = "button"; };  // lần bấm cuối: "button" nút trên mạch, "switch" công tắc ngoài
#if BOARD == 1
#define TYPE "rl"
#if CONFIG_IDF_TARGET_ESP32
Output outputs[] = {{"r1", "switch", "light", "Công tắc 1", 26, true, 0, false, 100}, {"r2", "switch", "", "Công tắc 2", 27, true, 0, false, 100}};
#else
Output outputs[] = {{"r1", "switch", "light", "Công tắc 1", 18, true, 0, false, 100}, {"r2", "switch", "", "Công tắc 2", 19, true, 0, false, 100}};
#endif
#define HAS_OUTPUTS 1
#include "cam_bien.h"
#elif BOARD == 4
#define TYPE "fan"
// Loại quạt: 1 = quạt DC qua MOSFET, 2 = quạt 220V qua rơ-le (chỉ bật tắt), 3 = quạt máy tính 4 dây (PWM thẳng vào quạt)
#ifndef FAN
#define FAN 1
#endif
#define FAN_PIN 5
#define SWITCH_PIN 6         // công tắc ngoài: một dây vào chân này, một dây vào GND. Tuyệt đối không đưa 220V vào đây
#include "cong_tac.h"
#define BUTTON_PIN BOOT_PIN  // nút BOOT trên mạch: Tắt, Thấp, Trung bình, Cao
#if FAN == 2
Output outputs[] = {{"fan", "switch", "fan", "Quạt", FAN_PIN, true, 0, false, 100}};
#else
Output outputs[] = {{"fan", "switch", "fan", "Quạt", FAN_PIN, false, 3, false, 67, "Nhẹ,Vừa,Mạnh"}};
#endif
#if FAN == 3
#define PWM_HZ 25000
#define MIN_DUTY 50
#else
#define PWM_HZ 5000
#define MIN_DUTY 90  // dưới mức này quạt dễ đứng yên mà vẫn ăn điện
#endif
#define HAS_OUTPUTS 1
#include "cam_bien.h"
#else
#define TYPE "cam"
#include <esp_camera.h>
#include <esp_http_server.h>
#if BOARD == 2
Output outputs[] = {{"flash", "switch", "light", "Đèn flash", 4, false, 1, false, 30}};
#define MAX_DUTY 128  // đèn flash trên mạch rất nóng, chỉ chạy tối đa nửa công suất
#define HAS_OUTPUTS 1
#endif
#endif
#ifndef MAX_DUTY
#define MAX_DUTY 255
#endif
#ifndef MIN_DUTY
#define MIN_DUTY 0
#endif
#ifndef PWM_HZ
#define PWM_HZ 5000
#endif
#define HAS_CAMERA (BOARD == 2 || BOARD == 3)

// Tên bản firmware trong danh sách cập nhật từ xa. Rỗng = mạch tự sửa, không có bản phát hành.
#if BOARD == 4
#define OTA_TARGET (FAN == 1 ? "quat-s3-dc" : FAN == 2 ? "quat-s3-220v" : "quat-s3-pc")
#elif BOARD == 3
#define OTA_TARGET "esp32s3cam"
#elif BOARD == 2
#define OTA_TARGET "esp32cam"
#elif CONFIG_IDF_TARGET_ESP32
#define OTA_TARGET "role-esp32"
#elif CONFIG_IDF_TARGET_ESP32C6
#define OTA_TARGET "role-esp32c6"
#else
#define OTA_TARGET ""
#endif

SET_LOOP_TASK_STACK_SIZE(16 * 1024);

Preferences prefs;
String devId, keyText, wifiName, wifiPass, serverUrl, remoteUrl;
uint8_t key[32];
int64_t clockOffset = 0, lastStamp = 0;
char camToken[33] = "";
bool pairing = false;

int64_t upMs() { return esp_timer_get_time() / 1000; }

String hex(const uint8_t *d, size_t n) {
  String s;
  char b[3];
  for (size_t i = 0; i < n; i++) { snprintf(b, sizeof b, "%02x", d[i]); s += b; }
  return s;
}

String sha256(const String &t) {
  uint8_t out[32];
  nhaSha256((const uint8_t *)t.c_str(), t.length(), out);
  return hex(out, 32);
}

String sign(const String &t) {
  uint8_t out[32];
  nhaHmac(key, (const uint8_t *)t.c_str(), t.length(), out);
  return hex(out, 32);
}

// So sánh không để lộ vị trí sai qua thời gian.
bool same(const String &a, const String &b) {
  if (a.length() != b.length()) return false;
  uint8_t d = 0;
  for (size_t i = 0; i < a.length(); i++) d |= a[i] ^ b[i];
  return d == 0;
}

// Bộ chứng chỉ gốc có sẵn trong gói esp32, để kiểm tra đúng máy chủ khi gọi qua https.
extern const uint8_t caStart[] asm("_binary_x509_crt_bundle_start");
extern const uint8_t caEnd[] asm("_binary_x509_crt_bundle_end");

bool viaRemote = false;             // đang gọi qua địa chỉ https
NetworkClientSecure *tls = nullptr; // giữ một kết nối suốt, vì mỗi lần bắt tay TLS rất chậm

void splitUrl(const String &url, String &host, int &port) {
  bool secure = url.startsWith("https://");
  host = url.substring(secure ? 8 : url.startsWith("http://") ? 7 : 0);
  int slash = host.indexOf('/');
  if (slash >= 0) host.remove(slash);
  port = secure ? 443 : 80;
  int colon = host.indexOf(':');
  if (colon > 0) { port = host.substring(colon + 1).toInt(); host.remove(colon); }
}

void dropTls() {
  delete tls;
  tls = nullptr;
}

bool openTls(const String &host, int port) {
  if (tls && tls->connected()) return true;
  dropTls();
  tls = new NetworkClientSecure();
  tls->setCACertBundle(caStart, caEnd - caStart);
  tls->setHandshakeTimeout(20);
  if (tls->connect(host.c_str(), port, 15000)) return true;
  dropTls();
  return false;
}

// Tự viết gọn vì thư viện HTTPClient chiếm quá nhiều IRAM khi có cả camera và Bluetooth.
bool sendRequest(Client &c, const String &host, const char *method, const char *path, const String &headers, const char *type, const uint8_t *body, size_t len) {
  String q = String(method) + " " + path + " HTTP/1.1\r\nHost: " + host + "\r\n" + headers;
  if (len || !strcmp(method, "POST")) q += "Content-Type: " + String(type) + "\r\nContent-Length: " + String((unsigned)len) + "\r\n";
  q += "\r\n";
  return c.write((const uint8_t *)q.c_str(), q.length()) == q.length() && (!len || c.write(body, len) == len);
}

volatile bool changed = false;  // vừa bấm nút trên mạch, cần báo máy chủ ngay
bool cutShort = false;          // bỏ dở lần chờ lệnh để báo trạng thái mới

// Đọc dòng trạng thái và các tiêu đề. Trả về mã HTTP, hoặc -1 nếu trả lời dở dang.
int readHead(Client &c, int &length, String &replySign, uint32_t waitMs) {
  int64_t end = upMs() + waitMs;
  String line;
  int code = 0;
  length = -1;
  while (true) {  // dòng trạng thái và các tiêu đề
    int b = c.read();
    if (b < 0) {
      if (changed && !code && line.isEmpty()) { cutShort = true; return -1; }
      if (!c.connected() || upMs() > end) return -1;
      delay(5);
      continue;
    }
    if (b != '\n') {
      if (b != '\r' && line.length() < 300) line += (char)b;
      continue;
    }
    if (line.isEmpty()) break;
    if (!code) {
      code = line.substring(line.indexOf(' ') + 1).toInt();
    } else {
      int at = line.indexOf(':');
      String name = line.substring(0, at), value = line.substring(at + 1);
      name.toLowerCase();
      value.trim();
      if (name == "content-length") length = value.toInt();
      if (name == "x-nha-sign") replySign = value;
    }
    line = "";
  }
  return code;
}

int readReply(Client &c, String &reply, String &replySign, uint32_t waitMs) {
  int64_t end = upMs() + waitMs;
  int length, code = readHead(c, length, replySign, waitMs);
  if (code < 0) return -1;
  if (length < 0 || length > 4096) return -1;
  reply = "";
  reply.reserve(length);
  while ((int)reply.length() < length) {
    int b = c.read();
    if (b >= 0) { reply += (char)b; continue; }
    if (!c.connected() || upMs() > end) return -1;
    delay(5);
  }
  return code;
}

// Gọi máy chủ một lần. Trả về mã HTTP, hoặc -1 nếu không nối được.
int httpCall(const char *method, const char *path, const String &headers, const String &body, String &reply, String &replySign, uint32_t waitMs) {
  String host;
  int port;
  splitUrl(viaRemote ? remoteUrl : serverUrl, host, port);
  const uint8_t *data = (const uint8_t *)body.c_str();
  if (viaRemote) {
    if (!openTls(host, port)) return -1;
    int code = sendRequest(*tls, host, method, path, headers, "application/json", data, body.length()) ? readReply(*tls, reply, replySign, waitMs) : -1;
    if (code != 200) dropTls();
    return code;
  }
  WiFiClient c;
  if (!c.connect(host.c_str(), port, remoteUrl.isEmpty() ? 5000 : 3000)) return -1;
  if (!sendRequest(c, host, method, path, "Connection: close\r\n" + headers, "application/json", data, body.length())) return -1;
  return readReply(c, reply, replySign, waitMs);
}

void loadIdentity() {
  uint8_t mac[6];
  esp_read_mac(mac, ESP_MAC_WIFI_STA);  // luôn 6 byte; esp_efuse_mac_get_default() trả 8 byte trên C6
  devId = String(TYPE "-") + hex(mac, 6);
  if (prefs.getBytes("key", key, 32) != 32) {
    esp_fill_random(key, 32);  // WiFi đã bật nên đây là số ngẫu nhiên thật
    prefs.putBytes("key", key, 32);
  }
  uint8_t b[48];
  size_t n = 0;
  mbedtls_base64_encode(b, sizeof b, &n, key, 32);
  keyText = String((char *)b).substring(0, 43);
  keyText.replace('+', '-');
  keyText.replace('/', '_');
}

// ---------- Ghép qua Bluetooth ----------
#define PAIR_SERVICE "7a0b1001-3c4d-4e5f-8a9b-5357415443a1"
#define PAIR_WRITE "7a0b1002-3c4d-4e5f-8a9b-5357415443a1"
#define PAIR_NOTIFY "7a0b1003-3c4d-4e5f-8a9b-5357415443a1"
enum { M_PHONE_PUB = 1, M_ESP_PUB, M_PHONE_COMMIT, M_ESP_COMMIT, M_PHONE_NONCE, M_ESP_NONCE, M_SEALED, M_FAIL = 15 };

struct Frame { uint16_t len; uint8_t d[200]; };  // len = 0: vừa nối, len = 1: vừa ngắt
QueueHandle_t frames;
BLEServer *bleServer = nullptr;
BLECharacteristic *notifyChar = nullptr;
NhaSession session;
uint8_t msg[700], phoneCommit[32], espNonce[16];
size_t msgLen = 0;
char pin[4] = "";
int stage = 0, wrongPins = 0;
int64_t blinkStart = 0, linkStart = 0;

void led(bool on) {
#ifdef LED_RGB
  rgbLedWrite(LED_PIN, 0, on ? 60 : 0, on ? 60 : 0);
#ifdef LED_PIN2
  rgbLedWrite(LED_PIN2, 0, on ? 60 : 0, on ? 60 : 0);
#endif
#elif defined(LED_LOW)
  digitalWrite(LED_PIN, on ? LOW : HIGH);
#else
  digitalWrite(LED_PIN, on ? HIGH : LOW);
#endif
}

// Chờ ghép: chớp nhẹ mỗi 2 giây. Đã nối: nháy 3 nhóm, mỗi nhóm 1 đến 5 lần, nghỉ dài rồi lặp lại.
void updateLed() {
  if (stage < 2 || stage > 4) return led(upMs() % 2000 < 60);
  int total = 3000;
  for (int i = 0; i < 3; i++) total += (pin[i] - '0') * 600 + 1400;
  int t = (upMs() - blinkStart) % total;
  for (int i = 0; i < 3; i++) {
    int len = (pin[i] - '0') * 600;
    if (t < len) return led(t % 600 < 280);
    t -= len + 1400;
    if (t < 0) break;
  }
  led(false);
}

void sendMsg(uint8_t type, const uint8_t *d, size_t n) {
  size_t at = 0;
  do {
    uint8_t f[162];
    size_t part = min((size_t)160, n - at);
    f[0] = type;
    f[1] = at + part == n;
    memcpy(f + 2, d + at, part);
    notifyChar->setValue(f, part + 2);
    notifyChar->notify();
    at += part;
    delay(20);
  } while (at < n);
}

void dropLink(uint8_t reason) {
  sendMsg(M_FAIL, &reason, 1);
  delay(200);
  stage = 0;
  session.end();
  bleServer->disconnect(bleServer->getConnId());
}

void sendJson(JsonDocument &d) {
  String t;
  serializeJson(d, t);
  static uint8_t out[1100];
  size_t n = session.seal((const uint8_t *)t.c_str(), t.length(), out, sizeof out);
  if (n) sendMsg(M_SEALED, out, n);
}

void onCommand(JsonDocument &in) {
  String c = in["c"] | "";
  JsonDocument out;
  out["c"] = c;
  if (c == "info") {
    out["id"] = devId;
    out["key"] = keyText;
    out["name"] = "ESP-" + devId.substring(devId.length() - 4);
    out["fw"] = FW_VERSION;
    JsonArray nets = out["nets"].to<JsonArray>();
    int n = WiFi.scanNetworks();
    for (int i = 0; i < n && nets.size() < 10; i++) {
      String name = WiFi.SSID(i);
      bool seen = name.isEmpty();
      for (JsonVariant v : nets) seen = seen || v.as<String>() == name;
      if (!seen) nets.add(name);
    }
    WiFi.scanDelete();
  } else if (c == "wifi") {
    wifiName = in["ssid"] | "";
    wifiPass = in["pass"] | "";
    serverUrl = in["server"] | "";
    remoteUrl = in["remote"] | "";
    WiFi.disconnect();
    WiFi.begin(wifiName.c_str(), wifiPass.c_str());
    int64_t end = upMs() + 20000;
    while (WiFi.status() != WL_CONNECTED && upMs() < end) { updateLed(); delay(20); }
    bool ok = WiFi.status() == WL_CONNECTED, reach = false;
    if (ok) {
      String reply, sig;
      reach = httpCall("GET", "/", "", "", reply, sig, 5000) == 200;
      if (!reach && !remoteUrl.isEmpty()) {
        // Bluetooth đang bật nên không đủ chỗ cho TLS. Chỉ thử nối tới cổng, chứng chỉ được kiểm tra sau khi khởi động lại.
        String host;
        int port;
        splitUrl(remoteUrl, host, port);
        WiFiClient c;
        reach = c.connect(host.c_str(), port, 8000);
      }
    }
    out["wifi"] = ok;
    out["server"] = reach;
  } else if (c == "save") {
    bool ok = !wifiName.isEmpty() && !serverUrl.isEmpty();
    if (ok) {
      prefs.putString("ssid", wifiName);
      prefs.putString("pass", wifiPass);
      prefs.putString("server", serverUrl);
      prefs.putString("remote", remoteUrl);
    }
    out["ok"] = ok;
    sendJson(out);
    if (ok) { delay(1000); ESP.restart(); }
    return;
  }
  sendJson(out);
}

void onMessage(uint8_t type) {
  if (type == M_PHONE_PUB && stage == 1 && msgLen == 65 && session.begin() && session.agree(msg)) {
    uint8_t r[3];
    do esp_fill_random(r, 3); while (r[0] >= 255 || r[1] >= 255 || r[2] >= 255);  // chia đều cho 5
    for (int i = 0; i < 3; i++) pin[i] = '1' + r[i] % 5;
    Serial.printf("Mã ghép: %c %c %c (nhập 3 số này vào app)\n", pin[0], pin[1], pin[2]);
    esp_fill_random(espNonce, 16);
    blinkStart = upMs();
    stage = 2;
    return sendMsg(M_ESP_PUB, session.pub, 65);
  }
  if (type == M_PHONE_COMMIT && stage == 2 && msgLen == 32) {
    memcpy(phoneCommit, msg, 32);
    uint8_t c[32];
    session.commit('e', pin, espNonce, c);
    stage = 3;
    return sendMsg(M_ESP_COMMIT, c, 32);
  }
  if (type == M_PHONE_NONCE && stage == 3 && msgLen == 16) {
    uint8_t c[32];
    if (!session.commit('p', pin, msg, c) || !nhaEqual(c, phoneCommit, 32)) {
      wrongPins++;
      return dropLink(1);
    }
    stage = 5;
    return sendMsg(M_ESP_NONCE, espNonce, 16);
  }
  if (type == M_SEALED && stage == 5) {
    static uint8_t plain[sizeof msg];
    size_t n = 0;
    JsonDocument d;
    if (session.open(msg, msgLen, plain, sizeof plain, &n) && !deserializeJson(d, (const char *)plain, n)) return onCommand(d);
  }
  dropLink(2);
}

class PairServer : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { Frame f; f.len = 0; xQueueSend(frames, &f, 0); }
  void onDisconnect(BLEServer *) override { Frame f; f.len = 1; xQueueSend(frames, &f, 0); }
};
class PairWrite : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *c) override {
    Frame f;
    f.len = c->getLength();
    if (f.len < 2 || f.len > sizeof f.d) return;
    memcpy(f.d, c->getData(), f.len);
    xQueueSend(frames, &f, 0);
  }
};

void startPairing() {
  pairing = true;
#ifndef LED_RGB
  pinMode(LED_PIN, OUTPUT);
#endif
  led(false);
  frames = xQueueCreate(8, sizeof(Frame));
  String name = "Nha-" TYPE "-" + devId.substring(devId.length() - 4);
  BLEDevice::init(name.c_str());
  BLEDevice::setMTU(200);
  bleServer = BLEDevice::createServer();
  bleServer->setCallbacks(new PairServer());
  BLEService *sv = bleServer->createService(PAIR_SERVICE);
  sv->createCharacteristic(PAIR_WRITE, BLECharacteristic::PROPERTY_WRITE)->setCallbacks(new PairWrite());
  notifyChar = sv->createCharacteristic(PAIR_NOTIFY, BLECharacteristic::PROPERTY_NOTIFY);
#ifdef NEED_2902
  notifyChar->addDescriptor(new BLE2902());
#endif
  sv->start();
  BLEAdvertising *ad = BLEDevice::getAdvertising();
  ad->addServiceUUID(PAIR_SERVICE);
  ad->setScanResponse(true);
  BLEDevice::startAdvertising();
  Serial.printf("Chờ ghép qua Bluetooth: %s\n", name.c_str());
}

void stopPairing(const char *why) {
  BLEDevice::deinit(true);
  pairing = false;
  led(false);
  Serial.printf("Đã tắt Bluetooth (%s). Rút và cắm lại nguồn để ghép.\n", why);
}

void pairingLoop() {
  Frame f;
  while (xQueueReceive(frames, &f, 0)) {
    if (f.len < 2) {
      session.end();
      msgLen = 0;
      stage = f.len == 0 ? 1 : 0;
      linkStart = upMs();
      if (f.len == 1) {
        if (wrongPins >= 3) return stopPairing("nhập sai mã 3 lần");
        delay(200);
        BLEDevice::startAdvertising();
      }
      continue;
    }
    if (stage == 0) continue;
    size_t n = f.len - 2;
    if (msgLen + n > sizeof msg) { msgLen = 0; dropLink(2); continue; }
    memcpy(msg + msgLen, f.d + 2, n);
    msgLen += n;
    if (f.d[1]) { onMessage(f.d[0]); msgLen = 0; }
  }
  updateLed();
  if (stage && stage < 5 && upMs() - linkStart > 120000) dropLink(2);  // nối mà không nhập mã
  if (!stage && upMs() > 600000) stopPairing("quá 10 phút");
}

// ---------- Camera ----------
#if HAS_CAMERA
const framesize_t BIG = FRAMESIZE_VGA;

bool startCamera() {
  camera_config_t c = {};
#if BOARD == 2
  int p[] = {32, -1, 0, 26, 27, 35, 34, 39, 36, 21, 19, 18, 5, 25, 23, 22};
#else
  int p[] = {-1, -1, 15, 4, 5, 16, 17, 18, 12, 10, 8, 9, 11, 6, 7, 13};
#endif
  c.pin_pwdn = p[0]; c.pin_reset = p[1]; c.pin_xclk = p[2]; c.pin_sccb_sda = p[3]; c.pin_sccb_scl = p[4];
  c.pin_d7 = p[5]; c.pin_d6 = p[6]; c.pin_d5 = p[7]; c.pin_d4 = p[8]; c.pin_d3 = p[9]; c.pin_d2 = p[10]; c.pin_d1 = p[11]; c.pin_d0 = p[12];
  c.pin_vsync = p[13]; c.pin_href = p[14]; c.pin_pclk = p[15];
  c.xclk_freq_hz = 20000000;
  c.ledc_timer = LEDC_TIMER_0;
  c.ledc_channel = LEDC_CHANNEL_0;
  c.pixel_format = PIXFORMAT_JPEG;
  c.jpeg_quality = 12;
  bool ram = psramFound();  // không có PSRAM thì chỉ đủ chỗ cho hình nhỏ
  c.frame_size = ram ? BIG : FRAMESIZE_QVGA;
  c.fb_count = ram ? 2 : 1;
  c.fb_location = ram ? CAMERA_FB_IN_PSRAM : CAMERA_FB_IN_DRAM;
  c.grab_mode = ram ? CAMERA_GRAB_LATEST : CAMERA_GRAB_WHEN_EMPTY;
  return esp_camera_init(&c) == ESP_OK;
}

esp_err_t streamHandler(httpd_req_t *req) {
  char query[64] = "", t[40] = "";
  httpd_req_get_url_query_str(req, query, sizeof query);
  httpd_query_key_value(query, "t", t, sizeof t);
  if (!camToken[0] || !same(t, camToken)) return httpd_resp_send_err(req, HTTPD_403_FORBIDDEN, "khong co quyen");
  sensor_t *cam = esp_camera_sensor_get();
  if (cam && psramFound() && cam->status.framesize != BIG) cam->set_framesize(cam, BIG);
  httpd_resp_set_type(req, "multipart/x-mixed-replace;boundary=nha");
  while (true) {
    int64_t start = upMs();
    camera_fb_t *fb = esp_camera_fb_get();
    if (!fb) return ESP_FAIL;
    char head[96];
    int n = snprintf(head, sizeof head, "\r\n--nha\r\nContent-Type: image/jpeg\r\nContent-Length: %u\r\n\r\n", (unsigned)fb->len);
    esp_err_t r = httpd_resp_send_chunk(req, head, n);
    if (r == ESP_OK) r = httpd_resp_send_chunk(req, (const char *)fb->buf, fb->len);
    esp_camera_fb_return(fb);
    if (r != ESP_OK) return r;
    int64_t rest = 33 - (upMs() - start);  // tối đa 30 hình/giây
    if (rest > 0) delay(rest);
  }
}

void startStream() {
  httpd_config_t cfg = HTTPD_DEFAULT_CONFIG();
  cfg.server_port = 81;
  cfg.lru_purge_enable = true;
  httpd_handle_t server = nullptr;
  httpd_uri_t uri = {};
  uri.uri = "/stream";
  uri.method = HTTP_GET;
  uri.handler = streamHandler;
  if (httpd_start(&server, &cfg) == ESP_OK) httpd_register_uri_handler(server, &uri);
}
#endif

// ---------- Nói chuyện với máy chủ ----------
bool cameraOk = false;

// ---------- Cập nhật từ xa ----------
extern "C" bool verifyRollbackLater() { return true; }  // chỉ giữ bản mới khi nó nối được máy chủ, xem keepOrRevert

String otaVersion, otaSha;
uint32_t otaSize = 0;

// Vùng nhớ cho bản mới, hoặc null nếu mạch được nạp kiểu chia vùng không có chỗ cập nhật.
const esp_partition_t *otaSlot() {
  const esp_partition_t *next = esp_ota_get_next_update_partition(nullptr);
  return OTA_TARGET[0] && next && next != esp_ota_get_running_partition() ? next : nullptr;
}

String statusBody(bool wait) {
  JsonDocument d;
  d["fw"] = FW_VERSION;
  d["wait"] = wait;
  if (otaSlot()) d["ota"] = OTA_TARGET;
  JsonArray ch = d["ch"].to<JsonArray>();
#if HAS_CAMERA
  if (cameraOk) {
    JsonObject o = ch.add<JsonObject>();
    o["id"] = "cam"; o["kind"] = "camera"; o["state"] = "";
    if (viaRemote) { o["push"] = true; } else { o["port"] = 81; o["path"] = "/stream"; }
    o["name"] = "Camera";
  }
#endif
#if HAS_OUTPUTS
  for (auto &r : outputs) {
    JsonObject o = ch.add<JsonObject>();
    o["id"] = r.id; o["kind"] = r.kind; o["name"] = r.name; o["state"] = r.on ? "on" : "off";
    if (r.look[0]) o["type"] = r.look;
    r.sent = r.presses;
    if (r.sent != r.told) o["by"] = (const char *)r.by;
    if (r.adjust) o["level"] = r.level;
    if (r.adjust > 1) o["steps"] = r.adjust;
    if (r.adjust > 1 && r.labels) {
      JsonArray names = o["labels"].to<JsonArray>();
      String all = String(r.labels) + ",";
      for (int at = 0, end; (end = all.indexOf(',', at)) >= 0; at = end + 1) names.add(all.substring(at, end));
    }
  }
#endif
#if !HAS_CAMERA
  for (Sensor *v : {&temp, &humi, &lux}) {
    if (!v->ok) continue;
    JsonObject o = ch.add<JsonObject>();
    o["id"] = v->id; o["kind"] = "sensor"; o["name"] = v->name;
    o["state"] = String(v->value, v == &lux ? 0 : 1) + " " + v->unit;
  }
#endif
  String s;
  serializeJson(d, s);
  return s;
}

#if HAS_OUTPUTS
void setOutput(Output &r, bool on) {
  if (r.adjust) {
    uint32_t duty = on ? MIN_DUTY + (uint32_t)r.level * (MAX_DUTY - MIN_DUTY) / 100 : 0;
#if BOARD == 4
    if (on && !r.on && r.level < 100) {  // đẩy mạnh nửa giây cho quạt quay, rồi mới hạ xuống mức chọn
      ledcWrite(r.pin, 255);
      delay(500);
    }
#endif
    ledcWrite(r.pin, r.activeLow ? 255 - duty : duty);
  } else {
    digitalWrite(r.pin, on != r.activeLow ? HIGH : LOW);
  }
  r.on = on;
}

// In ra Serial mỗi lần bật, tắt hay đổi chế độ, ví dụ: [App] Quạt: BẬT, chế độ Vừa (67%)
void logOutput(const char *from, Output &r) {
  String t = r.on ? "BẬT" : "TẮT";
  if (r.on && r.adjust) {
    if (r.adjust > 1 && r.labels) {
      int step = constrain((r.level * r.adjust + 50) / 100, 1, (int)r.adjust), at = 0;
      String all = String(r.labels) + ",";
      while (--step > 0) at = all.indexOf(',', at) + 1;
      t += ", chế độ " + all.substring(at, all.indexOf(',', at));
    }
    t += " (" + String(r.level) + "%)";
  }
  Serial.printf("[%s] %s: %s\n", from, r.name, t.c_str());
}

void startOutputs() {
  uint8_t channel = 2;  // camera dùng kênh 0 và bộ đếm giờ 0
  for (auto &r : outputs) {
    if (r.adjust) {
      ledcAttachChannel(r.pin, PWM_HZ, 8, channel++);
    } else {
      digitalWrite(r.pin, r.activeLow ? HIGH : LOW);
      pinMode(r.pin, OUTPUT);
    }
    setOutput(r, false);
  }
}
#endif

#ifdef BUTTON_PIN
// Bấm tại chỗ: bật tắt, hoặc chuyển Tắt, Nhẹ, Vừa, Mạnh. `flip`: chỉ bật tắt, giữ nguyên chế độ đang chọn.
void pressed(Output &f, bool flip, const char *from, const char *by) {
  if (flip || !f.adjust) {
    setOutput(f, !f.on);
  } else if (!f.on) {
    f.level = 33;
    setOutput(f, true);
  } else if (f.level > 67) {
    setOutput(f, false);
  } else {
    f.level = f.level > 33 ? 100 : 67;
    setOutput(f, true);
  }
  f.by = by;
  f.presses = f.presses + 1;
  logOutput(from, f);
  changed = !pairing;
}

// Bấm nút để đổi mức ngay trên mạch, kể cả khi mất mạng.
void buttonLoop() {
  static bool down = false;
  static int64_t since = 0;
  bool now = digitalRead(BUTTON_PIN) == LOW;
  if (now == down || upMs() - since < 60) return;
  down = now;
  since = upMs();
  if (!down) return;
  pressed(outputs[0], false, "Nút bấm", "button");
}

// Công tắc ngoài: nối giữa chân SWITCH_PIN và GND.
void switchLoop() {
  static WallSwitch sw;
  if (!sw.ready) sw.toggle = prefs.getBool("gat", false);
  bool hit = sw.update(digitalRead(SWITCH_PIN) == LOW, upMs());
  if (sw.learned) {
    sw.learned = false;
    prefs.putBool("gat", sw.toggle);
    Serial.println(sw.toggle ? "[Công tắc] Nhận ra công tắc gạt: mỗi lần gạt là bật hoặc tắt." : "[Công tắc] Nhận ra nút nhấn: mỗi lần nhấn là đổi chế độ.");
  }
  if (hit) pressed(outputs[0], sw.toggle, "Công tắc", "switch");
}
#endif

int64_t nextStamp() {
  int64_t now = upMs() + clockOffset;
  if (now <= lastStamp) now = lastStamp + 1;
  return lastStamp = now;
}

bool heard = false;    // máy chủ nhà có trả lời, dù nhận hay từ chối
bool watched = false;  // đang có người xem camera qua địa chỉ https

// Trả về true khi máy chủ nhận và chữ ký trả lời đúng.
bool syncOnce(bool wait) {
  changed = cutShort = false;
  String body = statusBody(wait);
  heard = watched = false;
  String stamp = String((long long)nextStamp());
  String reply, sig;
  int code = httpCall("POST", "/esp/sync",
                      "X-Nha-Id: " + devId + "\r\nX-Nha-Time: " + stamp + "\r\nX-Nha-Sign: " + sign(devId + "|" + stamp + "|" + sha256(body)) + "\r\n",
                      body, reply, sig, 28000);
  if (cutShort) return heard = true;
  JsonDocument d;
  if (code == 401 && !deserializeJson(d, reply) && d["time"].is<int64_t>()) {
    clockOffset = d["time"].as<int64_t>() - upMs();
    lastStamp = 0;
    heard = true;
    return false;
  }
  if (code != 200 || !same(sig, sign("r|" + stamp + "|" + sha256(reply))) || deserializeJson(d, reply)) return false;
  heard = true;
  otaVersion = d["ota"]["ver"] | "";
  otaSha = d["ota"]["sha"] | "";
  otaSize = d["ota"]["size"] | 0;
  for (JsonVariant v : d["view"].as<JsonArray>()) watched = watched || v == "cam";
  strlcpy(camToken, d["cam"] | "", sizeof camToken);
#if HAS_OUTPUTS
  for (auto &r : outputs) {
    JsonVariant v = d["set"][r.id], l = d["lvl"][r.id];
    r.told = r.sent;
    bool told = v.is<bool>();
    if (told) setOutput(r, v.as<bool>());
    if (r.adjust && l.is<int>() && l.as<int>() >= 1 && l.as<int>() <= 100) {
      r.level = l.as<int>();
      setOutput(r, true);
      told = true;
    }
    if (told) logOutput("App", r);
  }
#endif
  return true;
}

#if HAS_CAMERA
// Gửi hình qua https tới khi không còn ai xem hoặc app vừa gửi lệnh. Trả về false nếu đường truyền hỏng.
// Gửi trước vài khung rồi mới đọc trả lời, vì chờ từng khung một thì đường xa chỉ được 2-3 hình/giây.
bool pushFrames() {
  const int AHEAD = 8;
  String stamps[AHEAD], host;
  int port, sent = 0, answered = 0;
  splitUrl(remoteUrl, host, port);
  bool more = true;
  // Đường ra Internet của mạch hẹp (bộ đệm gửi chỉ khoảng 6 KB), nên gửi hình nhỏ hơn để vẫn mượt.
  sensor_t *cam = esp_camera_sensor_get();
  if (cam && cam->status.framesize > FRAMESIZE_CIF) cam->set_framesize(cam, FRAMESIZE_CIF);
  while (more || answered < sent) {
    if (more && sent - answered < AHEAD) {
      int64_t start = upMs();
      camera_fb_t *fb = esp_camera_fb_get();
      if (!fb) { dropTls(); return false; }
      uint8_t sum[32];
      nhaSha256(fb->buf, fb->len, sum);
      String stamp = String((long long)nextStamp());
      bool ok = sendRequest(*tls, host, "POST", "/esp/frame",
                            "X-Nha-Id: " + devId + "\r\nX-Nha-Time: " + stamp + "\r\nX-Nha-Ch: cam\r\nX-Nha-Sign: " +
                                sign("f|" + devId + "|" + stamp + "|cam|" + hex(sum, 32)) + "\r\n",
                            "image/jpeg", fb->buf, fb->len);
      esp_camera_fb_return(fb);
      if (!ok) { dropTls(); return false; }
      stamps[sent++ % AHEAD] = stamp;
      int64_t rest = 33 - (upMs() - start);
      if (rest > 0) delay(rest);
      if (sent - answered < AHEAD && !tls->available()) continue;
    }
    String reply, sig;
    int code = readReply(*tls, reply, sig, 15000);
    JsonDocument d;
    if (code != 200 || !same(sig, sign("r|" + stamps[answered % AHEAD] + "|" + sha256(reply))) || deserializeJson(d, reply)) {
      dropTls();
      return false;
    }
    answered++;
    if (!(d["more"] | false) || (d["sync"] | false)) more = false;
  }
  return true;
}
#endif

// Tải và ghi bản mới. SHA-256 nằm trong trả lời đã ký của máy chủ, sai một byte là bỏ.
bool updateFirmware() {
  const esp_partition_t *slot = otaSlot();
  if (!slot || !otaSize || otaSize > slot->size || otaSha.length() != 64) return false;
  Serial.printf("Đang cập nhật lên bản %s...\n", otaVersion.c_str());
  String host, sig, stamp = String((long long)nextStamp());
  int port, length = -1;
  splitUrl(viaRemote ? remoteUrl : serverUrl, host, port);
  WiFiClient plain;
  if (viaRemote ? !openTls(host, port) : !plain.connect(host.c_str(), port, 5000)) return false;
  Client &c = viaRemote ? *(Client *)tls : *(Client *)&plain;
  String head = "X-Nha-Id: " + devId + "\r\nX-Nha-Time: " + stamp + "\r\nX-Nha-Sha: " + otaSha + "\r\nX-Nha-Sign: " +
                sign("o|" + devId + "|" + stamp + "|" + otaSha) + "\r\n";
  changed = false;
  if (!sendRequest(c, host, "GET", "/esp/ota", head, "", nullptr, 0) || readHead(c, length, sig, 15000) != 200 || length != (int)otaSize) return false;

  esp_ota_handle_t handle;
  if (esp_ota_begin(slot, OTA_WITH_SEQUENTIAL_WRITES, &handle) != ESP_OK) return false;
  psa_hash_operation_t hash = PSA_HASH_OPERATION_INIT;
  psa_hash_setup(&hash, PSA_ALG_SHA_256);
  static uint8_t buf[2048];
  uint32_t got = 0;
  int64_t last = upMs();
  bool ok = true;
  while (ok && got < otaSize) {
    int n = c.available() ? c.read(buf, min((uint32_t)sizeof buf, otaSize - got)) : 0;
    if (n > 0) {
      ok = psa_hash_update(&hash, buf, n) == PSA_SUCCESS && esp_ota_write(handle, buf, n) == ESP_OK;
      got += n;
      last = upMs();
    } else {
      ok = upMs() - last < 30000 && c.connected();
      delay(5);
    }
  }
  uint8_t sum[32];
  size_t len = 0;
  ok = ok && psa_hash_finish(&hash, sum, sizeof sum, &len) == PSA_SUCCESS && same(hex(sum, 32), otaSha);
  psa_hash_abort(&hash);
  if (!ok) {
    esp_ota_abort(handle);
    return false;
  }
  return esp_ota_end(handle) == ESP_OK && esp_ota_set_boot_partition(slot) == ESP_OK;
}

// Bản vừa cập nhật mà 5 phút không nối được máy chủ thì quay về bản cũ.
void keepOrRevert(bool ok) {
  static bool settled = false;
  if (settled || (!ok && upMs() < 300000)) return;
  settled = true;
  esp_ota_img_states_t state;
  if (esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) != ESP_OK || state != ESP_OTA_IMG_PENDING_VERIFY) return;
  if (ok) {
    esp_ota_mark_app_valid_cancel_rollback();
    Serial.println("Bản mới chạy tốt.");
  } else {
    Serial.println("Bản mới không nối được máy chủ, quay về bản cũ.");
    esp_ota_mark_app_invalid_rollback_and_reboot();
  }
}

void syncTask(void *) {
  bool ok = false;
  int64_t remoteSince = 0;
  while (true) {
    keepOrRevert(ok);
    static int64_t wifiSeen = 0;
    if (WiFi.status() != WL_CONNECTED) {
      ok = false;
      if (upMs() - wifiSeen > 30000) {
        wifiSeen = upMs();
        Serial.printf("Chưa vào được WiFi \"%s\", đang thử lại. Nếu đã đổi WiFi: " RESET_HOW " để cài lại.\n", wifiName.c_str());
      }
      delay(500);
      continue;
    }
    wifiSeen = upMs();
    bool was = ok;
#if !HAS_CAMERA
    readSensors();
#endif
    ok = syncOnce(ok);  // lần đầu báo ngay, sau đó giữ kết nối để chờ lệnh
    if (ok != was) Serial.println(ok ? "Đã nối máy chủ nhà." : "Chưa nối được máy chủ (hoặc chưa thêm mạch vào app).");
    if (ok && otaSize) {
      bool done = updateFirmware();
      otaSize = 0;
      dropTls();
      Serial.println(done ? "Đã ghi bản mới, khởi động lại." : "Cập nhật không xong, vẫn dùng bản cũ.");
      if (done) { delay(500); ESP.restart(); }
      continue;
    }
#if HAS_CAMERA
    if (ok && watched && viaRemote && cameraOk) { ok = pushFrames(); continue; }
#endif
    if (viaRemote && ok && upMs() - remoteSince > 600000) {  // thỉnh thoảng thử lại đường trong nhà, nhanh hơn
      viaRemote = ok = false;
      dropTls();
    } else if (!heard && !remoteUrl.isEmpty()) {
      viaRemote = !viaRemote;
      remoteSince = upMs();
      dropTls();
      Serial.println(viaRemote ? "Không thấy máy chủ trong WiFi, gọi qua địa chỉ https." : "Thử lại máy chủ trong WiFi.");
      if (!viaRemote) delay(3000);
    } else if (!ok) {
      delay(3000);
    }
  }
}

void setup() {
#if BOARD == 2
  // ESP32-CAM hay bị sụt áp trong tích tắc lúc bật sóng, làm mạch khởi động lại mãi.
  // Chạy chậm lúc khởi động cho đỡ tốn điện. Không tắt bộ canh sụt áp: nguồn yếu mà vẫn ghi flash thì hỏng dữ liệu.
  setCpuFrequencyMhz(80);
#endif
  Serial.begin(115200);
  Serial.println("\nKhởi động bản " FW_VERSION);
  if (esp_reset_reason() == ESP_RST_BROWNOUT) Serial.println("NGUỒN YẾU: mạch vừa khởi động lại vì sụt áp. Đổi cáp USB và dùng sạc 5V/2A.");
  delay(300);  // chờ nguồn ổn định rồi mới bật sóng
#if HAS_OUTPUTS
  startOutputs();
#endif
  psa_crypto_init();
  prefs.begin("nha");
#if BOARD == 2
  // Cắm lại nguồn 5 lần liên tiếp thì xóa hết. Không tính những lần tự khởi động lại do nguồn yếu.
  int boots = esp_reset_reason() == ESP_RST_POWERON ? prefs.getInt("boots", 0) + 1 : 0;
  if (boots >= 5) { prefs.clear(); boots = 0; Serial.println("Đã xóa cài đặt, tạo khóa mới."); }
  prefs.putInt("boots", boots);
#else
  pinMode(BOOT_PIN, INPUT_PULLUP);
#endif
#ifdef SWITCH_PIN
  pinMode(SWITCH_PIN, INPUT_PULLUP);
#endif

  WiFi.mode(WIFI_STA);
#if BOARD == 2
  WiFi.setTxPower(WIFI_POWER_15dBm);
#endif
  Serial.println("Đã bật sóng WiFi.");
  loadIdentity();
  wifiName = prefs.getString("ssid", "");
  wifiPass = prefs.getString("pass", "");
  serverUrl = prefs.getString("server", "");
  remoteUrl = prefs.getString("remote", "");
  Serial.printf("\nMạch %s, bản " FW_VERSION "\n", devId.c_str());
  if (wifiName.isEmpty() || serverUrl.isEmpty()) return startPairing();

  WiFi.setAutoReconnect(true);
  WiFi.setSleep(false);
  WiFi.begin(wifiName.c_str(), wifiPass.c_str());
#if HAS_CAMERA
#if BOARD == 2
  setCpuFrequencyMhz(160);
#endif
  cameraOk = startCamera();
  Serial.println(cameraOk ? "Camera sẵn sàng." : "Không mở được camera: kiểm tra cáp và nguồn 5V.");
  if (cameraOk) startStream();
#endif
#if !HAS_CAMERA
  findSensors();
#endif
  xTaskCreate(syncTask, "sync", 12288, nullptr, 1, nullptr);
}

void loop() {
#if BOARD == 2
  static bool cleared = false;
  if (!cleared && millis() > 8000) { prefs.putInt("boots", 0); cleared = true; }
#else
  // Không đếm số lần bật nguồn như ESP32-CAM, vì trên S3 bấm RST cũng tính là bật nguồn.
  static int64_t held = 0;
  if (digitalRead(BOOT_PIN) == HIGH) held = 0;
  else if (!held) held = upMs();
  else if (upMs() - held > 8000) {
    Serial.println("Đã xóa cài đặt, tạo khóa mới.");
    prefs.clear();
    delay(200);
    ESP.restart();
  }
#endif
#ifdef BUTTON_PIN
  buttonLoop();
  switchLoop();
#endif
  if (pairing) pairingLoop();
#ifdef SWITCH_PIN
  delay(pairing ? 5 : 10);  // đọc dày để không bỏ sót cú nhấn nhanh
#else
  delay(pairing ? 5 : 50);
#endif
}
