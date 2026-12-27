/*
  Firmware chung cho các mạch ESP trong nhà (ESP32-CAM, ESP32-S3 CAM, công tắc rơ-le).
  - Lần đầu bật: mạch tự tạo khóa riêng 32 byte và phát WiFi "ESP-Nha-XXXX" (mật khẩu 12345678).
    Mở http://192.168.4.1 bằng Safari để thêm vào app và nhập WiFi nhà.
  - Sau đó mạch chỉ nối tới máy chủ nhà, ký mọi yêu cầu bằng khóa của nó (docs/esp-protocol.md).
  - Tạo khóa mới và cài lại từ đầu: rút, cắm nguồn 5 lần liên tiếp, mỗi lần để bật khoảng 2 giây.

  Arduino IDE: gói "esp32" của Espressif bản 3.x, thư viện "ArduinoJson" bản 7.
*/

// ====== CHỌN LOẠI MẠCH ======
// 1 = công tắc rơ-le, 2 = ESP32-CAM AI Thinker, 3 = ESP32-S3 CAM (kiểu Freenove N16R8)
#ifndef BOARD
#define BOARD 2
#endif

#include <ArduinoJson.h>
#include <DNSServer.h>
#include <HTTPClient.h>
#include <Preferences.h>
#include <WebServer.h>
#include <WiFi.h>
#include <esp_mac.h>
#include <esp_random.h>
#include <esp_system.h>
#include <esp_timer.h>
#include <mbedtls/base64.h>
#include <mbedtls/md.h>

#define FW_VERSION "1.0"

#if BOARD == 1
#define TYPE "rl"
// Sửa bảng này cho đúng mạch của bạn: mã, loại ("switch" hoặc "lock"), tên, chân GPIO, rơ-le kích mức thấp?
struct Relay { const char *id, *kind, *name; int pin; bool activeLow; volatile bool on; };
#if CONFIG_IDF_TARGET_ESP32
Relay relays[] = {{"r1", "switch", "Công tắc 1", 26, true, false}, {"r2", "switch", "Công tắc 2", 27, true, false}};
#else
Relay relays[] = {{"r1", "switch", "Công tắc 1", 18, true, false}, {"r2", "switch", "Công tắc 2", 19, true, false}};
#endif
#else
#define TYPE "cam"
#include <esp_camera.h>
#include <esp_http_server.h>
#endif

Preferences prefs;
String devId, keyText, wifiName, wifiPass, serverUrl;
uint8_t key[32];
int64_t clockOffset = 0, lastStamp = 0;
char camToken[33] = "";
bool portal = false;
WebServer web(80);
DNSServer dns;

int64_t upMs() { return esp_timer_get_time() / 1000; }

String hex(const uint8_t *d, size_t n) {
  String s;
  char b[3];
  for (size_t i = 0; i < n; i++) { snprintf(b, sizeof b, "%02x", d[i]); s += b; }
  return s;
}

String sha256(const String &t) {
  uint8_t out[32];
  mbedtls_md(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), (const uint8_t *)t.c_str(), t.length(), out);
  return hex(out, 32);
}

String sign(const String &t) {
  uint8_t out[32];
  mbedtls_md_hmac(mbedtls_md_info_from_type(MBEDTLS_MD_SHA256), key, 32, (const uint8_t *)t.c_str(), t.length(), out);
  return hex(out, 32);
}

// So sánh không để lộ vị trí sai qua thời gian.
bool same(const String &a, const String &b) {
  if (a.length() != b.length()) return false;
  uint8_t d = 0;
  for (size_t i = 0; i < a.length(); i++) d |= a[i] ^ b[i];
  return d == 0;
}

