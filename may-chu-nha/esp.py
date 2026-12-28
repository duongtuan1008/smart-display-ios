"""Cac mach ESP: moi mach mot khoa rieng. Giao thuc: docs/esp-protocol.md."""
import base64
import hashlib
import hmac
import json
import re
import threading
import time

import man_hinh
import sql_nha
from camera import IDLE
from cap_nhat import TARGET

ID = re.compile(r"[a-z]{2,4}-[0-9a-f]{12}")
TYPE = re.compile(r"[a-z]{1,12}")
CHANNEL = re.compile(r"[a-z0-9_]{1,16}")
PATH = re.compile(r"/[A-Za-z0-9/_.-]{0,60}")
SKEW_MS = 120 * 1000
HOLD = 20        # giu yeu cau cua mach toi da 20 giay de cho lenh
ONLINE = 45      # khong nghe tin qua 45 giay la mat ket noi
CONFIRM = 6      # cho mach bao da lam xong lenh
SETUP = 20       # nhu tren, cho lenh cai dat man hinh (co the phai tai anh)
PHOTOS = 60      # so anh cua cac man hinh giu trong RAM, de app khong phai hoi mach moi lan mo


def now_ms():
    return int(time.time() * 1000)


def key_bytes(text):
    if not re.fullmatch(r"[A-Za-z0-9_-]{43}", text):
        return None
    return base64.urlsafe_b64decode(text + "=")


def _mac(key, text):
    return hmac.new(key, text.encode(), hashlib.sha256).hexdigest()


def sign_request(key, eid, stamp, body):
    return _mac(key, "%s|%s|%s" % (eid, stamp, hashlib.sha256(body).hexdigest()))


def sign_frame(key, eid, stamp, channel, body):
    return _mac(key, "f|%s|%s|%s|%s" % (eid, stamp, channel, hashlib.sha256(body).hexdigest()))


def sign_ota(key, eid, stamp, sha):
    return _mac(key, "o|%s|%s|%s" % (eid, stamp, sha))


def sign_reply(key, stamp, body):
    return _mac(key, "r|%s|%s" % (stamp, hashlib.sha256(body).hexdigest()))


def camera_token(key):
    return _mac(key, "camera")[:32]


def reached(c, want):
    """Kenh da dung nhu lenh `want` chua."""
    if type(want) is int:
        return c.get("state") == "on" and c.get("level") == want
    return c.get("state") == ("on" if want else "off")


class Live:
    def __init__(self, start):
        self.stamp = start      # dau thoi gian lon nhat da nhan, chong phat lai
        self.frame = start      # nhu tren, rieng cho duong gui hinh
        self.seen = None
        self.ip = None
        self.channels = {}
        self.want = {}
        self.given = {}         # lenh tu app da giao, cho mach bao da lam
        self.target = ""        # ten ban firmware, rong neu mach khong cap nhat tu xa duoc
        self.viewed = {}        # kenh camera tu gui hinh -> lan cuoi co nguoi xem
        self.turn = 0           # so lan mach da bao trang thai
        self.screen = None      # cai dat man hinh mach bao len, None neu mach khong co
        self.asking = threading.Lock()  # moi luc chi mot lenh cai dat man hinh
        self.todo = None        # lenh cai dat dang cho giao
        self.photo = None       # anh dang cho mach tai ve
        self.done = {}          # mach bao da lam xong lenh cai dat nao


    def viewing(self):
        now = time.monotonic()
        return [k for k, at in self.viewed.items() if now - at < IDLE and self.channels.get(k, {}).get("push")]


