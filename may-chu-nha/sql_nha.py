"""Ghi du lieu quan ly nha sang MariaDB/MySQL (bang users, areas, devices, permissions, commands, sensors, readings, alerts).

Bat bang `sh noi-sql.sh`. May chu van tu giu tai khoan, mat khau va khoa cua mach; khong ghi nhung thu do sang SQL.
Chi them va sua cac dong do may chu nay tao ra, khong dung toi dong co san.
"""
import json
import re
import sys
import threading
import time

try:
    import pymysql
except ImportError:
    pymysql = None

EVERY = 5               # giay giua hai lan ghi
RETRY = 20              # giay cho khi SQL loi
READ_MIN = 30           # moi cam bien ghi toi da mot lan trong 30 giay
READ_MAX = 300          # khong doi thi van ghi moi 5 phut
NO_LIMIT = 1000000.0    # nguong mac dinh: coi nhu chua dat
NUMBER = re.compile(r"\s*(-?\d+(?:[.,]\d+)?)\s*(.*)", re.S)

SCHEMA = """
CREATE TABLE IF NOT EXISTS sqlmap(
  kind TEXT NOT NULL, local TEXT NOT NULL, remote INTEGER NOT NULL, PRIMARY KEY(kind, local));
CREATE TABLE IF NOT EXISTS sqlqueue(
  id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL, device_id INTEGER NOT NULL,
  action TEXT NOT NULL, at INTEGER NOT NULL, ok INTEGER NOT NULL);
CREATE TRIGGER IF NOT EXISTS sql_user_gone AFTER DELETE ON users BEGIN
  UPDATE sqlmap SET kind='gone-user', local=remote WHERE kind='user' AND local=CAST(OLD.id AS TEXT); END;
CREATE TRIGGER IF NOT EXISTS sql_device_gone AFTER DELETE ON devices BEGIN
  DELETE FROM sqlmap WHERE kind='sensor' AND local=CAST(OLD.id AS TEXT);
  UPDATE sqlmap SET kind='gone-device', local=remote WHERE kind='device' AND local=CAST(OLD.id AS TEXT); END;
"""

# Neu bang co rang buoc CHECK (... IN (...)) thi chon chu dau tien duoc phep.
WORDS = {
    ("users", "role"): {"owner": ["owner", "admin"], "member": ["member", "user", "family", "viewer"],
                        "guest": ["guest", "viewer", "user", "member"]},
    ("devices", "status"): {"online": ["online", "active", "on", "connected"],
                            "offline": ["offline", "inactive", "off", "disconnected"],
                            "removed": ["removed", "deleted", "disabled", "offline", "inactive", "off", "disconnected"]},
    ("permissions", "access"): {"control": ["control", "write", "full", "edit", "admin"], "view": ["view", "read", "readonly"]},
    ("commands", "action"): {"on": ["on", "turn_on"], "off": ["off", "turn_off"]},
    ("commands", "result"): {"ok": ["ok", "success", "done"], "failed": ["failed", "fail", "error", "timeout"]},
    ("alerts", "severity"): {"warning": ["warning", "medium", "high", "critical"]},
}
NEEDED = {
    "users": ["user_id", "full_name", "role", "created_at"], "areas": ["area_id", "area_name"],
    "devices": ["device_id", "device_name", "chip", "area_id", "status"],
    "permissions": ["user_id", "device_id", "access"],
    "commands": ["command_id", "user_id", "device_id", "action", "sent_at", "result"],
    "sensors": ["sensor_id", "device_id", "type", "unit", "min_limit", "max_limit"],
    "readings": ["reading_id", "sensor_id", "value", "recorded_at"], "alerts": ["alert_id", "reading_id", "severity"],
}


class SetupError(Exception):
    pass


def when(at=None):
    return time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(at))


def allowed_words(clause, column):
    """Cac chu nam trong `cot` IN (...). Rong neu khong co rang buoc."""
    m = re.search(r"`?\b%s\b`?\s*\)?\s+in\s*\(([^)]*)\)" % re.escape(column), clause, re.I)
    return re.findall(r"'((?:[^'\\]|\\.)*)'", m.group(1)) if m else []