void loadIdentity() {
  uint8_t mac[6];
  esp_efuse_mac_get_default(mac);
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

// ---------- Trang cài đặt lần đầu ----------
String esc(String s) {
  s.replace("&", "&amp;"); s.replace("<", "&lt;"); s.replace(">", "&gt;"); s.replace("\"", "&quot;"); s.replace("'", "&#39;");
  return s;
}

void showPage(const String &note = "") {
  String link = "smarthome://pair?id=" + devId + "&key=" + keyText + "&name=ESP-" + devId.substring(devId.length() - 4) + "&type=" TYPE;
  String p = F("<!doctype html><html lang=vi><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><title>Cài mạch ESP</title>"
               "<style>body{font:17px/1.5 -apple-system,sans-serif;max-width:430px;margin:0 auto;padding:20px;background:#07131c;color:#eaf4f8}"
               "a.b,button{display:block;width:100%;box-sizing:border-box;padding:14px;border:0;border-radius:12px;background:#00e5ff;color:#001;font:600 17px -apple-system,sans-serif;text-align:center;text-decoration:none}"
               "input{width:100%;box-sizing:border-box;padding:13px;margin:5px 0 14px;border-radius:10px;border:1px solid #4b7383;background:#0e212d;color:#fff;font-size:17px}"
               "code{display:block;overflow-wrap:anywhere;font-size:13px;background:#0e212d;padding:10px;border-radius:8px;-webkit-user-select:all;user-select:all}h2{margin-top:32px}</style>");
  if (note.length()) p += "<p><b>" + esc(note) + "</b></p>";
  p += "<h2>1. Thêm vào app</h2><p>Mã mạch: " + devId + "</p><a class=b href='" + esc(link) + "'>Thêm vào app SmartWatch</a><p>Nếu bấm không mở app, chép link này rồi dán vào app:</p><code>" + esc(link) + "</code>";
  p += F("<h2>2. Nối WiFi nhà</h2><form method=post action=/save><label>Tên WiFi (2.4 GHz)<input name=ssid required maxlength=32 list=l></label><datalist id=l>");
  int n = WiFi.scanComplete();
  for (int i = 0; i < n && i < 15; i++) p += "<option value=\"" + esc(WiFi.SSID(i)) + "\">";
  p += F("</datalist><label>Mật khẩu WiFi<input name=pass type=password maxlength=63></label><label>Địa chỉ máy chủ nhà<input name=server required placeholder='192.168.1.20:8080' autocapitalize=off></label><button>Lưu và khởi động lại</button></form></html>");
  web.sendHeader("Cache-Control", "no-store");
  web.send(200, "text/html; charset=utf-8", p);
}

void savePage() {
  String s = web.arg("server");
  s.trim();
  while (s.endsWith("/")) s.remove(s.length() - 1);
  if (!s.startsWith("http://")) s = "http://" + s;
  if (web.arg("ssid").isEmpty() || s.length() < 10) return showPage("Điền đủ tên WiFi và địa chỉ máy chủ.");
  prefs.putString("ssid", web.arg("ssid"));
  prefs.putString("pass", web.arg("pass"));
  prefs.putString("server", s);
  web.send(200, "text/html; charset=utf-8", "<meta charset=utf-8><meta name=viewport content='width=device-width'><h2>Đã lưu.</h2><p>Mạch đang khởi động lại. Hãy nối iPhone về WiFi nhà rồi mở app.</p>");
  delay(1500);
  ESP.restart();
}

void startPortal() {
  portal = true;
  WiFi.mode(WIFI_AP_STA);
  String ap = "ESP-Nha-" + devId.substring(devId.length() - 4);
  WiFi.softAP(ap.c_str(), "12345678");
  WiFi.scanNetworks(true);
  dns.start(53, "*", WiFi.softAPIP());
  web.on("/save", HTTP_POST, savePage);
  web.onNotFound([] { showPage(); });
  web.begin();
  Serial.printf("Cài đặt: nối WiFi %s, mở http://192.168.4.1\n", ap.c_str());
}

// ---------- Camera ----------
#if BOARD != 1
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
  c.frame_size = ram ? FRAMESIZE_VGA : FRAMESIZE_QVGA;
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
    int64_t rest = 80 - (upMs() - start);  // tối đa khoảng 12 hình/giây cho mạch đỡ nóng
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

String statusBody(bool wait) {
  JsonDocument d;
  d["fw"] = FW_VERSION;
  d["wait"] = wait;
  JsonArray ch = d["ch"].to<JsonArray>();
#if BOARD == 1
  for (auto &r : relays) {
    JsonObject o = ch.add<JsonObject>();
    o["id"] = r.id; o["kind"] = r.kind; o["name"] = r.name; o["state"] = r.on ? "on" : "off";
  }
#else
  if (cameraOk) {
    JsonObject o = ch.add<JsonObject>();
    o["id"] = "cam"; o["kind"] = "camera"; o["state"] = ""; o["port"] = 81; o["path"] = "/stream";
  }
#endif
  String s;
  serializeJson(d, s);
  return s;
}

#if BOARD == 1
void setRelay(Relay &r, bool on) {
  digitalWrite(r.pin, on != r.activeLow ? HIGH : LOW);
  r.on = on;
}
#endif

// Trả về true khi máy chủ nhận và chữ ký trả lời đúng.
bool syncOnce(bool wait) {
  String body = statusBody(wait);
  int64_t now = upMs() + clockOffset;
  if (now <= lastStamp) now = lastStamp + 1;
  lastStamp = now;
  String stamp = String((long long)now);
  WiFiClient client;
  HTTPClient http;
  http.setConnectTimeout(5000);
  http.setTimeout(28000);
  if (!http.begin(client, serverUrl + "/esp/sync")) return false;
  const char *keep[] = {"X-Nha-Sign"};
  http.collectHeaders(keep, 1);
  http.addHeader("Content-Type", "application/json");
  http.addHeader("X-Nha-Id", devId);
  http.addHeader("X-Nha-Time", stamp);
  http.addHeader("X-Nha-Sign", sign(devId + "|" + stamp + "|" + sha256(body)));
  int code = http.POST(body);
  String reply = code > 0 ? http.getString() : "";
  String sig = http.header("X-Nha-Sign");
  http.end();
  JsonDocument d;
  if (code == 401 && !deserializeJson(d, reply) && d["time"].is<int64_t>()) {
    clockOffset = d["time"].as<int64_t>() - upMs();
    lastStamp = 0;
    return false;
  }
  if (code != 200 || !same(sig, sign("r|" + stamp + "|" + sha256(reply))) || deserializeJson(d, reply)) return false;
  strlcpy(camToken, d["cam"] | "", sizeof camToken);
#if BOARD == 1
  for (auto &r : relays) {
    JsonVariant v = d["set"][r.id];
    if (v.is<bool>()) setRelay(r, v.as<bool>());
  }
#endif
  return true;
}

void syncTask(void *) {
  bool ok = false;
  while (true) {
    if (WiFi.status() != WL_CONNECTED) { ok = false; delay(500); continue; }
    bool was = ok;
    ok = syncOnce(ok);  // lần đầu báo ngay, sau đó giữ kết nối để chờ lệnh
    if (ok != was) Serial.println(ok ? "Đã nối máy chủ nhà." : "Chưa nối được máy chủ (hoặc chưa thêm mạch vào app).");
    if (!ok) delay(3000);
  }
}

void setup() {
  Serial.begin(115200);
#if BOARD == 1
  for (auto &r : relays) { digitalWrite(r.pin, r.activeLow ? HIGH : LOW); pinMode(r.pin, OUTPUT); setRelay(r, false); }
#endif
  prefs.begin("nha");
  // Cắm lại nguồn 5 lần liên tiếp thì xóa hết. Không tính những lần tự khởi động lại do nguồn yếu.
  int boots = esp_reset_reason() == ESP_RST_POWERON ? prefs.getInt("boots", 0) + 1 : 0;
  if (boots >= 5) { prefs.clear(); boots = 0; Serial.println("Đã xóa cài đặt, tạo khóa mới."); }
  prefs.putInt("boots", boots);

  WiFi.mode(WIFI_STA);
  loadIdentity();
  wifiName = prefs.getString("ssid", "");
  wifiPass = prefs.getString("pass", "");
  serverUrl = prefs.getString("server", "");
  Serial.printf("\nMạch %s, bản " FW_VERSION "\n", devId.c_str());
  if (wifiName.isEmpty() || serverUrl.isEmpty()) return startPortal();

  WiFi.setAutoReconnect(true);
  WiFi.setSleep(false);
  WiFi.begin(wifiName.c_str(), wifiPass.c_str());
#if BOARD != 1
  cameraOk = startCamera();
  Serial.println(cameraOk ? "Camera sẵn sàng." : "Không mở được camera: kiểm tra cáp và nguồn 5V.");
  if (cameraOk) startStream();
#endif
  xTaskCreate(syncTask, "sync", 10240, nullptr, 1, nullptr);
}

void loop() {
  static bool cleared = false;
  if (!cleared && millis() > 8000) { prefs.putInt("boots", 0); cleared = true; }
  if (portal) { dns.processNextRequest(); web.handleClient(); }
  delay(portal ? 2 : 50);
}