class EspHub:
    def __init__(self, app):
        self.app = app
        self.cond = threading.Condition()
        self.live = {}
        self.start = now_ms()   # sau khi khoi dong lai, khong nhan yeu cau cu
        self.serial = self.start % 1000000000
        self.photos = {}        # (mach, o anh, kich thuoc) -> JPEG

    def _get(self, eid):
        return self.live.setdefault(eid, Live(self.start))

    def forget(self, eid):
        with self.cond:
            old = self.live.pop(eid, None)
            if old:             # giu dau thoi gian, bo het phan con lai
                self.live[eid] = Live(max(old.stamp, old.frame))
            self.cond.notify_all()

    def verify(self, eid, stamp, sign, body, channel=None, ota=None):
        """`channel`: khi mach gui hinh cua kenh do. `ota`: khi mach tai firmware co SHA-256 do. Khong co ca hai la /esp/sync."""
        row = self.app.one("SELECT key FROM esps WHERE id=?", eid) if ID.fullmatch(eid) else None
        if not row or not re.fullmatch(r"[0-9]{13}", stamp):
            return None
        key = key_bytes(row["key"])
        if ota is not None:
            good = sign_ota(key, eid, stamp, ota)
        elif channel is not None:
            good = sign_frame(key, eid, stamp, channel, body)
        else:
            good = sign_request(key, eid, stamp, body)
        if not hmac.compare_digest(good.encode(), sign.encode()):
            return None
        with self.cond:
            live = self._get(eid)
            last = live.stamp if channel is None else live.frame
            if int(stamp) <= last or abs(int(stamp) - now_ms()) > SKEW_MS:
                return None
            if channel is None:
                live.stamp = int(stamp)
            else:
                live.frame = int(stamp)
        return key

    def _clean(self, body):
        """Chi giu cac kenh dung dinh dang."""
        out = {}
        items = body.get("ch")
        for c in (items if isinstance(items, list) else [])[:16]:
            if not isinstance(c, dict) or c.get("kind") not in ("camera", "switch", "lock", "sensor"):
                continue
            cid, state, name = c.get("id"), c.get("state", ""), c.get("name", "")
            if not (isinstance(cid, str) and CHANNEL.fullmatch(cid) and isinstance(state, str) and isinstance(name, str)):
                continue
            if c["kind"] in ("switch", "lock") and state not in ("on", "off"):
                continue
            port, path = c.get("port", 81), c.get("path", "/stream")
            if c["kind"] == "camera" and not (type(port) is int and 0 < port < 65536
                                               and isinstance(path, str) and PATH.fullmatch(path)):
                continue
            # Chuc nang them do mach tu bao: loai (den, quat...), muc 0-100, so nac.
            look, level, steps, labels = c.get("type"), c.get("level"), c.get("steps"), c.get("labels")
            if not (c["kind"] == "switch" and type(level) is int and 0 <= level <= 100):
                level = None
            if level is None or type(steps) is not int or not 2 <= steps <= 8:
                steps = None
            if not (steps and isinstance(labels, list) and len(labels) == steps
                    and all(isinstance(x, str) and 0 < len(x.strip()) <= 16 for x in labels)):
                labels = None
            out[cid] = {"kind": c["kind"], "state": state[:40], "name": name.strip()[:40], "port": port, "path": path,
                        "push": c["kind"] == "camera" and c.get("push") is True,
                        "look": look if isinstance(look, str) and TYPE.fullmatch(look) else "", "level": level,
                        "by": c.get("by") if c.get("by") in ("button", "switch") else None, "steps": steps, "labels": json.dumps([x.strip() for x in labels], ensure_ascii=False) if labels else None}
        return out

    def _by_hand(self, d, c, given):
        """Ghi lich su va SQL khi thiet bi doi trang thai ma khong phai do lenh tu app. Goi truoc khi luu trang thai moi."""
        if c["kind"] not in ("switch", "lock") or d["kind"] != c["kind"]:
            return
        on, level = c["state"] == "on", c["level"]
        flipped = d["state"] != c["state"]
        moved = on and level is not None and d["level"] is not None and level != d["level"]
        if not (flipped or moved) or (given is not None and reached(c, given)):
            return
        verb = ("khóa" if on else "mở khóa") if c["kind"] == "lock" else ("bật" if on else "tắt")
        # Mach khoi dong lai cung doi trang thai, nen chi goi la nut bam khi mach bao dung nhu vay.
        who = {"button": sql_nha.BUTTON, "switch": sql_nha.SWITCH}.get(c["by"], sql_nha.BOARD)
        name = sql_nha.NOT_PEOPLE[who]
        what = "%s %s" % (verb, d["name"]) if flipped else "chỉnh %s mức %d%%" % (d["name"], level)
        self.app.log(name, "%s (%s)" % (what, d["room"]))
        self.app.history.by(d["id"], name, on, level if moved else None)
        if flipped and not self.app.hidden(d["id"]):
            self.app.history.notice("system", d["id"], "%s: %s" % (name, what))
        if self.app.sql:
            self.app.sql.command({"id": who}, d, "level %d" % level if moved else "on" if on else "off", True)

    def sync(self, eid, body, ip):
        channels = self._clean(body)
        fw = body.get("fw")
        with self.cond:
            live = self._get(eid)
            given, live.given = live.given, {}
        with self.app.lock:
            row = self.app.one("SELECT * FROM esps WHERE id=?", eid)
            if not row:
                return {"time": now_ms(), "set": {}, "name": ""}
            self.app.run("UPDATE esps SET fw=?, seen=? WHERE id=?",
                         fw[:20] if isinstance(fw, str) else "", int(time.time()), eid)
            for cid, c in channels.items():
                name = row["name"] if len(channels) == 1 else c["name"] or cid
                old = self.app.one("SELECT d.*, f.level FROM devices d LEFT JOIN features f ON f.device_id=d.id WHERE esp=? AND ch=?", eid, cid)
                if old:
                    self._by_hand(old, c, given.get(cid))
                self.app.run("INSERT OR IGNORE INTO devices(name,kind,room,state,esp,ch) VALUES(?,?,?,?,?,?)",
                             name, c["kind"], row["room"], c["state"], eid, cid)
                self.app.run("UPDATE devices SET state=?, kind=? WHERE esp=? AND ch=? AND (state<>? OR kind<>?)",
                             c["state"], c["kind"], eid, cid, c["state"], c["kind"])
                self.app.run("INSERT INTO features(device_id,look,level,steps,labels) SELECT id,?,?,?,? FROM devices WHERE esp=? AND ch=? "
                             "ON CONFLICT(device_id) DO UPDATE SET look=excluded.look, level=excluded.level, steps=excluded.steps, labels=excluded.labels "
                             "WHERE look IS NOT excluded.look OR level IS NOT excluded.level OR steps IS NOT excluded.steps "
                             "OR labels IS NOT excluded.labels",
                             c["look"], c["level"], c["steps"], c["labels"], eid, cid)
                if c["kind"] in ("switch", "lock"):
                    self.app.history.switched(self.app.one("SELECT id FROM devices WHERE esp=? AND ch=?", eid, cid)["id"],
                                              c["state"] == "on", c["level"])
        self.app.updates.reported(eid, fw)
        target = body.get("ota")
        with self.cond:
            live = self._get(eid)
            live.seen, live.ip, live.channels = time.monotonic(), ip, channels
            live.target = target if isinstance(target, str) and TARGET.fullmatch(target) else ""
            live.screen = man_hinh.read_state(body.get("scr"))
            if isinstance(body.get("done"), dict):
                live.done = body["done"]
            live.turn += 1
            turn = live.turn
            self.cond.notify_all()
            if body.get("wait") is True:
                self.cond.wait_for(lambda: live.want or live.todo or live.viewing() or self.app.updates.waiting(eid) or live.turn != turn or self.live.get(eid) is not live, HOLD)
            # Lenh chi giao mot lan, cho lan goi moi nhat.
            commands = dict(live.want) if live.turn == turn else {}
            if commands:
                live.want.clear()
                live.given = commands
            view = live.viewing()
            todo = None
            if live.turn == turn:
                todo, live.todo = live.todo, None
            update = self.app.updates.offer(eid) if live.turn == turn and not commands and not todo else None
        key = key_bytes(row["key"])
        return {"time": now_ms(), "set": {k: v for k, v in commands.items() if type(v) is bool},
                "lvl": {k: v for k, v in commands.items() if type(v) is int},
                "name": row["name"], "cam": camera_token(key), "view": view, **({"ota": update} if update else {}), **({"scr": todo} if todo else {})}

    def target(self, eid):
        with self.cond:
            live = self.live.get(eid)
            return live.target if live else ""

    def alive(self, eid):
        """Mach dang tai firmware thi khong goi /esp/sync, nhung van con song."""
        with self.cond:
            if eid in self.live:
                self.live[eid].seen = time.monotonic()

    def wake(self):
        with self.cond:
            self.cond.notify_all()

    def online(self, eid, channel=None):
        with self.cond:
            live = self.live.get(eid)
            return bool(live and live.seen is not None and time.monotonic() - live.seen < ONLINE
                        and (channel is None or channel in live.channels))

    def resting(self, eid, channel):
        """Kenh tat co chu y chu khong phai mat ket noi: mach da bao bo kenh nay, hoac la dong ho (chi phat camera khi duoc bat)."""
        if self.online(eid, channel):
            return False
        with self.cond:
            live = self.live.get(eid)
            return eid.startswith("sw-") or bool(live and live.seen is not None and channel not in live.channels)

    def push_frame(self, eid, channel, jpeg):
        """Tra ve (co can gui tiep, co lenh dang cho), hoac None neu mach chua bao kenh nay la camera tu gui hinh."""
        with self.cond:
            live = self.live.get(eid)
            c = live and live.channels.get(channel)
            if not c or not c["push"]:
                return None
            live.seen = time.monotonic()
        more = self.app.hub.get("push:%s/%s" % (eid, channel)).push(jpeg, HOLD)
        with self.cond:
            if self.live.get(eid) is live:
                live.seen = time.monotonic()
            return more, bool(live.want)

    def ip(self, eid):
        with self.cond:
            live = self.live.get(eid)
            return live.ip if live else None

    def command(self, eid, channel, want):
        """`want`: True/False de bat tat, hoac muc 1-100. Gui lenh va cho mach bao da lam. Mach khong tra loi thi huy lenh, khong de lam muon."""
        if not self.online(eid, channel):
            return False
        with self.cond:
            live = self.live[eid]
            turn = live.turn
            live.want[channel] = want
            self.cond.notify_all()
            done = self.cond.wait_for(
                lambda: live.turn > turn and reached(live.channels.get(channel, {}), want)
                and channel not in live.want, CONFIRM)
            if not done:
                live.want.pop(channel, None)
            return done

    def screen(self, eid):
        """Cai dat man hinh mach vua bao, hoac None."""
        with self.cond:
            live = self.live.get(eid)
            return live.screen if live else None

    def setup(self, eid, order, photo=None):
        """Dua lenh cai dat cho man hinh va cho mach lam xong. Tra ve cau bao loi, hoac None neu xong."""
        gone = "Màn hình không phản hồi. Kiểm tra nguồn và WiFi của mạch."
        if not self.online(eid):
            return gone
        with self.cond:
            live = self.live[eid]
        if not live.asking.acquire(timeout=SETUP):
            return "Màn hình đang bận. Thử lại sau vài giây."
        try:
            with self.cond:
                self.serial += 1
                n = self.serial
                live.todo, live.photo = dict(order, n=n), photo
                self.cond.notify_all()
                if not self.cond.wait_for(lambda: live.done.get("n") == n, SETUP):
                    return gone
                error = live.done.get("err")
                return error[:120] if isinstance(error, str) and error else None
        finally:
            with self.cond:
                live.todo = live.photo = None
            live.asking.release()

    def waiting_photo(self, eid, sha):
        """Anh dang cho mach nay tai ve, hoac None."""
        with self.cond:
            live = self.live.get(eid)
            data = live.photo if live else None
        return data if data and hashlib.sha256(data).hexdigest() == sha else None

    def keep_photo(self, eid, slot, data):
        with self.cond:
            for old in [k for k in self.photos if k[:2] == (eid, slot)]:
                del self.photos[old]
            while len(self.photos) >= PHOTOS:
                self.photos.pop(next(iter(self.photos)))
            self.photos[(eid, slot, len(data))] = data

    def screen_photo(self, eid, slot):
        """JPEG cua mot o anh, hoi mach neu may chu chua co. Tra ve (anh, cau bao loi)."""
        for ask in (True, False):
            state = self.screen(eid) or {"photos": []}
            size = next((p["size"] for p in state["photos"] if p["slot"] == slot), None)
            with self.cond:
                data = self.photos.get((eid, slot, size))
            if data or size is None:
                return data, None
            error = self.setup(eid, {"c": "get", "slot": slot}) if ask else "Không đọc được ảnh trên mạch."
            if error:
                return None, error

    def camera_url(self, eid, channel):
        if not self.online(eid, channel):
            return None
        row = self.app.one("SELECT key FROM esps WHERE id=?", eid)
        with self.cond:
            live = self.live.get(eid)
            c = live and live.channels.get(channel)
            if not row or not c or c["kind"] != "camera":
                return None
            if c["push"]:
                live.viewed[channel] = time.monotonic()
                self.cond.notify_all()      # mach dang cho o /esp/sync thi bat dau gui hinh ngay
                return "push:%s/%s" % (eid, channel)
            return "http://%s:%d%s?t=%s" % (live.ip, c["port"], c["path"], camera_token(key_bytes(row["key"])))