class Mirror:
    def __init__(self, app, config):
        self.app, self.config = app, config
        app.db.executescript(SCHEMA)
        self.con, self.words, self.sent = None, {}, {}
        self.reads = {}         # cam bien -> (luc ghi, gia tri)
        self.bad = {}           # cam bien -> dang vuot nguong
        self.error = None

    # --- goi tu may chu ---
    def command(self, user, device, on, ok):
        if device["sim"]:
            return
        self.app.run("INSERT INTO sqlqueue(user_id,device_id,action,at,ok) VALUES(?,?,?,?,?)",
                     user["id"], device["id"], "on" if on else "off", int(time.time()), int(ok))
        self.app.run("DELETE FROM sqlqueue WHERE id <= (SELECT MAX(id) FROM sqlqueue) - 5000")

    def start(self):
        threading.Thread(target=self.loop, daemon=True).start()

    def loop(self):
        while True:
            try:
                self.tick()
                if self.error is not None:
                    print("  SQL: đã ghi lại được.", flush=True)
                self.error, pause = None, EVERY
            except Exception as e:  # SQL hong khong duoc lam dung may chu nha
                if str(e) != self.error:
                    print("  SQL lỗi: %s" % e, file=sys.stderr, flush=True)
                self.error, pause = str(e), RETRY
                self.close()
            time.sleep(pause)

    # --- ket noi ---
    def close(self):
        con, self.con, self.sent = self.con, None, {}
        if con:
            try:
                con.close()
            except Exception:
                pass

    def connect(self):
        if pymysql is None:
            raise SetupError("Thiếu thư viện python3-pymysql.")
        from pymysql.constants import CLIENT
        self.con = pymysql.connect(charset="utf8mb4", autocommit=False, connect_timeout=5, read_timeout=15,
                                   write_timeout=15, client_flag=CLIENT.FOUND_ROWS, **self.config)
        cols = {}
        for t, c in self.query("SELECT table_name, column_name FROM information_schema.columns WHERE table_schema=DATABASE()"):
            cols.setdefault(t.lower(), {})[c.lower()] = c
        for t, need in NEEDED.items():
            missing = [c for c in need if c not in cols.get(t, {})]
            if missing:
                raise SetupError("Bảng %s thiếu cột: %s" % (t, ", ".join(missing)))
        # Bang cua nguoi dung viet la owenr_id; chap nhan ca hai cach viet.
        self.owner_col = next((c for c in ("owner_id", "owenr_id") if c in cols["devices"]), None)
        self.words = {}
        for (table, column), values in WORDS.items():
            allow = allowed_words(self.query("SHOW CREATE TABLE `%s`" % table)[0][1], column)
            for word, options in values.items():
                pick = next((a for o in options for a in allow if a.lower() == o), None) if allow else word
                if pick is None:
                    raise SetupError("Cột %s.%s chỉ nhận: %s. Chưa biết ghi '%s' thành chữ nào." % (
                        table, column, ", ".join(allow), word))
                self.words[table, column, word] = pick

    def query(self, sql, *args):
        with self.con.cursor() as c:
            c.execute(sql, args)
            return c.fetchall()

    def write(self, sql, *args):
        with self.con.cursor() as c:
            return c.execute(sql, args)

    # --- doi chieu so thu tu ---
    def remote(self, kind, local):
        row = self.app.one("SELECT remote FROM sqlmap WHERE kind=? AND local=?", kind, str(local))
        return row and row["remote"]

    def insert(self, table, key, values, rid=None):
        """Bang khong tu tang so, nen lay so lon nhat cong 1."""
        if rid is None:
            rid = self.query("SELECT COALESCE(MAX(`%s`),0)+1 FROM `%s`" % (key, table))[0][0]
        names = [key] + list(values)
        self.write("INSERT INTO `%s`(%s) VALUES(%s)" % (table, ",".join("`%s`" % n for n in names), ",".join(["%s"] * len(names))),
                   rid, *values.values())
        return rid

    def put(self, kind, local, table, key, values, once=None):
        """Them hoac sua mot dong cua rieng may chu nay. `once`: cot chi dien luc them."""
        rid, mark = self.remote(kind, local), (kind, str(local))
        if rid is not None and self.sent.get(mark) == values:
            return rid
        if rid is None:
            rid = self.insert(table, key, {**values, **(once or {})})
            self.con.commit()
            self.app.run("INSERT INTO sqlmap VALUES(?,?,?)", kind, str(local), rid)
        elif not self.write("UPDATE `%s` SET %s WHERE `%s`=%%s" % (table, ",".join("`%s`=%%s" % c for c in values), key),
                            *values.values(), rid):
            self.insert(table, key, {**values, **(once or {})}, rid)   # dong da bi xoa trong phpMyAdmin
        self.con.commit()
        self.sent[mark] = values
        return rid

    def area(self, name):
        if not name:
            return None
        mark = ("area", name)
        if mark not in self.sent:
            row = self.query("SELECT area_id FROM areas WHERE area_name=%s LIMIT 1", name)
            self.sent[mark] = row[0][0] if row else self.insert("areas", "area_id", {"area_name": name})
            self.con.commit()
        return self.sent[mark]

    # --- mot luot ghi ---
    def tick(self):
        if self.con is None:
            self.connect()
        self.con.ping(reconnect=False)
        w, app, now = self.words, self.app, int(time.time())
        users = app.all("SELECT * FROM users ORDER BY id")
        uid = {}
        for u in users:
            uid[u["id"]] = self.put("user", u["id"], "users", "user_id", {
                "full_name": u["name"], "role": w["users", "role", u["role"]]}, {"created_at": when()})
        owner = next((uid[u["id"]] for u in users if u["role"] == "owner"), None)
        devices = app.all("SELECT * FROM devices WHERE sim=0 ORDER BY id")
        did = {}
        for d in devices:
            online = not d["esp"] or app.esp.online(d["esp"], d["ch"])
            row = {"device_name": d["name"], "chip": d["esp"] or "Camera WiFi", "area_id": self.area(d["room"]),
                   "status": w["devices", "status", "online" if online else "offline"]}
            if self.owner_col:
                row[self.owner_col] = owner
            did[d["id"]] = self.put("device", d["id"], "devices", "device_id", row)
            if d["kind"] == "sensor" and online:
                self.reading(d, did[d["id"]])
        self.permissions(users, uid, did, now)
        for q in app.all("SELECT * FROM sqlqueue ORDER BY id LIMIT 200"):
            if q["user_id"] in uid and q["device_id"] in did:
                self.insert("commands", "command_id", {
                    "user_id": uid[q["user_id"]], "device_id": did[q["device_id"]],
                    "action": w["commands", "action", q["action"]], "sent_at": when(q["at"]),
                    "result": w["commands", "result", "ok" if q["ok"] else "failed"]})
                self.con.commit()
            app.run("DELETE FROM sqlqueue WHERE id=?", q["id"])
        # Giu lai dong cua thiet bi va nguoi da xoa vi lich su con tro toi; chi go quyen.
        for g in app.all("SELECT * FROM sqlmap WHERE kind IN ('gone-user','gone-device')"):
            if g["kind"] == "gone-device":
                self.write("UPDATE devices SET status=%s WHERE device_id=%s", w["devices", "status", "removed"], g["remote"])
            self.write("DELETE FROM permissions WHERE %s=%%s" % ("user_id" if g["kind"] == "gone-user" else "device_id"), g["remote"])
            self.con.commit()
            app.run("DELETE FROM sqlmap WHERE kind=? AND local=?", g["kind"], g["local"])
        self.con.commit()

    def permissions(self, users, uid, did, now):
        want = {}
        active = {u["id"] for u in users if not u["disabled"] and (u["expires"] is None or u["expires"] > now)}
        for g in self.app.all("SELECT * FROM grants"):
            if g["user_id"] in active and g["device_id"] in did:
                want[uid[g["user_id"]], did[g["device_id"]]] = self.words["permissions", "access", "control" if g["control"] else "view"]
        if self.sent.get("permissions") == want:
            return
        mine_u, mine_d = set(uid.values()), set(did.values())
        have = {(u, d): a for u, d, a in self.query("SELECT user_id, device_id, access FROM permissions") if u in mine_u and d in mine_d}
        for u, d in have.keys() - want.keys():
            self.write("DELETE FROM permissions WHERE user_id=%s AND device_id=%s", u, d)
        for (u, d), access in want.items():
            if (u, d) not in have:
                self.write("INSERT INTO permissions(user_id,device_id,access) VALUES(%s,%s,%s)", u, d, access)
            elif have[u, d] != access:
                self.write("UPDATE permissions SET access=%s WHERE user_id=%s AND device_id=%s", access, u, d)
        self.con.commit()
        self.sent["permissions"] = want

    def reading(self, d, device_id):
        m = NUMBER.match(d["state"])
        if not m:
            return
        value = float(m.group(1).replace(",", "."))
        sid = self.put("sensor", d["id"], "sensors", "sensor_id",
                       {"device_id": device_id, "type": d["name"], "unit": m.group(2).strip()},
                       {"min_limit": -NO_LIMIT, "max_limit": NO_LIMIT})
        at, last = self.reads.get(sid, (None, None))
        passed = None if at is None else time.monotonic() - at
        if passed is not None and passed < (READ_MIN if value != last else READ_MAX):
            return
        rid = self.insert("readings", "reading_id", {"sensor_id": sid, "value": value, "recorded_at": when()})
        # Nguong do chu nha sua thang trong bang sensors. Chi bao mot lan khi vua vuot nguong.
        low, high = self.query("SELECT min_limit, max_limit FROM sensors WHERE sensor_id=%s", sid)[0]
        bad = not low <= value <= high
        if bad and not self.bad.get(sid):
            self.insert("alerts", "alert_id", {"reading_id": rid, "severity": self.words["alerts", "severity", "warning"]})
        self.con.commit()
        self.bad[sid], self.reads[sid] = bad, (time.monotonic(), value)


def open_mirror(app, path):
    """None neu chua chay noi-sql.sh."""
    try:
        with open(path) as f:
            config = json.load(f)
    except FileNotFoundError:
        return None
    return Mirror(app, config)


def check(path):
    """Dung cho noi-sql.sh: thu noi va doi chieu bang."""
    import sqlite3

    class Fake:
        db = sqlite3.connect(":memory:")
    Fake.db.executescript("CREATE TABLE users(id INTEGER); CREATE TABLE devices(id INTEGER);")
    with open(path) as f:
        m = Mirror(Fake, json.load(f))
    try:
        m.connect()
    except Exception as e:
        sys.exit("Chưa nối được SQL: %s" % e)
    print("Đã nối SQL, các bảng khớp.")


if __name__ == "__main__":
    check(sys.argv[1])
