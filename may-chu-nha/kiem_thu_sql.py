"""Kiem thu ghi SQL voi MariaDB that. Can mot co so du lieu trong rieng de thu, se bi XOA bang:
NHA_SQL_TEST='{"user":"..","password":"..","database":"nha_thu","unix_socket":"/run/mysqld/mysqld.sock"}' python kiem_thu_sql.py
"""
import json
import os
import tempfile
import time
import unittest

import pymysql

import server
import sql_nha

CONFIG = json.loads(os.environ.get("NHA_SQL_TEST", "null"))
TABLES = """
CREATE TABLE users(user_id INT PRIMARY KEY, full_name TEXT NOT NULL, email TEXT UNIQUE, ROLE TEXT NOT NULL CHECK(ROLE IN ('admin','user','guest')), created_at TEXT NOT NULL);
CREATE TABLE areas(area_id INT PRIMARY KEY, area_name TEXT NOT NULL);
CREATE TABLE devices(device_id INT PRIMARY KEY, device_name TEXT NOT NULL, chip TEXT NOT NULL, area_id INT REFERENCES areas(area_id), owenr_id INT REFERENCES users(user_id), status VARCHAR(20) NOT NULL);
CREATE TABLE permissions(user_id INT REFERENCES users(user_id), device_id INT REFERENCES devices(device_id), access VARCHAR(20) NOT NULL, PRIMARY KEY(user_id, device_id));
CREATE TABLE commands(command_id INT PRIMARY KEY, user_id INT NOT NULL REFERENCES users(user_id), device_id INT NOT NULL REFERENCES devices(device_id), action TEXT NOT NULL, sent_at TEXT NOT NULL, result TEXT NOT NULL);
CREATE TABLE sensors(sensor_id INT PRIMARY KEY, device_id INT NOT NULL REFERENCES devices(device_id), TYPE TEXT NOT NULL, unit TEXT NOT NULL, min_limit DOUBLE NOT NULL, max_limit DOUBLE NOT NULL);
CREATE TABLE readings(reading_id INT PRIMARY KEY, sensor_id INT NOT NULL REFERENCES sensors(sensor_id), value DOUBLE, recorded_at TEXT NOT NULL);
CREATE TABLE alerts(alert_id INT PRIMARY KEY, reading_id INT NOT NULL REFERENCES readings(reading_id), severity TEXT NOT NULL, handler_by INT REFERENCES users(user_id), handler_at TEXT);
INSERT INTO users VALUES(7,'Người cũ','cu@example.com','admin','2026-01-01');
INSERT INTO areas VALUES(3,'Bếp');
INSERT INTO devices VALUES(9,'Mạch cũ','ESP32',3,7,'online');
INSERT INTO permissions VALUES(7,9,'view');
"""
ESP = "rl-0123456789ab"


