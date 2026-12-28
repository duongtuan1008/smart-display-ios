"""Lich su so do cua cam bien, canh bao vuot nguong va thong bao cho app."""
import re
import threading
import time

EVERY = 10          # giay giua hai lan xem
READ_MIN = 30       # moi cam bien ghi toi da mot lan trong 30 giay
READ_MAX = 300      # khong doi thi van ghi moi 5 phut
GONE = 90           # mat ket noi lau hon the nay moi bao
KEEP_DAYS = 31
NUMBER = re.compile(r"\s*(-?\d+(?:[.,]\d+)?)\s*(.*)", re.S)

SCHEMA = """
CREATE TABLE IF NOT EXISTS readings(
  id INTEGER PRIMARY KEY AUTOINCREMENT, device_id INTEGER NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  at INTEGER NOT NULL, value REAL NOT NULL, alert INTEGER NOT NULL DEFAULT 0);
CREATE INDEX IF NOT EXISTS readings_at ON readings(device_id, at);
CREATE TABLE IF NOT EXISTS limits(
  device_id INTEGER PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, low REAL, high REAL);
CREATE TABLE IF NOT EXISTS notices(
  id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, kind TEXT NOT NULL,
  device_id INTEGER NOT NULL REFERENCES devices(id) ON DELETE CASCADE, text TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS switches(
  id INTEGER PRIMARY KEY AUTOINCREMENT, device_id INTEGER NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
  at INTEGER NOT NULL, who TEXT NOT NULL, state INTEGER NOT NULL, level INTEGER);
CREATE INDEX IF NOT EXISTS switches_of ON switches(device_id, id);
CREATE TABLE IF NOT EXISTS seen(
  user_id INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE, id INTEGER NOT NULL);
"""


def number(state):
    """"27,5 °C" -> (27.5, "°C"). None neu khong phai so do."""
    m = NUMBER.match(state)
    return (float(m.group(1).replace(",", ".")), m.group(2).strip()) if m else None


def show(value):
    return "%g" % round(value, 2)


class History:
    def __init__(self, app):
        self.app = app
        app.db.executescript(SCHEMA)
        self.last = {}      # cam bien -> (luc ghi, gia tri)
        self.bad = {}       # cam bien -> dang vuot nguong
        self.up = {}        # mach -> lan cuoi thay con noi, None neu da bao mat
        self.cleaned = 0

    def start(self):
        threading.Thread(target=self.loop, daemon=True).start()

    def loop(self):
        while True:
            time.sleep(EVERY)
            try:
                self.tick()
            except Exception as e:  # loi ghi lich su khong duoc lam dung may chu
                print("  Lịch sử lỗi: %s" % e, flush=True)

    def notice(self, kind, device_id, text):
        self.app.run("INSERT INTO notices(at,kind,device_id,text) VALUES(?,?,?,?)", int(time.time()), kind, device_id, text)

    def tick(self):
        app, clock = self.app, time.monotonic()
        for d in app.all("SELECT * FROM devices WHERE sim=0 AND esp IS NOT NULL "
                         "AND id NOT IN (SELECT device_id FROM features WHERE hidden=1) ORDER BY id"):
            online = app.esp.online(d["esp"], d["ch"])
            self.watch(d, online, clock)
            if online and d["kind"] == "sensor":
                self.read(d, clock)
        if clock - self.cleaned > 3600 or not self.cleaned:
            self.cleaned = clock
            old = int(time.time()) - KEEP_DAYS * 86400
            app.run("DELETE FROM readings WHERE at<?", old)
            app.run("DELETE FROM notices WHERE at<?", old)
            app.run("DELETE FROM switches WHERE at<?", old)

    def watch(self, d, online, clock):
        """Bao khi thiet bi mat ket noi va khi noi lai. Khong bao cho thiet bi chua noi lan nao tu luc may chu chay."""
        if online:
            if self.up.get(d["id"], clock) is None:
                self.notice("system", d["id"], "%s đã nối lại" % d["name"])
            self.up[d["id"]] = clock
        elif self.app.esp.resting(d["esp"], d["ch"]):
            self.up.pop(d["id"], None)
        elif self.up.get(d["id"]) is not None and clock - self.up[d["id"]] > GONE:
            self.up[d["id"]] = None
            self.notice("alert", d["id"], "%s mất kết nối" % d["name"])

    def read(self, d, clock):
        got = number(d["state"])
        if not got:
            return
        value, unit = got
        at, last = self.last.get(d["id"], (None, None))
        if at is not None and clock - at < (READ_MIN if value != last else READ_MAX):
            return
        limit = self.app.one("SELECT low, high FROM limits WHERE device_id=?", d["id"])
        low, high = (limit["low"], limit["high"]) if limit else (None, None)
        over = high is not None and value > high
        under = low is not None and value < low
        alert = (over or under) and not self.bad.get(d["id"])   # chi bao mot lan khi vua vuot nguong
        self.app.run("INSERT INTO readings(device_id,at,value,alert) VALUES(?,?,?,?)", d["id"], int(time.time()), value, int(alert))
        if alert:
            self.notice("alert", d["id"], "%s %s ngưỡng: %s %s" % (d["name"], "vượt" if over else "dưới", show(value), unit))
        self.bad[d["id"]], self.last[d["id"]] = over or under, (clock, value)

    def switched(self, device_id, on, level):
        """Ghi moi lan bat, tat, doi muc: 0 la tat; dang bat thi la muc 1-100, hoac 1 neu khong chinh muc duoc."""
        value = 0 if not on else 1 if level is None else level
        last = self.app.one("SELECT value FROM readings WHERE device_id=? ORDER BY id DESC LIMIT 1", device_id)
        if not last or last["value"] != value:
            self.app.run("INSERT INTO readings(device_id,at,value) VALUES(?,?,?)", device_id, int(time.time()), value)

    def by(self, device_id, who, on, level=None):
        """Ai vua bat, tat, doi muc: hien ngay duoi thiet bi trong app. `level` chi co khi vua doi muc."""
        self.app.run("INSERT INTO switches(device_id,at,who,state,level) VALUES(?,?,?,?,?)", device_id, int(time.time()), who, int(on), level)

    def recent(self, device_id, limit):
        return [{"at": r["at"], "who": r["who"], "on": bool(r["state"]), "level": r["level"]} for r in self.app.all(
            "SELECT * FROM switches WHERE device_id=? ORDER BY id DESC LIMIT ?", device_id, limit)]

    def stats(self, device, days):
        """So do gop theo tung khoang, moi khoang lay trung binh."""
        now = int(time.time())
        step = {1: 1800, 7: 10800, 30: 43200}[days]
        rows = self.app.all(
            "SELECT at/?*? AS slot, AVG(value) AS v, MIN(value) AS low, MAX(value) AS high FROM readings "
            "WHERE device_id=? AND at>? GROUP BY slot ORDER BY slot", step, step, device["id"], now - days * 86400)
        return {"points": [[r["slot"], round(r["v"], 2)] for r in rows],
                "low": min((r["low"] for r in rows), default=None), "high": max((r["high"] for r in rows), default=None)}
