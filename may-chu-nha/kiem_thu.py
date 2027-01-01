"""Kiem thu may chu: python kiem_thu.py"""
import base64
import hashlib
import http.client
import json
import os
import tempfile
import threading
import time
import unittest

import camera
import camera_gia_lap
import dat_mat_khau
import esp
import man_hinh
import nova
import server
import sql_nha


class Client:
    def __init__(self, port):
        self.port, self.token, self.extra = port, "", {}

    def call(self, path, body=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20)
        head = {"Authorization": "Bearer " + self.token, **self.extra}
        c.request("GET" if body is None else "POST", path, None if body is None else json.dumps(body), head)
        r = c.getresponse()
        data = r.read()
        c.close()
        out = json.loads(data) if "json" in r.getheader("Content-Type") else data
        if isinstance(out, dict) and "token" in out:
            self.token = out["token"]
        return r.status, out


class FakeEsp:
    """Mach ESP gia lap: hai cong tac, hoac mot camera."""

    def __init__(self, port, eid="rl-0123456789ab", channels=None):
        self.port, self.eid, self.key = port, eid, os.urandom(32)
        self.text = base64.urlsafe_b64encode(self.key).decode().rstrip("=")
        self.state = {"a": "off", "b": "off"}
        self.channels, self.on, self.obey, self.last = channels, False, True, 0

    def body(self, wait=False):
        ch = self.channels or [{"id": k, "kind": "switch", "name": "Den " + k, "state": v} for k, v in self.state.items()]
        return json.dumps({"fw": "1.0", "wait": wait, "ch": ch}).encode()

    def post(self, body, stamp=None, key=None):
        self.last = stamp or max(self.last + 1, esp.now_ms())
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)
        c.request("POST", "/esp/sync", body, {"X-Nha-Id": self.eid, "X-Nha-Time": str(self.last),
                                              "X-Nha-Sign": esp.sign_request(key or self.key, self.eid, self.last, body)})
        r = c.getresponse()
        data = r.read()
        c.close()
        if r.status == 200:
            assert r.getheader("X-Nha-Sign") == esp.sign_reply(self.key, self.last, data)
        return r.status, json.loads(data)

    def loop(self):
        while self.on:
            status, out = self.post(self.body(wait=True))
            if status == 200 and self.obey:
                self.state.update({k: "on" if v else "off" for k, v in out["set"].items()})
                for c in self.channels or []:
                    if c["id"] in out["set"]:
                        c["state"] = "on" if out["set"][c["id"]] else "off"
                    if c["id"] in out["lvl"]:
                        c.update(state="on", level=out["lvl"][c["id"]])

    def run(self):
        self.on = True
        threading.Thread(target=self.loop, daemon=True).start()
        time.sleep(0.4)


PW = "mat-khau-dai-123"