@unittest.skipUnless(CONFIG, "chua dat NHA_SQL_TEST")
class Test(unittest.TestCase):
    def setUp(self):
        self.con = pymysql.connect(charset="utf8mb4", autocommit=True, **CONFIG)
        for t in ("alerts", "readings", "sensors", "commands", "permissions", "devices", "areas", "users"):
            self.q("DROP TABLE IF EXISTS " + t)
        for s in TABLES.strip().split(";\n"):
            self.q(s.rstrip(";"))
        self.dir = tempfile.TemporaryDirectory()
        self.app = server.App(os.path.join(self.dir.name, "t.db"))
        a = self.app
        a.run("INSERT INTO users(id,name,role,pw) VALUES(1,'Chủ','owner','bi-mat'),(2,'Mẹ Vy','member','bi-mat')")
        a.run("INSERT INTO esps(id,key,name,room) VALUES(?,?,'Tủ điện','Bếp')", ESP, "khoa-bi-mat".ljust(43, "a"))
        self.sync("27.5 °C")
        self.den = a.one("SELECT * FROM devices WHERE ch='den'")
        self.m = sql_nha.Mirror(a, CONFIG)

    def tearDown(self):
        self.m.close()
        self.con.close()
        self.app.sim.shutdown()
        self.app.sim.server_close()
        self.app.db.close()
        self.dir.cleanup()

    def q(self, sql):
        with self.con.cursor() as c:
            c.execute(sql)
            return list(c.fetchall())

    def sync(self, temp):
        self.app.esp.sync(ESP, {"ch": [{"id": "den", "kind": "switch", "name": "Đèn", "state": "on"},
                                      {"id": "nhiet", "kind": "sensor", "name": "Nhiệt độ", "state": temp}]}, "192.168.1.9")

    def test_everything(self):
        a, m = self.app, self.m
        a.run("INSERT INTO grants VALUES(2,?,0)", self.den["id"])
        m.command({"id": 2}, self.den, "on", True)
        a.history.tick()
        m.tick()
        self.assertEqual(self.q("SELECT user_id,full_name,ROLE FROM users ORDER BY 1"),
                         [(7, "Người cũ", "admin"), (8, "Chủ", "admin"), (9, "Mẹ Vy", "user")])
        self.assertEqual(self.q("SELECT * FROM areas"), [(3, "Bếp")])
        self.assertEqual(self.q("SELECT * FROM devices ORDER BY 1"), [
            (9, "Mạch cũ", "ESP32", 3, 7, "online"), (10, "Đèn", ESP, 3, 8, "online"), (11, "Nhiệt độ", ESP, 3, 8, "online")])
        self.assertEqual(self.q("SELECT * FROM permissions ORDER BY 1"), [(7, 9, "view"), (9, 10, "view")])
        self.assertEqual(self.q("SELECT user_id,device_id,action,result FROM commands"), [(9, 10, "on", "ok")])
        self.assertEqual(self.q("SELECT sensor_id,device_id,TYPE,unit FROM sensors ORDER BY 1"), [(1, 10, "Đèn", "0/1"), (2, 11, "Nhiệt độ", "°C")])
        self.assertEqual(self.q("SELECT sensor_id,value FROM readings ORDER BY 1"), [(1, 1.0), (2, 27.5)])
        self.assertEqual(self.q("SELECT * FROM alerts"), [])

        # nguong dat trong SQL tao canh bao, chi mot lan
        self.q("UPDATE sensors SET min_limit=10, max_limit=30 WHERE sensor_id=2")
        for t in ("35,5 °C", "36 °C"):
            self.sync(t)
            m.tick()
            a.history.last.clear()
            a.history.tick()
            m.tick()
        self.assertEqual(self.q("SELECT max_limit FROM sensors WHERE sensor_id=2"), [(30.0,)])
        self.assertEqual(self.q("SELECT r.value,severity,handler_by FROM alerts JOIN readings r USING(reading_id)"), [(35.5, "warning", None)])

        # nguong dat trong app chep sang SQL
        self.assertEqual(tuple(a.one("SELECT low,high FROM limits")), (10.0, 30.0))
        a.run("UPDATE limits SET low=NULL, high=50")
        m.tick()
        self.assertEqual(self.q("SELECT min_limit,max_limit FROM sensors WHERE sensor_id=2"), [(-1000000.0, 50.0)])
        m.tick()
        self.assertEqual(tuple(a.one("SELECT low,high FROM limits")), (None, 50.0))

        # doi quyen, doi ten, khoa nguoi
        a.run("UPDATE grants SET control=1")
        a.run("UPDATE users SET name='Vy' WHERE id=2")
        m.command({"id": 2}, self.den, "level 60", True)
        m.tick()
        self.assertEqual(self.q("SELECT action FROM commands ORDER BY command_id"), [("on",), ("level 60",)])
        self.assertEqual(self.q("SELECT access FROM permissions WHERE user_id=9"), [("control",)])
        self.assertEqual(self.q("SELECT full_name FROM users WHERE user_id=9"), [("Vy",)])
        a.run("UPDATE users SET disabled=1 WHERE id=2")
        m.tick()
        self.assertEqual(self.q("SELECT * FROM permissions"), [(7, 9, "view")])

        # xoa roi tao nguoi moi: SQLite dung lai so 2, SQL phai la dong khac
        a.run("DELETE FROM users WHERE id=2")
        a.run("INSERT INTO users(id,name,role,pw) VALUES(2,'Khách','guest','x')")
        a.run("DELETE FROM esps")
        a.esp.forget(ESP)
        m.tick()
        self.assertEqual(self.q("SELECT user_id,full_name FROM users WHERE user_id>8 ORDER BY 1"), [(9, "Vy"), (10, "Khách")])
        self.assertEqual(self.q("SELECT device_id,status FROM devices ORDER BY 1"), [(9, "online"), (10, "removed"), (11, "removed")])
        self.assertEqual(len(self.q("SELECT * FROM commands")), 2)
        dump = str([self.q("SELECT * FROM " + t) for t in ("users", "devices")])
        self.assertNotIn("bi-mat", dump)

    def test_restart_and_outage(self):
        self.m.tick()
        before = [self.q("SELECT * FROM " + t) for t in ("users", "devices", "sensors")]
        self.m.close()
        self.m.command({"id": 1}, self.den, "off", False)   # SQL dang tat: lenh cho trong hang
        self.m = sql_nha.Mirror(self.app, CONFIG)
        self.m.tick()
        self.assertEqual(before, [self.q("SELECT * FROM " + t) for t in ("users", "devices", "sensors")])
        self.assertEqual(self.q("SELECT action,result FROM commands"), [("off", "failed")])
        self.q("KILL %d" % self.m.con.thread_id())
        self.m.start()
        time.sleep(1)
        self.assertTrue(self.m.error)       # may chu van chay
        self.assertTrue(self.app.one("SELECT 1 FROM users"))

    def test_switching_goes_to_readings(self):
        def fan(state, level):
            self.app.esp.sync(ESP, {"ch": [{"id": "quat", "kind": "switch", "name": "Quạt", "state": state, "level": level, "steps": 3},
                                          {"id": "den", "kind": "switch", "name": "Đèn", "state": "off"}]}, "192.168.1.9")
        for state, level in (("off", 67), ("on", 67), ("on", 67), ("on", 100), ("off", 100)):
            fan(state, level)
        self.m.tick()
        rows = lambda name: self.q("SELECT s.unit, r.value FROM readings r JOIN sensors s USING(sensor_id) WHERE s.type='%s' ORDER BY reading_id" % name)
        self.assertEqual(rows("Quạt"), [("%", 0), ("%", 67), ("%", 100), ("%", 0)])
        self.assertEqual(rows("Đèn"), [("0/1", 1), ("0/1", 0)])
        fan("on", 33)
        self.m.tick()
        self.assertEqual(rows("Quạt")[-1], ("%", 33))

    def test_button_on_board(self):
        """Nut tren mach ghi thanh mot dong rieng trong users, khong gan nham cho chu nha."""
        for who in (0, 0, -1):
            self.m.command({"id": who}, self.den, "off", True)
        self.m.tick()
        self.assertEqual(self.q("SELECT u.full_name, u.ROLE, c.action, c.result FROM commands c JOIN users u USING(user_id) ORDER BY command_id"),
                         [("Nút trên mạch", "guest", "off", "ok")] * 2 + [("Mạch tự báo", "guest", "off", "ok")])

    def test_unknown_words_rejected(self):
        self.q("ALTER TABLE devices ADD CONSTRAINT s CHECK(status IN ('xanh','online'))")
        with self.assertRaisesRegex(sql_nha.SetupError, "devices.status chỉ nhận: xanh, online"):
            self.m.tick()


if __name__ == "__main__":
    unittest.main()
