"""May chu nha - ban thu. Chi dung thu vien co san cua Python 3.8 tro len.

Chay:  python server.py            (dien thoai cung WiFi mo duoc)
       python server.py --chi-may-nay   (chi mo duoc tren chinh may nay)
"""
import argparse
import base64
import hashlib
import hmac
import ipaddress
import json
import os
import re
import secrets
import socket
import sqlite3
import struct
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, quote, urlparse

import camera
import camera_gia_lap
import cap_nhat
import esp
import lich_su
import man_hinh
import nova
import sql_nha

HERE = os.path.dirname(os.path.abspath(__file__))
SESSION_DAYS = 30
MAX_BODY = 16 * 1024
MAX_JPEG = 256 * 1024
MAX_UPLOAD = 90 * 1024      # anh cho man hinh Smart Display, da doi sang base64
FAIL_LIMIT = 5            # so lan nhap sai truoc khi khoa
FAIL_WINDOW = 15 * 60     # khoa trong 15 phut
HELLO = "Máy chủ nhà đang chạy. Mở tab Nhà trong app SmartWatch và nhập địa chỉ này.\n"

SCHEMA = """
CREATE TABLE IF NOT EXISTS users(
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE,
  role TEXT NOT NULL CHECK(role IN ('owner','member','guest')),
  pw TEXT NOT NULL, totp TEXT, totp_last INTEGER NOT NULL DEFAULT 0,
  expires INTEGER, disabled INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS sessions(
  token TEXT PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS esps(
  id TEXT PRIMARY KEY, key TEXT NOT NULL, name TEXT NOT NULL, room TEXT NOT NULL DEFAULT '',
  fw TEXT NOT NULL DEFAULT '', seen INTEGER);
CREATE TABLE IF NOT EXISTS devices(
  id INTEGER PRIMARY KEY, name TEXT NOT NULL,
  kind TEXT NOT NULL CHECK(kind IN ('camera','switch','lock','sensor')),
  room TEXT NOT NULL DEFAULT '', url TEXT, state TEXT NOT NULL DEFAULT '', sim INTEGER NOT NULL DEFAULT 0,
  esp TEXT REFERENCES esps(id) ON DELETE CASCADE, ch TEXT, UNIQUE(esp, ch));
CREATE TABLE IF NOT EXISTS grants(
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device_id INTEGER NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  control INTEGER NOT NULL DEFAULT 0, PRIMARY KEY(user_id, device_id));
CREATE TABLE IF NOT EXISTS features(
  device_id INTEGER PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
  look TEXT NOT NULL DEFAULT '', level INTEGER, steps INTEGER, hidden INTEGER NOT NULL DEFAULT 0, labels TEXT);
CREATE TABLE IF NOT EXISTS log(
  id INTEGER PRIMARY KEY, at INTEGER NOT NULL, who TEXT NOT NULL, what TEXT NOT NULL);
"""


class ApiError(Exception):
    def __init__(self, status, message, **extra):
        super().__init__(message)
        self.status, self.message, self.extra = status, message, extra


# ---------- mat khau va ma 2 buoc ----------
def hash_password(password):
    salt = secrets.token_bytes(16)
    key = hashlib.scrypt(password.encode(), salt=salt, n=2 ** 14, r=8, p=1)
    return salt.hex() + "$" + key.hex()


def check_password(password, stored):
    salt, key = stored.split("$")
    got = hashlib.scrypt(password.encode(), salt=bytes.fromhex(salt), n=2 ** 14, r=8, p=1)
    return hmac.compare_digest(got.hex(), key)


DUMMY_HASH = hash_password(secrets.token_hex(16))


def totp_code(secret, step):
    digest = hmac.new(base64.b32decode(secret), struct.pack(">Q", step), hashlib.sha1).digest()
    at = digest[-1] & 15
    return "%06d" % ((struct.unpack(">I", digest[at:at + 4])[0] & 0x7FFFFFFF) % 1000000)


def totp_match(secret, code, last_used):
    """Tra ve buoc thoi gian khop, hoac None. Moi ma chi dung duoc mot lan."""
    now = int(time.time()) // 30
    for step in (now - 1, now, now + 1):
        if step > last_used and hmac.compare_digest(totp_code(secret, step).encode(), code.encode()):
            return step
    return None


def token_hash(token):
    return hashlib.sha256(token.encode()).hexdigest()