class Test(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.app = server.App(os.path.join(self.dir.name, "t.db"))
        self.web = server.make_server(self.app, "127.0.0.1", 0)
        self.port = self.web.server_address[1]
        threading.Thread(target=self.web.serve_forever, daemon=True).start()
        self.owner = self.client()
        self.assertEqual(self.owner.call("/api/setup", {"code": self.app.setup_code, "name": "chu", "password": PW})[0], 200)

    def tearDown(self):
        for s in (self.web, self.app.sim):
            s.shutdown()
            s.server_close()
        self.app.db.close()
        self.dir.cleanup()

    def client(self):
        return Client(self.port)

    def add(self, name, role="member", **more):
        status, r = self.owner.call("/api/users", dict(name=name, role=role, password=PW, **more))
        self.assertEqual(status, 200, r)
        c = self.client()
        self.assertEqual(c.call("/api/login", {"name": name, "password": PW})[0], 200)
        return r["id"], c

    def grant(self, uid, device, level):
        self.assertEqual(self.owner.call("/api/users/%d/grant" % uid, {"device": device, "level": level})[0], 200)

    def test_setup_once(self):
        self.assertEqual(self.client().call("/api/setup", {"code": "x", "name": "ke xau", "password": PW})[0], 409)

    def test_lan_address_for_owner_only(self):
        self.assertIn("lan", self.owner.call("/api/status")[1])
        self.assertNotIn("lan", self.client().call("/api/status")[1])

    def test_everything_needs_login(self):
        c = self.client()
        for path in ("/api/devices", "/api/users", "/api/log", "/api/cameras/1/frame"):
            self.assertEqual(c.call(path)[0], 401, path)
        self.assertEqual(c.call("/api/devices/3/set", {"on": True})[0], 401)

    def test_member_sees_only_granted(self):
        uid, c = self.add("an")
        self.assertEqual(c.call("/api/devices")[1]["devices"], [])
        self.assertEqual(c.call("/api/cameras/1/frame")[0], 404)
        self.grant(uid, 1, "view")
        self.grant(uid, 3, "view")
        self.assertEqual([d["id"] for d in c.call("/api/devices")[1]["devices"]], [1, 3])
        self.assertEqual(c.call("/api/devices/3/set", {"on": True})[0], 403)
        self.assertEqual(c.call("/api/devices/4/set", {"on": True})[0], 404)
        self.grant(uid, 3, "control")
        self.assertEqual(c.call("/api/devices/3/set", {"on": True}), (200, {"state": "on"}))

    def test_member_cannot_manage(self):
        uid, c = self.add("an")
        for path, body in (("/api/users", None), ("/api/log", None), ("/api/users", {"name": "x1", "role": "member", "password": PW}),
                           ("/api/users/%d/grant" % uid, {"device": 1, "level": "control"}),
                           ("/api/cameras", {"name": "x", "url": "http://192.168.1.5/"}), ("/api/devices/1/delete", {})):
            self.assertIn(c.call(path, body)[0], (403, 404), path)
        self.assertEqual(self.owner.call("/api/users", {"name": "x2", "role": "owner", "password": PW})[0], 400)

    def test_revoke_stops_video_at_once(self):
        uid, c = self.add("an")
        self.grant(uid, 1, "view")
        status, jpeg = c.call("/api/cameras/1/frame")
        self.assertEqual((status, jpeg[:2]), (200, b"\xff\xd8"))
        self.grant(uid, 1, "none")
        self.assertEqual(c.call("/api/cameras/1/frame")[0], 404)

    def test_disable_and_delete_end_session(self):
        uid, c = self.add("an")
        self.owner.call("/api/users/%d" % uid, {"disabled": True})
        self.assertEqual(c.call("/api/devices")[0], 401)
        self.assertEqual(c.call("/api/login", {"name": "an", "password": PW})[0], 401)
        uid, c = self.add("binh")
        self.owner.call("/api/users/%d/delete" % uid, {})
        self.assertEqual(c.call("/api/devices")[0], 401)

    def test_guest_expires(self):
        uid, c = self.add("khach", "guest", hours=1)
        self.assertEqual(c.call("/api/devices")[0], 200)
        self.app.run("UPDATE users SET expires=? WHERE id=?", int(time.time()) - 1, uid)
        self.assertEqual(c.call("/api/devices")[0], 401)
        self.assertEqual(self.owner.call("/api/users", {"name": "k2", "role": "guest", "password": PW})[0], 400)

    def test_lockout(self):
        c = self.client()
        for _ in range(server.FAIL_LIMIT):
            self.assertEqual(c.call("/api/login", {"name": "chu", "password": "sai"})[0], 401)
        self.assertEqual(c.call("/api/login", {"name": "chu", "password": PW})[0], 429)

    def test_lockout_behind_funnel_is_per_client(self):
        attacker, other = self.client(), self.client()
        attacker.extra = {"X-Forwarded-For": "203.0.113.5", "Tailscale-Funnel-Request": "?1"}
        other.extra = {"X-Forwarded-For": "203.0.113.9", "Tailscale-Funnel-Request": "?1"}
        for i in range(5):
            attacker.call("/api/login", {"name": "la%d" % i, "password": "sai-mat-khau"})
        self.assertEqual(attacker.call("/api/login", {"name": "chu", "password": PW})[0], 429)
        self.assertEqual(other.call("/api/login", {"name": "chu", "password": PW})[0], 200)
        self.assertEqual(other.call("/api/setup", {"code": "1", "name": "x", "password": PW})[0], 403)

    def test_totp(self):
        # vi du trong RFC 6238
        self.assertEqual(server.totp_code("GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ", 59 // 30), "287082")
        s = self.owner.call("/api/me/totp/new", {})[1]["secret"]
        now = int(time.time()) // 30
        self.assertEqual(self.owner.call("/api/me/totp", {"secret": s, "password": PW, "code": server.totp_code(s, now - 1)})[0], 200)
        c = self.client()
        self.assertTrue(c.call("/api/login", {"name": "chu", "password": PW})[1]["need_code"])
        good = {"name": "chu", "password": PW, "code": server.totp_code(s, now + 1)}
        self.assertEqual(c.call("/api/login", good)[0], 200)
        self.assertEqual(self.client().call("/api/login", good)[0], 401, "ma da dung phai bi tu choi")

    def test_token_never_stored_plain(self):
        rows = [r["token"] for r in self.app.all("SELECT token FROM sessions")]
        self.assertNotIn(self.owner.token, rows)

    def test_camera_address_lan_only(self):
        for url in ("http://8.8.8.8/", "http://127.0.0.1/", "http://169.254.169.254/", "file:///etc/passwd", "http://example.com/"):
            self.assertEqual(self.owner.call("/api/cameras", {"name": "x", "url": url})[0], 400, url)
        self.assertEqual(self.owner.call("/api/cameras", {"name": "x", "url": "192.168.1.5:81/stream"})[0], 200)

    def test_many_viewers_one_camera_connection(self):
        seqs, start = [], time.time()

        def watch():
            c, after = http.client.HTTPConnection("127.0.0.1", self.port, timeout=20), 0
            for _ in range(20):
                c.request("GET", "/api/cameras/1/frame?after=%d" % after, headers={"Authorization": "Bearer " + self.owner.token})
                r = c.getresponse()
                r.read()
                after = int(r.getheader("X-Seq"))
            seqs.append(after)
            c.close()
        ts = [threading.Thread(target=watch) for _ in range(5)]
        [t.start() for t in ts]
        [t.join() for t in ts]
        self.assertEqual(len(seqs), 5)
        self.assertLess(time.time() - start, 5)
        self.assertEqual(len(self.app.hub.cameras), 1)

    def pair(self, mach, name="Tủ điện", room="Bếp"):
        r = self.owner.call("/api/esps", {"id": mach.eid, "key": mach.text, "name": name, "room": room})
        self.assertEqual(r[0], 200, r)

    def device_ids(self, client=None):
        return {d["name"]: d for d in (client or self.owner).call("/api/devices")[1]["devices"] if d["esp"]}

    def test_esp_needs_its_own_key(self):
        a, b = FakeEsp(self.port), FakeEsp(self.port, "rl-ffffffffffff")
        self.assertEqual(a.post(a.body())[0], 401)
        self.pair(a)
        self.pair(b, "Mạch hai")
        self.assertEqual(a.post(a.body(), key=b.key)[0], 401)
        self.assertEqual(a.post(a.body())[0], 200)
        self.assertEqual(sorted(self.device_ids()), ["Den a", "Den b"])

    def test_esp_replay_rejected(self):
        a = FakeEsp(self.port)
        self.pair(a)
        self.assertEqual(a.post(a.body())[0], 200)
        self.assertEqual(a.post(a.body(), stamp=a.last)[0], 401)
        self.assertEqual(a.post(a.body(), stamp=esp.now_ms() + 10 * 60000)[0], 401)

    def test_esp_command_confirmed(self):
        a = FakeEsp(self.port)
        self.pair(a)
        a.run()
        d = self.device_ids()["Den a"]
        self.assertTrue(d["online"])
        start = time.time()
        self.assertEqual(self.owner.call("/api/devices/%d/set" % d["id"], {"on": True})[0], 200)
        self.assertLess(time.time() - start, 2)
        self.assertEqual(a.state, {"a": "on", "b": "off"})
        self.assertEqual(self.device_ids()["Den a"]["state"], "on")
        a.obey = False
        self.assertEqual(self.owner.call("/api/devices/%d/set" % d["id"], {"on": False})[0], 503)
        self.assertEqual(self.device_ids()["Den a"]["state"], "on")
        a.on = False

    def test_button_on_board_is_logged(self):
        """Bam nut tren mach thi vao lich su va hang cho SQL; lenh tu app khong bi ghi hai lan."""
        self.app.sql = sql_nha.Mirror(self.app, {})
        fan = {"id": "fan", "kind": "switch", "type": "fan", "name": "Quạt", "state": "off", "level": 67, "steps": 3}
        a = FakeEsp(self.port, channels=[fan])
        self.pair(a)
        queue = lambda: [(r["user_id"], r["action"]) for r in self.app.all("SELECT * FROM sqlqueue ORDER BY id")]
        a.post(a.body())
        name = self.app.one("SELECT name FROM devices WHERE ch='fan'")["name"]
        self.assertEqual(queue(), [])
        fan.update(state="on", level=33, by="button")
        a.post(a.body())
        a.post(a.body())            # gui lai cung trang thai: khong ghi them
        fan.update(level=67, by="switch")
        a.post(a.body())
        del fan["by"]
        fan.update(state="off")     # nhu khi mach khoi dong lai
        a.post(a.body())
        self.assertEqual(queue(), [(0, "level 33"), (-2, "level 67"), (-1, "off")])
        rows = [(r["who"], r["what"].split(" (")[0]) for r in self.app.all("SELECT * FROM log ORDER BY id")][-3:]
        self.assertEqual(rows, [("Nút trên mạch", "bật " + name), ("Công tắc ngoài", "chỉnh %s mức 67%%" % name), ("Mạch tự báo", "tắt " + name)])
        a.run()
        url = "/api/devices/%d/set" % self.app.one("SELECT id FROM devices WHERE ch='fan'")["id"]
        self.assertEqual(self.owner.call(url, {"level": 100})[0], 200)
        self.assertEqual(self.owner.call(url, {"on": False})[0], 200)
        a.on = False
        self.assertEqual(queue()[3:], [(1, "level 100"), (1, "off")])
        self.assertEqual([r["value"] for r in self.app.all("SELECT value FROM readings ORDER BY id")], [0, 33, 67, 0, 100, 0])
        # Lich su rieng cua thiet bi, va dong moi nhat trong danh sach
        lines = self.owner.call(url[:-4] + "/log")[1]["log"]
        self.assertEqual([(x["who"], x["on"], x["level"]) for x in lines], [
            ("chu", False, None), ("chu", True, 100), ("Mạch tự báo", False, None), ("Công tắc ngoài", True, 67), ("Nút trên mạch", True, 33)])
        mine = [d for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"]][0]
        self.assertEqual((mine["last"], mine["mates"]), (lines[0], 1))
        _, vy = self.add("vy")
        self.assertEqual(vy.call(url[:-4] + "/log")[0], 404)
        self.assertEqual(vy.call(url[:-4] + "/delete", {"board": True})[0], 403)
        # An khoi man hinh, hien lai, roi go han ca mach
        shown = lambda: [d["id"] for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"]]
        self.assertEqual(self.owner.call(url[:-4] + "/show", {"on": False})[0], 200)
        self.assertEqual(shown(), [])
        self.owner.call(url[:-4] + "/show", {"on": True})
        self.assertEqual(self.owner.call(url[:-4] + "/delete", {})[0], 400)
        self.assertEqual(self.owner.call(url[:-4] + "/delete", {"board": True})[0], 200)
        self.assertEqual((shown(), self.owner.call("/api/esps")[1]["esps"]), ([], []))

    def test_offline_esp_never_acts_late(self):
        a = FakeEsp(self.port)
        self.pair(a)
        a.post(a.body())
        d = self.device_ids()["Den a"]
        self.assertEqual(self.owner.call("/api/devices/%d/set" % d["id"], {"on": True})[0], 503)
        self.assertEqual(a.post(a.body())[1]["set"], {})

    def test_revoke_and_rekey(self):
        a = FakeEsp(self.port)
        self.pair(a)
        a.post(a.body())
        uid, c = self.add("an")
        d = self.device_ids()["Den a"]
        self.grant(uid, d["id"], "control")
        old, new = a.key, FakeEsp(self.port)
        self.pair(new, "Tủ mới")
        self.assertEqual(a.post(a.body(), key=old)[0], 401, "khoa cu phai het tac dung")
        new.post(new.body())
        self.assertEqual(self.device_ids(c)["Den a"]["id"], d["id"], "quyen da cap van con")
        self.assertEqual(self.owner.call("/api/esps/%s/delete" % a.eid, {})[0], 200)
        self.assertEqual(new.post(new.body())[0], 401)
        self.assertEqual(self.device_ids(), {})

    def test_stats_limits_and_notices(self):
        board = FakeEsp(self.port, "sen-0123456789ab")
        self.owner.call("/api/esps", {"id": board.eid, "key": board.text, "name": "Bếp", "room": "Bếp"})
        def temp(value):
            board.channels = [{"id": "t", "kind": "sensor", "name": "Nhiệt độ", "state": value}]
            self.assertEqual(board.post(board.body())[0], 200)
            self.app.history.last.clear()
            self.app.history.tick()
        temp("30 °C")
        sensor = next(d for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"])
        path = "/api/devices/%d/limits" % sensor["id"]
        self.assertEqual(self.owner.call(path, {"low": 40, "high": 35})[0], 400)
        self.assertEqual(self.owner.call(path, {"high": 35})[0], 200)
        temp("36 °C")
        temp("37 °C")
        got = self.owner.call("/api/stats/1")[1]["sensors"]
        self.assertEqual([(s["name"], s["value"], s["unit"], s["low"], s["high"]) for s in got], [("Bếp", 37.0, "°C", 30.0, 37.0)])
        notes = self.owner.call("/api/notices")[1]["notices"]
        self.assertEqual([(n["kind"], n["text"]) for n in notes], [("alert", "Bếp vượt ngưỡng: 36 °C")])
        self.assertEqual(self.owner.call("/api/devices")[1]["unread"], 1)
        self.owner.call("/api/notices/seen", {"id": notes[0]["id"]})
        self.assertEqual(self.owner.call("/api/devices")[1]["unread"], 0)
        # nguoi chua duoc cap quyen khong thay gi
        self.owner.call("/api/users", {"name": "vy", "password": PW, "role": "member"})
        vy = self.client()
        vy.call("/api/login", {"name": "vy", "password": PW})
        self.assertEqual(vy.call("/api/notices")[1]["notices"], [])
        self.assertEqual(vy.call("/api/stats/7")[1]["sensors"], [])
        self.assertEqual(vy.call(path, {"high": 1})[0], 403)

    def test_detected_features(self):
        """Mach tu bao chuc nang; chu nha them bot tung chuc nang."""
        board = FakeEsp(self.port, channels=[
            {"id": "den", "kind": "switch", "type": "light", "name": "Đèn", "state": "off", "level": 40},
            {"id": "quat", "kind": "switch", "type": "fan", "name": "Quạt", "state": "off", "level": 100, "steps": 3, "labels": ["Nhẹ", "Vừa", "Mạnh"]},
            {"id": "t", "kind": "sensor", "name": "Nhiệt độ", "state": "27 °C", "level": 5, "type": "<x>"}])
        self.owner.call("/api/esps", {"id": board.eid, "key": board.text, "name": "Phòng", "room": "Khách"})
        board.run()
        def mine():
            return {d["name"]: d for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"]}
        d = mine()
        self.assertEqual((d["Đèn"]["look"], d["Đèn"]["level"], d["Đèn"]["steps"]), ("light", 40, None))
        self.assertEqual((d["Quạt"]["look"], d["Quạt"]["level"], d["Quạt"]["steps"]), ("fan", 100, 3))
        self.assertEqual((d["Quạt"]["labels"], d["Đèn"]["labels"]), (["Nhẹ", "Vừa", "Mạnh"], None))
        self.assertEqual((d["Nhiệt độ"]["look"], d["Nhiệt độ"]["level"]), ("", None))
        den = "/api/devices/%d" % d["Đèn"]["id"]
        self.assertEqual(self.owner.call(den + "/set", {"level": 70})[0], 200)
        self.assertEqual((mine()["Đèn"]["state"], mine()["Đèn"]["level"]), ("on", 70))
        self.assertEqual(self.owner.call(den + "/set", {"level": 0})[0], 400)
        self.assertEqual(self.owner.call("/api/devices/%d/set" % d["Nhiệt độ"]["id"], {"level": 9})[0], 400)

        self.owner.call("/api/users", {"name": "vy", "password": PW, "role": "member"})
        self.owner.call("/api/users/2/grant", {"device": d["Đèn"]["id"], "level": "control"})
        vy = self.client()
        vy.call("/api/login", {"name": "vy", "password": PW})
        self.assertEqual(vy.call(den + "/show", {"on": False})[0], 403)
        self.assertEqual(self.owner.call(den + "/show", {"on": False})[0], 200)
        self.assertEqual(sorted(mine()), ["Nhiệt độ", "Quạt"])
        self.assertEqual(vy.call(den + "/set", {"on": True})[0], 404)
        shown = {f["name"]: f["shown"] for f in self.owner.call("/api/esps")[1]["esps"][0]["features"]}
        self.assertEqual(shown, {"Đèn": False, "Quạt": True, "Nhiệt độ": True})
        self.owner.call(den + "/show", {"on": True})
        self.assertEqual(vy.call(den + "/set", {"on": False})[0], 200)
        board.on = False

    def test_camera_pushed_from_other_network(self):
        cam = FakeEsp(self.port, "sw-0123456789ab", [{"id": "cam", "kind": "camera", "name": "Camera", "state": "", "push": True}])
        self.owner.call("/api/esps", {"id": cam.eid, "key": cam.text, "name": "Đồng hồ", "room": ""})
        link = http.client.HTTPConnection("127.0.0.1", self.port, timeout=30)   # mot ket noi giu suot
        stamp = [esp.now_ms()]

        def frame(body, key=None, channel="cam"):
            stamp[0] += 1
            link.request("POST", "/esp/frame", body, {"X-Nha-Id": cam.eid, "X-Nha-Time": str(stamp[0]), "X-Nha-Ch": channel,
                                                      "X-Nha-Sign": esp.sign_frame(key or cam.key, cam.eid, stamp[0], channel, body)})
            r = link.getresponse()
            return r.status, json.loads(r.read())
        self.assertEqual(frame(b"")[0], 409)
        self.assertEqual(cam.post(cam.body())[0], 200)
        self.assertEqual(frame(b"\xff\xd8x", key=b"k" * 32)[0], 401)
        self.assertEqual(frame(b"GIF89a")[0], 400)
        self.assertEqual(frame(b"\xff\xd8mot"), (200, {"more": False, "sync": False}))      # chua ai xem thi dung gui
        did = next(d["id"] for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"])
        time.sleep(3.1)                                                      # khung cu khong con duoc dua ra
        got = []
        view = threading.Thread(target=lambda: got.append(self.owner.call("/api/cameras/%d/frame" % did)))
        threading.Timer(0.5, view.start).start()
        start = time.monotonic()
        self.assertEqual(frame(b""), (200, {"more": True, "sync": False}))                  # mach duoc danh thuc khi co nguoi xem
        self.assertLess(time.monotonic() - start, 5)
        self.assertEqual(frame(b"\xff\xd8hai"), (200, {"more": True, "sync": False}))
        view.join()
        self.assertEqual(got, [(200, b"\xff\xd8hai")])
        self.assertEqual(self.client().call("/api/cameras/%d/frame" % did)[0], 401)
        link.close()

    def test_firmware_update(self):
        new = b"\xe9" + os.urandom(20000)
        files = {"ota.json": json.dumps({"quat-s3-dc": {"ver": "1.10", "size": len(new), "sha256": hashlib.sha256(new).hexdigest()}}).encode(),
                 "quat-s3-dc-ota.bin": new}
        self.app.updates.fetch = files.__getitem__
        fan = FakeEsp(self.port, "fan-0123456789ab")
        self.owner.call("/api/esps", {"id": fan.eid, "key": fan.text, "name": "Quạt", "room": ""})
        path = "/api/esps/" + fan.eid + "/update"

        def report(fw, wait=False):
            return fan.post(json.dumps({"fw": fw, "ota": "quat-s3-dc", "wait": wait, "ch": []}).encode())[1]

        def view():
            return next(e for e in self.owner.call("/api/esps")[1]["esps"] if e["id"] == fan.eid)["update"]

        def download(sha, key=None):
            fan.last = max(fan.last + 1, esp.now_ms())
            c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
            c.request("GET", "/esp/ota", headers={"X-Nha-Id": fan.eid, "X-Nha-Time": str(fan.last), "X-Nha-Sha": sha,
                                                  "X-Nha-Sign": esp.sign_ota(key or fan.key, fan.eid, fan.last, sha)})
            r = c.getresponse()
            return r.status, r.read()
        self.assertEqual(self.owner.call(path, {})[0], 503)             # mach chua noi
        report("1.9")
        view()
        time.sleep(0.3)
        self.assertEqual((view()["new"], view()["latest"]), (True, "1.10"))
        self.assertEqual(download(hashlib.sha256(new).hexdigest())[0], 404)      # chua ai bam cap nhat
        self.owner.call("/api/users", {"name": "vy", "password": PW, "role": "member"})
        vy = self.client()
        vy.call("/api/login", {"name": "vy", "password": PW})
        self.assertEqual(vy.call(path, {})[0], 403)

        threading.Timer(0.3, self.owner.call, args=(path, {})).start()
        start = time.monotonic()
        offer = report("1.9", wait=True)["ota"]                          # mach dang cho duoc danh thuc
        self.assertLess(time.monotonic() - start, 5)
        self.assertNotIn("ota", report("1.9"))                           # chi moi mot lan, mach bo do thi bao loi
        self.assertEqual(view()["state"], "loi")

        self.owner.call(path, {})
        time.sleep(0.3)
        offer = report("1.9")["ota"]
        self.assertEqual(download(offer["sha"], key=b"k" * 32)[0], 401)
        self.assertEqual(download(offer["sha"]), (200, new))
        self.assertEqual(view()["state"], "khoi-dong")
        report("1.10")
        self.assertEqual((view()["state"], view()["new"]), ("xong", False))

        files["quat-s3-dc-ota.bin"] = b"hong"                           # file sai SHA-256 thi khong bao gio toi mach
        for f in os.listdir(self.app.updates.folder):
            os.remove(os.path.join(self.app.updates.folder, f))
        self.owner.call(path, {})
        time.sleep(0.3)
        self.assertEqual(view()["state"], "loi")
        self.assertNotIn("ota", report("1.10"))

    def test_screen_setup(self):
        def jpeg(side=240, mark=0xC0, fill=b"x"):
            return (b"\xff\xd8\xff\xe0\x00\x04ab\xff" + bytes([mark]) + b"\x00\x0b\x08" + side.to_bytes(2, "big") * 2
                    + b"\x01\x01\x11\x00" + fill * 500 + b"\xff\xd9")

        def send(photo):
            return self.owner.call(base + "/photo", {"jpeg": base64.b64encode(photo).decode()})
        old = jpeg(fill=b"cu")
        row = {"id": "clock", "type": "clock", "x": 0, "y": 136, "w": 240, "h": 60, "size": 6, "color": "#FFFFFF",
               "visible": True, "blink": False, "text": ""}
        scr = {"imgs": [[0, len(old)]], "max": 3, "active": 0, "show": False, "every": 5, "loc": "Hà Nội", "sleep": False,
               "min": 10, "clock": True, "gif": True, "ssid": "Nha", "rssi": -60, "layout": man_hinh.write_layout([row])}
        files, seen = {0: old}, []
        e = FakeEsp(self.port, "sd-0123456789ab", [{"id": "man", "kind": "switch", "type": "screen", "name": "", "state": "on", "level": 33, "steps": 3}])

        def photo(method, sha="", name="", data=None):
            stamp = max(e.last + 1, esp.now_ms())
            sign = esp.sign_frame(e.key, e.eid, stamp, name, data) if data else esp.sign_ota(e.key, e.eid, stamp, sha)
            c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
            c.request(method, "/esp/photo", data, {"X-Nha-Id": e.eid, "X-Nha-Time": str(stamp), "X-Nha-Sha": sha, "X-Nha-Ch": name, "X-Nha-Sign": sign})
            r = c.getresponse()
            out = r.status, r.read()
            c.close()
            return out

        def loop():
            done = {}
            while e.on:
                status, out = e.post(json.dumps({"fw": "53", "wait": True, "ch": e.channels, "scr": scr, "done": done}).encode())
                order = out.get("scr")
                if not order:
                    continue
                seen.append(order)
                done, c = {"n": order["n"]}, order["c"]
                if c == "img":
                    time.sleep(0.002)
                    status, data = photo("GET", order["sha"])
                    if status != 200 or hashlib.sha256(data).hexdigest() != order["sha"]:
                        done["err"] = "Không tải được ảnh."
                        continue
                    slot = next(i for i in range(3) if i not in files)
                    files[slot] = data
                elif c == "del":
                    del files[order["slot"]]
                elif c == "get":
                    photo("POST", name="anh%d" % order["slot"], data=files[order["slot"]])
                else:
                    scr.update({k: v for k, v in order.items() if k in scr})
                scr["imgs"] = [[k, len(v)] for k, v in sorted(files.items())]
        self.owner.call("/api/esps", {"id": e.eid, "key": e.text, "name": "Màn hình", "room": "Bếp"})
        e.on = True
        threading.Thread(target=loop, daemon=True).start()
        time.sleep(0.4)
        d = next(x for x in self.owner.call("/api/devices")[1]["devices"] if x.get("look") == "screen")
        self.assertTrue(d["setup"])
        base = "/api/devices/%d/screen" % d["id"]
        state = self.owner.call(base)[1]
        self.assertEqual((state["place"], state["layout"], state["photos"]), ("Hà Nội", [row], [{"slot": 0, "size": len(old)}]))
        self.assertEqual(self.owner.call(base + "/photo/0"), (200, old))          # anh co san tren mach
        self.assertEqual(self.owner.call(base + "/photo/0"), (200, old))
        self.assertEqual([o["c"] for o in seen], ["get"])                         # lan sau lay tu may chu
        self.assertEqual(self.owner.call(base + "/photo/2")[0], 404)

        new = jpeg(fill=b"z" * 100)                                               # lon hon gioi han cua cac yeu cau khac
        got = send(new)[1]
        self.assertEqual([p["slot"] for p in got.get("photos", [])], [0, 1], got)
        self.assertEqual(self.owner.call(base + "/photo/1"), (200, new))
        for bad in (jpeg(200), jpeg(mark=0xC2), b"xin chao", jpeg()[:-3], jpeg(fill=b"q" * 130)):
            self.assertEqual(send(bad)[0], 400)
        self.assertEqual(photo("GET", hashlib.sha256(new).hexdigest())[0], 404)   # chi tai duoc luc dang gui
        send(jpeg(fill=b"y"))
        self.assertEqual(send(jpeg())[0], 400)                                    # da du 3 anh
        self.assertEqual([p["slot"] for p in self.owner.call(base + "/photo/1/delete", {})[1]["photos"]], [0, 2])

        state = self.owner.call(base, {"show": True, "every": 30, "place": {"name": "Đà Nẵng", "lat": 16.07, "lon": 108.2},
                                       "layout": [dict(row, y=10, text="Chào")]})[1]
        self.assertEqual((state["show"], state["every"], state["place"], state["layout"][0]["y"], state["layout"][0]["text"]),
                         (True, 30, "Đà Nẵng", 10, "Chào"))
        for bad in ({}, {"every": 0}, {"layout": []}, {"layout": [dict(row, text="a|b")]}, {"layout": [dict(row, x=240)]}, {"layout": [row, row]},
                    {"place": {"name": "x", "lat": 99, "lon": 0}}, {"c": "del"}, {"show": 1}):
            self.assertEqual(self.owner.call(base, bad)[0], 400, bad)

        self.owner.call("/api/users", {"name": "vy", "password": PW, "role": "member"})
        vy = self.client()
        vy.call("/api/login", {"name": "vy", "password": PW})
        uid = next(u["id"] for u in self.owner.call("/api/users")[1]["users"] if u["name"] == "vy")
        self.assertEqual(vy.call(base)[0], 404)
        self.owner.call("/api/users/%d/grant" % uid, {"device": d["id"], "level": "view"})
        self.assertEqual((vy.call(base)[0], vy.call(base + "/photo/0")[0]), (403, 403))
        e.on = False

    def test_slow_camera_keeps_last_picture(self):
        cam = camera.PushCamera("push:thu/cam")
        cam.push(b"\xff\xd8mot", 0)
        self.assertEqual(cam.wait_frame(3, 0.2), (1, b"\xff\xd8mot"))    # app hoi truoc, camera chua kip gui
        cam.at -= camera.SLOW
        self.assertEqual(cam.wait_frame(3, 0.2), (0, None))              # dung han thi bao mat hinh

    def test_pushing_camera_still_takes_commands(self):
        channels = [{"id": "cam", "kind": "camera", "name": "Camera", "state": "", "push": True},
                    {"id": "flash", "kind": "switch", "name": "Đèn", "state": "off"}]
        cam = FakeEsp(self.port, "cam-0123456789ab", channels)
        self.owner.call("/api/esps", {"id": cam.eid, "key": cam.text, "name": "Cổng", "room": ""})
        status, first = cam.post(cam.body())[:2]
        self.assertEqual((status, first["view"]), (200, []))
        ids = {d["kind"]: d["id"] for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"]}
        # Mach cho lenh o /esp/sync duoc bao ngay khi co nguoi mo camera.
        view = threading.Thread(target=self.owner.call, args=("/api/cameras/%d/frame" % ids["camera"],))
        threading.Timer(0.5, view.start).start()
        start = time.monotonic()
        self.assertEqual(cam.post(cam.body(wait=True))[1]["view"], ["cam"])
        self.assertLess(time.monotonic() - start, 5)
        # Dang gui hinh ma co lenh thi tra loi cua khung hinh nhac mach goi /esp/sync.
        press = threading.Thread(target=self.owner.call, args=("/api/devices/%d/set" % ids["switch"], {"on": True}))
        press.start()
        time.sleep(0.5)
        self.assertEqual(self.app.esp.push_frame(cam.eid, "cam", b"\xff\xd8x"), (True, True))
        self.assertEqual(cam.post(cam.body())[1]["set"], {"flash": True})
        view.join()
        press.join()

    def test_watch_camera_off_is_not_lost(self):
        watch = FakeEsp(self.port, "sw-0123456789ab", [{"id": "cam", "kind": "camera", "name": "Camera đồng hồ", "state": ""}])
        self.owner.call("/api/esps", {"id": watch.eid, "key": watch.text, "name": "Đồng hồ", "room": ""})
        def get():
            return next(d for d in self.owner.call("/api/devices")[1]["devices"] if d["esp"])
        watch.post(watch.body())
        self.app.history.tick()
        self.assertEqual((get()["online"], get()["resting"]), (True, False))
        watch.post(b'{"fw":"3.2.0","ch":[]}')
        self.assertEqual((get()["online"], get()["resting"]), (False, True))
        self.app.history.up[get()["id"]] = time.monotonic() - 1000
        self.app.history.tick()
        self.assertEqual(self.owner.call("/api/notices")[1]["notices"], [])
        self.assertEqual(self.owner.call("/api/cameras/%d/frame" % get()["id"])[0], 503)

    def test_camera_frames_ahead(self):
        cam = self.app.hub.get(self.app.sim_base + "/cua/stream")
        seq, _ = cam.wait_frame(0, 5)
        self.assertGreater(cam.wait_frame(seq + 3, 5)[0], seq + 3)
        self.assertLess(cam.wait_frame(seq + 1000, 5)[0], seq + 1000)

    def test_rename_and_owner_only(self):
        a = FakeEsp(self.port, "cam-0123456789ab", [{"id": "cam", "kind": "camera", "state": ""}])
        self.pair(a, "Sân")
        a.post(a.body())
        self.assertEqual(self.owner.call("/api/esps/" + a.eid, {"name": "Sân sau", "room": "Vườn"})[0], 200)
        self.assertEqual(self.device_ids()["Sân sau"]["room"], "Vườn")
        self.assertEqual(a.post(a.body())[1]["name"], "Sân sau")
        _, c = self.add("an")
        self.assertEqual(c.call("/api/esps")[0], 403)
        self.assertEqual(c.call("/api/esps/" + a.eid + "/delete", {})[0], 403)
        self.assertNotIn(a.text, json.dumps(self.owner.call("/api/esps")[1]), "khoa khong bao gio gui lai cho app")

    def test_esp_camera_stream_needs_token(self):
        a = FakeEsp(self.port, "cam-0123456789ab")
        cam = camera_gia_lap.start(0, "/cua/stream?t=" + esp.camera_token(a.key))
        a.channels = [{"id": "cam", "kind": "camera", "port": cam.server_address[1], "path": "/cua/stream"}]
        self.pair(a, "Sân")
        self.assertEqual(a.post(a.body())[1]["cam"], esp.camera_token(a.key))
        status, jpeg = self.owner.call("/api/cameras/%d/frame" % self.device_ids()["Sân"]["id"])
        self.assertEqual((status, jpeg[:2]), (200, b"\xff\xd8"))
        cam.shutdown()
        cam.server_close()


class NovaTest(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.app = server.App(os.path.join(self.dir.name, "t.db"))
        for name, role in (("chu", "owner"), ("an", "member"), ("binh", "member")):
            self.app.run("INSERT INTO users(name,role,pw) VALUES(?,?,'x')", name, role)
        self.web = server.make_server(self.app, "127.0.0.1", 0)
        threading.Thread(target=self.web.serve_forever, daemon=True).start()
        self.who = {}
        for u in self.app.all("SELECT * FROM users"):
            c = Client(self.web.server_address[1])
            c.token, c.uid = self.app.new_session(u["id"]), u["id"]
            self.who[u["name"]] = c
        self.an = self.who["an"]
        self.url = "/api/nova/%d/NovaOS-3F2A" % self.an.uid

    def tearDown(self):
        self.web.shutdown()
        self.web.server_close()
        self.app.sim.shutdown()
        self.app.sim.server_close()
        self.app.db.close()
        self.dir.cleanup()

    def sync(self, **more):
        return self.an.call("/api/nova/sync", dict({"id": "NovaOS-3F2A"}, **more))

    def later(self, **more):
        box = []

        def go():
            try:
                box.append(self.sync(**more))
            except OSError:         # bai thu xong truoc khi het gio cho
                pass
        t = threading.Thread(target=go, daemon=True)
        t.start()
        time.sleep(0.2)
        return lambda: (t.join(10), box[0])[1]

    def test_commands_reach_the_board(self):
        self.assertEqual(self.sync()[1], {"cmds": [], "watch": False, "need": True})
        wait = self.later(st={"v": "0.7.0", "vol": 5})
        began = time.monotonic()
        self.assertEqual(self.an.call(self.url, {"t": "vol", "v": 30})[0], 200)
        status, out = wait()
        self.assertEqual((status, [json.loads(c) for c in out["cmds"]], out["watch"]), (200, [{"t": "vol", "v": 30}], True))
        self.assertLess(time.monotonic() - began, 1)
        self.assertEqual(self.sync(st={"v": "0.7.0", "vol": 30}, re={"t": "ls"})[1]["cmds"], [])
        seen = self.an.call(self.url)[1]
        self.assertEqual((seen["online"], seen["st"]["vol"], seen["re"], seen["rseq"]), (True, 30, {"t": "ls"}, 1))
        self.assertEqual(self.an.call("/api/nova")[1]["boards"], [{"user": self.an.uid, "id": "NovaOS-3F2A", "online": True, "v": "0.7.0"}])

    def test_opening_the_app_wakes_the_board(self):
        wait = self.later(st={"vol": 1})
        seen = []
        t = threading.Thread(target=lambda: seen.append(self.an.call(self.url)[1]))
        t.start()
        self.assertTrue(wait()[1]["watch"])
        self.sync(st={"vol": 2})
        t.join(5)
        self.assertEqual(seen[0]["st"]["vol"], 2)

    def test_only_same_account_or_owner(self):
        self.later(st={"v": "1"})
        for path, body in ((self.url, None), (self.url, {"t": "get"})):
            self.assertEqual(self.who["binh"].call(path, body)[0], 404)
            self.assertEqual(self.who["chu"].call(path, body)[0], 200)
            self.assertEqual(Client(self.an.port).call(path, body)[0], 401)
        self.assertEqual(self.who["binh"].call("/api/nova")[1]["boards"], [])
        self.assertEqual(Client(self.an.port).call("/api/nova/sync", {"id": "NovaOS-3F2A"})[0], 401)

    def test_refuses_dangerous_or_bad_commands(self):
        self.later(st={"v": "1"})
        for body in ({"t": "net", "a": "forget"}, {"t": "house", "a": "logout"}, {"t": "set", "k": "net", "v": False}, {"t": ["get"]}, {"t": "set", "k": {}}, {"t": "note", "body": "\ud83d"},
                     {"t": "pull"}, {}, {"t": "note", "body": "đ" * 300}):
            self.assertEqual(self.an.call(self.url, body)[0], 400, body)
        for name in ("NovaOS-xyz", "../x", None, 5):
            self.assertEqual(self.an.call("/api/nova/sync", {"id": name})[0], 400)

    def test_offline_and_stale(self):
        self.sync()
        board = self.app.nova.boards[self.an.uid, "NovaOS-3F2A"]
        self.assertEqual(self.an.call(self.url, {"t": "get"})[0], 200)
        board.cmds = [(at - nova.OLD - 1, c) for at, c in board.cmds]
        self.assertEqual(self.sync(st={})[1]["cmds"], [], "lenh cu khong chay lai")
        board.seen -= nova.SEEN + 1
        self.assertEqual(self.an.call(self.url, {"t": "get"})[0], 503)
        self.assertFalse(self.an.call(self.url)[1]["online"])

    def test_many_boards_and_session_renewal(self):
        for i in range(nova.MAX_BOARDS + 3):
            self.an.call("/api/nova/sync", {"id": "NovaOS-%04X" % i})
        self.assertEqual(len(self.an.call("/api/nova")[1]["boards"]), nova.MAX_BOARDS)
        key = server.token_hash(self.an.token)
        self.app.run("UPDATE sessions SET expires=? WHERE token=?", int(time.time()) + 3600, key)
        self.sync()
        self.assertGreater(self.app.one("SELECT expires FROM sessions WHERE token=?", key)["expires"], time.time() + 29 * 86400)
        wait = self.later(st={"v": "1"})
        self.app.run("UPDATE users SET disabled=1 WHERE id=?", self.an.uid)
        self.who["chu"].call(self.url, {"t": "get"})
        self.assertEqual(wait()[0], 401, "khoa tai khoan la bo mat quyen ngay")


class ResetTest(unittest.TestCase):
    def test_reset_owner_password(self):
        from unittest import mock
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "t.db")
            app = server.App(path)
            app.run("INSERT INTO users(name,role,pw,totp) VALUES('Tuấn','owner',?,'x')", server.hash_password("mat khau cu 1"))
            with mock.patch("builtins.input", return_value="1"), mock.patch("getpass.getpass", return_value="mat khau moi 1"), mock.patch("builtins.print") as out:
                self.assertTrue(dat_mat_khau.main(path))
            self.assertIn("Tuấn", str(out.mock_calls))
            web = server.make_server(app, "127.0.0.1", 0)
            threading.Thread(target=web.serve_forever, daemon=True).start()
            c = Client(web.server_address[1])
            self.assertEqual(c.call("/api/login", {"name": "Tuấn", "password": "mat khau cu 1"})[0], 401)
            self.assertEqual(c.call("/api/login", {"name": "Tuấn", "password": "mat khau moi 1"})[0], 200)
            for pw, again in (("ngan", "ngan"), ("mat khau moi 1", "khac hoan toan")):
                with mock.patch("builtins.input", return_value="1"), mock.patch("getpass.getpass", side_effect=[pw, again]), mock.patch("builtins.print"):
                    self.assertRaises(SystemExit, dat_mat_khau.main, path)
            web.shutdown()
            web.server_close()
            app.sim.shutdown()
            app.sim.server_close()
            app.db.close()


if __name__ == "__main__":
    unittest.main()