# ---------- ung dung ----------
class App:
    def __init__(self, db_path, sim_port=0):
        self.db_path = db_path
        self.lock = threading.RLock()
        self.db = sqlite3.connect(db_path, check_same_thread=False, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.executescript(SCHEMA)
        if "labels" not in [c["name"] for c in self.db.execute("PRAGMA table_info(features)")]:
            self.db.execute("ALTER TABLE features ADD COLUMN labels TEXT")
        self.updates = cap_nhat.Updates(os.path.join(os.path.dirname(os.path.abspath(db_path)), "firmware"))
        self.fails = {}
        self.sim = camera_gia_lap.start(sim_port)
        self.sim_base = "http://127.0.0.1:%d" % self.sim.server_address[1]
        self.hub = camera.Hub()
        self.esp = esp.EspHub(self)
        self.nova = nova.NovaHub()
        self.history = lich_su.History(self)
        self.sql = None
        self.setup_code = None
        if not self.one("SELECT 1 FROM users WHERE role='owner'"):
            self.setup_code = "%08d" % secrets.randbelow(10 ** 8)
        if not self.one("SELECT 1 FROM devices"):
            self.seed()

    def seed(self):
        for name, kind, room, url, state in [
            ("Cửa chính", "camera", "Ngoài sân", "sim:/cua/stream", ""),
            ("Phòng khách", "camera", "Phòng khách", "sim:/khach/stream", ""),
            ("Đèn trần", "switch", "Phòng khách", None, "off"),
            ("Quạt", "switch", "Phòng ngủ", None, "off"),
            ("Khóa cửa chính", "lock", "Ngoài sân", None, "on"),
            ("Nhiệt độ", "sensor", "Phòng ngủ", None, "27.5 °C"),
        ]:
            self.run("INSERT INTO devices(name,kind,room,url,state,sim) VALUES(?,?,?,?,?,1)",
                     name, kind, room, url, state)

    def one(self, sql, *args):
        with self.lock:
            return self.db.execute(sql, args).fetchone()

    def all(self, sql, *args):
        with self.lock:
            return self.db.execute(sql, args).fetchall()

    def run(self, sql, *args):
        with self.lock:
            return self.db.execute(sql, args)

    def log(self, who, what):
        self.run("INSERT INTO log(at,who,what) VALUES(?,?,?)", int(time.time()), who, what)
        self.run("DELETE FROM log WHERE id <= (SELECT MAX(id) FROM log) - 2000")

    # --- chong do mat khau ---
    def check_locked(self, *keys):
        now = time.time()
        with self.lock:
            for key in keys:
                recent = [t for t in self.fails.get(key, []) if now - t < FAIL_WINDOW]
                if recent:
                    self.fails[key] = recent
                else:
                    self.fails.pop(key, None)
                if len(recent) >= FAIL_LIMIT:
                    minutes = int((FAIL_WINDOW - (now - recent[0])) // 60) + 1
                    raise ApiError(429, "Nhập sai nhiều lần. Thử lại sau %d phút." % minutes)

    def add_fail(self, *keys):
        with self.lock:
            if len(self.fails) > 5000:
                self.fails.clear()
            for key in keys:
                self.fails.setdefault(key, []).append(time.time())

    def clear_fails(self, *keys):
        with self.lock:
            for key in keys:
                self.fails.pop(key, None)

    # --- quyen ---
    def user_for(self, token):
        if not token:
            return None
        now = int(time.time())
        return self.one(
            "SELECT u.* FROM sessions s JOIN users u ON u.id=s.user_id WHERE s.token=? AND s.expires>? "
            "AND u.disabled=0 AND (u.expires IS NULL OR u.expires>?)", token_hash(token), now, now)

    def access(self, user, device_id):
        """None = khong thay thiet bi, 0 = chi xem, 1 = xem va dieu khien."""
        if user["role"] == "owner":
            return 1
        if self.hidden(device_id):
            return None
        row = self.one("SELECT control FROM grants WHERE user_id=? AND device_id=?", user["id"], device_id)
        return None if row is None else row["control"]

    def hidden(self, device_id):
        """Chuc nang cua mach ma chu nha da bo khoi app."""
        return bool(self.one("SELECT 1 FROM features WHERE device_id=? AND hidden=1", device_id))

    def device(self, user, device_id, control=False):
        row = self.one("SELECT * FROM devices WHERE id=?", device_id)
        level = self.access(user, device_id) if row else None
        if level is None:
            # cung mot cau tra loi, de nguoi khong co quyen khong biet thiet bi co ton tai
            raise ApiError(404, "Không tìm thấy thiết bị.")
        if control and not level:
            raise ApiError(403, "Bạn chỉ được xem thiết bị này.")
        return row

    def new_session(self, user_id):
        token = secrets.token_urlsafe(32)
        self.run("DELETE FROM sessions WHERE expires<?", int(time.time()))
        self.run("INSERT INTO sessions VALUES(?,?,?)", token_hash(token), user_id,
                 int(time.time()) + SESSION_DAYS * 86400)
        return token


# ---------- kiem tra du lieu nhap ----------
def text(body, key, label, low=1, high=60):
    value = body.get(key)
    if not isinstance(value, str):
        raise ApiError(400, "Thiếu %s." % label)
    value = value.strip()
    if not low <= len(value) <= high:
        raise ApiError(400, "%s cần từ %d đến %d ký tự." % (label[0].upper() + label[1:], low, high))
    return value


def password(body, key="password"):
    value = body.get(key)
    if not isinstance(value, str) or not 10 <= len(value) <= 200:
        raise ApiError(400, "Mật khẩu cần ít nhất 10 ký tự.")
    return value


def raw_str(body, key):
    value = body.get(key, "")
    return value[:200] if isinstance(value, str) else ""


def camera_url(value):
    """Chi nhan dia chi IP trong mang nha, de may chu khong bi dung de goi ra ngoai."""
    if "://" not in value:
        value = "http://" + value
    try:
        parts = urlparse(value)
        ip = ipaddress.ip_address(parts.hostname or "")
        parts.port
    except ValueError:
        raise ApiError(400, "Nhập địa chỉ dạng http://192.168.1.50:81/stream.")
    lan = any(ip in ipaddress.ip_network(n) for n in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")) \
        if ip.version == 4 else False
    if parts.scheme != "http" or parts.username or not lan or re.search(r"\s", value):
        raise ApiError(400, "Camera phải có địa chỉ trong mạng nhà, ví dụ http://192.168.1.50:81/stream.")
    return value


def expiry(body):
    hours = body.get("hours")
    if type(hours) not in (int, float) or not 1 <= hours <= 24 * 90:
        raise ApiError(400, "Khách cần thời hạn từ 1 giờ đến 90 ngày.")
    return int(time.time() + hours * 3600)


# ---------- cac lenh ----------
def need_owner(user):
    if user["role"] != "owner":
        raise ApiError(403, "Chỉ chủ nhà làm được việc này.")


def public_user(user):
    return {"id": user["id"], "name": user["name"], "role": user["role"], "totp": bool(user["totp"]),
            "expires": user["expires"]}


def api_status(app, h, user, body):
    out = {"v": 3, "setup": app.setup_code is not None, "user": public_user(user) if user else None}
    if user and user["role"] == "owner":
        # Mach ESP luon noi thang trong WiFi nha, ke ca khi app dang vao tu xa.
        ip = lan_ip()
        out["lan"] = "http://%s:%d" % (ip, h.server.server_address[1]) if ip else None
    return out


def api_setup(app, h, user, body):
    if h.headers.get("Tailscale-Funnel-Request"):
        raise ApiError(403, "Tạo tài khoản chủ nhà khi đang ở cùng mạng với máy chủ.")
    keys = ("setup",)
    app.check_locked(*keys)
    with app.lock:
        if app.setup_code is None:
            raise ApiError(409, "Nhà này đã có chủ nhà.")
        if not hmac.compare_digest(raw_str(body, "code").strip().encode(), app.setup_code.encode()):
            app.add_fail(*keys)
            raise ApiError(403, "Mã cài đặt không đúng. Xem mã trên cửa sổ máy chủ.")
        name = text(body, "name", "tên", 2, 30)
        uid = app.run("INSERT INTO users(name,role,pw) VALUES(?,'owner',?)", name,
                      hash_password(password(body))).lastrowid
        app.setup_code = None
    app.log(name, "tạo tài khoản chủ nhà")
    return {"token": app.new_session(uid)}


def api_login(app, h, user, body):
    name, code = raw_str(body, "name").strip(), raw_str(body, "code").replace(" ", "")
    keys = ("ip:" + h.client_ip(), "user:" + name.lower())
    app.check_locked(*keys)
    now = int(time.time())
    row = app.one("SELECT * FROM users WHERE name=? AND disabled=0 AND (expires IS NULL OR expires>?)", name, now)
    good = check_password(raw_str(body, "password"), row["pw"] if row else DUMMY_HASH)
    if not row or not good:
        app.add_fail(*keys)
        raise ApiError(401, "Tên hoặc mật khẩu không đúng.")
    if row["totp"]:
        if not code:
            raise ApiError(401, "Nhập mã 6 số trong ứng dụng xác thực.", need_code=True)
        with app.lock:
            last = app.one("SELECT totp_last FROM users WHERE id=?", row["id"])["totp_last"]
            step = totp_match(row["totp"], code, last)
            if step is not None:
                app.run("UPDATE users SET totp_last=? WHERE id=?", step, row["id"])
        if step is None:
            app.add_fail(*keys)
            raise ApiError(401, "Mã 6 số không đúng hoặc đã dùng.", need_code=True)
    app.clear_fails(*keys)
    app.log(row["name"], "đăng nhập")
    return {"token": app.new_session(row["id"])}


def api_logout(app, h, user, body):
    app.run("DELETE FROM sessions WHERE token=?", token_hash(h.token()))
    return {}


def api_my_password(app, h, user, body):
    key = "pw:%d" % user["id"]
    app.check_locked(key)
    if not check_password(raw_str(body, "old"), user["pw"]):
        app.add_fail(key)
        raise ApiError(403, "Mật khẩu hiện tại không đúng.")
    app.run("UPDATE users SET pw=? WHERE id=?", hash_password(password(body)), user["id"])
    app.run("DELETE FROM sessions WHERE user_id=? AND token<>?", user["id"], token_hash(h.token()))
    app.log(user["name"], "đổi mật khẩu")
    return {}


def api_totp_new(app, h, user, body):
    secret = base64.b32encode(secrets.token_bytes(20)).decode()
    label = quote("Nha:" + user["name"])
    return {"secret": secret, "link": "otpauth://totp/%s?secret=%s&issuer=Nha" % (label, secret)}


def api_totp_set(app, h, user, body):
    key = "pw:%d" % user["id"]
    app.check_locked(key)
    if not check_password(raw_str(body, "password"), user["pw"]):
        app.add_fail(key)
        raise ApiError(403, "Mật khẩu không đúng.")
    if body.get("off") is True:
        app.run("UPDATE users SET totp=NULL WHERE id=?", user["id"])
        app.log(user["name"], "tắt xác thực 2 bước")
        return {}
    secret = raw_str(body, "secret")
    if not re.fullmatch(r"[A-Z2-7]{32}", secret):
        raise ApiError(400, "Mã bí mật không hợp lệ.")
    step = totp_match(secret, raw_str(body, "code").replace(" ", ""), 0)
    if step is None:
        raise ApiError(400, "Mã 6 số không đúng. Kiểm tra giờ trên điện thoại và máy chủ.")
    app.run("UPDATE users SET totp=?, totp_last=? WHERE id=?", secret, step, user["id"])
    app.log(user["name"], "bật xác thực 2 bước")
    return {}


def api_devices(app, h, user, body):
    out = []
    for d in app.all("SELECT * FROM devices ORDER BY kind<>'camera', id"):
        level = app.access(user, d["id"])
        if level is not None and not app.hidden(d["id"]):
            item = {k: d[k] for k in ("id", "name", "kind", "room", "state")}
            item.update(control=bool(level), sim=bool(d["sim"]), esp=bool(d["esp"]),
                        online=not d["esp"] or app.esp.online(d["esp"], d["ch"]))
            if d["esp"]:
                item["resting"] = app.esp.resting(d["esp"], d["ch"])
            f = app.one("SELECT * FROM features WHERE device_id=?", d["id"])
            if f:
                item.update(look=f["look"], level=f["level"], steps=f["steps"], labels=json.loads(f["labels"]) if f["labels"] else None)
            if d["kind"] == "sensor":
                limit = app.one("SELECT low, high FROM limits WHERE device_id=?", d["id"])
                item.update(low=limit and limit["low"], high=limit and limit["high"])
            if d["kind"] in ("switch", "lock"):
                item["last"] = next(iter(app.history.recent(d["id"], 1)), None)
            if d["esp"] and item.get("look") == "screen":
                item["setup"] = bool(level) and app.esp.screen(d["esp"]) is not None
            if d["esp"]:
                item["mates"] = app.one("SELECT COUNT(*) AS n FROM devices WHERE esp=?", d["esp"])["n"]
            out.append(item)
    seen = app.one("SELECT id FROM seen WHERE user_id=?", user["id"])
    return {"devices": out, "unread": sum(n["id"] > (seen["id"] if seen else 0) for n in my_notices(app, user))}


def api_device_log(app, h, user, body, device_id):
    """Cac lan bat, tat, doi che do gan day cua mot thiet bi."""
    app.device(user, device_id)
    return {"log": app.history.recent(device_id, 100)}


def my_notices(app, user):
    """Thong bao cua cac thiet bi nguoi nay dang duoc thay, moi nhat truoc."""
    return app.all("SELECT n.id, n.at, n.kind, n.text, d.room FROM notices n JOIN devices d ON d.id=n.device_id "
                   "WHERE (?='owner' OR n.device_id IN (SELECT device_id FROM grants WHERE user_id=?)) "
                   "AND n.device_id NOT IN (SELECT device_id FROM features WHERE hidden=1) "
                   "ORDER BY n.id DESC LIMIT 100", user["role"], user["id"])


def api_notices(app, h, user, body):
    seen = app.one("SELECT id FROM seen WHERE user_id=?", user["id"])
    return {"notices": [dict(n) for n in my_notices(app, user)], "seen": seen["id"] if seen else 0}


def api_notices_seen(app, h, user, body):
    last = body.get("id")
    if type(last) is not int or not 0 <= last < 2 ** 53:
        raise ApiError(400, "Dữ liệu gửi lên không hợp lệ.")
    app.run("INSERT INTO seen VALUES(?,?) ON CONFLICT(user_id) DO UPDATE SET id=MAX(id, excluded.id)", user["id"], last)
    return {}


def api_stats(app, h, user, body, days):
    out = []
    for d in app.all("SELECT * FROM devices WHERE kind='sensor' AND sim=0 ORDER BY id"):
        got = lich_su.number(d["state"])
        if app.access(user, d["id"]) is not None and got and not app.hidden(d["id"]):
            item = {"id": d["id"], "name": d["name"], "room": d["room"], "value": got[0], "unit": got[1],
                    "online": app.esp.online(d["esp"], d["ch"])}
            item.update(app.history.stats(d, days))
            out.append(item)
    return {"sensors": out}


def api_limits(app, h, user, body, device_id):
    need_owner(user)
    d = app.device(user, device_id)
    low, high = body.get("low"), body.get("high")
    for v in (low, high):
        if v is not None and (type(v) not in (int, float) or not abs(v) < 1e6):
            raise ApiError(400, "Ngưỡng phải là một số.")
    if d["kind"] != "sensor" or (low is not None and high is not None and low >= high):
        raise ApiError(400, "Ngưỡng dưới phải nhỏ hơn ngưỡng trên.")
    app.run("INSERT OR REPLACE INTO limits VALUES(?,?,?)", device_id, low, high)
    app.history.bad.pop(device_id, None)
    app.log(user["name"], "đổi ngưỡng cảnh báo " + d["name"])
    return {}


def api_device_set(app, h, user, body, device_id):
    d = app.device(user, device_id, control=True)
    level = body.get("level")
    if level is not None:
        f = app.one("SELECT level FROM features WHERE device_id=?", device_id)
        if not d["esp"] or not f or f["level"] is None or type(level) is not int or not 1 <= level <= 100:
            raise ApiError(400, "Thiết bị này không chỉnh mức được.")
        done = app.esp.command(d["esp"], d["ch"], level)
        if app.sql:
            app.sql.command(user, d, "level %d" % level, done)
        if not done:
            raise ApiError(503, "%s không phản hồi. Kiểm tra nguồn và WiFi của mạch." % d["name"])
        app.log(user["name"], "chỉnh %s mức %d%% (%s)" % (d["name"], level, d["room"]))
        app.history.by(device_id, user["name"], True, level)
        return {"state": "on", "level": level}
    if d["kind"] not in ("switch", "lock") or type(body.get("on")) is not bool:
        raise ApiError(400, "Thiết bị này không bật tắt được.")
    on = body["on"]
    if d["esp"]:
        done = app.esp.command(d["esp"], d["ch"], on)
        if app.sql:
            app.sql.command(user, d, "on" if on else "off", done)
        if not done:
            raise ApiError(503, "%s không phản hồi. Kiểm tra nguồn và WiFi của mạch." % d["name"])
    else:
        app.run("UPDATE devices SET state=? WHERE id=?", "on" if on else "off", device_id)
    verb = ("khóa" if on else "mở khóa") if d["kind"] == "lock" else ("bật" if on else "tắt")
    app.log(user["name"], "%s %s (%s)" % (verb, d["name"], d["room"]))
    app.history.by(device_id, user["name"], on)
    app.history.notice("system", device_id, "%s đã %s %s" % (user["name"], verb, d["name"]))
    return {"state": "on" if on else "off"}


def screen_of(app, user, device_id):
    d = app.device(user, device_id, control=True)
    state = app.esp.screen(d["esp"]) if d["esp"] else None
    if state is None:
        raise ApiError(404, "Màn hình này chưa chỉnh được trong app, hoặc đang mất kết nối. Mạch cần bản 53 trở lên.")
    return d, state


def screen_do(app, d, order, photo=None):
    error = app.esp.setup(d["esp"], order, photo)
    if error:
        raise ApiError(503, error)
    return app.esp.screen(d["esp"]) or {}


def api_screen(app, h, user, body, device_id):
    return screen_of(app, user, device_id)[1]


def api_screen_set(app, h, user, body, device_id):
    d, _ = screen_of(app, user, device_id)
    order = man_hinh.settings(body)
    if not order:
        raise ApiError(400, "Cài đặt màn hình không đúng.")
    state = screen_do(app, d, dict(order, c="set"))
    app.log(user["name"], "chỉnh cài đặt %s (%s)" % (d["name"], d["room"]))
    return state


def api_screen_photo(app, h, user, body, device_id, slot):
    d, _ = screen_of(app, user, device_id)
    data, error = app.esp.screen_photo(d["esp"], slot)
    if not data:
        raise ApiError(503 if error else 404, error or "Ảnh này không còn trên màn hình.")
    return data


def api_screen_add(app, h, user, body, device_id):
    d, state = screen_of(app, user, device_id)
    try:
        data = base64.b64decode(body.get("jpeg", ""), validate=True)
    except (TypeError, ValueError):
        data = b""
    error = man_hinh.photo_error(data)
    if error:
        raise ApiError(400, error)
    if len(state["photos"]) >= state["max"]:
        raise ApiError(400, "Màn hình đã đủ %d ảnh. Xóa bớt ảnh cũ trước." % state["max"])
    before = {p["slot"] for p in state["photos"]}
    state = screen_do(app, d, {"c": "img", "sha": hashlib.sha256(data).hexdigest(), "size": len(data)}, data)
    for p in state.get("photos", []):
        if p["slot"] not in before and p["size"] == len(data):
            app.esp.keep_photo(d["esp"], p["slot"], data)
    app.log(user["name"], "thêm ảnh vào %s (%s)" % (d["name"], d["room"]))
    return state


def api_screen_drop(app, h, user, body, device_id, slot):
    d, _ = screen_of(app, user, device_id)
    state = screen_do(app, d, {"c": "del", "slot": slot})
    app.log(user["name"], "xóa ảnh trên %s (%s)" % (d["name"], d["room"]))
    return state


def api_camera_add(app, h, user, body):
    need_owner(user)
    name = text(body, "name", "tên camera", 1, 40)
    url = camera_url(text(body, "url", "địa chỉ camera", 7, 200))
    room = raw_str(body, "room").strip()[:40]
    new = app.run("INSERT INTO devices(name,kind,room,url) VALUES(?,'camera',?,?)", name, room, url).lastrowid
    app.log(user["name"], "thêm camera " + name)
    return {"id": new}


def api_device_delete(app, h, user, body, device_id):
    need_owner(user)
    d = app.device(user, device_id)
    if d["esp"]:
        if body.get("board") is not True:
            raise ApiError(400, "Thiết bị này thuộc một mạch ESP. Hãy gỡ mạch đó trong mục Mạch ESP.")
        return api_esp_delete(app, h, user, body, d["esp"])
    app.run("DELETE FROM devices WHERE id=?", device_id)
    app.log(user["name"], "xóa thiết bị " + d["name"])
    return {}


def api_device_edit(app, h, user, body, device_id):
    need_owner(user)
    d = app.device(user, device_id)
    name, room = text(body, "name", "tên", 1, 40), raw_str(body, "room").strip()[:40]
    app.run("UPDATE devices SET name=?, room=? WHERE id=?", name, room, device_id)
    app.log(user["name"], "đổi tên %s thành %s" % (d["name"], name))
    return {}


def api_device_show(app, h, user, body, device_id):
    """Them hoac bo mot chuc nang cua mach trong app. Mach van bao trang thai, nen them lai luc nao cung duoc."""
    need_owner(user)
    d = app.device(user, device_id)
    if not d["esp"] or type(body.get("on")) is not bool:
        raise ApiError(400, "Chỉ thêm bớt được chức năng của mạch ESP.")
    app.run("INSERT INTO features(device_id,hidden) VALUES(?,?) ON CONFLICT(device_id) DO UPDATE SET hidden=excluded.hidden",
            device_id, int(not body["on"]))
    app.log(user["name"], ("thêm chức năng " if body["on"] else "bỏ chức năng ") + d["name"])
    return {}


def esp_name(body):
    name = text(body, "name", "tên", 1, 24)
    if len(name.encode()) > 24:
        raise ApiError(400, "Tên quá dài. Rút ngắn bớt vài chữ.")
    return name


def api_esps(app, h, user, body):
    need_owner(user)
    out = []
    for e in app.all("SELECT * FROM esps ORDER BY name"):
        rows = app.all("SELECT d.*, f.look, f.hidden FROM devices d LEFT JOIN features f ON f.device_id=d.id WHERE d.esp=? ORDER BY d.id", e["id"])
        devices = [d["name"] for d in rows]
        features = [{"id": d["id"], "name": d["name"], "room": d["room"], "kind": d["kind"], "look": d["look"] or "",
                     "state": d["state"], "shown": not d["hidden"]} for d in rows]
        out.append({"id": e["id"], "name": e["name"], "room": e["room"], "fw": e["fw"], "seen": e["seen"],
                    "online": app.esp.online(e["id"]), "ip": app.esp.ip(e["id"]),
                    "update": app.updates.view(e["id"], app.esp.target(e["id"]), e["fw"]), "devices": devices, "features": features})
    return {"esps": out}


def api_esp_pair(app, h, user, body):
    need_owner(user)
    eid, key = raw_str(body, "id").strip(), raw_str(body, "key").strip()
    if not esp.ID.fullmatch(eid) or not esp.key_bytes(key):
        raise ApiError(400, "Khóa của mạch không đúng. Sao chép lại toàn bộ khóa trên mạch.")
    name, room = esp_name(body), raw_str(body, "room").strip()[:40]
    known = app.one("SELECT * FROM esps WHERE id=?", eid)
    if known:  # mach da tao khoa moi: giu ten thiet bi va quyen da cap
        app.run("UPDATE esps SET key=?, name=?, room=? WHERE id=?", key, name, room, eid)
        app.run("UPDATE devices SET name=? WHERE esp=? AND name=?", name, eid, known["name"])
        app.esp.forget(eid)
    else:
        app.run("INSERT INTO esps(id,key,name,room) VALUES(?,?,?,?)", eid, key, name, room)
    app.log(user["name"], ("đổi khóa mạch " if known else "thêm mạch ") + name)
    return {}


def one_esp(app, user, eid):
    need_owner(user)
    row = app.one("SELECT * FROM esps WHERE id=?", eid)
    if not row:
        raise ApiError(404, "Không tìm thấy mạch này.")
    return row


def api_esp_edit(app, h, user, body, eid):
    e = one_esp(app, user, eid)
    name, room = esp_name(body), raw_str(body, "room").strip()[:40]
    app.run("UPDATE esps SET name=?, room=? WHERE id=?", name, room, eid)
    app.run("UPDATE devices SET name=? WHERE esp=? AND name=?", name, eid, e["name"])
    app.run("UPDATE devices SET room=? WHERE esp=? AND room=?", room, eid, e["room"])
    app.log(user["name"], "đổi tên mạch %s thành %s" % (e["name"], name))
    return {}


def api_esp_update(app, h, user, body, eid):
    e = one_esp(app, user, eid)
    if not app.esp.online(eid):
        raise ApiError(503, "Mạch đang mất kết nối nên chưa cập nhật được.")
    target = app.esp.target(eid)
    if not target:
        raise ApiError(400, "Firmware trên mạch chưa hỗ trợ cập nhật từ xa. Nạp bản mới qua dây USB một lần.")
    if not app.updates.start(eid, target, app.esp.wake):
        raise ApiError(503, "Chưa có bản mới, hoặc máy chủ chưa đọc được danh sách bản mới. Thử lại sau ít phút.")
    app.log(user["name"], "cập nhật firmware cho " + e["name"])
    return {}


def api_esp_delete(app, h, user, body, eid):
    e = one_esp(app, user, eid)
    app.run("DELETE FROM esps WHERE id=?", eid)
    app.esp.forget(eid)
    app.log(user["name"], "gỡ mạch và thu hồi khóa " + e["name"])
    return {}


def api_users(app, h, user, body):
    need_owner(user)
    users = []
    for u in app.all("SELECT * FROM users ORDER BY id"):
        item = public_user(u)
        item["disabled"] = bool(u["disabled"])
        item["grants"] = {str(g["device_id"]): bool(g["control"])
                          for g in app.all("SELECT * FROM grants WHERE user_id=?", u["id"])}
        users.append(item)
    return {"users": users}


def api_user_add(app, h, user, body):
    need_owner(user)
    name, role = text(body, "name", "tên", 2, 30), body.get("role")
    if role not in ("member", "guest"):
        raise ApiError(400, "Chọn người nhà hoặc khách.")
    until = expiry(body) if role == "guest" else None
    try:
        new = app.run("INSERT INTO users(name,role,pw,expires) VALUES(?,?,?,?)", name, role,
                      hash_password(password(body)), until).lastrowid
    except sqlite3.IntegrityError:
        raise ApiError(409, "Tên này đã có người dùng.")
    app.log(user["name"], "thêm tài khoản " + name)
    return {"id": new}


def other_user(app, user, user_id):
    need_owner(user)
    row = app.one("SELECT * FROM users WHERE id=?", user_id)
    if not row:
        raise ApiError(404, "Không tìm thấy người này.")
    if row["role"] == "owner":
        raise ApiError(400, "Không đổi được quyền của chủ nhà.")
    return row


def api_user_edit(app, h, user, body, user_id):
    row = other_user(app, user, user_id)
    if type(body.get("disabled")) is bool:
        app.run("UPDATE users SET disabled=? WHERE id=?", int(body["disabled"]), user_id)
        if body["disabled"]:
            app.run("DELETE FROM sessions WHERE user_id=?", user_id)
        app.log(user["name"], ("khóa" if body["disabled"] else "mở lại") + " tài khoản " + row["name"])
    if "hours" in body and row["role"] == "guest":
        app.run("UPDATE users SET expires=? WHERE id=?", expiry(body), user_id)
        app.log(user["name"], "gia hạn cho " + row["name"])
    if "password" in body:
        app.run("UPDATE users SET pw=?, totp=NULL WHERE id=?", hash_password(password(body)), user_id)
        app.run("DELETE FROM sessions WHERE user_id=?", user_id)
        app.log(user["name"], "đặt lại mật khẩu cho " + row["name"])
    return {}


def api_user_delete(app, h, user, body, user_id):
    row = other_user(app, user, user_id)
    app.run("DELETE FROM users WHERE id=?", user_id)
    app.log(user["name"], "xóa tài khoản " + row["name"])
    return {}


def api_grant(app, h, user, body, user_id):
    row = other_user(app, user, user_id)
    level, device_id = body.get("level"), body.get("device")
    if level not in ("none", "view", "control") or type(device_id) is not int:
        raise ApiError(400, "Quyền không hợp lệ.")
    d = app.device(user, device_id)
    if level == "none":
        app.run("DELETE FROM grants WHERE user_id=? AND device_id=?", user_id, device_id)
    else:
        app.run("INSERT OR REPLACE INTO grants VALUES(?,?,?)", user_id, device_id, int(level == "control"))
    label = {"none": "bỏ quyền", "view": "cho xem", "control": "cho điều khiển"}[level]
    app.log(user["name"], "%s %s: %s" % (label, d["name"], row["name"]))
    return {}


def api_log(app, h, user, body):
    need_owner(user)
    return {"log": [dict(r) for r in app.all("SELECT at,who,what FROM log ORDER BY id DESC LIMIT 100")]}


# ---------- bo Nova OS ----------
NOVA_ID = re.compile(r"NovaOS-[0-9A-F]{4}")
NO_NOVA = "Không tìm thấy bo Nova OS. Bo cần đăng nhập máy chủ này bằng tài khoản của bạn."


def api_nova_sync(app, h, user, body):
    name = body.get("id")
    if not isinstance(name, str) or not NOVA_ID.fullmatch(name):
        raise ApiError(400, "Dữ liệu gửi lên không hợp lệ.")
    # Bo dang dung thi phien khong het han giua chung; bo tat qua 30 ngay thi phai dang nhap lai.
    now = int(time.time())
    app.run("UPDATE sessions SET expires=? WHERE token=? AND expires<?", now + SESSION_DAYS * 86400, token_hash(h.token()),
            now + SESSION_DAYS * 43200)
    out = app.nova.sync(user["id"], name, body)
    # Kiem tra lai: tai khoan co the da bi khoa trong luc cho.
    if not app.user_for(h.token()):
        raise ApiError(401, "Bạn cần đăng nhập.")
    return out


def api_nova_list(app, h, user, body):
    return {"boards": app.nova.list(user)}


def api_nova_look(app, h, user, body, uid, name):
    out = app.nova.look(user, uid, name)
    if out is None:
        raise ApiError(404, NO_NOVA)
    return out


def api_nova_do(app, h, user, body, uid, name):
    cmd = nova.read_cmd(body)
    if cmd is None:
        raise ApiError(400, "Lệnh này không dùng được từ xa.")
    sent = app.nova.put(user, uid, name, cmd)
    if sent is None:
        raise ApiError(404, NO_NOVA)
    if not sent:
        raise ApiError(503, "Bo Nova OS đang mất kết nối. Kiểm tra nguồn và Wi-Fi của bo.")
    return {}


# (phuong thuc, duong dan, ham, can dang nhap)
ROUTES = [
    ("GET", r"/api/status", api_status, False),
    ("POST", r"/api/setup", api_setup, False),
    ("POST", r"/api/login", api_login, False),
    ("POST", r"/api/logout", api_logout, True),
    ("POST", r"/api/me/password", api_my_password, True),
    ("POST", r"/api/me/totp/new", api_totp_new, True),
    ("POST", r"/api/me/totp", api_totp_set, True),
    ("GET", r"/api/devices", api_devices, True),
    ("POST", r"/api/devices/(\d{1,9})/set", api_device_set, True),
    ("POST", r"/api/devices/(\d{1,9})/delete", api_device_delete, True),
    ("GET", r"/api/devices/(\d{1,9})/log", api_device_log, True),
    ("POST", r"/api/devices/(\d{1,9})", api_device_edit, True),
    ("POST", r"/api/devices/(\d{1,9})/show", api_device_show, True),
    ("POST", r"/api/devices/(\d{1,9})/limits", api_limits, True),
    ("GET", r"/api/devices/(\d{1,9})/screen", api_screen, True),
    ("POST", r"/api/devices/(\d{1,9})/screen", api_screen_set, True),
    ("POST", r"/api/devices/(\d{1,9})/screen/photo", api_screen_add, True),
    ("GET", r"/api/devices/(\d{1,9})/screen/photo/(\d{1,2})", api_screen_photo, True),
    ("POST", r"/api/devices/(\d{1,9})/screen/photo/(\d{1,2})/delete", api_screen_drop, True),
    ("GET", r"/api/stats/(1|7|30)", api_stats, True),
    ("GET", r"/api/notices", api_notices, True),
    ("POST", r"/api/notices/seen", api_notices_seen, True),
    ("POST", r"/api/cameras", api_camera_add, True),
    ("GET", r"/api/esps", api_esps, True),
    ("POST", r"/api/esps", api_esp_pair, True),
    ("POST", r"/api/esps/([a-z]{2,4}-[0-9a-f]{12})", api_esp_edit, True),
    ("POST", r"/api/esps/([a-z]{2,4}-[0-9a-f]{12})/delete", api_esp_delete, True),
    ("POST", r"/api/esps/([a-z]{2,4}-[0-9a-f]{12})/update", api_esp_update, True),
    ("GET", r"/api/users", api_users, True),
    ("POST", r"/api/users", api_user_add, True),
    ("POST", r"/api/users/(\d{1,9})", api_user_edit, True),
    ("POST", r"/api/users/(\d{1,9})/delete", api_user_delete, True),
    ("POST", r"/api/users/(\d{1,9})/grant", api_grant, True),
    ("GET", r"/api/log", api_log, True),
    ("POST", r"/api/nova/sync", api_nova_sync, True),
    ("GET", r"/api/nova", api_nova_list, True),
    ("GET", r"/api/nova/(\d{1,9})/(NovaOS-[0-9A-F]{4})", api_nova_look, True),
    ("POST", r"/api/nova/(\d{1,9})/(NovaOS-[0-9A-F]{4})", api_nova_do, True),
]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version, sys_version = "Nha", ""
    timeout = 40
    app = None

    def log_message(self, *args):
        pass

    def client_ip(self):
        # Tailscale chạy trên chính máy này và luôn tự ghi lại X-Forwarded-For, nên chỉ tin header đó khi kết nối đến từ loopback.
        ip = self.client_address[0]
        if ip == "127.0.0.1":
            return self.headers.get("X-Forwarded-For", "").split(",")[-1].strip()[:45] or ip
        return ip

    def token(self):
        kind, _, value = self.headers.get("Authorization", "").partition(" ")
        return value.strip() if kind == "Bearer" else ""

    def send(self, status, data, ctype="application/json; charset=utf-8", headers=()):
        if isinstance(data, dict):
            data = json.dumps(data, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        for key, value in headers:
            self.send_header(key, value)
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")

    def handle_request(self, method):
        try:
            url = urlparse(self.path)
            if method == "GET" and url.path == "/":
                return self.send(200, HELLO.encode(), "text/plain; charset=utf-8")
            if method == "POST" and url.path == "/esp/sync":
                return self.esp_sync()
            if method == "POST" and url.path == "/esp/frame":
                return self.esp_frame()
            if method == "GET" and url.path == "/esp/ota":
                return self.esp_ota()
            if url.path == "/esp/photo":
                return self.esp_photo(method)
            user = self.app.user_for(self.token())
            large = user and url.path.endswith("/screen/photo")
            body = self.read_body(MAX_UPLOAD if large else MAX_BODY) if method == "POST" else {}
            frame = re.fullmatch(r"/api/cameras/(\d{1,9})/frame", url.path)
            if method == "GET" and frame:
                if not user:
                    raise ApiError(401, "Bạn cần đăng nhập.")
                return self.send_frame(user, int(frame.group(1)), parse_qs(url.query))
            for verb, pattern, func, login in ROUTES:
                match = re.fullmatch(pattern, url.path) if verb == method else None
                if match:
                    if login and not user:
                        raise ApiError(401, "Bạn cần đăng nhập.")
                    out = func(self.app, self, user, body, *(int(g) if g.isdigit() else g for g in match.groups()))
                    return self.send(200, out, "image/jpeg") if isinstance(out, bytes) else self.send(200, out)
            raise ApiError(404, "Không có trang này.")
        except ApiError as e:
            self.send(e.status, dict(e.extra, error=e.message))
        except (ConnectionError, socket.timeout):
            self.close_connection = True

    def esp_sync(self):
        """Mach ESP goi vao day, khong dung tai khoan nguoi dung ma ky bang khoa rieng cua mach."""
        data = self.read_bytes()
        eid, stamp = self.headers.get("X-Nha-Id", ""), self.headers.get("X-Nha-Time", "")
        key = self.app.esp.verify(eid, stamp, self.headers.get("X-Nha-Sign", ""), data)
        if not key:
            raise ApiError(401, "Khóa của mạch không đúng.", time=esp.now_ms())
        body = self.parse(data)
        out = json.dumps(self.app.esp.sync(eid, body, self.client_ip()), ensure_ascii=False).encode()
        self.send(200, out, headers=[("X-Nha-Sign", esp.sign_reply(key, stamp, out))])

    def esp_ota(self):
        """Mach tai firmware ma chu nha vua bam cap nhat. SHA-256 da nam trong tra loi co chu ky cua /esp/sync."""
        eid, stamp, sha = (self.headers.get(k, "") for k in ("X-Nha-Id", "X-Nha-Time", "X-Nha-Sha"))
        if not self.app.esp.verify(eid, stamp, self.headers.get("X-Nha-Sign", ""), b"", ota=sha):
            raise ApiError(401, "Khóa của mạch không đúng.", time=esp.now_ms())
        found = self.app.updates.chunks(eid, sha)
        if not found:
            raise ApiError(404, "Không có bản firmware này.")
        size, parts = found
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(size))
        self.end_headers()
        for part in parts:
            self.wfile.write(part)
            self.app.esp.alive(eid)

    def esp_photo(self, method):
        """GET: man hinh tai anh app vua gui, SHA-256 da nam trong tra loi co chu ky. POST: man hinh gui len anh dang luu, theo lenh "get"."""
        data = self.read_bytes(MAX_JPEG) if method == "POST" else b""
        eid, stamp, sign, name = (self.headers.get(k, "") for k in ("X-Nha-Id", "X-Nha-Time", "X-Nha-Sign", "X-Nha-Ch"))
        sha = self.headers.get("X-Nha-Sha", "")
        key = self.app.esp.verify(eid, stamp, sign, data, name) if method == "POST" else self.app.esp.verify(eid, stamp, sign, b"", ota=sha)
        if not key:
            raise ApiError(401, "Khóa của mạch không đúng.", time=esp.now_ms())
        if method == "GET":
            photo = self.app.esp.waiting_photo(eid, sha)
            if not photo:
                raise ApiError(404, "Không có ảnh này.")
            return self.send(200, photo, "image/jpeg")
        slot = re.fullmatch(r"anh(\d{1,2})", name)
        if not slot or data[:2] != b"\xff\xd8":
            raise ApiError(400, "Hình phải là JPEG.")
        self.app.esp.keep_photo(eid, int(slot.group(1)), data)
        self.send(200, {})

    def esp_frame(self):
        """Mach o mang khac tu gui hinh camera len. Than rong: mach cho den khi co nguoi xem."""
        data = self.read_bytes(MAX_JPEG)
        eid, stamp, channel = (self.headers.get(k, "") for k in ("X-Nha-Id", "X-Nha-Time", "X-Nha-Ch"))
        key = self.app.esp.verify(eid, stamp, self.headers.get("X-Nha-Sign", ""), data, channel)
        if not key:
            raise ApiError(401, "Khóa của mạch không đúng.", time=esp.now_ms())
        if data and data[:2] != b"\xff\xd8":
            raise ApiError(400, "Hình phải là JPEG.")
        reply = self.app.esp.push_frame(eid, channel, data)
        if reply is None:
            raise ApiError(409, "Hãy báo kênh camera qua /esp/sync trước.")
        out = json.dumps({"more": reply[0], "sync": reply[1]}).encode()
        self.send(200, out, headers=[("X-Nha-Sign", esp.sign_reply(key, stamp, out))])

    def read_bytes(self, limit=MAX_BODY):
        try:
            size = int(self.headers.get("Content-Length", ""))
        except ValueError:
            size = -1
        if not 0 <= size <= limit:
            self.close_connection = True
            raise ApiError(413, "Dữ liệu gửi lên không hợp lệ.")
        return self.rfile.read(size)

    def read_body(self, limit=MAX_BODY):
        return self.parse(self.read_bytes(limit))

    def parse(self, data):
        try:
            body = json.loads(data or b"{}")
        except ValueError:
            body = None
        if not isinstance(body, dict):
            raise ApiError(400, "Dữ liệu gửi lên không hợp lệ.")
        return body

    def send_frame(self, user, device_id, query):
        """Moi khung hinh la mot yeu cau rieng, nen bo quyen la mat hinh ngay."""
        d = self.app.device(user, device_id)
        if d["kind"] != "camera":
            raise ApiError(404, "Không tìm thấy camera.")
        try:
            after = int(query.get("after", ["0"])[0])
        except ValueError:
            after = 0
        url = self.app.esp.camera_url(d["esp"], d["ch"]) if d["esp"] else d["url"]
        if not url:
            raise ApiError(503, "Camera đang tắt. Bật Phát camera trên thiết bị để xem." if d["esp"] and self.app.esp.resting(d["esp"], d["ch"])
                           else "Camera đang mất kết nối.")
        if url.startswith("sim:"):
            url = self.app.sim_base + url[4:]
        seq, jpeg = self.app.hub.get(url).wait_frame(after, 8)
        if jpeg is None:
            raise ApiError(503, "Không nhận được hình từ camera.")
        # Kiem tra lai: quyen co the da bi bo trong luc cho khung hinh.
        user = self.app.user_for(self.token())
        if not user:
            raise ApiError(401, "Bạn cần đăng nhập.")
        self.app.device(user, device_id)
        self.send(200, jpeg, "image/jpeg", [("X-Seq", str(seq))])


class Server(ThreadingHTTPServer):
    daemon_threads = True
    # Tren Windows, SO_REUSEADDR cho hai may chu cung giu mot cong.
    allow_reuse_address = os.name != "nt"


def make_server(app, host, port):
    return Server((host, port), type("AppHandler", (Handler,), {"app": app}))


def lan_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("192.0.2.1", 9))  # UDP: chi hoi he dieu hanh, khong gui goi nao
        return s.getsockname()[0]
    except OSError:
        return None
    finally:
        s.close()


def main():
    ap = argparse.ArgumentParser(description="Máy chủ nhà - bản thử")
    ap.add_argument("--cong", type=int, default=8080, help="cổng web, mặc định 8080")
    ap.add_argument("--chi-may-nay", action="store_true", help="chỉ mở được trên chính máy này")
    args = ap.parse_args()
    for stream in (sys.stdout, sys.stderr):
        stream.reconfigure(encoding="utf-8", errors="replace")
    os.makedirs(os.path.join(HERE, "du_lieu"), exist_ok=True)
    app = App(os.path.join(HERE, "du_lieu", "nha.db"))
    try:
        server = make_server(app, "127.0.0.1" if args.chi_may_nay else "0.0.0.0", args.cong)
    except OSError:
        sys.exit("Cổng %d đang được dùng. Thử: python server.py --cong 8090" % args.cong)
    print("\n  MÁY CHỦ NHÀ (bản thử) đang chạy\n")
    print("  Trên máy này:            http://localhost:%d" % args.cong)
    ip = None if args.chi_may_nay else lan_ip()
    if ip:
        print("  Nhập vào app iPhone:     http://%s:%d" % (ip, args.cong))
    if app.setup_code:
        print("\n  Mã cài đặt lần đầu:      %s" % app.setup_code)
    print("\n  Bấm Ctrl+C để dừng.\n", flush=True)
    app.history.start()
    app.sql = sql_nha.open_mirror(app, os.path.join(HERE, "du_lieu", "sql.json"))
    if app.sql:
        app.sql.start()
        print("  Đang ghi dữ liệu quản lý sang SQL.\n", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("Đã dừng.")


if __name__ == "__main__":
    main()
